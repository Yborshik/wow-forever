---
name: wow-forever
description: Context for World of Warcraft Forever (WoW Forever, "вов", "WoW") — the user's install, characters, addons, the CraftAdvisor addon and AH tools, and how addons can and cannot work. Use whenever the user talks about WoW / WoW Forever, their characters, addons, the game client, or anything in-game — including trade, professions, crafting, auction house/аукціон, prices, gold making, "що крафтити", "проаналізуй", or setting up these tools ("налаштуй", setup).
---

# WoW Forever — general context

This skill is **shareable**: it contains no personal data. Reply in the user's language (Ukrainian if they write in Ukrainian).

## First thing every time: the user's profile

Read **`%USERPROFILE%\wow-forever-ah\profile.md`** for the game folder, account, characters, faction, AH house and notes.
- If it doesn't exist, the tools are not set up for this user: read `docs\setup.md`.
- When you learn something lasting about the user (professions, goals, preferences), **add it to profile.md, not to this skill.**

Addon version: `analyze.ps1` checks it by itself and prints an `ADDON ACTION:` line at the top when something is off (skill vs installed in game vs last loaded by the game). Do what that line says. Reinstalling with `setup.ps1 -AddonOnly -NonInteractive` is safe to run yourself; then tell the user to `/reload`. Run `scripts\setup\check-addon.ps1` directly only when you don't run `analyze.ps1` (e.g. after editing the addon).

Something looks off (old prices, missing data, "is everything set up?"): run `scripts\query\status.ps1`. It changes nothing, makes no network calls and prints one `OK` / `ACTION: what to do` line per part (settings, game, addons, AH snapshot age, history, watcher, scan age per character).

## Sub-skills (`docs\`): read only the one you need

| File | Read it when |
|---|---|
| `docs\trade.md` | crafting, professions, the AH, prices, inventory, gold, "що крафтити", "проаналізуй". **Always read it before answering these.** |
| `docs\reference.md` | details behind trade.md: CraftAdvisorDB schema, Battle.net API endpoints, the collector and its files, seller tracking, item index, Mastercraft data. Only when a question needs them |
| `docs\setup.md` | first-time setup, re-install or update of the tools, the API key, missing requirements |
| `docs\dev.md` | editing the CraftAdvisor addon or the scripts |

## Folder layout (docs mention scripts by bare name; they live here)

```
setup.cmd, ah-watch.cmd,      launchers for humans (double-click). craft.cmd opens Claude Code (Sonnet) with "what to craft now?".
craft.cmd                     Setup puts craft.cmd and an ah-watch.cmd stub into %USERPROFILE%\wow-forever-ah\ (stable paths).
addon\CraftAdvisor\           in-game addon source (deploy: setup.ps1 -AddonOnly)
scripts\setup\                setup.ps1, find-house.ps1, check-addon.ps1, settings.template.json
scripts\collector\            fetch-ah.ps1 (one AH download), diff-ah.ps1 (sales estimate), ah-watch.ps1 (hourly loop),
                              archive-scans.ps1 (in-game market scans -> files),
                              cloud-sync.ps1 / cloud-publish.ps1 / cloud-ci.ps1 (dataSource = cloud, see reference.md)
scripts\query\                ah.ps1 (AH queries), analyze.ps1 (craft profit), status.ps1 (read-only health check);
                              modules of the first two in query\ah\ and query\analyze\
scripts\lib\                  common.ps1 (helpers every script dot-sources), lua.ps1 (SavedVariables parser)
docs\                         sub-skills
..\..\README.md               human guide (Ukrainian), at the repo/plugin root
```
Run scripts as `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill>\scripts\<group>\<name>.ps1" ...` (from PowerShell, `& "<path>" ...` also works).

Never print or copy the Battle.net API secret into chat, skill files or other files: scripts read it from the `apiConfig` file.

## The game

**World of Warcraft: Forever** is Blizzard's official "Classic+" branch of WoW:
- announced at BlizzCon on 2026-09-12 and released on 2026-11-04. It needs a normal WoW subscription or game time;
- set in the first year of the original timeline: Vanilla-style rules, level cap 60, no flying, with new zones, races and systems added;
- uses **rulesets** (PvE, PvP, RP, RP-PvP, Hardcore) instead of classic realms;
- the client is "classic-like" (`## Interface: 16001`), but **the profession window and the auction house are the modern ones** (`C_TradeSkillUI`, `AuctionHouseFrame`, `C_AuctionHouse`);
- `GetRealmName()` returns an **empty string**, so characters are keyed by name only;
- install folder: `...\World of Warcraft\_forever_`. The Battle.net product code is `wowf`.

The game is newer than most training data. **Do not answer game facts from memory.** Check them on the web: Wowhead (`wowhead.com/forever`), warcraft.wiki.gg, Icy Veins (`icy-veins.com/wow-forever`) or CurseForge. Say so when a fact is unverified, because fan sites often contradict each other.

## How addons work (explain this when asked "why can't you connect directly")

- Addon Lua runs in a **sandbox**: no network, no file I/O, no OS calls. This is deliberate, both for security (stopping account theft) and against bots.
- Reading game memory or injecting code counts as cheating, and the anticheat (Warden) bans for it. **Never suggest or build this**, and never build anything that automates gameplay or AH actions (auto-buy, auto-post, scan loops without a click).
- The only legitimate channel from the game to Claude is **SavedVariables**, which the game writes to disk on `/reload`, logout or character switch.
- The Battle.net Game Data API serves Forever auctions (public data only: no characters, bags, gold or sales). Account data comes only from CraftAdvisor.
