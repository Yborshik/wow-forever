# WoW Forever — trade reference (sub-skill of wow-forever)

Details behind `docs\trade.md`. **Don't read this for a normal "що крафтити" report.** Read the section you need when you debug the data, change the scripts or addon, or answer a question about the API, sellers, the collector or the recipe catalog.

## Data pipeline (in-game side)

1. **Auctionator** does the in-game auction house scans. Its own DB (`SavedVariables\Auctionator.lua`, `AUCTIONATOR_PRICE_DATABASE`) is **binary-serialized**, so don't try to parse it.
2. **CraftAdvisor** is our addon (source in `addon\CraftAdvisor\` in this skill, deployed to `<wowPath>\Interface\AddOns\`). It gets prices through `Auctionator.API.v1` in-game and writes everything readable to
   `<wowPath>\WTF\Account\<account>\SavedVariables\CraftAdvisor.lua`. `analyze.ps1` finds that file by itself.
3. "Scan professions" (`/ca update`) opens, scans and closes every profession window through `C_TradeSkillUI.OpenTradeSkill`, then shows a Reload popup that writes the data to disk. Recipes are scanned only this way (since 1.5.2 opening a profession window by hand does not scan it).
   - `/ca` shows status, `/ca top [N]` shows a quick in-game profit list, and `/ca save` saves and reloads without scanning.
   - Gotcha: `/ca save` writes the data *before* the reload, so after editing the addon files the user must `/reload` first, or the old code writes the file.
   - The bank and the AH can't be opened from an addon (they need the NPC), and AH scanning must stay manual (no automation).

## CraftAdvisorDB schema

```
CraftAdvisorDB = {
  version = 1, pricesUpdated = <unix>, auctionator = true|false,
  chars = {
    ["Name"] = {          -- name only (the realm is empty in Forever); old data may use "Name-"
      class, level, money (copper), bagsScanned, bankScanned,
      location = { zone, subZone?, map?, mapID?, x?, y? (percent, like /way; nil in instances),
                   instance? ("party"|"raid"|"pvp"|"arena"|"scenario"), t },  -- last known, as of the last save
      bags = { [itemID] = count }, bank = { [itemID] = count },
      professions = {
        ["Tailoring"] = { rank, maxRank, scanned, isCraft?,   -- isCraft = Enchanting craft window
          recipes = { { name, difficulty ("optimal"/"medium"/"easy"/"trivial"),
                        output = itemID|nil, minMade, maxMade, cooldown?,
                        reagents = { { id, qty } } } } } } } },
  items = { [itemID] = { name, quality, stack, vendorSell, ah, ageDays, vendorBuy } },
  settings = { trackSellers (false), scansToKeep (1-3, default 3), minimap = { hide?, minimapPos? } },  -- set in the in-game window
  market = {                                   -- our own full AH scans: the newest + a small buffer
    older? = { <scan>, ... },                  -- previous scans, oldest first (scansToKeep - 1 at most)
    latest = { time, listings, itemCount, seconds,       -- <scan>:
      items = { [itemID] = { name?, n = listings, q = total qty, s = distinct sellers,
                             min, p25, med,        -- per-unit buyout; p25/med weighted by quantity
                             ladder = "price:qty,price:qty,...",   -- first 8 price levels
                             sellers? = "name:qty:minUnit:listings,..." } },   -- top 10 by qty, only with tracking
      sellers? = { [name] = { listings, qty, value (listed copper), items } } },   -- only with tracking
    live? = { time, items = { [itemID] = { t, name, n, q, s, min, p25, med, ladder, partial? } | { t, name, none } } },  -- "Refresh my items"
    -- (before 1.3: history / sellerHistory lived here; the addon deletes them on load, the archive below replaces them)
  },
  mySales = { { kind, item, qty, price, net, cut, id?, t, exp, char } },   -- own AH mails, see "Own AH results"
  ahLog = { { t, char, kind, id?, item?, qty?, unit?, price?, bid?, deposit?, duration?, auction?, ok?, bidOnly?, from?, subject? } },  -- live actions
  addonVersion = "1.2.0", addonLoaded = <unix>,   -- build the game loaded (check-addon.ps1)
}
```
All money values are in copper (1g = 10000c). `ah` is Auctionator's latest price. `vendorBuy` is set only for items Auctionator has seen at a merchant.

## Seller tracking

**Opt-in, in game:** the CraftAdvisor window (minimap icon or `/ca`) → "Save seller names in market scans" (`CraftAdvisorDB.settings.trackSellers`, default false for people the skill is shared with). It applies to the next market scan. Without it only the seller *count* is stored. Names come only from in-game scans; the Battle.net API has none. Scripts can't change addon settings (the game owns the file); tell the user where to click.
- Reports: `analyze.ps1 -Sellers [-Top N]` (biggest sellers by listed value, with the user's own characters marked "(you)"), `-Seller <Name>` (what they list, their share of each item's quantity, and history), and `-Market <ids>` also lists sellers per item.
- Use it for competition: who dominates a market, who undercuts, and whether a market is one big seller (risky to enter) or many small ones. Don't use it to single out or harass players. Present it as market structure.

## In-game market scan (Forever has the modern AH)
- `C_AuctionHouse.ReplicateItems()` returns **every listing at once**. The server allows it once per 15 min.
- `C_AuctionHouse.ReplicateItems()` scans are read **only when the user presses "Scan market"** (`/ca scan`, at an open AH); since 1.5.2 full scans other addons start by themselves (Auctionator replicate mode, **Blackthornes Tradeskills "Auto Scan"** on every AH visit) are ignored. They still use up the per-player 15-min limit, so the "Scan market" cooldown counts them. `market.latest.by` is always CraftAdvisor in new scans (older ones may say Auctionator / Blackthornes / another addon). The AH must stay open until "market scan saved" is printed. After that a Reload popup appears.
- Prefer `market.latest` over `items[].ah`: it has depth (q, n, s) and median, so outliers can be spotted. `items[].ah` is just Auctionator's last minimum.
- One scan of the whole AH (~7000 items) is ~1.7 MB in `CraftAdvisor.lua` (~2x with seller names). So the addon keeps only `scansToKeep` scans (`latest` + `older`, the buffer covers scans made without a Reload in between), and the scripts archive them.

### Refresh my items (live per-item prices)
- CraftAdvisor window → **"Refresh my items"** (or `/ca refresh`), at an open AH. One click = one pass of `C_AuctionHouse.SendSearchQuery` per item, like Auctionator's shopping list: no 15-min limit, but paced (>= 1.5 s between requests, 10 s pause after `AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED`) because the request channel is shared with the player and other addons; about 2 s per item. The progress bar text says what it waits for (item info, pacing, "AH busy", "too fast" pause, answer). Clicking again stops it. It never repeats by itself.
- Items: own auctions (`QueryOwnedAuctions`) plus outputs and reagents of every scanned character's recipes; items with a known `vendorBuy` and bind-on-pickup items are skipped.
- Stored in `market.live = { time, items = { [itemID] = { t, name, n, q, s, min, p25, med, ladder, partial? } | { t, name, none = true } } }`. Same fields as a scan item; `n` = result rows (commodities: price rows, not single auctions, so n is much smaller than in a full scan; gear: about one row per auction), `s` = approximate seller count (from the owners the AH lists per row; not comparable with a scan), non-commodity `buyoutAmount` is per unit (1.4.2-1.5.0 divided it by quantity: their prices of stacked non-commodities such as quivers are far too low), `partial` = only the cheapest result pages loaded (q is still the server total), `none` = not on the AH at time `t`. Entries older than 3 days are dropped on the next refresh.
- `analyze.ps1` overlays an item's live entry on the snapshot (API or game scan) when `t` is newer: it prints a `LIVE PRICES:` header line, such items get `src=live`, and `none` removes the item (so it falls back to the Auctionator price and is flagged not-listed-now). `-Market` prints `source: live refresh <time>`. History/trends still come from the snapshots.

### Game scan archive
`archive-scans.ps1` (every `ah-watch` cycle) and `analyze.ps1` (every start) copy each scan still in the file into `dataDir\game-scans\`, once per scan time (`archived.txt`):
- `scans\<yyyy-MM-ddTHH-mm-ss>.tsv.gz`: the full scan (`item name n q s min p25 med ladder sellers`), ~200 KB; `...-sellers.tsv.gz` with per-seller totals when names were saved. Kept `gameScanDays` (30).
- `items-<yyyy-MM>.csv`: `time,item,min,p25,med,qty,listings,sellers`, one line per item per scan (~300 KB per scan); `sellers-<yyyy-MM>.csv`: `time,seller,listings,qty,value,items`. Kept `historyDailyDays`. `analyze.ps1 -Market` / `-Seller` print this history.
- A scan that drops out of the addon's buffer before any script ran (more scans than `scansToKeep` between two runs with the game file saved) is lost; that is rare.

## AH collector (built 2026-11-28)

Code lives in this skill folder. Settings, profile and data are in `%USERPROFILE%\wow-forever-ah\` (created by `setup.cmd` from `settings.template.json`).
- **`settings.json`** (user-editable): `wowPath` (the `_forever_` folder), `apiConfig` (path to the credentials), `dataDir`, `endpoints` (`commodities`, `items`), **`rawRetentionDays`** (default 2), `historyHourlyDays` (7; older hourly data is compacted to daily), `historyDailyDays` (365), `ladderLevels` (8), for the watcher `fetchMinute` (25) and `retryMinutes` (5), and `gameScanDays` (30, full in-game scan files). Change values here; never hard-code them in scripts. Addon settings are not here: they live in the game (`CraftAdvisorDB.settings`). An `addon` section left in an older settings.json is ignored.
- **`fetch-ah.ps1`** does one run (about 20 s). If the newest snapshot it has is less than 1 h old (by its `Last-Modified` in `state.json`), it exits at once without any network call, because Blizzard publishes only one snapshot per hour. After that it asks with `If-Modified-Since`, so a run with nothing new costs about 1 s. `-Force` skips both checks and re-downloads.
- **`ah-watch.cmd` / `ah-watch.ps1`** is a console app that the user runs by double-click. It fetches immediately, then every hour at `fetchMinute`. If the snapshot is over 62 min old, it retries every `retryMinutes`, backs off on errors, and re-reads the settings each cycle. It shows a live countdown; Ctrl+C stops it. It runs the fetch as a child process, so memory is freed each cycle.
- Hourly collection is done by the user running the launcher `%USERPROFILE%\wow-forever-ah\ah-watch.cmd` (written by setup; it calls the skill's `ah-watch.cmd` at its current path, and a running watcher warns when a newer version was installed). There is no Task Scheduler task; ask before creating one.
- Output in `dataDir`:
  - `raw\<yyyy-MM-ddTHH-mm>Z_<endpoint>.json.gz`: API bytes as received, pruned after `rawRetentionDays`;
  - `latest.json`: `{snapshotUtc, snapshotUnix, house, auctions, itemCount, items: {id: {n, q, min, p25, med, ladder}}}`, about 0.75 MB;
  - `history\hourly\yyyy-MM-dd.csv`: `time,item,min,p25,med,qty,listings`, about 270 KB per snapshot;
  - `history\daily\yyyy-MM.csv`: `date,item,min,medAvg,qtyAvg,listingsAvg,points`;
  - `history\sales\` and `history\sales-daily\`: the sales estimate (see "Sales estimation");
  - `fetch.log`, `state.json` (last-modified per endpoint) and `sales-state.json`;
  - `items.json`: the item name index (below).

## Cloud data source (`dataSource`, built 2026-11-29)

`settings.json` → `dataSource`: `cloud` (default: ready-made data, no API key) or `local` (this PC calls the Battle.net API, as above). A settings file from before 1.6.0 without `dataSource` stays `local` when its API key file exists (`Get-WfSettings`); setup does the same when it has no answer. In cloud mode, `raw` files left from local mode are pruned after `rawRetentionDays`.
- **Cloud side:** the public repo `github.com/Yborshik/wow-forever-data` runs the workflow `collect.yml` (Windows runner, `workflow_dispatch` only). It is triggered by an external cron (a cron-job.org job POSTs `/actions/workflows/collect.yml/dispatches` at :27 and :52 UTC with a fine-grained PAT that has Actions read/write on the data repo only); GitHub's own `schedule` trigger was dropped on 2026-11-29 because it fired about 1 of 17 slots. A fork needs its own external trigger, or can add `schedule:` back and accept missed runs. Manual "Run workflow" works too. It checks out this plugin repo (`main`) and runs `collector\cloud-ci.ps1`:
  1. restore: `cloud-sync.ps1 -Collector`, which also restores `state.json`, `sales-state.json` and the newest raw file per endpoint, so diff-ah can compare with the previous snapshot;
  2. `fetch-ah.ps1`;
  3. `cloud-publish.ps1`.
  The API credentials are the repo secret `BNET_API` (the whole `.bnet-api.json`). It collects one auction house: `cloud.house` (113, EU).
- **Release `ah-latest`:** `manifest.json` (`{v, house, region, snapshotUnix, snapshotUtc, published, files: [{p, a, h, n, c}]}`: path, asset name, sha256 of the file as stored, size, `c=1` = collector-only) + one gzipped asset per file (`history.hourly.2026-11-29.csv.gz`, ...). Publish uploads only changed files, `manifest.json` last, and deletes assets no longer listed. Download URL: `https://github.com/<repo>/releases/download/<tag>/<asset>`. GitHub answers 404 when the request has no `Accept` header.
- **Client** (`cloud-sync.ps1`; `fetch-ah.ps1` hands over to it when `dataSource = cloud`, so ah-watch, `analyze -Refresh` and trade.md's "run fetch-ah first" work unchanged):
  - skips the network while `latest.json` is < 1 h old;
  - downloads only files whose hash differs from `cloud-state.json`, checks each hash, retries while the job is replacing an asset, and writes `latest.json` last;
  - deletes files the cloud dropped, but only ones it got from the cloud;
  - `items.json`: keeps local names the cloud index lacks (in-game names), then runs `ah.ps1 index`, which makes no API calls in cloud mode, only adds names seen in game.
  - Never touches `game-scans\`, `raw\` or the CraftAdvisor data. A full first sync is about 2 MB and 3 s.
- ah-watch in cloud mode syncs at `cloud.syncMinute` (40) instead of `fetchMinute`, and retries every `retryMinutes` while the snapshot is > 62 min old. The external trigger fires on time; the job itself takes 1-2 min.
- **Delays:** Blizzard publishes at about :22 UTC; the cloud copy is ready a few minutes after the job runs (:27 or :52 UTC + about 1-2 min for the job).
- **Other houses/regions:** use `local`, or fork the data repo, set its own `BNET_API` secret and point `cloud.repo` / `cloud.house` at it.

## Item index (`items.json`)

About 2 MB of static item data, **not AH prices** (those are in `latest.json` and `history\`). It holds ~19.6k items with `n` name, `q` quality, `c/s` class/subclass, `lvl` (item level), `rl` (required character level; 0 = none or unknown; older indexes get it backfilled once by `index`, about 100 search calls), `src`, `sell` (what a vendor pays the player: the price floor, used by `deals`) and `buy`.
- **`buy` is Blizzard's base purchase price and exists for every item, even ones no vendor sells (e.g. Light Leather), so never use it as a reagent cost or as proof that a vendor sells the item.** For real vendor availability and prices use CraftAdvisor `vendorBuy` (Auctionator's merchant cache) or Mastercraft `VendorData.lua`.
- Sources in order: `forever` (static-forever search), `classic` (static-classic1x search or direct `/item/{id}`; old items Forever didn't re-publish, e.g. 647 Destiny), `game` (names CraftAdvisor saw in game) and `miss` (about 200 brand-new Forever items unknown to every API, shown as `#id`; they get names after an in-game "Scan market" plus `ah.ps1 index`).
- `fetch-ah.ps1` runs `index` after every new snapshot, and `ah.ps1` builds it automatically the first time it's missing (about 1–2 min). `index -Full` retries the unknown ids.

## Battle.net API

Credentials and settings: the `apiConfig` file, by default `%USERPROFILE%\.bnet-api.json` (`id`, `secret`, `region`=eu, `namespace`=dynamic-forever-eu, `ruleset`=1, `house`). `setup.cmd` creates it. Endpoint facts verified 2026-11-28 on EU.
- Token: `POST https://oauth.battle.net/token`, basic auth id:secret, `grant_type=client_credentials`. Lasts 24 h.
- Houses: `GET https://eu.api.blizzard.com/data/wow/ruleset/1/auctions/?namespace=dynamic-forever-eu`. IDs 110–125 (no 122); 112/115/118 are always empty. Every ruleset lists the same houses, so the API does not say which ruleset a house serves.
- Listings: `.../ruleset/1/auctions/{house}/commodities?namespace=dynamic-forever-eu` → `auctions[] = {item:{id}, quantity, unit_price (copper), time_left}`. About 10 MB, refreshed hourly at about :22 UTC. `If-Modified-Since` returns 304. No seller names.
- **Non-commodities (gear and other unstackable items) have a separate endpoint:** `.../ruleset/1/auctions/{house}?namespace=dynamic-forever-eu` (without `/commodities`). About 20 MB, about 207k auctions and 5.7k items. Each entry is `{id, item:{id, bonus_lists, modifiers}, buyout (total, copper), quantity, time_left}`, so per-unit price = buyout/quantity. Some entries have no buyout (bid only). **Crafted gear (e.g. Dark Leather Tunic 2317) is only here.** `/commodities` covers only stackables (about 150k auctions, 1.35k items). `/items` returns 404.
- **Which house is the user's:** the API doesn't say. Each faction has several houses (one per ruleset group), and Blackwater is the neutral AH. **`find-house.ps1`** downloads every house's commodities and compares the minimum prices with in-game prices in CraftAdvisor.lua. The right house has a clearly lower median deviation (about 16% vs 33%+ in the first real test). `-Save` writes it into `house`. Re-run it after a fresh in-game scan if the top two are close. The chosen house is recorded in the user's profile.md.
- `connected-realm/index` returns 404 for Forever: use the ruleset paths.
- In PowerShell, build URLs as `"$b/recipe/$($id)?$ns"`. `"$id?..."` breaks because `?` becomes part of the variable name.
- Static data (`namespace=static-forever-eu`): `/profession/index`, `/profession/{id}/skill-tier/{tier}` (categories → recipes), `/recipe/{id}` = name, crafted item, quantity and reagents only. **No learn skill, source or skill-up data.** Tier min/max skill is wrong (Leatherworking says 1–75 for 593 recipes), and it includes a "SEASON OF DISCOVERY" category that may not exist in Forever. Use it only to cross-check Mastercraft.
- Source of these endpoint facts: public repo FrancoisCordier/forever-broke, `docs/api-notes.md`.

## Mastercraft data (recipe catalog)

Files in `Interface\AddOns\Mastercraft\`, generated by its author from Wowhead Forever data (snapshot 2026-11-14), so they may lag behind patches:
- `RecipeData.lua`: `ns.RECIPE_INFO[profession][recipe name] = { s = skill to learn, t = trainer|start|vendor|quest|drop|world|object|crafted|unknown, w = short where, d = details, i = spell id, p = recipe item, o = output item, r = "itemID:qty,...", n = made per craft, v = vendor NPC ids, q = alternative recipe items }`.
- `SkillUpData.lua`: `ns.SKILLUP[spell id] = { orange, yellow, green, grey }` (0 = it skips that colour).
- `TrainerData.lua` (trainers by rank, NPC places) and `VendorData.lua` (who sells each material).
- No trainer training costs. Drop rates are Wowhead's estimates.
- Read by `Read-MastercraftData` (`common.ps1`; `Get-SkillColour` / `Get-SkillChance` turn the thresholds into a colour and a skill-up chance). `analyze.ps1` uses it for the SKILL-UP chances and colours, the `TIP:` lines and `-Learn`. Known recipes are matched by the scanned recipe `id` (= spell id), else by name. Vendor prices come from `d` ("Costs 1g 20s"), the NPC and zone from its "Sold by" lines; `(A)`/`(H)` there is compared with the `faction` setting.

## Sales estimation (built 2026-11-28: `collector\diff-ah.ps1`)

`fetch-ah.ps1` calls `diff-ah.ps1` after every new snapshot. It compares each raw file with the previous one of the same endpoint, auction id by auction id, and catches up on every pair not processed yet (`sales-state.json` = last processed file per endpoint; `-Rebuild` redoes the hours the raw files still cover and keeps older rows, which can't be recomputed). About 10 s per pair.
- Auction `id`s are stable between snapshots. Classification of each old lot:
  - same id, smaller quantity (commodities only) → `certain` sale, also counted in `sold`;
  - vanished while it had `SHORT`/`MEDIUM` left (or `LONG` when snapshots are > 2 h apart), or a bid-only lot → `ended` (expired or sold, unknown);
  - vanished with `LONG`/`VERY_LONG` left: `sold` if no cheaper old lot of the same item survived (same bonus variant for gear: `bonus_lists`/`modifiers` minus `context`), else `cancel` (buyers take the cheapest lot first). Ties count as sold.
  - lots that appeared → `new` / `newLots`.
- Pairs more than 6 h apart are skipped.
- Output: `history\sales\yyyy-MM-dd.csv` = `time,item,from,sold,soldValue,certain,cancel,ended,new,newLots` (one row per item with activity, about 6.7k rows / 300 KB per hour); days older than `historyHourlyDays` are summed into `history\sales-daily\yyyy-MM.csv` = `date,item,sold,soldValue,certain,cancel,ended,new,snapshots`.
- **Limits, say them when quoting:** it is an estimate. A seller cancelling the cheapest lot looks like a sale. A gear lot with a unique variant always counts as sold when it vanishes early. A cancel+repost can't be told apart from a buy at a tie price. Compare `sold` with `cancel`/`new` and with the user's own results (`-MySales`).
- Readers: `ah.ps1 sales <item>|[-Hours N] [-Class]`, and `analyze.ps1` (`s2h`/`s7h`/`s24h`/`s7d` + `sold@` columns, `NO-SALES` and `ASK>SOLD` flags).
- In-game replicate data has no auction id and the API has no seller names. Joining them would need fingerprints of (item, quantity, buyout).

## Own AH results (`CraftAdvisorDB.mySales`, added 2026-11-28)

The addon reads the mailbox on `MAIL_SHOW` / `MAIL_INBOX_UPDATE` (only while the user has it open): `GetInboxInvoiceInfo` gives `seller` (sold) and `buyer` (bought) invoices, and the subjects `AUCTION_EXPIRED_MAIL_SUBJECT` / `AUCTION_REMOVED_MAIL_SUBJECT` give expired and cancelled lots. Entries: `{ kind = sold|bought|expired|cancelled, item (name), qty, price (total buyout), net (gold received), cut, id? (expired/cancelled only), t (≈ arrival = mail expiry - 30 d), exp, char }`, last 3000 kept. A mail is not logged twice: it matches on kind/item/price/qty and an expiry within 10 min. It records only mails still in the box when it's opened, so sales whose mail was taken before the addon update are lost. Report: `analyze.ps1 -MySales [-Days N]`.
- **Live actions (`ahLog`, addon 1.2.0):** passive `hooksecurefunc` post-hooks, each wrapped in `pcall`, on calls the user makes (nothing is automated):
  - `C_AuctionHouse.PostItem` / `PostCommodity` → `posted` (unit price, qty, deposit from `Calculate*Deposit`). `AUCTION_HOUSE_AUCTION_CREATED` sets `ok` + `auction`, and `OWNED_AUCTIONS_UPDATED` fills a missing item.
  - `CancelAuction` → `cancelled`. Item, qty and price come from the owned-auctions cache, which is filled when the Auctions tab has been open. `AUCTION_CANCELED` sets `ok`.
  - `ConfirmCommoditiesPurchase` + the `COMMODITY_PRICE_UPDATED` quote → `bought` (exact unit and total), logged on `COMMODITY_PURCHASE_SUCCEEDED`.
  - `PlaceBid` → `buyout` (gear: amount paid; item via `GetAuctionInfoByID` when available; `bidOnly` when below the buyout).
  - `TakeInboxMoney` / `TakeInboxItem` / `AutoLootMailItem` → `mailMoney` / `mailItem` for any mail (sender, subject).
  - Untested in game when written: whether the mail header still holds the money/items inside the post-hook, and whether `AUCTION_HOUSE_AUCTION_CREATED` / `GetAuctionInfoByID` exist on this client (they fail silently if not; posts stay `unconfirmed`).
- Sales and expiries come only from the mail invoices (`mySales`). The reports don't double count: `mailMoney` from a sold mail is shown separately as "taken from mail".
- Reports: `analyze.ps1 -MySales [-Days N]` (per item: posted, sold, avg/unit, net, expired, cancelled, bought, spent, deposits) and `-Journal [-Days N] [-Top N]` (events one by one).
- Auctionator's `AUCTIONATOR_POSTING_HISTORY` has only postings made through Auctionator (it was empty for this user), not sales.

## Extending

- Before adding in-game data sources, check `AddOns\Auctionator\Source\API\v1\` for what Auctionator already exposes.
- Never add AH automation (auto-buy, auto-post loops): that is a ToS and ban risk.
