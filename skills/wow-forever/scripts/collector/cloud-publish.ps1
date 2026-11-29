# cloud-publish.ps1 - publish dataDir as assets of a GitHub release, for cloud-sync.ps1 (dataSource = cloud).
# Run by the cloud job (cloud-ci.ps1) after fetch-ah.ps1; needs the GitHub CLI (gh) with write access to the repo.
# Release layout (tag cloud.tag in cloud.repo):
#   manifest.json   {v, house, region, snapshotUnix, snapshotUtc, published, files: [{p, a, h, n, c}]}
#                   p = path in dataDir ('/' separators), a = asset name, h = sha256 of the file as stored in dataDir,
#                   n = its size, c = 1 for collector-only files (state + newest raw snapshot; clients skip them)
#   <a>             the file gzipped (raw\*.json.gz as is): history.hourly.2026-11-29.csv.gz, latest.json.gz, ...
# Only files whose hash changed are uploaded; manifest.json goes last, so a client never sees a manifest
# that points at files not uploaded yet. Assets no longer listed are deleted.
# Usage: cloud-publish.ps1 [-Settings path] [-Repo owner/name] [-Tag tag]
param(
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
    [string]$Repo, [string]$Tag
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$cfg = Get-WfSettings $Settings
if (-not $Repo) { $Repo = $cfg.cloud.repo }
if (-not $Tag) { $Tag = $cfg.cloud.tag }
$dataDir = $cfg.dataDir
# PS 5.1: redirected stderr of a native command throws under ErrorActionPreference = Stop
function Invoke-Gh { $ErrorActionPreference = 'Continue'; $out = & gh @args 2>&1; if ($LASTEXITCODE -ne 0) { throw "gh $($args -join ' ') failed: $out" }; $out }

$snapUnix = Get-WfSnapshotUnix $dataDir
if (-not $snapUnix) { throw "no latest.json in $dataDir - nothing to publish" }
$latest = Get-Content (Join-Path $dataDir 'latest.json') -Raw | ConvertFrom-Json

# ---------- files ----------
$list = New-Object System.Collections.Generic.List[object]
function Add-File([string]$rel, [int]$collector) { if (Test-Path (Join-Path $dataDir $rel)) { $list.Add(@($rel, $collector)) } }
Add-File 'latest.json' 0
Add-File 'items.json' 0
foreach ($d in 'hourly', 'daily', 'sales', 'sales-daily') {
    Get-ChildItem (Join-Path $dataDir "history\$d") -Filter '*.csv' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { Add-File "history/$d/$($_.Name)" 0 }
}
Add-File 'state.json' 1
Add-File 'sales-state.json' 1
foreach ($ep in $cfg.endpoints) {   # diff-ah needs the previous snapshot for the next sales estimate
    $f = Get-ChildItem (Join-Path $dataDir 'raw') -Filter "*Z_$ep.json.gz" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if ($f) { Add-File "raw/$($f.Name)" 1 }
}

# ---------- the manifest published now (to upload only what changed) ----------
$client = New-Object System.Net.Http.HttpClient
$client.DefaultRequestHeaders.Add('User-Agent', 'wow-forever-cloud-publish')
$client.DefaultRequestHeaders.Add('Cache-Control', 'no-cache')
$client.DefaultRequestHeaders.Add('Accept', '*/*')   # without an Accept header github.com answers 404
$old = @{}
$r = $client.GetAsync("https://github.com/$Repo/releases/download/$Tag/manifest.json").Result
if ($r.IsSuccessStatusCode) { foreach ($f in ([Text.Encoding]::UTF8.GetString($r.Content.ReadAsByteArrayAsync().Result) | ConvertFrom-Json).files) { $old[$f.p] = $f.h } }

$out = Join-Path ([IO.Path]::GetTempPath()) ("wf-publish-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $out | Out-Null
$sha = [Security.Cryptography.SHA256]::Create()
$files = @(); $upload = @()
foreach ($e in $list) {
    $rel = $e[0]; $bytes = [IO.File]::ReadAllBytes((Join-Path $dataDir $rel))
    $h = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-').ToLower()
    $asset = ($rel -replace '/', '.'); if ($asset -notlike '*.gz') { $asset += '.gz' }
    $entry = [ordered]@{ p = $rel; a = $asset; h = $h; n = $bytes.Length }
    if ($e[1]) { $entry.c = 1 }
    $files += $entry
    if ($old[$rel] -eq $h) { continue }
    $dst = Join-Path $out $asset
    if ($rel -like '*.gz') { [IO.File]::WriteAllBytes($dst, $bytes) }
    else {
        $fs = [IO.File]::Create($dst)
        try { $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionLevel]::Optimal); $gz.Write($bytes, 0, $bytes.Length); $gz.Dispose() } finally { $fs.Dispose() }
    }
    $upload += $dst
}
$sha.Dispose()
if ($upload.Count -eq 0) { Write-Output "publish: nothing changed (snapshot $($latest.snapshotUtc))"; Remove-Item $out -Recurse -Force; return }

$man = [ordered]@{ v = 1; house = $latest.house; region = $cfg.cloud.region; snapshotUnix = $snapUnix; snapshotUtc = $latest.snapshotUtc
    published = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); files = $files }
$manPath = Join-Path $out 'manifest.json'
[IO.File]::WriteAllText($manPath, ($man | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))

# ---------- upload ----------
$exists = $true; try { $null = Invoke-Gh release view $Tag -R $Repo --json tagName } catch { $exists = $false }
if (-not $exists) {
    Invoke-Gh release create $Tag -R $Repo --title 'AH data (hourly)' --latest=false --notes 'WoW Forever auction house data, updated every hour by the collect workflow. Read by the wow-forever plugin (settings.json: dataSource = cloud). Files are listed in manifest.json.' | Out-Null
    Write-Output "publish: created release $Tag in $Repo"
}
for ($i = 0; $i -lt $upload.Count; $i += 20) {   # a few files per call keeps the command line short
    $chunk = @($upload[$i..([Math]::Min($i + 19, $upload.Count - 1))])
    Invoke-Gh release upload $Tag -R $Repo --clobber @chunk | Out-Null
}
Invoke-Gh release upload $Tag -R $Repo --clobber $manPath | Out-Null

# ---------- drop assets nobody lists any more ----------
$keep = @{ 'manifest.json' = $true }; foreach ($f in $files) { $keep[$f.a] = $true }
$names = @(Invoke-Gh release view $Tag -R $Repo --json assets -q '.assets[].name' | Where-Object { $_ -is [string] -and $_.Trim() })
$gone = 0
foreach ($n in $names) { if (-not $keep["$n".Trim()]) { Invoke-Gh release delete-asset $Tag "$n".Trim() -R $Repo -y | Out-Null; $gone++ } }

$mb = ($upload | ForEach-Object { (Get-Item $_).Length } | Measure-Object -Sum).Sum / 1MB
Remove-Item $out -Recurse -Force
Write-Output ("publish: snapshot {0}, {1} of {2} files uploaded ({3:N1} MB), {4} old assets deleted" -f $latest.snapshotUtc, $upload.Count, $files.Count, $mb, $gone)
