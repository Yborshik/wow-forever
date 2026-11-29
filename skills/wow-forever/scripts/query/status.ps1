# status.ps1 - read-only health check of the wow-forever tools: one line per thing, "OK" or "ACTION: what to do".
# Changes nothing and never calls the network (setup.ps1 is the one that installs and fixes).
# Usage: status.ps1 [-Settings path]
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')
function Ago($unix) { if (-not $unix) { return 'never' }
    $m = [int](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$unix) / 60)
    if ($m -lt 120) { "$m min ago" } elseif ($m -lt 2880) { "$([Math]::Floor($m / 60)) h ago" } else { "$([Math]::Floor($m / 1440)) days ago" } }
function AgoHours($unix) { ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$unix) / 3600 }
function Line($name, $ok, $text) { '{0,-15}{1}{2}' -f "${name}:", $(if ($ok) { 'OK  ' } else { 'ACTION: ' }), $text }

if (-not (Test-Path $Settings)) { Line 'settings' $false "none at $Settings - run scripts\setup\setup.ps1 -NonInteractive (docs\setup.md)"; exit 0 }
$cfg = Get-WfSettings $Settings
Line 'settings' $true "$Settings (dataSource = $($cfg.dataSource)$(if ($cfg.faction) { ", faction = $($cfg.faction)" }))"
$profilePath = Join-Path (Split-Path $Settings) 'profile.md'
Line 'profile' (Test-Path $profilePath) $(if (Test-Path $profilePath) { $profilePath } else { "no profile.md next to the settings - run setup" })

# ---- game and addons
$wowOk = $cfg.wowPath -and (Test-Path $cfg.wowPath)
Line 'game' $wowOk $(if ($wowOk) { $cfg.wowPath } else { "wowPath '$($cfg.wowPath)' not found - rerun setup with -WowPath" })
if ($wowOk) {
    $ad = @(& (Join-Path $PSScriptRoot '..\setup\check-addon.ps1') -Settings $Settings)
    $adTxt = ($ad -join ' ') -replace '^ADDON (OK|ACTION):\s*', ''
    Line 'CraftAdvisor' (($ad -join ' ') -like 'ADDON OK*') $adTxt
    foreach ($dep in 'Auctionator', 'Mastercraft') {
        $has = Test-Path (Join-Path $cfg.wowPath "Interface\AddOns\$dep")
        Line $dep $has $(if ($has) { 'installed' } elseif ($dep -eq 'Auctionator') { 'missing - install it from CurseForge (required)' } else { 'missing - install it from CurseForge (no skill-up colours, -Learn, WORTH LEARNING without it)' })
    }
}

# ---- AH data
$snap = Get-WfSnapshotUnix $cfg.dataDir
$hint = if ($cfg.dataSource -eq 'cloud') { "run scripts\collector\fetch-ah.ps1; if it says 'no newer snapshot in the cloud', the cloud job of $($cfg.cloud.repo) is not running (its Actions page; the external cron trigger or its token may have expired)" }
        else { "run scripts\collector\fetch-ah.ps1 and read its last line (API key: $($cfg.apiConfig))" }
