# lots.ps1 - ah.ps1 lots <item> [-Top N]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$id = (Resolve-Item ($Args2 -join ' '))[0]
$rawDir = Join-Path $dataDir 'raw'
# Raw files exist only in local mode (dataSource = cloud syncs summary + history, not raw), so the newest raw file can be
# far older than latest.json. Then show the price tiers of the current snapshot instead of stale individual auctions.
$lat = Get-Latest; $latKey = ([string]$lat.snapshotUtc).Substring(0, 16).Replace(':', '-')   # 2026-11-29T19-23
$newestRaw = Get-ChildItem $rawDir -Filter '*Z_*.json.gz' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
if (-not $newestRaw -or $newestRaw.Name.Substring(0, 16) -lt $latKey) {
    $m = Get-Mkt $id
    $why = if ($newestRaw) { "newest raw file is $($newestRaw.Name.Substring(0, 16))Z, older than the snapshot" } else { 'no raw files' }
    "$(Name $id) ($id): individual auctions not available ($why; raw files are kept only with dataSource = local)."
    if (-not $m) { "Not listed in the snapshot $($lat.snapshotUtc)."; return }
    "Price tiers from the snapshot $($lat.snapshotUtc) (cheapest $(@(([string]$m.ladder) -split ',').Count) tiers; $($m.n) lots, $($m.q) units in all):"
    @(([string]$m.ladder) -split ',') | Select-Object -First $Top | ForEach-Object { $pq = $_ -split ':'; [pscustomobject]@{ unit = Fmt ([double]$pq[0]); qty = $pq[1] } } | Out-Rows
    return
}
$rows = New-Object System.Collections.Generic.List[object]; $snap = ''
foreach ($ep in 'commodities', 'items') {
    $f = Get-ChildItem $rawDir -Filter "*Z_$ep.json.gz" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $f) { continue }; $snap = $f.Name.Substring(0, 16)
    $txt = Read-GzipFile $f.FullName
    $needle = '"item":{"id":' + $id
    $pos = 0
    while (($pos = $txt.IndexOf($needle, $pos)) -ge 0) {
        $after = $txt[$pos + $needle.Length]
        if ($after -ne ',' -and $after -ne '}') { $pos++; continue }   # 2318 vs 23180
        $start = $txt.LastIndexOf('{"id":', $pos)
        $tl = $txt.IndexOf('"time_left":"', $pos); $end = $txt.IndexOf('"', $tl + 13)
        $chunk = $txt.Substring($start, $end - $start + 1)
        $q = [int]([regex]::Match($chunk, '"quantity":(\d+)').Groups[1].Value)
        $up = [regex]::Match($chunk, '"unit_price":(\d+)'); $bo = [regex]::Match($chunk, '"buyout":(\d+)'); $bid = [regex]::Match($chunk, '"bid":(\d+)')
        $unit = if ($up.Success) { [double]$up.Groups[1].Value } elseif ($bo.Success) { [double]$bo.Groups[1].Value / $q } else { $null }
        $rows.Add([pscustomobject]@{ auction = [long]([regex]::Match($chunk, '^\{"id":(\d+)').Groups[1].Value); qty = $q; unit = $unit
            bidOnly = (-not $up.Success -and -not $bo.Success); bid = if ($bid.Success) { [double]$bid.Groups[1].Value } else { $null }
            timeLeft = $txt.Substring($tl + 13, $end - $tl - 13) })
        $pos = $end
    }
}
$tq = ($rows | Measure-Object qty -Sum).Sum
"$(Name $id) ($id): $($rows.Count) auctions, $tq units, raw snapshot ${snap}Z (UTC). Cheapest first:"
$rows | Sort-Object @{ e = { if ($null -eq $_.unit) { 1e15 } else { $_.unit } } } | Select-Object -First $Top auction, qty,
    @{ n = 'unit'; e = { if ($_.bidOnly) { 'bid ' + (Fmt ($_.bid / $_.qty)) } else { Fmt $_.unit } } }, timeLeft | Out-Rows
