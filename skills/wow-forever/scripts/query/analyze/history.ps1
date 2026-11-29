# history.ps1 - 3-hour listing trend and estimated sales (API hourly history, history\sales) and the flags built on them.
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

# 3-hour trend of every recipe output and reagent (API hourly history): id -> { time -> [min, qty] }
$series = @{}; $snapTs = @{}; $sAt = @{}
if ($histT) {
    $want = @{}; foreach ($x in $mcWant.Keys) { $want[$x] = $true }
    foreach ($c in $db['chars'].Values) { foreach ($p in $c['professions'].Values) { foreach ($r in $p['recipes'].Values) {
        if ($r['output']) { $want[[string][int]$r['output']] = $true }
        foreach ($rg in $r['reagents'].Values) { $want[[string][int]$rg['id']] = $true } } } }
    $from = $histT - 4 * 3600; $upTo = $histT - 600
    $files = Get-ChildItem (Join-Path $ahData 'history\hourly') -Filter *.csv -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 2
    foreach ($f in $files) { $prevTs = ''; $inWin = $false
        foreach ($line in [IO.File]::ReadLines($f.FullName)) {
            $c1 = $line.IndexOf(','); if ($c1 -lt 1 -or $line[0] -eq 't') { continue }
            $ts = $line.Substring(0, $c1)
            if ($ts -ne $prevTs) { $prevTs = $ts; $curT = [long]$ts; $inWin = $curT -ge $from -and $curT -le $upTo; if ($inWin) { $snapTs[$curT] = $true } }
            if (-not $inWin) { continue }
            $c2 = $line.IndexOf(',', $c1 + 1); $id = $line.Substring($c1 + 1, $c2 - $c1 - 1)
            if (-not $want.ContainsKey($id)) { continue }
            $v = $line.Split(','); if (-not $series[$id]) { $series[$id] = @{} }
            $series[$id][$curT] = [double[]]@([double]$v[2], [double]$v[5]) } }
    foreach ($h in 3, 2, 1) { $hT = $histT - 3600 * $h; $best = $null; $bd = 1500
        foreach ($t in $snapTs.Keys) { $d = [Math]::Abs($t - $hT); if ($d -le $bd) { $bd = $d; $best = $t } }
        if ($best) { $sAt[$h] = $best } }
}
$script:trendCache = @{}
function Trend($id) {   # listed qty ~3h,2h,1h ago and now; FLOOD; drop from the 3h max
    $id = [string]$id; if ($script:trendCache.ContainsKey($id)) { return $script:trendCache[$id] }
    $res = $null
    if ($sAt.Count) {
        $m = $mItems[$id]; $qNow = if ($m) { [double]$m['q'] } else { 0.0 }; $pNow = if ($m) { [double]$m['min'] } else { $null }
        $qs = @(); $p0 = $null
        foreach ($h in 3, 2, 1) { if (-not $sAt.ContainsKey($h)) { continue }
            $e = if ($series[$id]) { $series[$id][$sAt[$h]] } else { $null }
            $qs += $(if ($e) { $e[1] } else { 0.0 }); if ($e -and $null -eq $p0) { $p0 = $e[0] } }
        $lo = ($qs | Measure-Object -Minimum).Minimum; $hi = ($qs | Measure-Object -Maximum).Maximum
        $res = @{ txt = ((@($qs) + $qNow | ForEach-Object { [int]$_ }) -join '>') + $(if ($p0 -and $pNow) { ' p' + (Pct $pNow $p0) } else { '' })
                  flood = ($qNow -gt 2 * $lo -and $qNow - $lo -ge 5)
                  drop = $(if ($hi -gt 0) { ($hi - $qNow) / $hi } else { 0.0 }); q = $qNow }
    }
    $script:trendCache[$id] = $res; $res }
