# WoW Forever auction house collector (Battle.net Game Data API).
# Downloads the hourly AH snapshot, keeps raw files for N days, writes a per-item
# summary (latest.json), an hourly -> daily price history and a sales estimate (diff-ah.ps1).
# Settings: settings.json.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File fetch-ah.ps1 [-Settings path] [-Force]
param(
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
    [switch]$Force   # re-process the newest raw files even if the API has nothing new
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http

function Expand-Path($p) { [Environment]::ExpandEnvironmentVariables($p) }
function Write-Log($msg) {
    $line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg
    Write-Output $line
    Add-Content -Path (Join-Path $script:dataDir 'fetch.log') -Value $line -Encoding UTF8
}

# ---------- settings ----------
$cfg = Get-Content $Settings -Raw | ConvertFrom-Json
$script:dataDir = Expand-Path $cfg.dataDir
$rawDir = Join-Path $dataDir 'raw'
$hourDir = Join-Path $dataDir 'history\hourly'
$dayDir = Join-Path $dataDir 'history\daily'
foreach ($d in $dataDir, $rawDir, $hourDir, $dayDir) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$ladderLevels = [int]$cfg.ladderLevels
$statePath = Join-Path $dataDir 'state.json'
$state = @{}
if (Test-Path $statePath) { (Get-Content $statePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value } }

# ---------- skip the network while the snapshot we have is still the newest ----------
# Blizzard publishes one snapshot per hour, so nothing newer can exist before
# (oldest endpoint Last-Modified + 1 h). Counted from the snapshot time, not the last run,
# so a run at :15 still checks at :22 when the next snapshot is due.
$snapshotIntervalMin = 60
if (-not $Force -and (Test-Path (Join-Path $dataDir 'latest.json'))) {
    $lms = @($cfg.endpoints | ForEach-Object { $state["lastModified_$_"] })
    if ($lms.Count -gt 0 -and -not ($lms -contains $null)) {
        $oldest = ($lms | ForEach-Object { [DateTimeOffset]::Parse($_) } | Sort-Object | Select-Object -First 1)
        $due = $oldest.AddMinutes($snapshotIntervalMin)
        if ([DateTimeOffset]::UtcNow -lt $due) {
            Write-Log ("snapshot {0:HH:mm} is the newest; next one is due at about {1:HH:mm} - not fetching (-Force to check anyway)" -f $oldest.LocalDateTime, $due.LocalDateTime)
            return
        }
    }
}

# ---------- API ----------
$apiPath = Expand-Path $cfg.apiConfig
if (-not (Test-Path $apiPath)) { Write-Log "no API credentials at $apiPath - run setup.cmd"; exit 1 }
$api = Get-Content $apiPath -Raw | ConvertFrom-Json
if (-not $api.house -or [int]$api.house -eq 0) {
    Write-Log "auction house id not set in $apiPath - do one in-game 'Scan market' + Reload, then run scripts\setup\find-house.ps1 -Save"
    exit 1
}
$pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($api.id):$($api.secret)"))
$token = (Invoke-RestMethod -Method Post -Uri 'https://oauth.battle.net/token' -Headers @{ Authorization = "Basic $pair" } -Body @{ grant_type = 'client_credentials' }).access_token
$base = "https://$($api.region).api.blizzard.com/data/wow/ruleset/$($api.ruleset)/auctions/$($api.house)"
$paths = @{ commodities = "$base/commodities?namespace=$($api.namespace)"; items = "$($base)?namespace=$($api.namespace)" }

$handler = New-Object System.Net.Http.HttpClientHandler
$handler.AutomaticDecompression = [System.Net.DecompressionMethods]::None
$client = New-Object System.Net.Http.HttpClient($handler)
$client.Timeout = [TimeSpan]::FromMinutes(5)
$client.DefaultRequestHeaders.Add('Authorization', "Bearer $token")
$client.DefaultRequestHeaders.Add('Accept-Encoding', 'gzip')

function Read-GzipText([byte[]]$bytes) {
    $ms = New-Object IO.MemoryStream(, $bytes)
    $gz = New-Object IO.Compression.GZipStream($ms, [IO.Compression.CompressionMode]::Decompress)
    $sr = New-Object IO.StreamReader($gz, [Text.Encoding]::UTF8)
    try { $sr.ReadToEnd() } finally { $sr.Dispose() }
}
function ConvertTo-Gzip([byte[]]$bytes) {
    $ms = New-Object IO.MemoryStream
    $gz = New-Object IO.Compression.GZipStream($ms, [IO.Compression.CompressionMode]::Compress)
    $gz.Write($bytes, 0, $bytes.Length); $gz.Dispose()
    $ms.ToArray()
}

$newData = $false
foreach ($ep in $cfg.endpoints) {
    $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $paths[$ep])
    $lmKey = "lastModified_$ep"
    if ($state[$lmKey] -and -not $Force) { $req.Headers.IfModifiedSince = [DateTimeOffset]::Parse($state[$lmKey]) }
    $resp = $client.SendAsync($req).Result
    if ($resp.StatusCode -eq [System.Net.HttpStatusCode]::NotModified) {
        $have = ([DateTimeOffset]::Parse($state[$lmKey])).LocalDateTime
        Write-Log ("{0} : no newer snapshot on the server (already have {1:HH:mm})" -f $ep, $have); continue }
    if (-not $resp.IsSuccessStatusCode) { Write-Log "$ep : HTTP $([int]$resp.StatusCode) - skipped"; continue }
    $lm = $resp.Content.Headers.LastModified
    if (-not $lm) { $lm = [DateTimeOffset]::UtcNow }
    $bytes = $resp.Content.ReadAsByteArrayAsync().Result
    if (-not ($resp.Content.Headers.ContentEncoding -contains 'gzip')) { $bytes = ConvertTo-Gzip $bytes }
    $file = Join-Path $rawDir ("{0:yyyy-MM-ddTHH-mm}Z_{1}.json.gz" -f $lm.UtcDateTime, $ep)
    if (-not (Test-Path $file)) {
        [IO.File]::WriteAllBytes($file, $bytes)
        Write-Log ("{0} : saved {1} ({2:N1} MB gz)" -f $ep, (Split-Path $file -Leaf), ($bytes.Length / 1MB))
        $newData = $true
    } else { Write-Log "$ep : $(Split-Path $file -Leaf) already saved" }
    $state[$lmKey] = $lm.ToString('r')
}

