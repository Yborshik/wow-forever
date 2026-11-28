# diff-ah.ps1 - estimate AH sales by comparing consecutive raw API snapshots auction by auction.
# Called by fetch-ah.ps1 after every new snapshot; on its own it catches up on every raw pair
# not processed yet (so the first run back-fills from the raw files still kept).
# Output: history\sales\YYYY-MM-DD.csv, one row per item per snapshot pair with any activity:
#   time,item,from,sold,soldValue,certain,cancel,ended,new,newLots
#   sold      units that most likely sold (estimate, see below); soldValue = copper paid for them
#   certain   part of 'sold' that is certain: a commodity lot whose quantity went down
#   cancel    units of lots that vanished with time left while a cheaper old lot of the same item stayed
#   ended     units of lots that vanished near the end of their time (SHORT/MEDIUM), or bid-only lots:
#             expired or sold, can't tell
#   new       units in lots that appeared (newLots = how many lots)
# Rule: buyers take the cheapest lot. A lot that vanished with LONG/VERY_LONG time left is 'sold'
# if no cheaper lot of the same item (and same bonus variant for gear) survived, else 'cancel'.
# Days older than historyHourlyDays are summed into history\sales-daily\YYYY-MM.csv.
# Usage: diff-ah.ps1 [-Settings path] [-Rebuild]
param(
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
    [switch]$Rebuild   # redo the hours the raw files still cover; older rows of the hourly sales files are kept
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$cfg = Get-WfSettings $Settings
$lock = Enter-WfLock   # same lock as fetch-ah (re-entrant when fetch-ah calls this script in its process)
$dataDir = $cfg.dataDir
$rawDir = Join-Path $dataDir 'raw'
$salesDir = Join-Path $dataDir 'history\sales'
$salesDayDir = Join-Path $dataDir 'history\sales-daily'
foreach ($d in $salesDir, $salesDayDir) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$statePath = Join-Path $dataDir 'sales-state.json'
$header = 'time,item,from,sold,soldValue,certain,cancel,ended,new,newLots'

function Get-SnapUnix($file) {
    $t = [DateTime]::SpecifyKind([datetime]::ParseExact($file.Name.Substring(0, 16), 'yyyy-MM-ddTHH-mm', $null), 'Utc')
    [long]([DateTimeOffset]$t).ToUnixTimeSeconds()
}

$done = @{}
# -Rebuild redoes only what the raw files still cover: rows older than the first pair that can be
# diffed again are kept (raw files live rawRetentionDays, the hourly sales files much longer).
$rebuildFrom = $null
if ($Rebuild) {
    $firstT = foreach ($ep in $cfg.endpoints) {
        $rf = @(Get-ChildItem $rawDir -Filter "*Z_$ep.json.gz" -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($rf.Count -ge 2) { Get-SnapUnix $rf[1] }
    }
    $rebuildFrom = ($firstT | Measure-Object -Minimum).Minimum
    if ($null -eq $rebuildFrom) { Write-Output 'sales: nothing to rebuild (fewer than two raw snapshots per endpoint) - existing data kept' }
}
if ($null -ne $rebuildFrom) {
    foreach ($f in Get-ChildItem $salesDir -Filter '*.csv') {
        $all = [IO.File]::ReadAllLines($f.FullName)
        $keep = @($all | Where-Object { $_ -and ($_[0] -eq 't' -or [long]$_.Substring(0, $_.IndexOf(',')) -lt $rebuildFrom) })
        if ($keep.Count -eq $all.Count) { continue }
        if ($keep.Count -le 1) { Remove-Item $f.FullName -Force }
        else { [IO.File]::WriteAllLines($f.FullName, [string[]]$keep, [Text.Encoding]::ASCII) }
        Write-Output "sales: rebuild - dropped $($all.Count - $keep.Count) rows from $($f.Name), kept $([Math]::Max(0, $keep.Count - 1)) older ones"
    }
}
elseif (Test-Path $statePath) { (Get-Content $statePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $done[$_.Name] = $_.Value } }

# commodities: {"id":1,"item":{"id":2},"quantity":3,"unit_price":4,"time_left":"SHORT"}
$reC = [regex]'\{"id":(\d+),"item":\{"id":(\d+)\},"quantity":(\d+),"unit_price":(\d+),"time_left":"(\w+)"'
# items: the item object may hold bonus_lists / modifiers (random-suffix variants), bid and buyout are optional
$reI = [regex]'\{"id":(\d+),"item":\{"id":(\d+)((?:[^{}]|\{[^{}]*\})*)\}(?:,"bid":\d+)?(?:,"buyout":(\d+))?,"quantity":(\d+),"time_left":"(\w+)"'
$reCtx = [regex]',"context":\d+'

# auction id -> @(itemId, variantKey, unitPrice (-1 = bid only), qty, timeLeft)
function Read-Snap($path, $ep) {
    $txt = Read-GzipFile $path
    $map = New-Object 'System.Collections.Generic.Dictionary[long,object]'
    if ($ep -eq 'commodities') {
        foreach ($m in $reC.Matches($txt)) { $g = $m.Groups
            $map[[long]$g[1].Value] = @([int]$g[2].Value, $g[2].Value, [double]$g[4].Value, [int]$g[3].Value, $g[5].Value) }
    } else {
        foreach ($m in $reI.Matches($txt)) { $g = $m.Groups; $q = [int]$g[5].Value
            $p = if ($g[4].Success -and $q -gt 0) { [double]$g[4].Value / $q } else { -1.0 }
            $map[[long]$g[1].Value] = @([int]$g[2].Value, ($g[2].Value + $reCtx.Replace($g[3].Value, '')), $p, $q, $g[6].Value) }
    }
    $total = 0; $pos = 0; while (($pos = $txt.IndexOf('"time_left"', $pos)) -ge 0) { $total++; $pos += 11 }
    if ($map.Count -lt $total) { $script:warn += "parsed $($map.Count) of $total auctions in $(Split-Path $path -Leaf)" }
    , $map
}

function Compare-Snaps($prev, $cur, [long]$tPrev, [long]$tCur) {
    # with a gap over 2 h a LONG lot (2-12 h) may have expired too
    $endedTl = if ($tCur - $tPrev -gt 7200) { @('SHORT', 'MEDIUM', 'LONG') } else { @('SHORT', 'MEDIUM') }
    $minSurv = @{}   # variant -> cheapest unit price among old lots that are still there
    $c = $null
    foreach ($kv in $prev.GetEnumerator()) {
        if ($cur.TryGetValue($kv.Key, [ref]$c)) { $v = $kv.Value
            if ($v[2] -ge 0) { $k = $v[1]; if (-not $minSurv.ContainsKey($k) -or $v[2] -lt $minSurv[$k]) { $minSurv[$k] = $v[2] } } } }
    $agg = @{}   # item -> sold, soldValue, certain, cancel, ended, new, newLots
    foreach ($kv in $prev.GetEnumerator()) { $v = $kv.Value
        $a = $agg[$v[0]]; if (-not $a) { $a = New-Object double[] 7; $agg[$v[0]] = $a }
        if ($cur.TryGetValue($kv.Key, [ref]$c)) {
            $d = $v[3] - $c[3]
            if ($d -gt 0) { $a[0] += $d; $a[1] += $d * $v[2]; $a[2] += $d }
            continue }
        if ($v[2] -lt 0 -or $endedTl -contains $v[4]) { $a[4] += $v[3]; continue }
        $ms = $minSurv[$v[1]]
        if ($null -ne $ms -and $ms -lt $v[2]) { $a[3] += $v[3] } else { $a[0] += $v[3]; $a[1] += $v[3] * $v[2] } }
    foreach ($kv in $cur.GetEnumerator()) {
        if (-not $prev.ContainsKey($kv.Key)) { $v = $kv.Value
            $a = $agg[$v[0]]; if (-not $a) { $a = New-Object double[] 7; $agg[$v[0]] = $a }
            $a[5] += $v[3]; $a[6] += 1 } }
    $lines = New-Object System.Collections.Generic.List[string]
    $tot = New-Object double[] 3
    foreach ($id in $agg.Keys) { $a = $agg[$id]
        if ($a[0] + $a[3] + $a[4] + $a[5] -eq 0) { continue }
        $lines.Add(('{0},{1},{2},{3},{4},{5},{6},{7},{8},{9}' -f $tCur, $id, $tPrev, $a[0], [math]::Round($a[1]), $a[2], $a[3], $a[4], $a[5], $a[6]))
        $tot[0] += $a[0]; $tot[1] += $a[1]; $tot[2] += $a[3] }
    @{ lines = $lines; sold = $tot[0]; value = $tot[1]; cancel = $tot[2] }
}

$script:warn = @()
foreach ($ep in $cfg.endpoints) {
    $files = @(Get-ChildItem $rawDir -Filter "*Z_$ep.json.gz" -ErrorAction SilentlyContinue | Sort-Object Name)
    $prevMap = $null; $prevName = $null
    for ($i = 1; $i -lt $files.Count; $i++) {
        $p = $files[$i - 1]; $cf = $files[$i]
        if ($done[$ep] -and $cf.Name -le $done[$ep]) { continue }
        $tP = Get-SnapUnix $p; $tC = Get-SnapUnix $cf
        if ($tC - $tP -gt 6 * 3600) { Write-Output "sales: $ep $($cf.Name.Substring(0,16)) skipped, previous snapshot is $([int](($tC - $tP) / 3600)) h older"; $done[$ep] = $cf.Name; $prevName = $null; continue }
        if ($prevName -ne $p.Name) { $prevMap = Read-Snap $p.FullName $ep }
        $curMap = Read-Snap $cf.FullName $ep
        $r = Compare-Snaps $prevMap $curMap $tP $tC
        $day = [DateTimeOffset]::FromUnixTimeSeconds($tC).UtcDateTime.ToString('yyyy-MM-dd')
        $out = Join-Path $salesDir "$day.csv"
        if (-not (Test-Path $out)) { Set-Content $out $header -Encoding ASCII }
        if ($r.lines.Count) { Add-Content $out $r.lines -Encoding ASCII }
        Write-Output ("sales: {0} {1}: {2} items active, ~{3} units sold (~{4:N0}g), {5} units cancelled" -f $ep, $cf.Name.Substring(0, 16), $r.lines.Count, $r.sold, ($r.value / 10000), $r.cancel)
        $done[$ep] = $cf.Name
        $done | ConvertTo-Json | Set-Content $statePath -Encoding UTF8
        $prevMap = $curMap; $prevName = $cf.Name
    }
}
$done | ConvertTo-Json | Set-Content $statePath -Encoding UTF8
$script:warn | ForEach-Object { Write-Output "sales: warning: $_" }

# ---------- sum old days into monthly daily files ----------
$cut = (Get-Date).Date.AddDays(-[double]$cfg.historyHourlyDays)
foreach ($f in Get-ChildItem $salesDir -Filter '*.csv') {
    $day = [datetime]::ParseExact($f.BaseName, 'yyyy-MM-dd', $null)
    if ($day -ge $cut) { continue }
    $sum = @{}; $hours = @{}
    foreach ($line in [IO.File]::ReadLines($f.FullName)) {
        if ($line[0] -eq 't') { continue }
        $v = $line.Split(','); $hours[$v[0]] = 1
        $a = $sum[$v[1]]; if (-not $a) { $a = New-Object double[] 6; $sum[$v[1]] = $a }
        for ($k = 0; $k -lt 6; $k++) { $a[$k] += [double]$v[3 + $k] } }
    $dayFile = Join-Path $salesDayDir ("{0:yyyy-MM}.csv" -f $day)
    if (-not (Test-Path $dayFile)) { Set-Content $dayFile 'date,item,sold,soldValue,certain,cancel,ended,new,snapshots' -Encoding ASCII }
    $lines = foreach ($id in $sum.Keys) { $a = $sum[$id]; '{0},{1},{2},{3},{4},{5},{6},{7},{8}' -f $f.BaseName, $id, $a[0], [math]::Round($a[1]), $a[2], $a[3], $a[4], $a[5], $hours.Count }
    if ($lines) { Add-Content $dayFile $lines -Encoding ASCII }
    Remove-Item $f.FullName -Force
    Write-Output "sales compacted: $($f.Name) -> $(Split-Path $dayFile -Leaf)"
}
$dayCut = (Get-Date).AddDays(-[double]$cfg.historyDailyDays)
Get-ChildItem $salesDayDir -Filter '*.csv' | Where-Object { [datetime]::ParseExact($_.BaseName, 'yyyy-MM', $null).AddMonths(1) -lt $dayCut } |
    ForEach-Object { Remove-Item $_.FullName -Force; Write-Output "sales daily pruned: $($_.Name)" }
