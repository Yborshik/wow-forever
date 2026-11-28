# Find which Battle.net auction house (house id) is yours.
# The API does not say which ruleset/realm a house serves, so we compare its prices with
# prices you saw in game (CraftAdvisor data: own market scan or Auctionator prices).
# Usage: find-house.ps1 [-Settings path] [-Save]    (-Save writes the best house into .bnet-api.json)
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'), [switch]$Save)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
$cfg = Get-Content $Settings -Raw | ConvertFrom-Json
$wow = [Environment]::ExpandEnvironmentVariables($cfg.wowPath)
$apiPath = [Environment]::ExpandEnvironmentVariables($cfg.apiConfig)
$api = Get-Content $apiPath -Raw | ConvertFrom-Json

# ---- reference prices from the game ----
$file = Get-ChildItem (Join-Path $wow 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $file) { throw "No CraftAdvisor data yet. In game: open the AH, press 'Scan market' (or do an Auctionator full scan), Reload, then run this again." }
$ref = @{}
foreach ($m in [regex]::Matches([IO.File]::ReadAllText($file.FullName), '\[(\d+)\] = \{([^{}]*)\}')) {
    $b = $m.Groups[2].Value
    $x = [regex]::Match($b, '\["min"\] = (\d+)')            # own market scan (preferred)
    if (-not $x.Success) { $x = [regex]::Match($b, '\["ah"\] = (\d+)') }   # Auctionator price
    if ($x.Success -and [double]$x.Groups[1].Value -gt 0) { $ref[$m.Groups[1].Value] = [double]$x.Groups[1].Value }
}
Write-Host "Reference: $($ref.Count) item prices from $($file.FullName)"
if ($ref.Count -lt 10) { throw 'Too few in-game prices to compare. Do a market scan in game first.' }

# ---- API ----
$pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($api.id):$($api.secret)"))
$token = (Invoke-RestMethod -Method Post -Uri 'https://oauth.battle.net/token' -Headers @{ Authorization = "Basic $pair" } -Body @{ grant_type = 'client_credentials' }).access_token
$hdr = @{ Authorization = "Bearer $token" }
$base = "https://$($api.region).api.blizzard.com/data/wow/ruleset/$($api.ruleset)/auctions"
$houses = (Invoke-RestMethod -Uri "$base/?namespace=$($api.namespace)" -Headers $hdr).auctions
$handler = New-Object System.Net.Http.HttpClientHandler
$handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip
$client = New-Object System.Net.Http.HttpClient($handler)
$client.Timeout = [TimeSpan]::FromMinutes(3)
$client.DefaultRequestHeaders.Add('Authorization', "Bearer $token")

$results = foreach ($h in $houses) {
    $id = [int]([regex]::Match($h.key.href, '/auctions/(\d+)').Groups[1].Value)
    $name = $h.name.en_GB; if (-not $name) { $name = $h.name.en_US }
    Write-Host -NoNewline "  house $id ($name)... "
    $txt = $client.GetStringAsync("$base/$id/commodities?namespace=$($api.namespace)").Result
    $mins = @{}
    foreach ($a in ($txt | ConvertFrom-Json).auctions) {
        $k = [string]$a.item.id; $p = [double]$a.unit_price
        if (-not $mins.ContainsKey($k) -or $p -lt $mins[$k]) { $mins[$k] = $p }
    }
    $dev = foreach ($k in $ref.Keys) { if ($mins.ContainsKey($k)) { [Math]::Abs($mins[$k] - $ref[$k]) / $ref[$k] } }
    $dev = @($dev | Sort-Object)
    $med = if ($dev.Count) { $dev[[int]($dev.Count / 2)] } else { $null }
    Write-Host ("{0} items, {1} common, median deviation {2}" -f $mins.Count, $dev.Count, $(if ($null -ne $med) { '{0:P0}' -f $med } else { '-' }))
    [pscustomobject]@{ house = $id; name = $name; items = $mins.Count; common = $dev.Count; deviation = $med }
}
$ranked = $results | Where-Object { $_.common -ge 10 } | Sort-Object deviation
$ranked | Format-Table house, name, items, common, @{ n = 'median deviation'; e = { '{0:P0}' -f $_.deviation } } -AutoSize | Out-String | Write-Host
$best = $ranked | Select-Object -First 1
if (-not $best) { throw 'No house shares enough items with your in-game prices.' }
$second = $ranked | Select-Object -Skip 1 -First 1
Write-Host ("Best match: house {0} ({1}), deviation {2:P0}" -f $best.house, $best.name, $best.deviation) -ForegroundColor Green
if ($second -and $second.deviation -lt $best.deviation * 1.5) {
    Write-Host 'Warning: the second best house is close - scan the AH in game again later and re-run to be sure.' -ForegroundColor Yellow
}
if ($Save) {
    $api.house = $best.house
    $api | ConvertTo-Json | Set-Content $apiPath -Encoding UTF8
    Write-Host "Saved house $($best.house) to $apiPath"
}