# ---------- prune raw files ----------
$rawCutoff = (Get-Date).AddDays(-[double]$cfg.rawRetentionDays)
Get-ChildItem $rawDir -Filter '*.json.gz' | Where-Object { $_.LastWriteTime -lt $rawCutoff } | ForEach-Object {
    Remove-Item $_.FullName -Force; Write-Log "raw pruned: $($_.Name)" }

# ---------- summarise newest snapshot ----------
$snapFiles = @{}
foreach ($ep in $cfg.endpoints) {
    $f = Get-ChildItem $rawDir -Filter "*Z_$ep.json.gz" | Sort-Object Name -Descending | Select-Object -First 1
    if ($f) { $snapFiles[$ep] = $f }
}
$snapTime = ($snapFiles.Values | ForEach-Object { [datetime]::ParseExact($_.Name.Substring(0, 16), 'yyyy-MM-ddTHH-mm', $null) } | Sort-Object -Descending | Select-Object -First 1)
$snapUnix = [long]([DateTimeOffset]([DateTime]::SpecifyKind($snapTime, 'Utc'))).ToUnixTimeSeconds()

if (-not $newData -and -not $Force -and $state['lastSummary'] -eq $snapUnix) { Write-Log 'nothing new - Blizzard updates about once an hour (around :22 UTC)'; $state | ConvertTo-Json | Set-Content $statePath -Encoding UTF8; return }

$agg = @{}   # itemId -> List of [price, qty]
$totalAuctions = 0
foreach ($ep in $snapFiles.Keys) {
    $json = Read-GzipText ([IO.File]::ReadAllBytes($snapFiles[$ep].FullName)) | ConvertFrom-Json
    foreach ($a in $json.auctions) {
        $q = [int]$a.quantity
        if ($q -le 0) { continue }
        if ($ep -eq 'commodities') { $p = [double]$a.unit_price }
        else { if (-not $a.buyout) { continue }; $p = [double]$a.buyout / $q }
        $id = [int]$a.item.id
        $l = $agg[$id]
        if (-not $l) { $l = New-Object System.Collections.Generic.List[double[]]; $agg[$id] = $l }
        $l.Add([double[]]@($p, $q))
        $totalAuctions++
    }
    $json = $null
}

