# WoW Forever: setup and requirements (sub-skill of wow-forever)

Read this only when a user needs first-time setup, a re-install or update of the tools, or when a requirement check fails.

## Setting up a new user (when you, the agent, do it)

1. Run `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill>\scripts\setup\setup.ps1" -NonInteractive`. It never prompts. Read the **`SETUP SUMMARY`** `key=value` block at the end.
   - Exit `2` / `wowPath=NOT_FOUND`: ask the user where the `_forever_` folder is, then rerun with `-WowPath "<path>"`.
   - `auctionator=missing` / `mastercraft=missing`: tell the user to install them from CurseForge (Auctionator is required).
   - `addon=installed-new`: the user must **restart the game client**; for `updated`, a `/reload` is enough.
   - **Data source:** ask the user before setup: "cloud" (ready hourly data for EU auction house 113, no API key) or "local" (own Battle.net API key, any house). Pass `-DataSource cloud|local`. Without it, the current setting is kept; with none yet, setup picks `cloud`, or `local` when an API key file already exists. In `cloud` mode skip steps 2–3 (`api=not-needed (cloud)`); details in reference.md "Cloud data source".
2. **Battle.net API key (local mode only): never handle the secret yourself.** Don't ask for it in chat and don't write `.bnet-api.json` from chat input. If `api=missing`, tell the user to double-click **`setup.cmd -ApiOnly`** (in the skill root), or run `setup.cmd` in a normal console; it reads the secret with a hidden prompt. Then rerun step 1 to check: `api=ok` / `invalid`.
3. When `house=unset`: after the user did one in-game "Scan market" + Reload, run `scripts\setup\find-house.ps1 -Save` (non-interactive, about 1 min). If it warns that the top two are close, ask for a fresh scan later.
4. Data: run `scripts\collector\fetch-ah.ps1` once (the first run takes about 2 min because it builds the item index). **Never run `ah-watch` inline:** it runs forever and would block the session. Setup writes a stable launcher, `%USERPROFILE%\wow-forever-ah\ah-watch.cmd` (`watchLauncher` in the summary; the skill folder itself moves with every plugin version). Tell the user to double-click it, or, when they ask you to start it, open it in its own window: `Start-Process "$env:USERPROFILE\wow-forever-ah\ah-watch.cmd"`.
5. Fill in `profile.md`: faction/ruleset (ask the user) and anything learned.

After a plugin update run `setup.ps1 -AddonOnly -NonInteractive`: it redeploys the addon and re-points the launcher at the new version; a watcher window that is already open says so and must be restarted.

Other setup switches: `-AddonOnly` redeploys the addon (and removes files it no longer ships); `-ApiOnly` is the human-only API key step; `-SkipApi` skips it. The human-facing guide is `README.md` (Ukrainian).

## Requirements

| # | Requirement | What it gives | How to check | If it's missing |
|---|---|---|---|---|
| 1 | Setup done | settings, profile and the installed addon | `%USERPROFILE%\wow-forever-ah\settings.json` and `profile.md` exist; `wowPath` is set | run setup (above) |
| 2 | **CraftAdvisor** data | characters, recipes, skill, bags, bank, gold, in-game prices | `<wowPath>\WTF\Account\*\SavedVariables\CraftAdvisor.lua` has `chars.<Name>.professions.*.scanned` | in game: CraftAdvisor window (minimap icon or `/ca`) → "Scan professions" / "Scan market" (at the AH), then Reload |
| 3 | **Auctionator** addon | in-game AH scans; CraftAdvisor reads prices through its API | `<wowPath>\Interface\AddOns\Auctionator\` exists | install it from CurseForge |
| 4 | **Mastercraft** addon (third-party, used only as a data source) | full Forever recipe catalog: skill to learn, source, skill-up colours, trainers, vendors | `...\AddOns\Mastercraft\RecipeData.lua` etc. exist | install it from CurseForge; without it there are no "what to learn" plans |
| 5 | **Battle.net API** (optional) | hourly full AH snapshot without logging in | the `apiConfig` file holds `id`, `secret`, `region`, `namespace`, `ruleset` and `house` (≠ 0), and a token request succeeds | `setup.cmd -ApiOnly` (human), then `find-house.ps1 -Save` |
| 6 | PowerShell 5.1 | runs the scripts | always present on Windows | — |

`scripts\query\status.ps1` checks rows 1-5 in one read-only run (`OK` / `ACTION:` lines; it does not test the API key online).

Say which requirements are missing or stale (an unscanned character, an old scan) and work with what is available.
