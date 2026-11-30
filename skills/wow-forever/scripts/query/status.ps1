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
Line 'settings' $true "$Settings (AH data: $($cfg.cloud.repo), $($cfg.cloud.region) house $($cfg.cloud.house)$(if ($cfg.faction) { ", faction = $($cfg.faction)" }))"
$profilePath = Join-Path (Split-Path $Settings) 'profile.md'
Line 'profile' (Test-Path $profilePath) $(if (Test-Path $profilePath) { $profilePath } else { "no profile.md next to the settings - run setup" })

# ---- game and addons
$wowOk = $cfg.wowPath -and (Test-Path $cfg.wowPath)
Line 'game' $wowOk $(if ($wowOk) { $cfg.wowPath } else { "wowPath '$($cfg.wowPath)' not found - rerun setup with -WowPath" })
if ($wowOk) {
    $ad = @(& (Join-Path $PSScriptRoot '..\setup\check-addon.ps1') -Settings $Settings)
    $adTxt = ($ad -join ' ') -replace '^ADDON (OK|ACTION):\s*', ''
    Line 'CraftAdvisor' (($ad -join ' ') -like 'ADDON OK*') $adTxt
    $mc = try { Read-MastercraftData $cfg.wowPath } catch { $null }
    foreach ($a in Get-AddonCompat $cfg.wowPath $mc) {
        if (-not $a.version) { Line $a.name $false $(if ($a.name -eq 'Auctionator') { 'missing - install it from CurseForge (required)' } else { 'missing - install it from CurseForge (no skill-up colours, -Learn, WORTH LEARNING without it)' }); continue }
        $txt = "$($a.version)$(if ($a.changed) { ", scripts checked against $($a.tested)" })" + $(if ($a.name -eq 'Mastercraft' -and $mc) { "; $(@($mc.recipes.Values | ForEach-Object { $_.Values }).Count) recipes, $($mc.skillup.Count) skill colours read" } else { '' })
        if ($a.problems.Count) { Line $a.name $false "$txt - its data no longer reads right: $($a.problems -join '; ') - fix the reader (docs\dev.md `"Other addons`")" }
        elseif ($a.changed) { Line $a.name $true "$txt - new version$(if ($a.name -eq 'Mastercraft') { ', its data reads fine' }); check what changed and update `$WfAddonCompat (docs\dev.md `"Other addons`")" }
        else { Line $a.name $true $txt }
    }
}

# ---- AH data
$snap = Get-WfSnapshotUnix $cfg.dataDir
$hint = "run scripts\data\sync.ps1 and read its last line; if the cloud has not updated for hours, the collector of $($cfg.cloud.repo) is not running (its Actions page; the cron-job.org trigger or its token may have expired)"
if (-not $snap) { Line 'AH snapshot' $false "none yet - $hint" }
else { $h = AgoHours $snap; Line 'AH snapshot' ($h -le 2.1) "$(LocalT $snap) local, $(Ago $snap)$(if ($h -gt 2.1) { " - $hint" })" }
if ($cfg.PSObject.Properties['dataSource'] -and $cfg.dataSource -eq 'local') { "               note: dataSource = local in settings.json is ignored since 2.0.0 (data always comes from the cloud)" }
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
Line 'item index' (Test-Path $idx) $(if (Test-Path $idx) { "items.json $([Math]::Round((Get-Item $idx).Length / 1MB, 1)) MB" } else { 'no items.json - run scripts\data\sync.ps1' })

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