$summary = [ordered]@{}
$histLines = New-Object System.Collections.Generic.List[string]
foreach ($id in $agg.Keys) {
    $arr = $agg[$id].ToArray()
    [Array]::Sort([double[]]@($arr | ForEach-Object { $_[0] }), $arr)
    $total = 0; foreach ($e in $arr) { $total += $e[1] }
    $p25 = $null; $med = $null; $acc = 0
    foreach ($e in $arr) { $acc += $e[1]; if ($null -eq $p25 -and $acc -ge $total * 0.25) { $p25 = $e[0] }; if ($acc -ge $total * 0.5) { $med = $e[0]; break } }
    $ladder = New-Object System.Collections.Generic.List[string]; $lastP = $null; $lq = 0
    foreach ($e in $arr) {
        $p = [math]::Round($e[0])
        if ($p -eq $lastP) { $lq += $e[1]; continue }
        if ($null -ne $lastP) { $ladder.Add("${lastP}:$lq"); if ($ladder.Count -ge $ladderLevels) { $lastP = $null; break } }
        $lastP = $p; $lq = $e[1]
    }
    if ($null -ne $lastP -and $ladder.Count -lt $ladderLevels) { $ladder.Add("${lastP}:$lq") }
    $min = [math]::Round($arr[0][0]); $p25 = [math]::Round($p25); $med = [math]::Round($med)
    $summary["$id"] = [ordered]@{ n = $arr.Length; q = $total; min = $min; p25 = $p25; med = $med; ladder = ($ladder -join ',') }
    $histLines.Add("$snapUnix,$id,$min,$p25,$med,$total,$($arr.Length)")
}

$latest = [ordered]@{
    snapshotUtc = $snapTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); snapshotUnix = $snapUnix
    house = $api.house; auctions = $totalAuctions; itemCount = $summary.Count
    files = @($snapFiles.Values | ForEach-Object { $_.Name }); items = $summary
}
$latest | ConvertTo-Json -Depth 5 -Compress | Set-Content (Join-Path $dataDir 'latest.json') -Encoding UTF8
Write-Log ("summary: {0} auctions, {1} items, snapshot {2}" -f $totalAuctions, $summary.Count, $latest.snapshotUtc)

# ---------- hourly history (one block per snapshot) ----------
if ($state['lastSummary'] -ne $snapUnix) {
    $hourFile = Join-Path $hourDir ("{0:yyyy-MM-dd}.csv" -f $snapTime)
    if (-not (Test-Path $hourFile)) { Set-Content $hourFile 'time,item,min,p25,med,qty,listings' -Encoding ASCII }
    Add-Content $hourFile $histLines -Encoding ASCII
}
$state['lastSummary'] = $snapUnix

# ---------- compact old hourly files into monthly daily files ----------
$hourCutoff = (Get-Date).Date.AddDays(-[double]$cfg.historyHourlyDays)
foreach ($hf in Get-ChildItem $hourDir -Filter '*.csv') {
    $day = [datetime]::ParseExact($hf.BaseName, 'yyyy-MM-dd', $null)
    if ($day -ge $hourCutoff) { continue }
    $rows = Import-Csv $hf.FullName
    $dayLines = foreach ($g in ($rows | Group-Object item)) {
        $mins = $g.Group | ForEach-Object { [double]$_.min }
        $meds = $g.Group | ForEach-Object { [double]$_.med }
        $qtys = $g.Group | ForEach-Object { [double]$_.qty }
        $lst = $g.Group | ForEach-Object { [double]$_.listings }
        "{0},{1},{2},{3},{4},{5},{6}" -f $hf.BaseName, $g.Name, ($mins | Measure-Object -Minimum).Minimum,
            [math]::Round(($meds | Measure-Object -Average).Average), [math]::Round(($qtys | Measure-Object -Average).Average),
            [math]::Round(($lst | Measure-Object -Average).Average), $g.Count
    }
    $dayFile = Join-Path $dayDir ("{0:yyyy-MM}.csv" -f $day)
    if (-not (Test-Path $dayFile)) { Set-Content $dayFile 'date,item,min,medAvg,qtyAvg,listingsAvg,points' -Encoding ASCII }
    Add-Content $dayFile $dayLines -Encoding ASCII
    Remove-Item $hf.FullName -Force
    Write-Log "history compacted: $($hf.Name) -> $(Split-Path $dayFile -Leaf)"
}
$dayCutoff = (Get-Date).AddDays(-[double]$cfg.historyDailyDays)
Get-ChildItem $dayDir -Filter '*.csv' | Where-Object { [datetime]::ParseExact($_.BaseName, 'yyyy-MM', $null).AddMonths(1) -lt $dayCutoff } |
    ForEach-Object { Remove-Item $_.FullName -Force; Write-Log "daily history pruned: $($_.Name)" }

$state | ConvertTo-Json | Set-Content $statePath -Encoding UTF8

# ---------- sales estimate: diff this snapshot against the previous one, auction by auction ----------
try {
    & (Join-Path $PSScriptRoot 'diff-ah.ps1') -Settings $Settings | ForEach-Object { Write-Log $_ }
} catch { Write-Log "sales diff failed: $_" }

# ---------- item name index: name items that appeared for the first time ----------
# (first run builds the whole index, ~1 min; afterwards usually a no-op)
try {
    $idxOut = & (Join-Path $PSScriptRoot '..\query\ah.ps1') index -Settings $Settings
    Write-Log ($idxOut | Select-Object -Last 1)
} catch { Write-Log "item index update failed: $_" }
