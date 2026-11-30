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
$data = Join-Path $tmp 'data'; $wow = Join-Path $tmp 'wow'
foreach ($d in $data, $wow) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$settings = Join-Path $tmp 'settings.json'
# an "old" settings file: only the keys the first version had
@{ wowPath = $wow; dataDir = $data; historyDailyDays = 100 } | ConvertTo-Json | Set-Content $settings -Encoding ASCII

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
    Check 'settings: new key gameScanDays gets its default' $cfg.gameScanDays 30
    Check 'settings: own values win' $cfg.historyDailyDays 100

    $lk = Enter-WfLock 'wf-test-lock' 5
    $other = @(& powershell -NoProfile -Command ". '$scripts\lib\common.ps1'; try { `$l = Enter-WfLock 'wf-test-lock' 1; 'got' } catch { 'busy' }")
    Check 'lock: a second process waits and gives up while it is held' ($other -join '') 'busy'
    Exit-WfLock $lk
    $other = @(& powershell -NoProfile -Command ". '$scripts\lib\common.ps1'; try { `$l = Enter-WfLock 'wf-test-lock' 1; 'got' } catch { 'busy' }")
    Check 'lock: free again after release' ($other -join '') 'got'

    Write-Host 'common.ps1 (Lua SavedVariables parser)'
    $lp = Join-Path $tmp 'parse.lua'
    @'
OtherAddonDB = { ["x"] = 1 }
CraftAdvisorDB = {
["s"] = "quote \" backslash \\ newline\
tab\t dec \65 end",
["neg"] = -12.5,
["exp"] = 1e3,
["t"] = true, ["f"] = false, ["nil"] = nil,
[12345] = { ["name"] = "Item", }, -- comment with { braces }
["arr"] = { "a", "b", { 1, 2 }, }, -- [3]
["Key"] = "case",
}
'@ | Set-Content $lp -Encoding ASCII
    $p = Read-LuaSavedVar $lp 'CraftAdvisorDB'
    Check 'lua: escapes'            $p['s'] "quote `" backslash \ newline`ntab`t dec A end"
    Check 'lua: numbers'            "$($p['neg']) $($p['exp'])" '-12.5 1000'
    Check 'lua: booleans and nil'   "$($p['t']) $($p['f']) $($null -eq $p['nil'])" 'True False True'
    Check 'lua: numeric keys become strings' $p['12345']['name'] 'Item'
    Check 'lua: array parts get 1..n'        "$($p['arr']['2']) $($p['arr']['3']['2'])" 'b 2'
    Check 'lua: keys are case-insensitive like [ordered]@{}' $p['key'] 'case'
    Check 'lua: picks the named global'      (Read-LuaSavedVar $lp 'OtherAddonDB')['x'] 1
    Check 'lua: missing global is null'      ($null -eq (Read-LuaSavedVar $lp 'Nope')) $true

    # sales estimate as the cloud publishes it (made by the collector's diff.ps1 in wow-forever-data):
    # one recent snapshot pair with activity only for an unrelated item
    $salesDir = Join-Path $data 'history\sales'; New-Item -ItemType Directory -Force -Path $salesDir | Out-Null
    $tS = [DateTimeOffset]::UtcNow.AddHours(-1).ToUnixTimeSeconds()
    $csv = Join-Path $salesDir ([DateTimeOffset]::FromUnixTimeSeconds($tS).UtcDateTime.ToString('yyyy-MM-dd') + '.csv')
    Set-Content $csv @('time,item,from,sold,soldValue,certain,cancel,ended,new,newLots', "$tS,100,$($tS - 3600),4,200,4,5,0,7,1") -Encoding ASCII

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
    CheckMatch 'plan: revenue after the cut'              $out 'Revenue \(expected, -5%\):\s+19s00c'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Plan', 'Nope:1')
    CheckMatch 'plan: unknown recipe is one ERROR line' $out "ERROR: 'Nope': no such recipe"

    # ------------------------------------------------------------------ analyze.ps1 -Learn (Mastercraft catalog)
    Write-Host 'analyze.ps1 (skill-up route, -Learn)'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn')
    CheckMatch 'learn: no Mastercraft = one ERROR line' $out 'ERROR: Mastercraft recipe data not found'
    $mcDir = Join-Path $wow 'Interface\AddOns\Mastercraft'; New-Item -ItemType Directory -Force -Path $mcDir | Out-Null
    # Widget (known): orange to 15, then yellow/green to grey 25; it earns, so it is used while its chance is >= 30% (up to 22).
    # Gadget: learn at 12 from a Horde vendor for 5s, orange to 30; Spec needs a specialization and is never offered.
    @'
