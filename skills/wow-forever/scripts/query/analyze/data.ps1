# data.ps1 - loads CraftAdvisorDB and picks the price sources (API snapshot / in-game scan / live refresh / Auctionator); prints the source header.
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

if ($Refresh) {
    $fa = Join-Path $ScriptsDir 'collector\fetch-ah.ps1'
    $fo = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $fa -Settings $AhSettings | ForEach-Object { "$_" })
    "Refresh (fetch-ah): " + $(if ($fo.Count) { $fo[-1] } else { 'no output' })
}

if (-not $File) {
    if (-not (Test-Path $AhSettings)) { throw "No -File and no settings at $AhSettings - run setup.cmd first." }
    $wow = (Get-WfSettings $AhSettings).wowPath
    $caFile = Find-CraftAdvisorFile $wow
    if ($caFile) { $File = $caFile.FullName }
    if (-not $File) { throw "CraftAdvisor.lua not found under $wow\WTF\Account - run the addon in game and /reload first." }
}

$db = Read-LuaSavedVar $File 'CraftAdvisorDB'
if ($db -isnot [Collections.IDictionary]) { throw "No CraftAdvisorDB table in $File - /reload in game so the addon saves its data." }

$items = $db['items']; if (-not $items) { $items = @{} }
$mk = if ($db['market']) { $db['market']['latest'] } else { $null }
$mItems = if ($mk) { $mk['items'] } else { @{} }
$gameItems = $mItems   # in-game scan items keep seller data even when API prices replace $mItems
$own = @{}; if ($db['chars']) { foreach ($k in $db['chars'].Keys) { $own[($k -split '-')[0]] = $true } }
function SellerTag($n) { if ($own[$n]) { "$n (you)" } else { $n } }
# history lines from the game scan archive (Save-GameScans): $kind = items | sellers, $key = item id | seller name
function Get-ScanHistory([string]$kind, [string]$key) {
    if (-not $scanDir -or -not (Test-Path $scanDir)) { return }
    Get-ChildItem $scanDir -Filter "$kind-*.csv" | Sort-Object Name |
        Select-String -SimpleMatch ",$key," -Encoding UTF8 | ForEach-Object { $f = $_.Line -split ','; if ($f[1] -ceq $key) { , $f } }
}

$script:idx = $null   # items.json (static item index), loaded on first need
function Idx($id) {
    if ($null -eq $script:idx) { $script:idx = Read-ItemIndex $ahData }
    $script:idx[[string]$id] }
function Name($id) { $id = [string]$id
    if ($items[$id] -and $items[$id]['name']) { return $items[$id]['name'] }
    if ($mItems[$id] -and $mItems[$id]['name']) { return $mItems[$id]['name'] }
    $x = Idx $id; if ($x -and $x.n) { return $x.n }
    return "#$id" }
function Age($unix) { if (-not $unix) { return '' }
    $m = [int](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$unix) / 60)
    if ($m -lt 60) { "$m min ago" } elseif ($m -lt 2880) { "{0}h{1:00} ago" -f [Math]::Floor($m / 60), ($m % 60) } else { "$([Math]::Floor($m / 1440)) days ago" } }
