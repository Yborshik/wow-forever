# WoW Forever — trade & crafting (sub-skill of wow-forever)

Read this for professions, crafting, the AH, prices, gold, "що крафтити", "проаналізуй". The user's paths, characters and AH house are in `%USERPROFILE%\wow-forever-ah\profile.md`.
Schema, API endpoints, the collector, sellers, the item index and Mastercraft are in **`docs\reference.md`**: open it only when a question needs those details.

Scripts: `$q = "<skill>\scripts\query"`; `$c = "<skill>\scripts\collector"`.

## Which source for what (decided with the user 2026-11-28)

| Need | Source |
|---|---|
| Prices, depth, history | **Battle.net API** (`fetch-ah.ps1` / the user's `ah-watch`): the primary source, updated hourly at about :22 UTC. With `dataSource = cloud` the same data comes from the cloud job, a few minutes later; the commands don't change |
| Recipes, skill, bags, bank, gold | **CraftAdvisor "Scan professions"** (only in game) |
| Seller names | in-game **"Scan market"** with "Save seller names" ticked in the CraftAdvisor window (see reference.md) |
| A price "right now", or no API key | in-game "Scan market" (optional) |
| Live prices of the user's own crafts/reagents right before crafting or posting | in-game **"Refresh my items"** + Reload (optional; `src=live` in analyze, see reference.md) |

- **Don't ask the user to scan the AH in game before an analysis.** Run `& "$c\fetch-ah.ps1"` first. It is instant and offline while the snapshot is < 1 h old, so running it before every analysis is fine. It writes files, so in plan mode skip it and say how old the snapshot is.
- Do ask for "Scan professions" (CraftAdvisor window: minimap icon or `/ca`; or `/ca update`) when recipes or inventory are stale, or a character was never scanned. Open the bank first if it changed.

## "Що крафтити": one command

`& "$q\analyze.ps1" -Refresh [-Char <Name>] [-Batch N] [-All]` prints, per character and profession, the **profitable** recipes sorted by profit; losing ones are collapsed into one line (`-All` lists them). `-Refresh` runs `fetch-ah.ps1` first (skip it in plan mode). The header gives the snapshot time **and its age** (all times are local).
The report prints its own legend for every column and flag right under the header: read it there, it is the single source (don't restate it from memory). `cost` walks the AH ladder for `-Batch` crafts (default 1); `sell`/`profit` use the AH min; `s2h`/`s7h`/`s24h`/`s7d` (units sold) and `sold@` (their avg price) are estimates; `N10` says how many crafts fit before reagents get 10% dearer.
After each profession: **SKILL-UP** block, the 6 cheapest known recipes per expected skill point (net cost after selling the result ÷ chance). With Mastercraft installed the chance is the real one at the current skill (orange 100%, yellow/green `(grey - skill) / (grey - yellow)`) and `colours` says when each recipe turns yellow/green/grey; without it: optimal 100%, medium ~60%, easy ~20%. Then up to 3 **`TIP:`** lines: recipes the character doesn't know yet (trainer, vendor, pattern on the AH) that make the next 40 points cheaper, with where to get them. At the end: **MAKE vs BUY** for every craftable intermediate used by those recipes.

**"Як прокачати / який рецепт купити для скілу" → `-Learn`:** `& "$q\analyze.ps1" -Learn [-Char <Name>] [-Prof <text>] [-Target N]` (default target = the profession's current max). It prints:
- **ROUTE**: skill ranges, the recipe for each, colour, expected crafts and cost (negative = earns), and how to get it (`known` / `trainer` / `vendor <price>: <NPC>, <zone>` / `AH <price>: Pattern: ...`), plus depth and sales of the result;
- **RECIPES TO GET**: what to buy/learn and how much each saves on the route (`needed` = no other usable recipe for some levels);
- **RECIPES YOU CAN STILL LEARN** before the target with cost, sell, net/craft and sales, then the ones not obtainable now.
The route sells results at min(AH min, avg really sold), and only about one day of estimated sales per recipe: beyond that the result is priced at the vendor, so it doesn't plan 40 crafts into a market that buys 20 a day. Crafts under 30% chance are not used. Vendors of the other faction (setting `faction`) and vendors that need reputation are skipped unless the pattern is on the AH; specialization recipes are never offered. Trainer fees are unknown (counted as 0). Catalog and colours come from Mastercraft (Wowhead snapshot), so tell the user to check the required skill on the pattern before buying.

**Several crafts → `-Plan`**, not hand calculations: `& "$q\analyze.ps1" -Plan "Dark Leather Tunic:3,Handstitched Leather Pants:6"` (`:N`, `xN` or `*N`; a unique part of the name works, an ambiguous one prints `ERROR:` with the candidates). It prints per recipe cost/craft at that volume, sell, BE, vend, profit, 3h trend, N10 and warnings (`FLOOD`, `cost +10% after N`, `more than listed`); then one reagent table (bags+bank used first and shared between recipes, intermediates crafted when cheaper, purchases priced at the total qty), the lists CRAFT FIRST / BUY AT VENDOR / BUY ON AH (with the most expensive lot needed), cash to spend, own materials used, revenue and profit. The AH deposit is not included.

This is normally enough. Use `ah.ps1` only for follow-ups.

## Judgement checklist

1. **Quote sources correctly:** prices come from the source in "MARKET PRICES" (normally the API). Auctionator is only a fallback; mention it only for rows flagged `not-listed-now` / `stale-reagent`. Warn when the snapshot or the profession scan is old (> ~1–2 days).
2. Intermediates (Cured Hide, Medium Leather, Armor Kit) are compared by the script (`make` column, MAKE vs BUY block): quote its verdict. Only intermediates of **scanned** characters' recipes are known.
3. Use `now` and `toBuy`: say what can be crafted right now from owned materials, and what to buy otherwise. Owned reagents still cost their AH price (opportunity cost).
4. Skill-ups: use the SKILL-UP block and the `TIP:` lines; for "how to level / which recipe to buy" run `-Learn` instead of computing by hand. Skip `FLOOD` / thin markets. Flag when selling raw mats beats crafting, and recipes on cooldown.
5. **Size by depth:** don't suggest crafting more than roughly the listed qty. Avoid `FLOOD` markets or advise 1–2 units. Many lots and a thin ladder = crowded market.
6. **Listed price ≠ selling price.** `sell`/`profit` use the AH min, i.e. what sellers *ask*. Check `s2h`..`s7d`, `sold@` and the flags: with `ASK>SOLD` or `NO-SALES`, or a price that jumped in `3h`, quote the profit at the avg sold price instead, and say so. Sales are an **estimate** from snapshot diffs (cancels of the cheapest lot look like sales; see reference.md), so say "≈" and how many hours of data there are; with < ~6 h say the data is still thin. The user's own results (`-MySales`) beat the estimate when they exist. Recommend moderate quantities for illiquid items.
7. Output a short table in g/s/c with these columns: name, profit/craft, margin, **sold ≈2h / 7h / 24h / 7d as four separate columns** (copy `s2h`, `s7h`, `s24h`, `s7d` from the report, never only one of them; write "-" where a window has no data yet), sold@, depth/trend, verdict. Say how many hours of sales data there are (the "sales data really covers" line). Point out when `s2h` is far below its share of `s7h` (demand is fading) or above it (demand is growing). Then give 2–4 concrete recommendations. Reply in the user's language.

## Follow-up queries: `ah.ps1`

`& "$q\ah.ps1" <command>`. One line per item, rows capped by `-Top` (default 20). Names and ids both work. Several items: `price "Deviate Scale Belt","Dark Leather Tunic"`, `price "A,B"` or `price 2318,6470`.
| Command | Answers |
|---|---|
| `find <text>` | item ids by name, listed items first |
| `price <items>` | min/p25/med, qty, lots, change vs 1 h and 24 h, vendor sell (`*` = Classic data) |
| `history <item> [-Days N]` | the trend of one item |
| `lots <item> [-Top N]` | individual auctions in the newest raw snapshot (time left, undercut tiers) |
| `sales <item> [-Days N]` | **does it actually sell?** per snapshot: sold (≈), avg sold price, certain, cancelled, ended (expired or sold), posted |
| `sales [-Hours 24] [-Class text]` | items with the most estimated sales by value (what really moves) |
| `movers [-Hours 24] [-MinValue copper]` | biggest p25 moves among markets worth ≥ MinValue with ≥ 5 lots |
| `deals` | units below vendor sell price, and items whose min is < 60% of p25 |
| `top [-By value/qty/listings] [-Class text]` | biggest markets, e.g. `-Class Leather`, `-Class Herb` |

Other `analyze.ps1` modes: `-Market <ids>` (ladder, in-game sellers, API history), `-Sellers`, `-Seller <Name>`, **`-MySales [-Days 30]`** (the user's own AH activity per item: posted, sold with avg price, net, expired, cancelled, bought, spent, deposits: real sale prices and how often their lots expire), **`-Journal`** (the same events one by one, plus gold/items taken from mail). Sold/expired come from auction mails (seen when the user opens a mailbox); posted/cancelled/bought are logged live.
Errors print one `ERROR:` line. An unresolved name is listed under "not resolved" with candidates; retry with the id. Write an ad-hoc script only when these can't answer, and consider adding a command instead.

## Never
- Never present the sales estimate as exact counts: it is "≈ N sold" (only `certain` is exact, for commodities).
- Never add AH automation (auto-buy, auto-post, scan loops): that is a ToS and ban risk.
- `items.json` `buy` is not a vendor price (see reference.md).