local ADDON, ns = ...
ns.RECIPE_INFO = {
    ["Testing"] = {
        ["Test Widget"] = { s = 1, t = "trainer", w = "Trainer", i = 500, o = 2001, r = "1001:2,1002:1" },
        ["Test Gadget"] = { s = 12, t = "vendor", w = "Vendor: Vic (H) - 5s", i = 501, d = "Sold by Vic (H) - Orgrimmar - limited stock\nCosts 5s", p = 3001, o = 2002, r = "1002:1" },
        ["Test Spec"] = { s = 11, t = "vendor", w = "Vendor: Zed - 1s - needs Fancy Testing", i = 502, d = "Sold by Zed - Nowhere\nCosts 1s", p = 3002, o = 2003, r = "1002:1" },
    },
}
'@ | Set-Content (Join-Path $mcDir 'RecipeData.lua') -Encoding ASCII
    @'
local ADDON, ns = ...
ns.SKILLUP = {
    [500] = { 1, 15, 20, 25 },
    [501] = { 12, 30, 35, 40 },
    [502] = { 11, 30, 35, 40 },
}
'@ | Set-Content (Join-Path $mcDir 'SkillUpData.lua') -Encoding ASCII
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn', '-Target', '30')
    # sales data says Widget sold 0 in 24 h: the AH takes 2 crafts, after that it is priced at the vendor (5c) and Gadget is cheaper
    CheckMatch 'learn: known recipe only while the AH absorbs it' $out '(?m)^\s+10-12\s+Test Widget\s+orange\s+2\s+-12s40c\s'
    CheckMatch 'learn: then the recipe to buy, with vendor and place' $out '(?m)^\s+12-30\s+Test Gadget\s+orange\s.*learn at 12: vendor 5s00c: Vic, Orgrimmar'
    CheckMatch 'learn: recipe that fills a gap is marked needed' $out '(?m)^\s+Test Gadget\s+12\s.*needed: nothing else covers its levels'
    Check 'learn: specialization recipe is never offered' (@($out | Where-Object { $_ -match 'Test Spec' }).Count) 0
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    CheckMatch 'skill-up: chance and colour changes from the catalog' $out '(?m)^\s+Test Widget\s+optimal\s+100%\s.*yellow@15 green@20 grey@25'
    CheckMatch 'skill-up: TIP names the recipe to get' $out 'TIP: get Test Gadget \(learn at 12; vendor 5s00c: Vic, Orgrimmar\)'

    # ------------------------------------------------------------------ expected price, WORTH LEARNING, -Inventory
    Write-Host 'analyze.ps1 (expected price, WORTH LEARNING, -Inventory)'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Inventory')
    # 4 ore in the bags, AH min 1s, nothing known about sales: 4 x 1s x 0.95
    CheckMatch 'inventory: value after the cut, reagent of an own recipe marked' $out '(?m)^\s+Test Ore\s+4\s+1s00c\s+-\s+3s80c\s+AH\b.*reagent'
    # Widget is listed at 10s but 4 units really sold at 5s on average: profit = 500 x 0.95 - 330
    Add-Content $csv "$($now - 1800),2001,$($now - 5400),4,2000,0,0,0,0,0" -Encoding ASCII
    # Gizmo: a trainer recipe learnable at 5 (the character has 10) that is already grey - useless for skill, but it earns
    (Get-Content (Join-Path $mcDir 'RecipeData.lua') -Raw).Replace('["Test Spec"]', '["Test Gizmo"] = { s = 5, t = "trainer", w = "Trainer", i = 503, o = 2001, r = "1002:1" },' + "`n" + '        ["Test Spec"]') |
        Set-Content (Join-Path $mcDir 'RecipeData.lua') -Encoding ASCII
    (Get-Content (Join-Path $mcDir 'SkillUpData.lua') -Raw).Replace('[502]', "[503] = { 5, 6, 7, 8 },`n    [502]") | Set-Content (Join-Path $mcDir 'SkillUpData.lua') -Encoding ASCII
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    $row = @($out | Where-Object { $_ -match '^\s+Test Widget\s+optimal\s+3s30c' })[0]
    CheckMatch 'profit uses what buyers really paid, the asking price stays in sell' $row '\s3s30c\s+10s00c\s+1s45c\s+44\s'
    CheckMatch 'the gap is flagged' $row 'ASK>SOLD\(5s00c\)'
    CheckMatch 'worth learning: a grey recipe that earns, compared with the known ones' $out '(?m)^\s+Test Gizmo\s+trainer \(fee not known\)\s+30c\s+4s45c\s.*BEATS every known recipe'
    Check 'legend is printed by default' (@($out | Where-Object { $_ -like 'Columns: *' }).Count) 1
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-NoLegend')
    Check '-NoLegend hides it' (@($out | Where-Object { $_ -like 'Columns: *' }).Count) 0
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn', '-Target', '30', '-Brief')
    CheckMatch 'learn -Brief keeps the route' $out '(?s)ROUTE:.*Test Gadget'
    Check 'learn -Brief drops the long list' (@($out | Where-Object { $_ -like '*RECIPES YOU CAN STILL LEARN*' }).Count) 0

    Write-Host 'common.ps1 (history CSV reader)'
    $cf = Join-Path $tmp 'rows.csv'
    "time,item,v`n100,1,a`n100,2,b`n200,1,c`n200,3,d`n300,1,e" | Set-Content $cf -Encoding ASCII
    $ts = @{}; $rr = [WfCsv]::Rows($cf, @{ '1' = $true }, 100, 200, $ts)
    Check 'csv: rows of the wanted items inside the time window' (($rr | ForEach-Object { $_ -join ',' }) -join ' ') '100,1,a 200,1,c'
    Check 'csv: every snapshot time in the window is reported' ((@($ts.Keys) | Sort-Object) -join ',') '100,200'
    Check 'csv: no item filter = all rows' ([WfCsv]::Rows($cf, $null, 200, 200, $null)).Count 2

    # ------------------------------------------------------------------ archive-scans.ps1
    Write-Host 'archive-scans.ps1 (in-game market scans -> files)'
    $svDir = Join-Path $wow 'WTF\Account\TEST\SavedVariables'; New-Item -ItemType Directory -Force -Path $svDir | Out-Null
    $sv = Join-Path $svDir 'CraftAdvisor.lua'
    function Scan($t, $min, $sellers) {
        $s = if ($sellers) { '["sellers"] = { ["Bob"] = { ["listings"] = 2, ["qty"] = 7, ["value"] = 700, ["items"] = 1, }, },' } else { '' }
        "{ [`"time`"] = $t, [`"listings`"] = 2, [`"itemCount`"] = 1, [`"items`"] = { [1001] = { [`"name`"] = `"Test Ore`", [`"n`"] = 2, [`"q`"] = 7, [`"s`"] = 1, [`"min`"] = $min, [`"p25`"] = $min, [`"med`"] = 120, [`"ladder`"] = `"${min}:3,120:4`", [`"sellers`"] = `"Bob:7:${min}:2`", }, }, $s }"
    }
    $tA = $now - 7200; $tB = $now - 3600
    "CraftAdvisorDB = {`n[`"market`"] = { [`"latest`"] = $(Scan $tB 110 $true), [`"older`"] = { $(Scan $tA 100 $false), }, },`n}" | Set-Content $sv -Encoding ASCII
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    Check 'both buffered scans are archived' @($out | Where-Object { $_ -like 'game scan archived*' }).Count 2
    $gs = Join-Path $data 'game-scans'
    $itemLines = @(Get-ChildItem $gs -Filter 'items-*.csv' | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ -match '^\d' })
    Check 'one history line per item per scan' $itemLines.Count 2
    Check 'history line: time,item,min,p25,med,qty,listings,sellers' $itemLines[0] "$tA,1001,100,100,120,7,2,1"
    Check 'full scan files (+ sellers file for the scan that has them)' @(Get-ChildItem (Join-Path $gs 'scans')).Count 3
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    CheckMatch 'unchanged file: nothing new' $out 'nothing new'
    (Get-Item $sv).LastWriteTime = Get-Date   # same scans, newer file: parsed again, nothing duplicated
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    Check 'a scan is archived only once' @(Get-ChildItem $gs -Filter 'items-*.csv' | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ -match '^\d' }).Count 2
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Market', '1001')
    CheckMatch 'analyze -Market shows the archived history' $out '(?s)game scan history.*1s00c.*1s10c'
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Seller', 'Bob')
    CheckMatch 'analyze -Seller shows the archived seller history' $out '(?s)history from archived game scans.*\s2\s+7\s+7s00c\s+1'

    # ------------------------------------------------------------------ live per-item refresh (market.live)
    Write-Host 'analyze.ps1 (Refresh my items overlay)'
    # API snapshot is at $now: 1001 live is newer (used), 1002 live is older (ignored), 2001 live says not listed
    $tNew = $now + 60; $tOld = $now - 100
    $live = "[`"live`"] = { [`"time`"] = $tNew, [`"items`"] = { " +
        "[1001] = { [`"t`"] = $tNew, [`"n`"] = 1, [`"q`"] = 4, [`"s`"] = 1, [`"min`"] = 95, [`"p25`"] = 95, [`"med`"] = 95, [`"ladder`"] = `"95:4`", }, " +
        "[1002] = { [`"t`"] = $tOld, [`"n`"] = 1, [`"q`"] = 1, [`"s`"] = 1, [`"min`"] = 1, [`"p25`"] = 1, [`"med`"] = 1, [`"ladder`"] = `"1:1`", }, " +
        "[2001] = { [`"t`"] = $tNew, [`"none`"] = true, }, }, },"
    "CraftAdvisorDB = {`n[`"market`"] = { [`"latest`"] = $(Scan $tB 110 $true), $live },`n}" | Set-Content $sv -Encoding ASCII
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Market', '1001,1002,2001')
    CheckMatch 'live: header names the refresh' $out 'LIVE PRICES: .* 2 item\(s\) newer than the snapshot use it \(1 not on the AH then\)'
    CheckMatch 'live: newer live entry replaces the snapshot' $out '(?s)\(1001\)\s+source: live refresh[^\n]*\s+listings 1  qty 4  sellers 1  min 95c'
    CheckMatch 'live: older live entry is ignored' $out '(?s)\(1002\)\s+listings 1  qty 10'
    CheckMatch 'live: not listed now removes the snapshot price' $out '(?s)\(2001\)\s+source: live refresh[^\n]*\s+not on the AH'

    # ------------------------------------------------------------------ analyze modules: structure and single functions
    Write-Host 'analyze modules (no hidden shared variables)'
    # The rule of query\analyze\*.ps1: a file holds only functions (and constants), and a function reads only its parameters,
    # its own variables and those constants. Everything else must come through the context parameter.
    $auto = '_', 'null', 'true', 'false', 'Matches', 'args', 'PSItem', 'input', 'this', 'PSScriptRoot', 'AhKeep'
    $modFiles = @(Get-ChildItem (Join-Path $scripts 'query\analyze') -Filter *.ps1)
    $asts = @{}; $consts = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $stray = @(); $leaks = @()
    foreach ($mf in $modFiles) { $tk = $null; $er = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($mf.FullName, [ref]$tk, [ref]$er); $asts[$mf.Name] = $ast
        foreach ($st in $ast.EndBlock.Statements) {
            if ($st -is [System.Management.Automation.Language.FunctionDefinitionAst]) { continue }
            if ($st -is [System.Management.Automation.Language.AssignmentStatementAst] -and $st.Left -is [System.Management.Automation.Language.VariableExpressionAst]) { [void]$consts.Add($st.Left.VariablePath.UserPath); continue }
            $stray += "$($mf.Name):$($st.Extent.StartLineNumber)" } }
    function Targets($e) {   # the variables an assignment target defines
        if ($e -is [System.Management.Automation.Language.VariableExpressionAst]) { $e.VariablePath.UserPath }
        elseif ($e -is [System.Management.Automation.Language.AttributedExpressionAst]) { Targets $e.Child }
        elseif ($e -is [System.Management.Automation.Language.ArrayLiteralAst]) { foreach ($el in $e.Elements) { Targets $el } } }
    foreach ($name in $asts.Keys) { foreach ($fn in $asts[$name].EndBlock.Statements) {
        if ($fn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { continue }
        $def = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($n in $auto) { [void]$def.Add($n) }; foreach ($n in $consts) { [void]$def.Add($n) }
        foreach ($pa in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.ParameterAst] }, $true)) { [void]$def.Add($pa.Name.VariablePath.UserPath) }
        foreach ($as in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) { foreach ($n in @(Targets $as.Left)) { [void]$def.Add($n) } }
        foreach ($fe in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.ForEachStatementAst] }, $true)) { [void]$def.Add($fe.Variable.VariablePath.UserPath) }
        foreach ($v in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)) { $n = $v.VariablePath.UserPath
            if ($n -like 'env:*' -or $def.Contains($n)) { continue }
            $leaks += "$name $($fn.Name): `$$n" } } }
    Check 'module files hold only functions and constants' ($stray -join ' ') ''
    Check 'functions read only their parameters, own variables and constants' (($leaks | Select-Object -Unique) -join '; ') ''

    Write-Host 'analyze modules (single functions on a hand-made context)'
    foreach ($m in 'data', 'costs', 'history', 'skillup') { . (Join-Path $scripts "query\analyze\$m.ps1") }
    # Ore: 1 unit at 1s, 2 units at 2s, p25 1s50c. Flux: 50c on the AH, 30c at a vendor.
    $c = @{ db = @{ chars = @{} }; idx = @{}; liveTs = @{}; mSrc = 'API'
        items = @{ '1' = @{ name = 'Ore' }; '2' = @{ name = 'Flux'; vendorBuy = 30 } }
        mItems = @{ '1' = @{ n = 2; q = 3; min = 100; p25 = 150; med = 200; ladder = '100:1,200:2' }; '2' = @{ n = 1; q = 9; min = 50; p25 = 50; med = 50; ladder = '50:9' } } }
    Add-Costs $c
    Check 'FillUnit: average price walking up the ladder' (FillUnit $c '1' 2).unit 150
    $fu = FillUnit $c '1' 5   # 100 + 2x200 + 2 more at max(last tier, p25) = 900
    Check 'FillUnit: beyond the known tiers the rest is priced at the last tier, marked short' "$($fu.unit) $($fu.short)" '180 True'
    Check 'BuyCost: the vendor wins when cheaper, and the source is noted' "$(BuyCost $c 2) $($c.costSrc['2'])" '30 vendor'
    Check 'BuyCost: no price anywhere is null' ($null -eq (BuyCost $c 3)) $true
    Check 'Name: game data first, then #id' "$(Name $c 1) $(Name $c 99)" 'Ore #99'
    $si = @{ price = 100.0 }
    $c.salesBy = @{ '24h' = @{ '1' = [double[]](1, 10) }; '7d' = @{ '1' = [double[]](9, 90) } }
    Check 'RealSell: one sold unit does not lower the price' (RealSell $c 1 $si) 100
    $c.salesBy['24h']['1'] = [double[]](4, 200)
    Check 'RealSell: the avg really sold when below the asking price' (RealSell $c 1 $si) 50
    $c.salesBy['24h']['1'] = [double[]](4, 800)
    Check 'RealSell: never above the asking price' (RealSell $c 1 $si) 100
    Check 'RealSell: 7 d is used only without 24 h sales' (RealSell $c 2 $si) 100
    # A costs 10 per craft and always gives a point; B costs 4 with a 50% chance (8 per point), then 20% (below the minimum)
    $rt = SeqRoute @(@{ name = 'A'; ch = [double[]](1, 1); net = 10.0; netV = 10.0; cap = 1e9 }, @{ name = 'B'; ch = [double[]](0.5, 0.2); net = 4.0; netV = 4.0; cap = 1e9 }) 2
    Check 'SeqRoute: cheapest per expected point, low chances skipped' "$(($rt.pick | ForEach-Object { $_.name }) -join ',') $($rt.total)" 'B,A 18'
    Check 'ColTxt: only the colour changes still ahead' (ColTxt @(1, 15, 20, 25) 16) 'green@20 grey@25'
    Check 'CopperOf: vendor price text' (CopperOf "Sold by X`nCosts 1g 20s") 12000

    # ------------------------------------------------------------------ other addons: Mastercraft 2.3.0 layout, data checks, versions
    Write-Host 'other addons (Mastercraft layouts, compatibility check)'
    $mcRec = Join-Path $mcDir 'RecipeData.lua'; $mcSu = Join-Path $mcDir 'SkillUpData.lua'
    $oldRec = Get-Content $mcRec -Raw; $oldSu = Get-Content $mcSu -Raw
    # 2.3.0 layout: P["Name"]={k=v,...}, S[id]={...}; a trainer recipe without s gets its first colour threshold
    @'
