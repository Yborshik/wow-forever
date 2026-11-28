# Tests for the wow-forever scripts. No dependencies; run after changing anything in scripts\:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
# They build tiny fixtures in a temp folder (never touch real data or the network) and run the
# real scripts against them. Exit code 0 = all passed.
$ErrorActionPreference = 'Stop'
$scripts = (Resolve-Path (Join-Path $PSScriptRoot '..\skills\wow-forever\scripts')).Path
. (Join-Path $scripts 'lib\common.ps1')

$script:failed = 0; $script:passed = 0
function Check([string]$name, $actual, $expected) {
    if ("$actual" -eq "$expected") { $script:passed++; Write-Host "  ok    $name" }
    else { $script:failed++; Write-Host "  FAIL  $name`n          expected: $expected`n          actual:   $actual" -ForegroundColor Red }
}
function CheckMatch([string]$name, $text, [string]$pattern) {
    if (($text -join "`n") -match $pattern) { $script:passed++; Write-Host "  ok    $name" }
    else { $script:failed++; Write-Host "  FAIL  $name`n          no match for: $pattern" -ForegroundColor Red }
}
function Write-Gz([string]$path, [string]$text) {
    $fs = [IO.File]::Create($path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Compress)
    $b = [Text.Encoding]::UTF8.GetBytes($text); $gz.Write($b, 0, $b.Length); $gz.Dispose(); $fs.Dispose()
}
function Run([string]$script, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scripts $script) @arguments 2>&1 | ForEach-Object { "$_" })
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("wf-tests-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$data = Join-Path $tmp 'data'; $raw = Join-Path $data 'raw'; $wow = Join-Path $tmp 'wow'
foreach ($d in $raw, $wow) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$settings = Join-Path $tmp 'settings.json'
# an "old" settings file: only the keys the first version had
@{ wowPath = $wow; apiConfig = (Join-Path $tmp 'no-api.json'); dataDir = $data; endpoints = @('commodities', 'items') } | ConvertTo-Json | Set-Content $settings -Encoding ASCII

try {
    # ------------------------------------------------------------------ common.ps1
    Write-Host 'common.ps1'
    Check 'Fmt gold'            (Fmt 123456) '12g34s'
    Check 'Fmt silver'          (Fmt 318)    '3s18c'
    Check 'Fmt zero is a price' (Fmt 0)      '0c'
    Check 'Fmt negative'        (Fmt -250)   '-2s50c'
    Check 'Fmt no value'        (Fmt $null)  '-'
    Check 'Fmt csv string'      (Fmt '318')  '3s18c'
    Check 'Pct'                 (Pct 110 100) '+10%'
    $cfg = Get-WfSettings $settings
    Check 'settings: missing key gets the template default' $cfg.historyHourlyDays 7
    Check 'settings: missing addon section defaults to no seller tracking' $cfg.addon.trackSellers $false
    Check 'settings: own values win' ($cfg.endpoints -join ',') 'commodities,items'

    # ------------------------------------------------------------------ diff-ah.ps1
    Write-Host 'diff-ah.ps1 (sales estimate)'
    $t1 = [DateTime]::UtcNow.AddHours(-2); $t2 = [DateTime]::UtcNow.AddHours(-1)
    $n1 = $t1.ToString('yyyy-MM-ddTHH-mm'); $n2 = $t2.ToString('yyyy-MM-ddTHH-mm')
    function Lot($id, $item, $qty, $price, $tl) { '{"id":' + $id + ',"item":{"id":' + $item + '},"quantity":' + $qty + ',"unit_price":' + $price + ',"time_left":"' + $tl + '"}' }
    # item 100: lot 1 shrinks 10 -> 6 (certain sale of 4); lot 2 vanishes while the cheaper lot 1 stays (cancel); lot 5 is new
    # item 200: lot 3 vanishes with LONG left and nothing cheaper stays (sold); lot 4 vanishes with SHORT left (ended)
    Write-Gz (Join-Path $raw "${n1}Z_commodities.json.gz") ('{"auctions":[' + ((Lot 1 100 10 50 'LONG'), (Lot 2 100 5 60 'VERY_LONG'), (Lot 3 200 3 10 'LONG'), (Lot 4 200 2 20 'SHORT') -join ',') + ']}')
    Write-Gz (Join-Path $raw "${n2}Z_commodities.json.gz") ('{"auctions":[' + ((Lot 1 100 6 50 'LONG'), (Lot 5 100 7 55 'LONG') -join ',') + ']}')
    # gear, item 300: lot 10 vanishes while cheaper lot 11 of the SAME variant stays (cancel);
    # lot 12 is another variant with nothing cheaper left (sold); lot 13 is bid-only (ended)
    $g10 = '{"id":10,"item":{"id":300,"bonus_lists":[1]},"buyout":1000,"quantity":1,"time_left":"LONG"}'
    $g11 = '{"id":11,"item":{"id":300,"bonus_lists":[1]},"buyout":900,"quantity":1,"time_left":"LONG"}'
    $g12 = '{"id":12,"item":{"id":300,"bonus_lists":[2]},"buyout":2000,"quantity":1,"time_left":"LONG"}'
    $g13 = '{"id":13,"item":{"id":300},"bid":5,"quantity":1,"time_left":"LONG"}'
    Write-Gz (Join-Path $raw "${n1}Z_items.json.gz") ('{"auctions":[' + ($g10, $g11, $g12, $g13 -join ',') + ']}')
    Write-Gz (Join-Path $raw "${n2}Z_items.json.gz") ('{"auctions":[' + $g11 + ']}')

    $out = Run 'collector\diff-ah.ps1' @('-Settings', $settings)
    CheckMatch 'runs without warnings' ($out -join "`n") '^(?![\s\S]*warning)[\s\S]*sales: items'
    $salesDir = Join-Path $data 'history\sales'
    function Sales-Row($item) { @(Get-ChildItem $salesDir -Filter *.csv | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ -match "^\d+,$item," }) }
    function Fields($item) { $r = @(Sales-Row $item); ($r[0].Split(',')[3..9]) -join ',' }   # sold,soldValue,certain,cancel,ended,new,newLots
    function Rows($item) { @(Sales-Row $item).Count }
    Check 'commodity: shrink = certain sale, dearer lot vanishing = cancel, new lot' (Fields 100) '4,200,4,5,0,7,1'
    Check 'commodity: cheapest lot gone = sold, SHORT lot gone = ended'              (Fields 200) '3,30,0,0,2,0,0'
    Check 'gear: variants are separate markets, bid-only = ended'                    (Fields 300) '1,2000,0,1,1,0,0'

    $out = Run 'collector\diff-ah.ps1' @('-Settings', $settings)
    Check 'second run adds nothing' (Rows 100) 1

    # -Rebuild must keep rows the raw files can no longer recompute
    $csv = (Get-ChildItem $salesDir -Filter *.csv | Select-Object -First 1).FullName
    $oldT = [long]([DateTimeOffset]$t1).ToUnixTimeSeconds() - 36000
    Add-Content $csv "$oldT,999,$($oldT - 3600),1,10,1,0,0,0,0" -Encoding ASCII
    $out = Run 'collector\diff-ah.ps1' @('-Settings', $settings, '-Rebuild')
    Check 'rebuild keeps older rows'        (Rows 999) 1
    Check 'rebuild does not duplicate rows' (Rows 100) 1
    Check 'rebuild recomputes the same'     (Fields 100) '4,200,4,5,0,7,1'

    # ------------------------------------------------------------------ analyze.ps1
    Write-Host 'analyze.ps1 (craft pricing)'
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $lua = Join-Path $tmp 'CraftAdvisor.lua'
    @"
CraftAdvisorDB = {
["chars"] = {
["Tester"] = {
["bagsScanned"] = $now,
["bags"] = {
[1001] = 4,
},
["professions"] = {
["Testing"] = {
["rank"] = 10,
["maxRank"] = 75,
["recipes"] = {
{
["name"] = "Test Widget",
["difficulty"] = "optimal",
["output"] = 2001,
["minMade"] = 1,
["maxMade"] = 1,
["reagents"] = {
{
["id"] = 1001,
["qty"] = 2,
}, -- [1]
{
["id"] = 1002,
["qty"] = 1,
}, -- [2]
},
}, -- [1]
},
},
},
},
},
["items"] = {
[1001] = {
["name"] = "Test Ore",
},
[1002] = {
["name"] = "Test Flux",
["vendorBuy"] = 30,
},
[2001] = {
["name"] = "Test Widget",
["vendorSell"] = 5,
},
},
["pricesUpdated"] = $now,
}
"@ | Set-Content $lua -Encoding ASCII
    # Ore: 1 unit at 1s, then 2s -> two units cost 3s. Flux: 50c on the AH but 30c at the vendor.
    [ordered]@{ snapshotUtc = 'x'; snapshotUnix = $now; house = 1; auctions = 10; itemCount = 3; items = [ordered]@{
        '1001' = @{ n = 2; q = 3; min = 100; p25 = 100; med = 200; ladder = '100:1,200:2' }
        '1002' = @{ n = 1; q = 10; min = 50; p25 = 50; med = 50; ladder = '50:10' }
        '2001' = @{ n = 3; q = 5; min = 1000; p25 = 1000; med = 1000; ladder = '1000:5' } } } |
        ConvertTo-Json -Depth 5 -Compress | Set-Content (Join-Path $data 'latest.json') -Encoding UTF8

    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    $row = @($out | Where-Object { $_ -match '^\s+Test Widget\s+optimal' })[0]
    CheckMatch 'uses the API snapshot' $out 'MARKET PRICES: Battle\.net API snapshot'
    # cost = ore 100 + 200 (ladder) + flux 30 (vendor) = 3s30c; profit = 1000 x 0.95 - 330 = 6s20c; BE = 330 / 0.95
    CheckMatch 'cost walks the ladder and prefers the vendor' $row '\s3s30c\s+10s00c\s'
    CheckMatch 'profit after the AH cut, margin, break-even'   $row '\s6s20c\s+188\s+3s47c\s'
    CheckMatch 'now: 0 crafts from bags, 2 with vendor reagents' $row '\s0 \(2v\)\s'
    CheckMatch 'toBuy marks vendor reagents' $row 'Test Flux x1\(v\)'

    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Plan', 'Widget:2')
    CheckMatch 'plan: partial recipe name resolves'    $out '(?m)^\s+Test Widget\s+Tester\s+2\s'
    CheckMatch 'plan: owned ore is used, flux from vendor' $out 'BUY AT VENDOR: Test Flux x2 \(60c\)'
    CheckMatch 'plan: cash is only what must be bought'   $out 'Cash to spend:\s+60c'
    CheckMatch 'plan: revenue after the cut'              $out 'Revenue \(AH min, -5%\):\s+19s00c'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Plan', 'Nope:1')
    CheckMatch 'plan: unknown recipe is one ERROR line' $out "ERROR: 'Nope': no such recipe"
}
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ''
if ($script:failed) { Write-Host "$($script:failed) FAILED, $($script:passed) passed" -ForegroundColor Red; exit 1 }
Write-Host "all $($script:passed) tests passed" -ForegroundColor Green