if (-not $snap) { Line 'AH snapshot' $false "none yet - $hint" }
else { $h = AgoHours $snap; Line 'AH snapshot' ($h -le 2.1) "$(LocalT $snap) local, $(Ago $snap)$(if ($h -gt 2.1) { " - $hint" })" }
if ($cfg.dataSource -ne 'cloud') {
    $apiOk = Test-Path $cfg.apiConfig; $house = if ($apiOk) { [int](Get-Content $cfg.apiConfig -Raw | ConvertFrom-Json).house } else { 0 }
    Line 'API key' ($apiOk -and $house) $(if (-not $apiOk) { "no file $($cfg.apiConfig) - a human runs setup.cmd -ApiOnly" } elseif (-not $house) { 'house not set - scripts\setup\find-house.ps1 -Save after an in-game Scan market' } else { "file present, house $house (not tested here: no network calls)" })
}
$log = Join-Path $cfg.dataDir 'fetch.log'
if (Test-Path $log) { $last = Get-Content $log -Tail 1; "               last fetch.log line: $last" }
foreach ($d in 'hourly', 'sales') {
    $fs = @(Get-ChildItem (Join-Path $cfg.dataDir "history\$d") -Filter *.csv -ErrorAction SilentlyContinue | Sort-Object Name)
    $times = @{}
    if ($fs.Count) { $null = [WfCsv]::Rows($fs[-1].FullName, @{}, 0, [long]::MaxValue, $times) }
    $newest = ($times.Keys | Measure-Object -Maximum).Maximum
    $what = if ($d -eq 'hourly') { 'price history' } else { 'sales data' }
    Line $what ($fs.Count -gt 0) $(if ($fs.Count) { "$($fs.Count) day file(s) from $($fs[0].BaseName), $($times.Count) snapshot(s) in the newest, last $(if ($newest) { Ago $newest } else { '-' })" } else { 'none yet - it builds up hour by hour once snapshots arrive' })
}
$idx = Join-Path $cfg.dataDir 'items.json'
Line 'item index' (Test-Path $idx) $(if (Test-Path $idx) { "items.json $([Math]::Round((Get-Item $idx).Length / 1MB, 1)) MB" } else { 'no items.json - run scripts\query\ah.ps1 index (or fetch-ah.ps1)' })
$watch = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*ah-watch.ps1*' })
"watcher:       $(if ($watch.Count) { 'running (hourly updates)' } else { "not running (optional: $(Join-Path (Split-Path $Settings) 'ah-watch.cmd'); analyze -Refresh updates on demand)" })"

# ---- CraftAdvisor data
$sv = if ($wowOk) { Find-CraftAdvisorFile $cfg.wowPath } else { $null }
if (-not $sv) { Line 'game data' $false 'no CraftAdvisor.lua yet - in game: /ca, Scan professions, Reload'; exit 0 }
$db = Read-LuaSavedVar $sv.FullName 'CraftAdvisorDB'
if ($db -isnot [Collections.IDictionary]) { Line 'game data' $false "no CraftAdvisorDB in $($sv.FullName) - /reload in game"; exit 0 }
"game data:     $($sv.FullName), saved $('{0:dd.MM HH:mm}' -f $sv.LastWriteTime)"
if ($db['chars']) { foreach ($ck in $db['chars'].Keys) { $c = $db['chars'][$ck]
    $profs = @(if ($c['professions']) { foreach ($pk in $c['professions'].Keys) { $p = $c['professions'][$pk]; "$pk $([int]$p['rank'])/$([int]$p['maxRank']) ($(@($p['recipes'].Keys).Count) recipes, scanned $(Ago $p['scanned']))" } })
    $old = -not $c['bagsScanned'] -or (AgoHours $c['bagsScanned']) -gt 48
    Line "  $ck" (-not $old -and $profs.Count) ("level $([int]$c['level']), bags $(Ago $c['bagsScanned']), bank $(Ago $c['bankScanned']); " + $(if ($profs.Count) { $profs -join '; ' } else { 'no professions scanned' }) +
        $(if ($old -or -not $profs.Count) { ' - in game on this character: /ca, Scan professions, Reload' }))
} } else { Line '  characters' $false 'none scanned - in game: /ca, Scan professions, Reload' }
$mk = if ($db['market']) { $db['market']['latest'] } else { $null }
"market scan:   $(if ($mk) { "$(Ago $mk['time']) ($([int]$mk['itemCount']) items$(if ($mk['sellers']) { ', seller names saved' }))" } else { 'none (optional: Scan market at the AH)' })"
$lv = if ($db['market']) { $db['market']['live'] } else { $null }
if ($lv) { "live refresh:  $(Ago $lv['time']) ($(@($lv['items'].Keys).Count) items)" }
"own AH log:    $(if ($db['mySales']) { @($db['mySales'].Keys).Count } else { 0 }) auction mails, $(if ($db['ahLog']) { @($db['ahLog'].Keys).Count } else { 0 }) live actions (analyze.ps1 -MySales)"