local ADDON, ns = ...
local R = ns.RECIPE_INFO
R["Testing"] = R["Testing"] or {}
do local P = R["Testing"]
P["Test Widget"]={i=500,t="trainer",o=2001,r="1001:2,1002:1"}
P["Test Gadget"]={i=501,s=12,t="item",w="Recipe",p=3001,o=2002,r="1002:1",f=270,fr=4}
end
'@ | Set-Content $mcRec -Encoding ASCII
    "local S = ns.SKILLUP`nS[500]={0,15,20,25}`nS[501]={12,30,35,40}" | Set-Content $mcSu -Encoding ASCII
    $mc = Read-MastercraftData $wow
    Check 'mastercraft 2.3.0: recipes read' ((@($mc.recipes['Testing'].Keys) | Sort-Object) -join ',') 'Test Gadget,Test Widget'
    Check 'mastercraft 2.3.0: fields and faction' "$($mc.recipes['Testing']['Test Gadget']['p']) $($mc.recipes['Testing']['Test Gadget']['r']) $($mc.recipes['Testing']['Test Gadget']['f'])" '3001 1002:1 270'
    Check 'mastercraft 2.3.0: trainer skill from its colours' $mc.recipes['Testing']['Test Widget']['s'] 15
    Check 'mastercraft 2.3.0: skill colours' ($mc.skillup[[long]501] -join ',') '12,30,35,40'
    Check 'compat: a catalog that reads right has no problems' @(Test-MastercraftData $mc).Count 0
    # a layout the reader does not know: lines that look like recipes but none read
    "X(`"Testing`", `"Test Widget`", {i=500,r=`"1001:2`"})" | Set-Content $mcRec -Encoding ASCII
    CheckMatch 'compat: unknown layout is reported' (Test-MastercraftData (Read-MastercraftData $wow)) 'no recipes read from RecipeData.lua \(1 lines look like recipes\)'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    CheckMatch 'compat: analyze prints a COMPAT line for unreadable data' $out 'COMPAT: Mastercraft \? \(scripts checked against [\d.]+\): no recipes read'
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'compat: status makes it an ACTION' $out 'Mastercraft:\s+ACTION: .*its data no longer reads right'
    # a new version whose data still reads fine: a NOTE, not an error
    $oldRec | Set-Content $mcRec -Encoding ASCII; $oldSu | Set-Content $mcSu -Encoding ASCII
    "## Interface: 16001`n## Version: 99.0.0" | Set-Content (Join-Path $mcDir 'Mastercraft.toc') -Encoding ASCII
    Check 'compat: version from the .toc' (Get-AddonVersion $wow 'Mastercraft') '99.0.0'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    CheckMatch 'compat: analyze notes a new version' $out 'NOTE: Mastercraft 99\.0\.0 is newer than the scripts were checked against \([\d.]+\); its data reads fine'
    Check 'compat: no COMPAT line when it reads fine' (@($out | Where-Object { $_ -match '^COMPAT:' }).Count) 0
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'compat: status OK with the new version noted' $out 'Mastercraft:\s+OK\s+99\.0\.0, scripts checked against [\d.]+; \d+ recipes.* - new version'

    # ------------------------------------------------------------------ ah.ps1 lots
    Write-Host 'ah.ps1 lots (price tiers)'
    $out = Run 'query\ah.ps1' @('lots', '1001', '-Settings', $settings)
    CheckMatch 'lots: price tiers of the snapshot' $out '(?s)price tiers from the snapshot.*1s00c\s+1.*2s00c\s+2'

    # ------------------------------------------------------------------ status.ps1
    Write-Host 'status.ps1 (read-only health check)'
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'status: settings and a fresh snapshot are OK' $out '(?s)settings:\s+OK.*AH snapshot:\s+OK'
    CheckMatch 'status: an addon that is not installed is an ACTION' $out 'CraftAdvisor:\s+ACTION: CraftAdvisor is not installed'
    CheckMatch 'status: reads the game data file' $out 'market scan:\s+\d+ (min|h) ago'
}
finally { Write-Host "TMP=$tmp"; if (-not $env:WF_KEEP) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue } }

Write-Host ''
if ($script:failed) { Write-Host "$($script:failed) FAILED, $($script:passed) passed" -ForegroundColor Red; exit 1 }
Write-Host "all $($script:passed) tests passed" -ForegroundColor Green