$tz = [TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now); $tzTxt = "local time, UTC{0}{1:hh\:mm}" -f $(if ($tz -lt 0) { '-' } else { '+' }), $tz
$mSrc = if ($mk) { 'game' } else { $null }   # where $mItems came from: game | API
# Battle.net API snapshot (fetch-ah.ps1): used instead of the in-game scan when newer
$ahData = $null; $scanDir = $null; $histT = 0
if (Test-Path $AhSettings) {
    $wfCfg = Get-WfSettings $AhSettings
    $ahData = $wfCfg.dataDir; $scanDir = Get-GameScanDir $ahData
    # the addon holds only its last few scans: copy new ones into the archive before anything else
    try { Save-GameScans $db $wfCfg } catch { "WARNING: game scan archive failed: $($_.Exception.Message)" }
    $lp = Join-Path $ahData 'latest.json'
    if (Test-Path $lp) {
        $al = Get-Content $lp -Raw | ConvertFrom-Json
        $gameT = if ($mk) { [long]$mk['time'] } else { 0 }
        $histT = [long]$al.snapshotUnix   # API history (trend, sales) is used whichever source gives the prices
        if ([long]$al.snapshotUnix -gt $gameT) {
            $mItems = @{}
            foreach ($pr in $al.items.PSObject.Properties) { $v = $pr.Value
                $mItems[$pr.Name] = @{ n = $v.n; q = $v.q; s = $null; min = $v.min; p25 = $v.p25; med = $v.med; ladder = $v.ladder } }
            $mSrc = 'API'
            $apiT = $al.snapshotUnix; $apiInfo = "$($al.auctions) auctions, $($al.itemCount) items"
        }
    }
}
# "Refresh my items" (addon, live per-item AH searches): an item's live entry replaces the snapshot when newer
$liveTs = @{}; $liveT = 0; $liveNone = 0
$lv = if ($db['market']) { $db['market']['live'] } else { $null }
if ($lv -and $lv['items']) {
    $snapT = switch ($mSrc) { 'API' { [long]$apiT } 'game' { [long]$mk['time'] } default { 0 } }
    $merged = @{}; foreach ($k in $mItems.Keys) { $merged[[string]$k] = $mItems[$k] }   # copy: $gameItems keeps the scan as it was
    foreach ($k in $lv['items'].Keys) { $e = $lv['items'][$k]; $t = [long]$e['t']; $id = [string]$k
        if ($t -le $snapT) { continue }
        if ($e['none']) { [void]$merged.Remove($id); $liveNone++ }
        else { $merged[$id] = @{ name = $e['name']; n = $e['n']; q = $e['q']; s = $e['s']; min = $e['min']; p25 = $e['p25']; med = $e['med']; ladder = $e['ladder']; partial = $e['partial'] } }
        $liveTs[$id] = $t; if ($t -gt $liveT) { $liveT = $t } }
    if ($liveTs.Count) { $mItems = $merged; if (-not $mSrc) { $mSrc = 'live' } }
}
function MSrc($id) { if ($liveTs.ContainsKey([string]$id)) { 'live' } else { $mSrc } }   # price source of one item
try { & (Join-Path $ScriptsDir 'setup\check-addon.ps1') -Settings $AhSettings -Quiet } catch { }   # one line, only when the addon needs action
"All times are $tzTxt."
switch ($mSrc) {
    'API'  { "MARKET PRICES: Battle.net API snapshot $(LocalT $apiT), $(Age $apiT) ($apiInfo)  [src=API]" }
    'game' { "MARKET PRICES: in-game market scan $(LocalT $mk['time']), $(Age $mk['time']) ($([int]$mk['listings']) listings)  [src=game]" }
    'live' { "MARKET PRICES: no snapshot, only the in-game 'Refresh my items' for the items below  [src=live]" }
    default { "MARKET PRICES: none - only Auctionator minimums, no depth  [src=Auct]" }
}
if ($mSrc -eq 'API' -and [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$apiT -gt 7500) {
    "STALE DATA: that snapshot is over 2 h old (a new one appears every hour) - run with -Refresh; if it stays old, the data source is not delivering (scripts\query\status.ps1 says why)" }
if ($mk -and $mSrc -eq 'API') { "  (in-game market scan $(LocalT $mk['time']) is older, so not used for prices)" }
if ($liveTs.Count) { "LIVE PRICES: in-game 'Refresh my items' $(LocalT $liveT), $(Age $liveT): $($liveTs.Count) item(s) newer than the snapshot use it ($liveNone not on the AH then)  [src=live]" }
"FALLBACK for items missing from that snapshot: Auctionator prices from $(LocalT $db['pricesUpdated']), $(Age $db['pricesUpdated'])  [src=Auct, may be stale]"
"Vendor-buy prices for reagents: Auctionator merchant cache  [src=vendor]"
if (-not $db['chars']) { $db['chars'] = [ordered]@{} }   # market scan only, no character scanned yet
$invT = (@($db['chars'].Values | ForEach-Object { $_['bagsScanned'] } | Where-Object { $_ }) | Measure-Object -Maximum).Maximum
"Recipes/inventory: " + $(if ($invT) { "CraftAdvisor scan $(LocalT $invT), $(Age $invT)" } else { 'none yet - in game: Scan professions + Reload' })
""
