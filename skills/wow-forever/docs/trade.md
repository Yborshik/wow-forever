# WoW Forever — trade & crafting (sub-skill of wow-forever)

Read this for professions, crafting, the AH, prices, gold, "що крафтити", "проаналізуй". The user's paths, characters and AH house are in `%USERPROFILE%\wow-forever-ah\profile.md`.
Schema, API endpoints, the collector, sellers, the item index and Mastercraft are in **`docs\reference.md`**: open it only when a question needs those details.

Scripts: `$q = "<skill>\scripts\query"`; `$c = "<skill>\scripts\collector"`.

## Which source for what (decided with the user 2026-11-28)

| Need | Source |
|---|---|
| Prices, depth, history | **Battle.net API** (`fetch-ah.ps1` / the user's `ah-watch`): the primary source, updated hourly at about :22 UTC |
| Recipes, skill, bags, bank, gold | **CraftAdvisor "Scan professions"** (only in game) |
| Seller names | in-game **"Scan market"** with `addon.trackSellers` (see reference.md) |
| A price "right now", or no API key | in-game "Scan market" (optional) |

- **Don't ask the user to scan the AH in game before an analysis.** Run `& "$c\fetch-ah.ps1"` first. It is instant and offline while the snapshot is < 1 h old, so running it before every analysis is fine. It writes files, so in plan mode skip it and say how old the snapshot is.
- Do ask for "Scan professions" (button above the AH window, or `/ca update`) when recipes or inventory are stale, or a character was never scanned. Open the bank first if it changed.

## "Що крафтити": one command

`& "$q\analyze.ps1" -Refresh [-Char <Name>] [-Batch N] [-All]` prints, per character and profession, the **profitable** recipes sorted by profit; losing ones are collapsed into one line (`-All` lists them). `-Refresh` runs `fetch-ah.ps1` first (skip it in plan mode). The header gives the snapshot time **and its age** (all times are local).
Columns: `cost` (reagents for 1 craft: each bought **up the AH ladder** for `-Batch` crafts (default 1), or vendor if cheaper, or **crafted** when that is cheaper), `sell` (AH min), `med` (only shown if >10% above min), `profit` (after the 5% AH cut), `margin%`, `BE` (break-even AH price per unit), `vend` (vendor sell price of the result), `depth` (qty/Listings[/Sellers]), `3h` (listed qty ~3h>2h>1h ago>now, e.g. `9>38>72`, plus min-price change), `sold24h` (estimated units sold @ avg sold price / hours of sales data, e.g. `11@31s82c/2h`; `0/12h` = nothing sold), `now` (crafts from bags+bank of all characters; `0 (6v)` = 6 if you also buy the vendor-sold reagents, `any` = all missing ones are vendor-sold), `N10` (crafts until one more craft costs >10% more than the first; `?` = known price tiers ran out first, `40+` = no rise within 40), `flag`, `make` (reagents priced as crafted: `make-cost<buy-cost`, other char in brackets), `toBuy` (shortfall for 1 craft after bags+bank; `(v)` = sold by a vendor).
Flags: `FLOOD` (listed qty more than doubled vs the 3 h low: someone is dumping, the price will likely fall), `NO-SALES` (listed, but nothing sold in 6+ h of sales data), `ASK>SOLD(x)` (AH min is 25%+ above the avg price that really sold, x: profit at AH min is overstated, recompute at x), `LOW-reagent:<item> <qty>(-x%/3h)` (an AH-bought reagent with < 10x the need listed, or < 100x and down ≥ 40% from its 3 h max), `min<<median` (one cheap lot), `1-listing`, `not-listed-now` / `stale-reagent` / `src=Auct` (an Auctionator fallback price), `thin-reagent` (the 8 cheapest price tiers don't hold enough for the batch; the rest is priced at ≥ p25, so the cost is an estimate), `noPrice:<reagents>`.
After each profession: **SKILL-UP** block, the 6 cheapest recipes per expected skill point (net cost after selling the result ÷ chance: optimal 100%, medium ~60%, easy ~20%, approximations). At the end: **MAKE vs BUY** for every craftable intermediate used by those recipes.

**Several crafts → `-Plan`**, not hand calculations: `& "$q\analyze.ps1" -Plan "Dark Leather Tunic:3,Handstitched Leather Pants:6"` (`:N`, `xN` or `*N`; a unique part of the name works, an ambiguous one prints `ERROR:` with the candidates). It prints per recipe cost/craft at that volume, sell, BE, vend, profit, 3h trend, N10 and warnings (`FLOOD`, `cost +10% after N`, `more than listed`); then one reagent table (bags+bank used first and shared between recipes, intermediates crafted when cheaper, purchases priced at the total qty), the lists CRAFT FIRST / BUY AT VENDOR / BUY ON AH (with the most expensive lot needed), cash to spend, own materials used, revenue and profit. The AH deposit is not included.

This is normally enough. Use `ah.ps1` only for follow-ups.

## Judgement checklist

1. **Quote sources correctly:** prices come from the source in "MARKET PRICES" (normally the API). Auctionator is only a fallback; mention it only for rows flagged `not-listed-now` / `stale-reagent`. Warn when the snapshot or the profession scan is old (> ~1–2 days).
2. Intermediates (Cured Hide, Medium Leather, Armor Kit) are compared by the script (`make` column, MAKE vs BUY block): quote its verdict. Only intermediates of **scanned** characters' recipes are known.
3. Use `now` and `toBuy`: say what can be crafted right now from owned materials, and what to buy otherwise. Owned reagents still cost their AH price (opportunity cost).
4. Skill-ups: use the SKILL-UP block (cheapest per point first; skip `FLOOD` / thin markets). Flag when selling raw mats beats crafting, and recipes on cooldown.
5. **Size by depth:** don't suggest crafting more than roughly the listed qty. Avoid `FLOOD` markets or advise 1–2 units. Many lots and a thin ladder = crowded market.
6. **Listed price ≠ selling price.** `sell`/`profit` use the AH min, i.e. what sellers *ask*. Check `sold24h` and the flags: with `ASK>SOLD` or `NO-SALES`, or a price that jumped in `3h`, quote the profit at the avg sold price instead, and say so. Sales are an **estimate** from snapshot diffs (cancels of the cheapest lot look like sales; see reference.md), so say "≈" and how many hours of data there are; with < ~6 h say the data is still thin. The user's own results (`-MySales`) beat the estimate when they exist. Recommend moderate quantities for illiquid items.
7. Output a short table (name, profit/craft, margin, depth/trend, verdict) in g/s/c, then 2–4 concrete recommendations. Reply in the user's language.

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
