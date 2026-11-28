# First-time setup (and updates) for the wow-forever skill tools.
#
# Humans:  double-click setup.cmd        - finds the game, installs the addon, settings, profile, asks for the API key
# Agents:  powershell -NoProfile -ExecutionPolicy Bypass -File setup.ps1 -NonInteractive [-WowPath <_forever_ folder>]
#          Never prompts. Ends with a "SETUP SUMMARY" block of key=value lines. Exit code 0 = core setup OK,
#          2 = game folder not found (ask the user for it, rerun with -WowPath), 1 = other error.
#          The API secret is never handled by the agent: tell the user to run setup.cmd -ApiOnly themselves.
# Other:   -AddonOnly   just (re)install the CraftAdvisor addon + sync its config
#          -ApiOnly     only the Battle.net API key step (interactive, for the human)
param([string]$WowPath, [switch]$AddonOnly, [switch]$ApiOnly, [switch]$NonInteractive, [switch]$SkipApi)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot                                   # scripts\setup
$skill = (Resolve-Path (Join-Path $here '..\..')).Path  # skill root (addon\, *.cmd)
$home2 = Join-Path $env:USERPROFILE 'wow-forever-ah'
$settingsPath = Join-Path $home2 'settings.json'
# no console to type into (agent, CI, redirected stdin) => never prompt
$interactive = -not $NonInteractive -and -not [Console]::IsInputRedirected -and [Environment]::UserInteractive
$summary = [ordered]@{}

