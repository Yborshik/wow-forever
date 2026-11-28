# WoW Forever: changing the tools (sub-skill of wow-forever)

Read this only when you edit the CraftAdvisor addon or the scripts in this skill. The folder layout is in `SKILL.md`.

## Files

| File | What it is |
|---|---|
| `addon\CraftAdvisor\` | **Canonical source** of our in-game addon (`CraftAdvisor.lua`, `Config.lua`, `.toc`) |
| `setup.cmd` → `scripts\setup\setup.ps1` | setup and updates (see `docs\setup.md`) |
| `scripts\setup\settings.template.json` | defaults for `%USERPROFILE%\wow-forever-ah\settings.json` |
| `scripts\setup\sync-config.ps1` | writes the `addon` section of settings.json into the installed addon as `Config.lua` (the addon can't read files). Runs from setup and every ah-watch cycle |
| `scripts\setup\check-addon.ps1` | addon version check: skill vs installed vs loaded in game; one `ADDON OK` / `ADDON ACTION:` line |
| `scripts\setup\find-house.ps1` | finds the user's Battle.net auction house by comparing in-game prices (`-Save`) |
| `scripts\collector\fetch-ah.ps1` | one download of the Battle.net AH snapshot, plus summary, history and the item index (calls `scripts\query\ah.ps1 index`) |
| `scripts\collector\diff-ah.ps1` | sales estimate: diffs consecutive raw snapshots by auction id into `history\sales\` (called by fetch-ah; catches up by itself; `-Rebuild`) |
| `ah-watch.cmd` → `scripts\collector\ah-watch.ps1` | console app that runs `fetch-ah` every hour (and `sync-config`) |
| `scripts\query\ah.ps1` | compact AH queries (see `docs\trade.md`) |
| `scripts\query\analyze.ps1` | craft-profit report (see `docs\trade.md`; data formats in `docs\reference.md`) |
| `README.md` | human-readable guide (Ukrainian), for sharing |

Cross-script calls use paths relative to `$PSScriptRoot` (e.g. `..\query\ah.ps1`). Keep them in sync if files move.

## Editing the addon

- Edit `addon\CraftAdvisor\` in this skill, then run `powershell -ExecutionPolicy Bypass -File "<skill>\scripts\setup\setup.ps1" -AddonOnly -NonInteractive` to copy it into the game. The user then does `/reload`. A new file in the `.toc` or a brand-new addon needs a client restart. **Never edit only the copy in the game folder.**
- **Bump `## Version` in `CraftAdvisor.toc` on every addon change** (and the plugin `version` in `.claude-plugin/plugin.json` on release). `check-addon.ps1` compares the skill's version, the installed copy (version + file hashes, except the generated `Config.lua`) and `CraftAdvisorDB.addonVersion`, which the addon writes on `ADDON_LOADED`. Note: that value reaches disk only at the *next* save, so straight after a `/reload` it still shows the old build until another `/reload` or logout.
- `.toc` needs `## Interface: 16001`. If that changes after a patch, copy the number from a working addon.
- Use API fallbacks (`C_Container.*` or `GetContainer*`) and register events with `pcall`, because some events don't exist on this client.
- A reference for API usage on this exact client is the source of Mastercraft (`AddOns\Mastercraft\Recipes.lua`) and Auctionator (`Source_ModernAH\`).
- Default WoW fonts may lack Cyrillic, so use English text on buttons.
- Gotcha: `/ca save` writes data *before* the reload, so after updating the addon files the user must `/reload` first, or the old code writes the file.
- No in-game toggles for settings: put them in `settings.json` → `addon` and read `CraftAdvisor_Config` in Lua.

## Editing the scripts

- Keep `.ps1` files **ASCII-only**, because PowerShell 5.1 reads BOM-less UTF-8 as ANSI, so Cyrillic turns into mojibake.
- PowerShell variables are case-insensitive: a parameter `$A` and a variable `$a` are the same variable. Also, `@(@('a','b'))` flattens to `@('a','b')`; use `,@('a','b')` for a one-element array of pairs.
- Read paths from `settings.json` (default `%USERPROFILE%\wow-forever-ah\settings.json`); never hard-code user paths, because the skill is shared.
- Use the `Out-Rows` helper in `ah.ps1` instead of `Format-Table`, which silently drops columns in narrow hosts.
- Scripts that agents run must never prompt (see `setup.ps1` for the `-NonInteractive` pattern).