# estimated sales (collector\diff-ah.ps1) per window: 2sc = the last 2 API snapshots, then 7 h, 24 h, 7 days
# $salesBy[window][id] = [units sold, copper paid]; $salesCov[window] = snapshots (2sc) or hours of data the window really has
$salesWins = [ordered]@{ '2sc' = 0; '7h' = 7; '24h' = 24; '7d' = 168 }
$salesBy = @{}; $salesCov = @{}; foreach ($w in $salesWins.Keys) { $salesBy[$w] = @{}; $salesCov[$w] = 0 }
if ($histT) {
    $from7d = $histT - 168 * 3600 + 600; $salesTo = $histT + 600; $recs = New-Object System.Collections.Generic.List[object]; $snapT = @{}
    foreach ($f in (Get-ChildItem (Join-Path $ahData 'history\sales') -Filter *.csv -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 9)) {
        foreach ($line in [IO.File]::ReadLines($f.FullName)) {
            $c1 = $line.IndexOf(','); if ($c1 -lt 1 -or $line[0] -eq 't') { continue }
            $t = [long]$line.Substring(0, $c1); if ($t -lt $from7d -or $t -gt $salesTo) { continue }
            $snapT[$t] = 1
            $c2 = $line.IndexOf(',', $c1 + 1); $id = $line.Substring($c1 + 1, $c2 - $c1 - 1)
            if (-not $want.ContainsKey($id)) { continue }
            $v = $line.Split(','); $recs.Add(@($t, $id, [double]$v[3], [double]$v[4])) } }
    $times = @($snapT.Keys | Sort-Object -Descending)
    if ($times.Count) {
        $cut = @{}; foreach ($w in $salesWins.Keys) {
            $cut[$w] = if ($salesWins[$w]) { $histT - $salesWins[$w] * 3600 + 600 } else { $times[[Math]::Min(1, $times.Count - 1)] }
            $in = @($times | Where-Object { $_ -ge $cut[$w] })
            $salesCov[$w] = if ($salesWins[$w]) { @($in | ForEach-Object { [math]::Floor($_ / 3600) } | Select-Object -Unique).Count } else { $in.Count } }
        foreach ($x in $recs) { foreach ($w in $salesWins.Keys) { if ($x[0] -lt $cut[$w]) { continue }
            $a = $salesBy[$w][$x[1]]; if (-not $a) { $a = New-Object double[] 2; $salesBy[$w][$x[1]] = $a }
            $a[0] += $x[2]; $a[1] += $x[3] } }
    }
}
$sales24 = $salesBy['24h']; $salesHours = $salesCov['24h']   # used by the flags
function SoldTxt($id, $w) {   # estimated units sold in window $w ('' without sales data)
    if (-not $id -or -not $salesCov[$w]) { return '' }; $a =$salesBy[$w][[string]$id]
    if (-not $a -or $a[0] -le 0) { return '0' }; [string][int]$a[0] }
function SoldAvg($id) {   # avg price that really sold: 24 h, else 7 d
    foreach ($w in '24h', '7d') { $a = $salesBy[$w][[string]$id]; if ($a -and $a[0] -gt 0) { return Fmt ($a[1] / $a[0]) } }; '' }
function SalesCovTxt {   # how much data each window really has
    if (-not $salesCov['2sc']) { return 'no sales data yet' }
    "s2h=last $($salesCov['2sc']) hourly snapshots, s7h=$($salesCov['7h'])h, s24h=$($salesCov['24h'])h, s7d=$($salesCov['7d'])h of data" }
function SalesFlags($id, $si) {   # NO-SALES: listed but nothing sold for 6+ h; ASK>SOLD: AH min 25%+ above what really sold
    if (-not $salesHours -or -not $si -or $si.src -eq 'Auct') { return @() }
    $a = $sales24[[string]$id]; $f = @()
    if ((-not $a -or $a[0] -le 0) -and $salesHours -ge 6 -and $si.n -ge 3) { $f += 'NO-SALES' }
    if ($a -and $a[0] -ge 2 -and $si.price -gt 1.25 * ($a[1] / $a[0])) { $f += "ASK>SOLD($(Fmt ($a[1] / $a[0])))" }
    $f }
function LowTxt($id, $need) {   # AH reagent that is scarce: < 10x the need listed, or < 100x and qty fell >= 40% from the 3h max
    $m = $mItems[[string]$id]; if (-not $m) { return $null }
    $q = [double]$m['q']; $tr = Trend $id; $fell = $tr -and $tr.drop -ge 0.4 -and $q -lt 100 * $need
    if ($fell -or $q -lt 10 * $need) { "$(Name $id) $([int]$q)" + $(if ($fell) { "(-{0:0}%/3h)" -f (100 * $tr.drop) } else { '' }) } }