function Write-Step($t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Write-Ok($t) { Write-Host "   OK  $t" -ForegroundColor Green }
function Write-Warn2($t) { Write-Host "   !!  $t" -ForegroundColor Yellow }
function Write-Summary([int]$code) {
    Write-Output ''
    Write-Output 'SETUP SUMMARY'
    foreach ($k in $summary.Keys) { Write-Output "$k=$($summary[$k])" }
    exit $code
}

# ---------- 1. settings ----------
New-Item -ItemType Directory -Force -Path $home2 | Out-Null
if (-not (Test-Path $settingsPath)) {
    Copy-Item (Join-Path $here 'settings.template.json') $settingsPath
    Write-Ok "created $settingsPath"
}
$settingsText = Get-Content $settingsPath -Raw
$settings = $settingsText | ConvertFrom-Json
$summary.settings = $settingsPath
$apiPath = [Environment]::ExpandEnvironmentVariables($settings.apiConfig)

# ---------- API key step (human only) ----------
function Invoke-ApiStep {
    Write-Step 'Battle.net API (hourly AH data without logging in)'
    if (Test-Path $apiPath) { Write-Ok "credentials already in $apiPath (delete the file to enter new ones)" }
    elseif (-not $interactive) {
        Write-Warn2 'no API key. A human must enter it: double-click setup.cmd, or run setup.cmd -ApiOnly in a normal console.'
        Write-Warn2 'Do NOT paste the client secret into a chat.'
    } else {
        Write-Host '   1. Open https://develop.battle.net/access/clients and log in with your Battle.net account.'
        Write-Host '   2. Create Client: any name, Redirect URL http://localhost, Service URL empty, purpose "personal AH analysis".'
        Write-Host '   3. Copy Client ID and Client Secret here (they stay only in your user folder).'
        $id = Read-Host '   Client ID (empty = skip for now)'
        if ($id) {
            $sec = Read-Host '   Client Secret' -AsSecureString
            $secret = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
            $region = Read-Host '   Region (eu/us) [eu]'; if (-not $region) { $region = 'eu' }
            $api = [ordered]@{ id = $id.Trim(); secret = $secret.Trim(); region = $region; namespace = "dynamic-forever-$region"; ruleset = 1; house = 0 }
            $api | ConvertTo-Json | Set-Content $apiPath -Encoding UTF8
        } else { Write-Warn2 'skipped - the in-game scan still works; run setup.cmd -ApiOnly later.' }
    }
    $summary.api = 'missing'; $summary.house = 'unset'
    if (Test-Path $apiPath) {
        $api = Get-Content $apiPath -Raw | ConvertFrom-Json
        $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($api.id):$($api.secret)"))
        try {
            $null = Invoke-RestMethod -Method Post -Uri 'https://oauth.battle.net/token' -Headers @{ Authorization = "Basic $pair" } -Body @{ grant_type = 'client_credentials' }
            Write-Ok 'API token works'; $summary.api = 'ok'
        } catch { Write-Warn2 "token request failed: $($_.Exception.Message). Delete $apiPath and enter the key again."; $summary.api = 'invalid' }
        if ($api.house -and [int]$api.house -ne 0) { Write-Ok "auction house id: $($api.house)"; $summary.house = [int]$api.house }
        else { Write-Warn2 "auction house id not set: after one in-game 'Scan market' + Reload run scripts\setup\find-house.ps1 -Save" }
    }
}

if ($ApiOnly) {
    if (-not $interactive) { Write-Warn2 '-ApiOnly needs a human at a console.' }
    Invoke-ApiStep
    if ($interactive) { Read-Host 'Press Enter to close' | Out-Null }
    Write-Summary 0
}

# ---------- 2. find WoW Forever ----------
Write-Step 'WoW Forever install'
if (-not $WowPath -and $settings.wowPath) { $WowPath = [Environment]::ExpandEnvironmentVariables($settings.wowPath) }
if (-not $WowPath -or -not (Test-Path $WowPath)) {
    $candidates = New-Object System.Collections.Generic.List[string]
    $bnet = Join-Path $env:APPDATA 'Battle.net\Battle.net.config'
    if (Test-Path $bnet) {
        $m = [regex]::Match((Get-Content $bnet -Raw), '"DefaultInstallPath"\s*:\s*"([^"]+)"')
        if ($m.Success) { $candidates.Add((Join-Path ($m.Groups[1].Value -replace '\\/', '\') 'World of Warcraft\_forever_')) }
    }
    foreach ($d in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' })) {
        foreach ($rel in 'World of Warcraft\_forever_', 'Games\World of Warcraft\_forever_', 'Program Files (x86)\World of Warcraft\_forever_', 'Program Files\World of Warcraft\_forever_', 'Blizzard\World of Warcraft\_forever_') {
            $candidates.Add((Join-Path $d.Root $rel))
        }
    }
    $WowPath = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
$tries = 0
while ((-not $WowPath -or -not (Test-Path $WowPath)) -and $interactive -and $tries -lt 3) {
    Write-Warn2 'WoW Forever folder not found automatically.'
    $WowPath = Read-Host '   Path to the _forever_ folder (e.g. D:\Games\World of Warcraft\_forever_)'
    $tries++
}
if (-not $WowPath -or -not (Test-Path $WowPath)) {
    Write-Warn2 'WoW Forever folder not found. Rerun with -WowPath "<...\World of Warcraft\_forever_>".'
    $summary.wowPath = 'NOT_FOUND'
    Write-Summary 2
}
$WowPath = (Resolve-Path $WowPath).Path
Write-Ok "game: $WowPath"
$summary.wowPath = $WowPath
$settingsText = $settingsText -replace '"wowPath":\s*"[^"]*"', ('"wowPath": ' + ($WowPath | ConvertTo-Json))
[IO.File]::WriteAllText($settingsPath, $settingsText, (New-Object Text.UTF8Encoding($false)))

# ---------- 3. addon ----------
Write-Step 'CraftAdvisor addon'
$addons = Join-Path $WowPath 'Interface\AddOns'
New-Item -ItemType Directory -Force -Path $addons | Out-Null
$firstInstall = -not (Test-Path (Join-Path $addons 'CraftAdvisor'))
Copy-Item (Join-Path $skill 'addon\CraftAdvisor') $addons -Recurse -Force
Write-Ok "installed to $addons\CraftAdvisor"
$sync = & (Join-Path $here 'sync-config.ps1') -Settings $settingsPath
Write-Ok "settings.json -> addon Config.lua: $sync"
$summary.addon = if ($firstInstall) { 'installed-new (restart the game client)' } else { 'updated (/reload in game)' }
if ($AddonOnly) { Write-Summary 0 }
foreach ($dep in 'Auctionator', 'Mastercraft') {
    $ok = Test-Path (Join-Path $addons $dep)
    if ($ok) { Write-Ok "$dep found" } else { Write-Warn2 "$dep is missing - install it from CurseForge" }
    $summary[$dep.ToLower()] = if ($ok) { 'found' } else { 'missing (CurseForge)' }
}

# ---------- 4. Battle.net API ----------
if ($SkipApi) { $summary.api = 'skipped' } else { Invoke-ApiStep }

# ---------- 5. personal profile for Claude ----------
Write-Step 'Profile for Claude'
$profilePath = Join-Path $home2 'profile.md'
$accounts = Get-ChildItem (Join-Path $WowPath 'WTF\Account') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' }
$chars = foreach ($a in $accounts) { Get-ChildItem $a.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' } |
    ForEach-Object { Get-ChildItem $_.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' } | ForEach-Object { $_.Name } } }
if (-not (Test-Path $profilePath)) {
    @"
# My WoW Forever profile (read by Claude; not part of the shared skill)

- Game folder: ``$WowPath``
- Account folder(s): $((@($accounts | ForEach-Object { '`' + $_.FullName + '`' })) -join ', ')
- Characters (WTF folders): $(@($chars) -join ', ')
- Faction / ruleset: (fill in, e.g. Horde, PvP)
- Battle.net auction house id: see ``$apiPath`` (``house``); verify with find-house.ps1

## Notes
(Claude adds facts here: professions per character, goals, preferences.)
"@ | Set-Content $profilePath -Encoding UTF8
    Write-Ok "created $profilePath"
} else { Write-Ok "profile exists: $profilePath" }
$summary.profile = $profilePath
$summary.characters = (@($chars) -join ',')
$caData = Get-ChildItem (Join-Path $WowPath 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue | Select-Object -First 1
$summary.craftadvisorData = if ($caData) { 'present' } else { 'none yet (in game: Scan professions + Reload)' }

Write-Step 'Next steps'
$next = New-Object System.Collections.Generic.List[string]
if ($summary.addon -like 'installed-new*') { $next.Add('restart the game client so it loads CraftAdvisor') } else { $next.Add('/reload in game') }
$next.Add('in game at the auction house: Scan professions (and Scan market once), then Reload')
if ($summary.api -eq 'missing') { $next.Add('optional: human runs setup.cmd -ApiOnly to add a Battle.net API key') }
elseif ($summary.house -eq 'unset') { $next.Add('after an in-game Scan market + Reload: scripts\setup\find-house.ps1 -Save') }
if ($summary.api -eq 'ok' -and $summary.house -ne 'unset') { $next.Add('human double-clicks ah-watch.cmd for hourly prices (agents: run scripts\collector\fetch-ah.ps1 once instead)') }
foreach ($n in $next) { Write-Host "   - $n" }
$summary.next = ($next -join ' | ')
if ($interactive) { Write-Host ''; Read-Host 'Press Enter to close' | Out-Null }
Write-Summary 0
