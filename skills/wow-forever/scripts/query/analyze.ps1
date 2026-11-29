# CraftAdvisor analyzer: craft profit table using the CraftAdvisor SavedVariables.
# Usage: & analyze.ps1 -File <CraftAdvisor.lua> [-Char Name] [-Market <itemID,...>]
#   -Market: print market depth / ladder / history for given item IDs instead of recipes.
#   -File is optional: by default the newest WTF\Account\*\SavedVariables\CraftAdvisor.lua under settings.wowPath.
#   -Sellers [-Top N]: biggest sellers in the last in-game scan (needs seller tracking on in the addon).
#   -Seller <name>: what one seller lists (items, qty, prices) and their history.
#   -Plan "Recipe A:3,Recipe B x6": one shopping list for several crafts (bags used first, vendor/AH/craft split, cash, profit).
#      Names: exact or a unique part of the name. Without a count = 1 craft.
#   -Refresh: run fetch-ah.ps1 first (instant when the API snapshot is < 1 h old).
#   -All: also list losing recipes in full (by default they are collapsed into one line).
#   -MySales [-Days N]: own AH activity per item: posted, sold (avg price), expired, cancelled, bought, deposits.
#   -Journal [-Days N] [-Top N]: the same events one by one, newest first (incl. gold/items taken from mail).
#   -Learn [-Char Name] [-Prof text] [-Target N]: levelling route to skill N (default the profession's max) with known recipes
#      plus recipes still to learn (trainer, vendor, patterns on the AH), from the Mastercraft recipe catalog.
param([string]$File, [string]$Char, [string[]]$Market, [switch]$Sellers, [string]$Seller, [int]$Top = 25, [int]$Batch = 1,
      [string[]]$Plan, [switch]$Refresh, [switch]$All, [switch]$MySales, [switch]$Journal, [int]$Days = 30,
      [switch]$Learn, [string]$Prof, [int]$Target,
      [string]$AhSettings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'   # a failed read must stop the report, not print numbers from partial data
. (Join-Path $PSScriptRoot '..\lib\common.ps1')   # Get-WfSettings, Fmt, Pct, LocalT, Out-Rows, $AhKeep

if ($Refresh) {
    $fa = Join-Path $PSScriptRoot '..\collector\fetch-ah.ps1'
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
    if ($null -eq $script:idx) { $script:idx = @{}
        $ip = if ($ahData) { Join-Path $ahData 'items.json' } else { $null }
        if ($ip -and (Test-Path $ip)) { try { (Get-Content $ip -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $script:idx[$_.Name] = $_.Value } } catch { } } }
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
try { & (Join-Path $PSScriptRoot '..\setup\check-addon.ps1') -Settings $AhSettings -Quiet } catch { }   # one line, only when the addon needs action
"All times are $tzTxt."
switch ($mSrc) {
    'API'  { "MARKET PRICES: Battle.net API snapshot $(LocalT $apiT), $(Age $apiT) ($apiInfo)  [src=API]" }
    'game' { "MARKET PRICES: in-game market scan $(LocalT $mk['time']), $(Age $mk['time']) ($([int]$mk['listings']) listings)  [src=game]" }
    'live' { "MARKET PRICES: no snapshot, only the in-game 'Refresh my items' for the items below  [src=live]" }
    default { "MARKET PRICES: none - only Auctionator minimums, no depth  [src=Auct]" }
}
if ($mk -and $mSrc -eq 'API') { "  (in-game market scan $(LocalT $mk['time']) is older, so not used for prices)" }
if ($liveTs.Count) { "LIVE PRICES: in-game 'Refresh my items' $(LocalT $liveT), $(Age $liveT): $($liveTs.Count) item(s) newer than the snapshot use it ($liveNone not on the AH then)  [src=live]" }
"FALLBACK for items missing from that snapshot: Auctionator prices from $(LocalT $db['pricesUpdated']), $(Age $db['pricesUpdated'])  [src=Auct, may be stale]"
"Vendor-buy prices for reagents: Auctionator merchant cache  [src=vendor]"
if (-not $db['chars']) { $db['chars'] = [ordered]@{} }   # market scan only, no character scanned yet
$invT = (@($db['chars'].Values | ForEach-Object { $_['bagsScanned'] } | Where-Object { $_ }) | Measure-Object -Maximum).Maximum
"Recipes/inventory: " + $(if ($invT) { "CraftAdvisor scan $(LocalT $invT), $(Age $invT)" } else { 'none yet - in game: Scan professions + Reload' })
""

if ($Sellers -or $Seller) {
    $ss = if ($mk) { $mk['sellers'] } else { $null }
    if (-not $ss) { "No seller data: in game open CraftAdvisor (minimap icon or /ca), tick 'Save seller names in market scans', then Scan market + Reload."; return }
    $scanT = [DateTimeOffset]::FromUnixTimeSeconds([long]$mk['time']).LocalDateTime
    if ($Seller) {
        "== $Seller in scan $scanT"
        $g = $ss[$Seller]
        if (-not $g) { "  not found in the last scan (names are case-sensitive)" }
        else { "  listings $([int]$g['listings'])  qty $([int]$g['qty'])  listed value $(Fmt $g['value'])  items $([int]$g['items'])" }
        $rows = foreach ($id in $gameItems.Keys) { $sv = $gameItems[$id]['sellers']; if (-not $sv) { continue }
            foreach ($e in ($sv -split ',')) { $f = $e -split ':'
                if ($f[0] -eq $Seller) { [pscustomobject]@{ item = Name $id; id = $id; qty = [int]$f[1]; min = Fmt ([double]$f[2]); listings = [int]$f[3]
                    marketMin = Fmt $gameItems[$id]['min']; marketQty = [int]$gameItems[$id]['q']; share = '{0:P0}' -f ([double]$f[1] / [double]$gameItems[$id]['q']) } } } }
        $rows | Sort-Object qty -Descending | Out-Rows
        $sh = @(Get-ScanHistory 'sellers' $Seller)
        if ($sh) { "  history from archived game scans (time listings qty value items):"; foreach ($f in $sh) {
            "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, $f[2], $f[3], (Fmt ([double]$f[4])), $f[5] } }
        "  (only items where this seller is among the top $(10) sellers by quantity are listed)"
        return
    }
    "Top sellers by listed value, scan $scanT ($($ss.Count) sellers)"
    $ss.Keys | ForEach-Object { $g = $ss[$_]; [pscustomobject]@{ seller = SellerTag $_; value = [double]$g['value']; listings = [int]$g['listings']; qty = [int]$g['qty']; items = [int]$g['items'] } } |
        Sort-Object value -Descending | Select-Object -First $Top seller, @{ n = 'listed value'; e = { Fmt $_.value } }, listings, qty, items | Out-Rows
    return
}

if ($MySales -or $Journal) {
    # own AH activity logged by CraftAdvisor:
    #   mySales = auction mails seen in the mailbox (sold / bought / expired / cancelled) - the source for sales
    #   ahLog   = live actions (posted / cancelled / bought / buyout / mailMoney / mailItem)
    $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Days * 86400
    $ev = New-Object System.Collections.Generic.List[object]
    foreach ($src in 'mySales', 'ahLog') { if (-not $db[$src]) { continue }
        foreach ($e in $db[$src].Values) { if ([double]$e['t'] -lt $cut) { continue }
            $item = if ($e['item']) { $e['item'] } elseif ($e['id']) { Name ([int]$e['id']) } else { '?' }
            $ev.Add([pscustomobject]@{ src = $src; t = [double]$e['t']; kind = [string]$e['kind']; item = $item; qty = $(if ($e['qty']) { [double]$e['qty'] } else { 1.0 })
                price = $(if ($null -ne $e['price']) { [double]$e['price'] } else { $null }); net = $e['net']; deposit = $e['deposit']; ok = $e['ok']
                char = (([string]$e['char']) -split '-')[0]; sender = $e['from']; subject = $e['subject'] }) } }
    if ($ev.Count -eq 0) { "Nothing logged in the last $Days days. CraftAdvisor 1.2+ logs AH actions live and reads auction mails when you open a mailbox; /reload or logout writes them to disk."; return }
    if ($Journal) {
        "== AH journal, last $Days days, newest first (top $Top). mail:* = auction mails (time ~ arrival), others = your actions (time exact)"
        $ev | Sort-Object t -Descending | Select-Object -First $Top | ForEach-Object { $x = $_
            $notes = @()
            if ($null -ne $x.net) { $notes += "net $(Fmt ([double]$x.net))" }
            if ($x.deposit) { $notes += "deposit $(Fmt ([double]$x.deposit))" }
            if ($x.sender -and $x.kind -like 'mail*') { $notes += "from $($x.sender)" }
            if ($x.src -eq 'ahLog' -and ($x.kind -eq 'posted' -or $x.kind -eq 'cancelled') -and -not $x.ok) { $notes += 'unconfirmed' }
            [pscustomobject][ordered]@{ time = LocalT $_.t; char = $_.char; what = $(if ($_.src -eq 'mySales') { "mail:$($_.kind)" } else { $_.kind })
                item = $(if ($_.kind -eq 'mailMoney') { "$($_.subject)" } else { $_.item }); qty = $(if ($_.kind -eq 'mailMoney') { '' } else { $_.qty })
                total = Fmt $_.price; unit = $(if ($_.price -and $_.qty -gt 0 -and $_.kind -ne 'mailMoney') { Fmt ($_.price / $_.qty) } else { '' })
                note = ($notes -join ', ') } } | Out-Rows
        return
    }
    "== My AH activity, last $Days days ($($ev.Count) events)"
    $sum = { param($g, $src, $kind, $field) ($g | Where-Object { $_.src -eq $src -and $_.kind -eq $kind } | ForEach-Object { $_.$field } | Measure-Object -Sum).Sum }
    $ev | Where-Object { $_.kind -notin 'mailMoney', 'mailItem' } | Group-Object item | ForEach-Object { $g = $_.Group
        $sq = & $sum $g 'mySales' 'sold' 'qty'; $sg = & $sum $g 'mySales' 'sold' 'price'; $sn = (& $sum $g 'mySales' 'sold' 'net')
        $bq = (& $sum $g 'ahLog' 'bought' 'qty') + (& $sum $g 'ahLog' 'buyout' 'qty'); $bs = (& $sum $g 'ahLog' 'bought' 'price') + (& $sum $g 'ahLog' 'buyout' 'price')
        if (-not $bq) { $bq = & $sum $g 'mySales' 'bought' 'qty'; $bs = & $sum $g 'mySales' 'bought' 'price' }   # older data: mail invoices only
        $lastSold = ($g | Where-Object { $_.src -eq 'mySales' -and $_.kind -eq 'sold' } | Measure-Object t -Maximum).Maximum
        [pscustomobject][ordered]@{ item = $_.Name; posted = [int](& $sum $g 'ahLog' 'posted' 'qty'); sold = [int]$sq
            'avg/unit' = $(if ($sq) { Fmt ($sg / $sq) } else { '' }); net = $(if ($sq) { Fmt $sn } else { '' })
            expired = [int](& $sum $g 'mySales' 'expired' 'qty'); cancelled = [int][Math]::Max((& $sum $g 'ahLog' 'cancelled' 'qty'), (& $sum $g 'mySales' 'cancelled' 'qty'))
            bought = [int]$bq; spent = $(if ($bq) { Fmt $bs } else { '' }); deposits = $(if (($d = & $sum $g 'ahLog' 'posted' 'deposit')) { Fmt $d } else { '' })
            'last sold' = $(if ($lastSold) { LocalT $lastSold } else { '' }) } } |
        Sort-Object @{ e = { $_.sold + $_.posted + $_.bought }; Descending = $true } | Out-Rows
    $mm = @($ev | Where-Object { $_.kind -eq 'mailMoney' }); $mi = @($ev | Where-Object { $_.kind -eq 'mailItem' })
    if ($mm -or $mi) { "  Taken from mail: $(Fmt (($mm | Measure-Object price -Sum).Sum)) gold in $($mm.Count) mail(s), $($mi.Count) item stack(s)  (-Journal for details)" }
    "  (sold/expired from auction mails; posted/cancelled/bought from live actions; avg/unit = price before the 5% cut; net = gold received)"
    return
}

if ($Market) {
    foreach ($id in (($Market -join ',') -split ',')) { $id = $id.Trim(); $m = $mItems[$id]
        "== $(Name $id) ($id)"
        if ($liveTs.ContainsKey($id)) { "  source: live refresh $(LocalT $liveTs[$id]), $(Age $liveTs[$id])$(if ($m -and $m['partial']) { ' (cheapest pages only)' })" }
        if ($m) { "  listings $([int]$m['n'])  qty $([int]$m['q'])  sellers $(if ($m['s']) { [int]$m['s'] } else { '?' })  min $(Fmt $m['min'])  p25 $(Fmt $m['p25'])  median $(Fmt $m['med'])"
                  "  ladder: " + (($m['ladder'] -split ',' | ForEach-Object { $p,$q = $_ -split ':'; "$(Fmt ([double]$p))x$q" }) -join '  ') }
        else { "  not on the AH in the last own scan" }
        $gi = $gameItems[$id]
        if ($gi -and $gi['sellers']) {
            "  sellers in in-game scan (name qty min listings):"
            foreach ($e in ($gi['sellers'] -split ',')) { $f = $e -split ':'; "    {0,-24} {1,6}  {2,8}  {3}" -f (SellerTag $f[0]), $f[1], (Fmt ([double]$f[2])), $f[3] }
        }
        $gh = @(Get-ScanHistory 'items' $id)
        if ($gh) { "  game scan history (time min p25 med qty listings sellers):"; foreach ($f in $gh) {
            "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}  {5}  {6}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, (Fmt $f[2]), (Fmt $f[3]), (Fmt $f[4]), $f[5], $f[6], $f[7] } }
        if ($ahData) {
            $daily = Get-ChildItem (Join-Path $ahData 'history\daily') -Filter *.csv -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line }
            if ($daily) { "  API daily history (date min medAvg qtyAvg listingsAvg):"; $daily | ForEach-Object { $f = $_ -split ','; "    {0}  {1}  {2}  {3}  {4}" -f $f[0], (Fmt ([double]$f[2])), (Fmt ([double]$f[3])), $f[4], $f[5] } }
            $hourly = Get-ChildItem (Join-Path $ahData 'history\hourly') -Filter *.csv -ErrorAction SilentlyContinue | Select-String -Pattern "^\d+,$id," | ForEach-Object { $_.Line }
            if ($hourly) { "  API hourly history (time min p25 med qty listings):"; $hourly | ForEach-Object { $f = $_ -split ','
                "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}  {5}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, (Fmt ([double]$f[2])), (Fmt ([double]$f[3])), (Fmt ([double]$f[4])), $f[5], $f[6] } }
        }
    }
    return
}

# owned across all chars
$owned = @{}
foreach ($c in $db['chars'].Values) { foreach ($b in 'bags','bank') { if ($c[$b]) { foreach ($k in $c[$b].Keys) { $owned[$k] = [int]$owned[$k] + [int]$c[$b][$k] } } } }

$script:costSrc = @{}   # per reagent: which source priced it (for the recipe's src column)
$script:thin = @{}      # reagents whose cheapest ladder tiers can't cover the needed qty
$script:ladders = @{}
function Ladder($id) {   # cheapest price tiers of the snapshot: List of [price, qty]
    if ($script:ladders.ContainsKey($id)) { return ,$script:ladders[$id] }
    $l = New-Object 'System.Collections.Generic.List[double[]]'; $m = $mItems[$id]
    if ($m -and $m['ladder']) { foreach ($e in ([string]$m['ladder'] -split ',')) { $pq = $e -split ':'; if ($pq.Count -eq 2) { $l.Add([double[]]@([double]$pq[0], [double]$pq[1])) } } }
    $script:ladders[$id] = $l; return ,$l }
function FillUnit($id, $need) {   # average unit price to buy $need units walking up the ladder
    $m = $mItems[$id]; if (-not $m) { return $null }
    $lad = Ladder $id; if ($need -lt 1) { $need = 1 }
    if ($lad.Count -eq 0) { return @{ unit = [double]$m['min']; short = $false } }
    $left = $need; $sum = 0.0; $last = [double]$m['min']
    foreach ($t in $lad) { $take = [Math]::Min($left, $t[1]); $sum += $take * $t[0]; $left -= $take; $last = $t[0]; if ($left -le 0) { break } }
    $short = $left -gt 0
    if ($short) { $last = [Math]::Max($last, [double]$m['p25']); $sum += $left * $last }   # beyond the known tiers: at least p25
    @{ unit = $sum / $need; short = $short; top = $last } }
function BuyCost($id, $need = 1) { $id = [string]$id; $best = $null; $src = $null
    $m = $mItems[$id]; $it = $items[$id]
    if ($m) { $f = FillUnit $id $need; $best = $f.unit; $src = MSrc $id; $script:thin[$id] = $f.short }
    elseif ($it -and $null -ne $it['ah']) { $best = [double]$it['ah']; $src = 'Auct' }
    if ($it -and $it['vendorBuy'] -and ($null -eq $best -or [double]$it['vendorBuy'] -lt $best)) { $best = [double]$it['vendorBuy']; $src = 'vendor' }
    $script:costSrc[$id] = $src
    $best }

# make-vs-buy: every recipe output of any scanned character can be crafted instead of bought
$makers = @{}
foreach ($ck in $db['chars'].Keys) { foreach ($p in $db['chars'][$ck]['professions'].Values) { foreach ($r in $p['recipes'].Values) {
    if ($r['output']) { $oid = [string][int]$r['output']; if (-not $makers[$oid]) { $makers[$oid] = @() }; $makers[$oid] += @{ char = $ck; rec = $r } } } } }
function MakeCost($id, $need, $depth) {   # cheapest unit cost to craft $id (reagents themselves bought or made), or $null
    $id = [string]$id; if ($depth -le 0 -or -not $makers[$id]) { return $null }
    $best = $null
    foreach ($mr in $makers[$id]) { $rec = $mr.rec; $mm = ([double]$rec['minMade'] + [double]$rec['maxMade']) / 2; if ($mm -le 0) { $mm = 1 }
        $sum = 0.0; $ok = $true
        foreach ($rg in $rec['reagents'].Values) { $rid = [string][int]$rg['id']; $rq = [int]$rg['qty']
            $u = UnitCost $rid ([Math]::Ceiling($rq * $need / $mm)) ($depth - 1)
            if ($null -eq $u) { $ok = $false; break }; $sum += $u.cost * $rq }
        if ($ok -and ($null -eq $best -or $sum / $mm -lt $best.cost)) { $best = @{ cost = $sum / $mm; char = $mr.char; recipe = $rec['name']; rec = $rec; mm = $mm } } }
    $best }
function UnitCost($id, $need, $depth) {   # cheaper of buying and crafting
    $b = BuyCost $id $need; $mc = MakeCost $id $need $depth
    if ($mc -and ($null -eq $b -or $mc.cost -lt $b)) { return @{ cost = $mc.cost; make = $true; buy = $b; char = $mc.char; recipe = $mc.recipe; rec = $mc.rec; mm = $mc.mm } }
    if ($null -eq $b) { return $null }
    @{ cost = $b; make = $false; buy = $b } }
function SellInfo($id) { $id = [string]$id; $m = $mItems[$id]
    if ($m) { return @{ price = [double]$m['min']; med = [double]$m['med']; q = [int]$m['q']; n = [int]$m['n']; s = [int]$m['s']; src = (MSrc $id) } }
    $it = $items[$id]; if ($it -and $null -ne $it['ah']) { return @{ price = [double]$it['ah']; med = $null; q = $null; n = $null; s = $null; src = 'Auct' } }
    $null }

function VendorSold($id) { $it = $items[[string]$id]; [bool]($it -and $it['vendorBuy']) }   # Auctionator saw it at a merchant
function VendSell($id) { $it = $items[[string]$id]; if ($it -and $it['vendorSell']) { return [double]$it['vendorSell'] }
    if ($id) { $x = Idx $id; if ($x -and $x.sell) { return [double]$x.sell } }; $null }

# Mastercraft recipe catalog: skill colours of known recipes and recipes still to learn (-Learn, TIP lines)
$mc = $null; $mcWant = @{}
$faction = if ($wfCfg -and $wfCfg.faction) { ([string]$wfCfg.faction).Substring(0, 1).ToUpper() } else { $null }   # H / A: skips the other faction's vendors
if (-not $Plan -and $wfCfg -and $wfCfg.wowPath) {
    try { $mc = Read-MastercraftData $wfCfg.wowPath } catch { "WARNING: Mastercraft data unreadable: $($_.Exception.Message)" } }
if ($mc) { foreach ($ck in $db['chars'].Keys) { foreach ($pk in $db['chars'][$ck]['professions'].Keys) {
    $p = $db['chars'][$ck]['professions'][$pk]; $cat = $mc.recipes[$pk]; if (-not $cat) { continue }
    foreach ($e in $cat.Values) { if ($e['s'] -gt [int]$p['maxRank']) { continue }
        foreach ($x in @($e['o'], $e['p']) + @($e['q'])) { if ($x) { $mcWant[[string]$x] = $true } }
        if ($e['r']) { foreach ($x in ($e['r'] -split ',')) { $mcWant[($x -split ':')[0]] = $true } } } } } }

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
function CraftCost($r, $n) {   # total cost of $n crafts, reagents bought up the ladder for that volume (or crafted)
    $sum = 0.0; $short = $false
    foreach ($rg in $r['reagents'].Values) { $id = [string][int]$rg['id']; $q = [int]$rg['qty']
        $u = UnitCost $id ($q * $n) 2; if ($null -eq $u) { return $null }
        $sum += $u.cost * $q * $n
        if (-not $u.make -and $script:costSrc[$id] -ne 'vendor' -and $script:thin[$id]) { $short = $true } }
    @{ total = $sum; short = $short } }
function CraftsUntil($r, $cap = 40) {   # crafts until one more craft costs > 110% of the first ('?' = the known price tiers ran out first, 'cap+' = never)
    $c1 = CraftCost $r 1; if (-not $c1 -or $c1.total -le 0 -or $c1.short) { return '' }
    $prevT = $c1.total
    for ($n = 2; $n -le $cap; $n++) { $c = CraftCost $r $n; if (-not $c) { return "$($n - 1)" }
        if ($c.short) { return "$($n - 1)?" }
        if ($c.total - $prevT -gt 1.1 * $c1.total) { return "$($n - 1)" }
        $prevT = $c.total }
    "$cap+" }
function Made($r) { $mm = ([double]$r['minMade'] + [double]$r['maxMade']) / 2; if ($mm -le 0) { 1.0 } else { $mm } }

# ---------- skill-up route (Mastercraft colours + known recipes + recipes to learn) ----------
$minChance = 0.3   # the route skips crafts with a lower skill-up chance (too many crafts per point)
function McColours($pk, $rec) {   # int[4] colour thresholds of a scanned recipe, or $null
    if (-not $mc) { return $null }
    if ($rec['id'] -and $mc.skillup[[long]$rec['id']]) { return $mc.skillup[[long]$rec['id']] }
    $e = if ($mc.recipes[$pk]) { $mc.recipes[$pk][[string]$rec['name']] } else { $null }
    if ($e -and $e['i'] -and $mc.skillup[[long]$e['i']]) { return $mc.skillup[[long]$e['i']] }
    $null }
function ColTxt($c, [int]$rank) {   # future colour changes: "yellow@145 green@155 grey@165"
    if (-not $c) { return '' }
    $t = @(); foreach ($k in @(@('yellow', $c[1]), @('green', $c[2]), @('grey', $c[3]))) { if ($k[1] -gt $rank) { $t += "$($k[0])@$($k[1])" } }
    $t -join ' ' }
function SkillSell($oid) {   # conservative unit price for selling the result: min(AH min, avg really sold), else vendor
    $si = SellInfo $oid; $p = if ($si) { $si.price } else { $null }
    foreach ($w in '24h', '7d') { $a = $salesBy[$w][[string]$oid]; if ($a -and $a[0] -gt 0) { $avg = $a[1] / $a[0]; if ($null -eq $p -or $avg -lt $p) { $p = $avg }; break } }
    if ($null -ne $p) { return @{ unit = $p * $AhKeep; src = 'AH' } }
    $v = VendSell $oid; if ($v) { return @{ unit = $v; src = 'vendor' } }
    @{ unit = 0.0; src = 'none' } }
function CopperOf([string]$txt) {   # "Costs 1g 20s" -> 12000
    if ($txt -notmatch 'Costs ((?:\d+[gsc]\s*)+)') { return $null }; $v = 0.0
    foreach ($m in [regex]::Matches($Matches[1], '(\d+)([gsc])')) { $v += [double]$m.Groups[1].Value * @{ g = 10000; s = 100; c = 1 }[$m.Groups[2].Value] }; $v }
function SkillOption($r, $c, $extra) {   # one way to gain points: costs and selling of one craft
    $cc = if ($r['reagents'] -and $r['reagents'].Count) { CraftCost $r 1 } else { $null }
    $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }; $made = Made $r
    $sell = if ($oid) { SkillSell $oid } else { @{ unit = 0.0; src = 'none' } }
    $vs = if ($oid) { VendSell $oid } else { $null }
    $cap = 1e9   # crafts whose results the AH absorbs (about one day of estimated sales); the rest go to a vendor
    if ($oid -and $sell.src -eq 'AH' -and $salesCov['24h']) { $a = $salesBy['24h'][$oid]; $cap = [Math]::Max(2.0, $(if ($a) { $a[0] } else { 0 })) / $made }
    $o = @{ name = [string]$r['name']; c = $c; oid = $oid; made = $made; sell = $sell; cap = $cap
        cost = $(if ($cc) { $cc.total } else { $null })
        net = $(if ($cc) { $cc.total - $sell.unit * $made } else { $null })
        netV = $(if ($cc) { $cc.total - $(if ($vs) { $vs } else { 0.0 }) * $made } else { $null }) }
    foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
    $o }
function SkillOptions($ck, $pk) {   # every way to gain points in one profession: known recipes + catalog recipes to learn
    $p = $db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $maxR = [int]$p['maxRank']
    $opts = New-Object System.Collections.Generic.List[object]; $known = @{}
    foreach ($r in $p['recipes'].Values) { $known[[string]$r['name']] = $true
        $c = McColours $pk $r; if (-not $c) { continue }
        $o = SkillOption $r $c @{ s = 0; known = $true; acq = 0.0; how = 'known'; note = '' }
        if ($null -ne $o.net) { $o.ok = $true; $opts.Add($o) } }
    $cat = if ($mc) { $mc.recipes[$pk] } else { $null }
    if ($cat) { foreach ($e in $cat.Values) {
        if ($known[$e['name']] -or $e['s'] -gt $maxR -or $e['t'] -eq 'start' -or -not $e['i']) { continue }
        $c = $mc.skillup[[long]$e['i']]; if (-not $c -or ($c[3] -gt 0 -and $c[3] -le $rank)) { continue }
        $w = [string]$e['w']; $notes = @()
        if ($w -match "needs [^,]*\b$([regex]::Escape($pk))") { continue }   # specialization recipe
        # ways to get it: pattern on the AH, vendor (own faction, no reputation needed), trainer
        $ah = $null; $ahId = $null
        foreach ($patId in @($e['p']) + @($e['q'])) { if (-not $patId) { continue }; $m = $mItems[[string]$patId]
            if ($m -and ($null -eq $ah -or [double]$m['min'] -lt $ah)) { $ah = [double]$m['min']; $ahId = [string]$patId } }
        $vend = $null
        if ($e['t'] -eq 'vendor') { $vend = CopperOf $e['d']
            $fa = @([regex]::Matches($w, '\((A|H)\)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            if ($faction -and $fa.Count -and $fa -notcontains $faction) { $vend = $null; $notes += 'other-faction vendor' }
            elseif ($w -match 'needs [^,]*(Friendly|Honored|Revered|Exalted)') { $vend = $null; $notes += 'vendor needs reputation' } }
        $acq = $null; $how = ''
        if ($e['t'] -eq 'trainer') { $acq = 0.0; $how = 'trainer (fee not known)' }
        if ($null -ne $vend -and ($null -eq $acq -or $vend -lt $acq) -and ($null -eq $ah -or $vend -le $ah)) { $acq = $vend
            $at = @(([string]$e['d']) -split "`n" | Where-Object { $_ -match '^Sold by (.+?)(?: \((A|H)\))? - ([^-]+?)(?: - limited stock)?$' -and (-not $faction -or -not $Matches[2] -or $Matches[2] -eq $faction) } |
                ForEach-Object { "$($Matches[1]), $($Matches[3].Trim())" } | Select-Object -First 1)
            $how = "vendor $(Fmt $vend)" + $(if ($at) { ": $($at[0])" } else { '' }) }
        if ($null -ne $ah -and ($null -eq $acq -or $ah -lt $acq)) { $acq = $ah; $how = "AH $(Fmt $ah): $(Name $ahId)" }
        if ($null -eq $acq) { $how = "$($e['t']): not on the AH" }
        $r = @{ name = $e['name']; output = $e['o']; minMade = $(if ($e['n']) { $e['n'] } else { 1 }); maxMade = $(if ($e['n']) { $e['n'] } else { 1 }); reagents = @{} }
        $k = 0; foreach ($x in ([string]$e['r'] -split ',')) { $f = $x -split ':'; if ($f.Count -eq 2) { $k++; $r.reagents[$k] = @{ id = [int]$f[0]; qty = [int]$f[1] } } }
        $o = SkillOption $r $c @{ s = [int]$e['s']; known = $false; acq = $acq; how = $how; t = $e['t']; w = $w }
        if ($null -eq $o.net) { $notes += 'reagent without price' }
        $o.note = $notes -join ', '; $o.ok = ($null -ne $acq -and $null -ne $o.net)
        $opts.Add($o) } }
    , $opts }
$gapCost = 1e7   # a skill level no recipe covers counts as 1000g per point
function SeqRoute($opts, [int]$n) {   # level by level, the cheapest usable recipe; results beyond a recipe's AH capacity are priced at the vendor
    $used = @{}; $tot = 0.0; $pick = New-Object object[] $n; $money = New-Object double[] $n
    for ($i = 0; $i -lt $n; $i++) { $best = $null; $bv = 0.0; $bm = 0.0
        foreach ($o in $opts) { $ch = $o.ch[$i]; if ($ch -lt $minChance) { continue }
            $net = if ([double]$used[$o.name] -lt $o.cap) { $o.net } else { $o.netV }
            $val = if ($net -gt 0) { $net / $ch } else { $net }   # earning recipes: a low chance is not a bonus
            if ($null -eq $best -or $val -lt $bv) { $best = $o; $bv = $val; $bm = $net / $ch } }
        if ($best) { $tot += $bv; $used[$best.name] = [double]$used[$best.name] + 1 / $best.ch[$i]; $pick[$i] = $best; $money[$i] = $bm } else { $tot += $gapCost } }
    @{ total = $tot; pick = $pick; money = $money } }
function PlanRoute($ck, $pk, [int]$to) {   # greedy: add the recipe to learn that cuts the route cost most (its price included), repeat
    $p = $db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $n = [Math]::Max(0, $to - $rank)
    $all = SkillOptions $ck $pk; $usable = New-Object System.Collections.Generic.List[object]
    foreach ($o in $all) { $chs = New-Object double[] $n; $any = $false
        for ($i = 0; $i -lt $n; $i++) { $L = $rank + $i
            if ($o.ok -and $L -ge $o.s) { $chs[$i] = Get-SkillChance $o.c $L; if ($chs[$i] -ge $minChance) { $any = $true } } }
        $o.ch = $chs; if ($any) { $usable.Add($o) } }
    $set = New-Object System.Collections.Generic.List[object]; foreach ($o in $usable) { if ($o.known) { $set.Add($o) } }
    $cand = @($usable | Where-Object { -not $_.known -and $_.s -lt $to }); $added = New-Object System.Collections.Generic.List[object]
    $cur = (SeqRoute $set $n).total
    while ($true) { $bestO = $null; $bestGain = 0.0
        foreach ($o in $cand) { if ($set.Contains($o)) { continue }
            $set.Add($o); $t = (SeqRoute $set $n).total; [void]$set.Remove($o)
            $g = $cur - $t - $o.acq; if ($g -gt $bestGain) { $bestGain = $g; $bestO = $o } }
        if (-not $bestO) { break }
        $set.Add($bestO); $added.Add($bestO); $cur = (SeqRoute $set $n).total }
    $route = SeqRoute $set $n
    $inUse = @{}; foreach ($x in $route.pick) { if ($x) { $inUse[$x.name] = $true } }
    foreach ($o in $added.ToArray()) { if (-not $inUse[$o.name]) { [void]$set.Remove($o); [void]$added.Remove($o) } }   # replaced by later picks
    $route = SeqRoute $set $n
    $res = foreach ($o in $added.ToArray()) { [void]$set.Remove($o); $t = (SeqRoute $set $n).total; $set.Add($o)
        $sv = $t - $route.total - $o.acq
        @{ o = $o; gain = $sv; txt = $(if ($t - $route.total -ge $gapCost / 2) { 'needed: nothing else covers its levels' } else { Fmt $sv }) } }
    @{ all = $all; added = @($res); route = $route; rank = $rank; to = $to } }
function RouteSegments($rp) {   # consecutive levels with the same recipe
    $segs = @(); $seg = $null
    for ($i = 0; $i -lt $rp.route.pick.Count; $i++) { $L = $rp.rank + $i; $o = $rp.route.pick[$i]
        $ch = if ($o) { $o.ch[$i] } else { 0 }
        $col = if ($o) { @{ optimal = 'orange'; medium = 'yellow'; easy = 'green' }[(Get-SkillColour $o.c $L)] } else { '' }
        if ($seg -and $seg.o -eq $o) { $seg.to = $L + 1; if ($o) { $seg.crafts += 1 / $ch; $seg.cost += $rp.route.money[$i] }; if ($seg.cols -notcontains $col) { $seg.cols += $col } }
        else { if ($seg) { $segs += $seg }
            $seg = @{ o = $o; from = $L; to = $L + 1; crafts = $(if ($o) { 1 / $ch } else { 0 }); cost = $(if ($o) { $rp.route.money[$i] } else { 0 }); cols = @($col) } } }
    if ($seg) { $segs += $seg }
    $segs }

# ---------- -Plan: one shopping list for several crafts ----------
if ($Plan) {
    $allRec = @(foreach ($ck in $db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
        foreach ($pk in $db['chars'][$ck]['professions'].Keys) { foreach ($r in $db['chars'][$ck]['professions'][$pk]['recipes'].Values) { @{ char = $ck; prof = $pk; rec = $r } } } })
    $entries = @(); $bad = @()
    foreach ($part in (($Plan -join ',') -split ',')) { $part = $part.Trim(); if (-not $part) { continue }
        $n = 1; if ($part -match '^(.+?)\s*(?::|\*|\sx)\s*(\d+)$') { $part = $Matches[1].Trim(); $n = [int]$Matches[2] }
        $hit = @($allRec | Where-Object { $_.rec['name'] -eq $part })
        if (-not $hit) { $hit = @($allRec | Where-Object { ([string]$_.rec['name']).IndexOf($part, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) }
        $names = @($hit | ForEach-Object { $_.rec['name'] } | Select-Object -Unique)
        if ($names.Count -eq 1) { $entries += @{ e = $hit[0]; n = $n } }
        elseif ($names.Count -eq 0) { $bad += "'$part': no such recipe on scanned characters" }
        else { $bad += "'$part': ambiguous - $($names -join ' | ')" } }
    $bad | ForEach-Object { "ERROR: $_" }
    if (-not $entries) { return }

    # expand: bags+bank first, then craft intermediates when cheaper (their reagents go back into the queue), else buy
    $avail = @{}; foreach ($k in $owned.Keys) { $avail[$k] = [int]$owned[$k] }
    $info = [ordered]@{}; $crafts = [ordered]@{}; $missing = @()
    $work = New-Object System.Collections.Queue
    foreach ($en in $entries) { foreach ($rg in $en.e.rec['reagents'].Values) { $work.Enqueue(@([string][int]$rg['id'], ([int]$rg['qty'] * $en.n), 0)) } }
    while ($work.Count) { $w = $work.Dequeue(); $id = $w[0]; $qty = [int]$w[1]; $lvl = [int]$w[2]
        if (-not $info.Contains($id)) { $info[$id] = @{ need = 0; have = 0; craft = 0; buy = 0 } }
        $x = $info[$id]; $x.need += $qty
        $use = [Math]::Min([int]$avail[$id], $qty); $avail[$id] = [int]$avail[$id] - $use; $x.have += $use; $rest = $qty - $use
        if ($rest -le 0) { continue }
        $u = UnitCost $id $rest ([Math]::Max(0, 2 - $lvl))
        if ($null -eq $u) { $missing += "$(Name $id) x$rest"; continue }
        if ($u.make) { $k = [int][Math]::Ceiling($rest / $u.mm); $x.craft += $rest
            $key = "$($u.recipe) ($($u.char))"; if (-not $crafts.Contains($key)) { $crafts[$key] = 0 }; $crafts[$key] += $k
            foreach ($rg in $u.rec['reagents'].Values) { $work.Enqueue(@([string][int]$rg['id'], ([int]$rg['qty'] * $k), ($lvl + 1))) } }
        else { $x.buy += $rest } }

    # price the purchases at the TOTAL quantity per reagent (shared reagents walk the ladder once)
    $cash = 0.0; $ownVal = 0.0; $vendL = @(); $ahL = @()
    $reagRows = foreach ($id in $info.Keys) { $x = $info[$id]
        if ($x.have) { $u1 = BuyCost $id 1; if ($null -ne $u1) { $ownVal += $u1 * $x.have } }
        $unit = $null; $src = ''; $note = @()
        if ($x.buy) { $f = FillUnit $id $x.buy; $vb = if (VendorSold $id) { [double]$items[$id]['vendorBuy'] } else { $null }
            if ($null -ne $vb -and ($null -eq $f -or $vb -le $f.unit)) { $unit = $vb; $src = 'vendor'; $vendL += "$(Name $id) x$($x.buy) ($(Fmt ($vb * $x.buy)))" }
            elseif ($f) { $unit = $f.unit; $src = MSrc $id; $ahL += "$(Name $id) x$($x.buy) up to $(Fmt $f.top)$(if ($f.short) { '?' })"
                if ($f.short) { $note += 'thin: price tiers ran out, estimate' }
                $lt = LowTxt $id $x.buy; if ($lt) { $note += "LOW $lt" } }
            else { $unit = BuyCost $id $x.buy; $src = 'Auct'; $ahL += "$(Name $id) x$($x.buy) (~$(Fmt $unit) stale)" }
            $cash += $unit * $x.buy }
        $tr = Trend $id; $m = $mItems[$id]
        [pscustomobject][ordered]@{ item = Name $id; need = $x.need; bags = $x.have; craft = $x.craft; buy = $x.buy; from = $src
            unit = $(if ($x.buy) { Fmt $unit } else { '' }); total = $(if ($x.buy) { Fmt ($unit * $x.buy) } else { '' })
            'AH qty' = $(if ($m) { [int]$m['q'] } else { '' }); '3h qty' = $(if ($tr) { $tr.txt } else { '' }); note = ($note -join '; ') } }

    $rev = 0.0
    $recRows = foreach ($en in $entries) { $r = $en.e.rec; $n = $en.n; $made = Made $r
        $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }
        $si = if ($oid) { SellInfo $oid } else { $null }; $sell = if ($si) { $si.price } else { $null }
        $c = CraftCost $r $n; $per = if ($c) { $c.total / $n } else { $null }
        if ($sell) { $rev += $sell * $made * $n * $AhKeep }
        $pc = if ($sell -and $null -ne $per) { $sell * $made * $AhKeep - $per } else { $null }
        $n10 = CraftsUntil $r; $tr = if ($oid) { Trend $oid } else { $null }
        $fl = @()
        if ($tr -and $tr.flood) { $fl += 'FLOOD' }
        if ($si -and $si.n -eq 1) { $fl += '1-listing' }
        if ($si -and $si.med -and $si.price -lt 0.7 * $si.med) { $fl += 'min<<median' }
        if ($n10 -match '^\d+' -and $n -gt [int]$Matches[0]) { $fl += "cost +10% after $n10" }
        if ($si -and $null -ne $si.q -and $n * $made -gt $si.q) { $fl += 'more than listed' }
        if ($oid) { $fl += SalesFlags $oid $si }
        [pscustomobject][ordered]@{ recipe = $r['name']; char = $en.e.char; crafts = $n; 'cost/craft' = Fmt $per; sell = Fmt $sell
            BE = $(if ($null -ne $per) { Fmt ($per / ($made * $AhKeep)) } else { '-' }); vend = Fmt (VendSell $oid)
            'profit/craft' = Fmt $pc; total = $(if ($null -ne $pc) { Fmt ($pc * $n) } else { '-' })
            depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }); '3h qty' = $(if ($tr) { $tr.txt } else { '' })
            s2h = SoldTxt $oid '2sc'; s7h = SoldTxt $oid '7h'; s24h = SoldTxt $oid '24h'; s7d = SoldTxt $oid '7d'; 'sold@' = SoldAvg $oid
            N10 = $n10; flag = ($fl -join ' ') } }

    "== PLAN"
    $recRows | Out-Rows
    ""
    "  Reagents (bags = taken from bags+bank of all chars, craft = made yourself, buy = to purchase):"
    $reagRows | Out-Rows
    ""
    if ($crafts.Count) { "  CRAFT FIRST:   " + (($crafts.Keys | ForEach-Object { "$_ x$($crafts[$_])" }) -join ', ') }
    if ($vendL) { "  BUY AT VENDOR: " + ($vendL -join ', ') }
    if ($ahL) { "  BUY ON AH:     " + ($ahL -join ', ') }
    if ($missing) { "  NO PRICE:      " + ($missing -join ', ') + '  (not counted)' }
    "  Cash to spend:            $(Fmt $cash)"
    "  Own materials used:       $(Fmt $ownVal) (market value)"
    "  Revenue (AH min, -5%):    $(Fmt $rev)"
    "  Profit in cash:           $(Fmt ($rev - $cash))"
    "  Profit if own mats count: $(Fmt ($rev - $cash - $ownVal))"
    "  (BE = break-even AH price per unit; vend = vendor sell price; N10 = crafts until reagent cost per craft is +10%;"
    "   s2h/s7h/s24h/s7d = estimated units sold, sold@ = their avg price ($(SalesCovTxt));"
    "   'up to' = most expensive AH lot you will need; ? = estimate beyond the known price tiers; AH deposit not included)"
    return
}

# ---------- -Learn: levelling route with recipes still to learn ----------
if ($Learn) {
    if (-not $mc) { "ERROR: Mastercraft recipe data not found under $(if ($wfCfg) { $wfCfg.wowPath } else { '<wowPath>' })\Interface\AddOns\Mastercraft - install the Mastercraft addon (setup.cmd does it)."; return }
    "Recipe catalog and skill colours: Mastercraft (Wowhead Forever snapshot, may lag behind patches). Chance per craft: orange 100%, yellow/green (grey - skill) / (grey - yellow);"
    "crafts below $([int]($minChance * 100))% chance are not used. net = reagents - result sold at min(AH min, avg really sold) after the cut, else to a vendor. Trainer fees are not known (counted as 0)."
    foreach ($ck in $db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
        foreach ($pk in $db['chars'][$ck]['professions'].Keys) { if ($Prof -and $pk.IndexOf($Prof, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $p = $db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $maxR = [int]$p['maxRank']
            if (-not $mc.recipes[$pk]) { if ($Prof) { ""; "== $ck - $pk $rank/$($maxR): no recipes (gathering profession)" }; continue }
            $to = if ($Target -gt 0) { [Math]::Min($Target, $maxR) } else { $maxR }
            ""; "== $ck - $pk $rank/$maxR -> $to" + $(if ($Target -gt $maxR) { "  (capped at $($maxR): learn the next rank at a trainer first)" } else { '' })
            if ($rank -ge $to) { "  nothing to level"; continue }
            $rp = PlanRoute $ck $pk $to
            $segs = @(RouteSegments $rp); $craftTot = 0.0; $gap = 0
            "  ROUTE:"
            $segs | ForEach-Object { $o = $_.o
                if (-not $o) { $gap += $_.to - $_.from
                    return [pscustomobject][ordered]@{ skill = "$($_.from)-$($_.to)"; recipe = '(no priced recipe - gap)'; colour = ''; 'crafts~' = ''; 'cost~' = ''; 'per point' = ''; get = ''; depth = ''; s24h = ''; 'sold@' = '' } }
                $cr = [Math]::Ceiling($_.crafts - 0.01); $cost = $_.cost; $craftTot += $cost
                $si = if ($o.oid) { SellInfo $o.oid } else { $null }
                [pscustomobject][ordered]@{ skill = "$($_.from)-$($_.to)"; recipe = $o.name; colour = ($_.cols -join '>'); 'crafts~' = $cr; 'cost~' = Fmt $cost
                    'per point' = Fmt ($cost / ($_.to - $_.from)); get = $(if ($o.known) { 'known' } else { "learn at $($o.s): $($o.how)" })
                    depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }); s24h = SoldTxt $o.oid '24h'; 'sold@' = SoldAvg $o.oid } } | Out-Rows
            $acqTot = 0.0; foreach ($a in $rp.added) { $acqTot += $a.o.acq }
            "  Total ~$(Fmt ($craftTot + $acqTot)): crafting ~$(Fmt $craftTot) + recipes $(Fmt $acqTot)" + $(if ($gap) { "; $gap point(s) without a priced recipe (see the list below)" } else { '' }) + "  (negative = you earn)"
            if ($rp.added) {
                "  RECIPES TO GET (each one saves this much on the route, its price included):"
                $rp.added | ForEach-Object { [pscustomobject][ordered]@{ recipe = $_.o.name; learn = $_.o.s; get = $_.o.how; saves = $_.txt; note = $_.o.note } } | Out-Rows }
            $learnable = @($rp.all | Where-Object { -not $_.known -and $_.s -lt $to } | Sort-Object { $_.s }, { $_.name })
            $okL = @($learnable | Where-Object { $_.ok }); $noL = @($learnable | Where-Object { -not $_.ok })
            "  RECIPES YOU CAN STILL LEARN before $to, obtainable now ($($okL.Count)):"
            $okL | ForEach-Object { [pscustomobject][ordered]@{ recipe = $_.name; learn = $_.s; 'o/y/g/grey' = ($_.c -join '/'); get = $_.how; cost = Fmt $_.cost
                'sell-5%' = $(if ($_.sell.src -eq 'vendor') { "$(Fmt $_.sell.unit) vend" } else { Fmt $_.sell.unit }); 'net/craft' = Fmt $_.net
                s24h = SoldTxt $_.oid '24h'; 'sold@' = SoldAvg $_.oid; note = $_.note } } | Out-Rows
            if ($noL) { "  + $($noL.Count) not obtainable now (drop/quest/world pattern not on the AH, or no price): " + (($noL | Select-Object -First 12 | ForEach-Object { "$($_.name) ($($_.s), $($_.t))" }) -join ', ') + $(if ($noL.Count -gt 12) { ', ...' } else { '' }) }
        } }
    return
}

$rows = foreach ($ck in $db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
  $ch = $db['chars'][$ck]
  foreach ($pk in $ch['professions'].Keys) { $p = $ch['professions'][$pk]
    foreach ($r in $p['recipes'].Values) {
      $cost = 0.0; $miss = @(); $now = 999; $nowV = 999; $buy = @()
      $stale = @()
      $makeTxt = @(); $thinTxt = @(); $lowTxt = @()
      foreach ($rg in $r['reagents'].Values) { $id = [string][int]$rg['id']; $q = [int]$rg['qty']
          $u = UnitCost $id ($q * $Batch) 2
          if ($null -eq $u) { $miss += (Name $id) } else { $cost += $u.cost * $q
              if ($u.make) { $makeTxt += "$(Name $id) $(Fmt $u.cost)<$(if ($null -ne $u.buy) { Fmt $u.buy } else { 'n/a' })" + $(if ($u.char -ne $ck) { " ($($u.char))" } else { '' }) } }
          [void](BuyCost $id ($q * $Batch))   # re-run so costSrc/thin refer to buying this reagent
          if ($script:thin[$id]) { $thinTxt += (Name $id) }
          if ($script:costSrc[$id] -eq 'Auct' -and $mSrc) { $stale += (Name $id) }
          $have = [int]$owned[$id]; $fit = [Math]::Floor($have / $q); $now = [Math]::Min($now, $fit)
          $vs = VendorSold $id; if (-not $vs) { $nowV = [Math]::Min($nowV, $fit) }
          if ($have -lt $q) { $buy += "$(Name $id) x$($q - $have)" + $(if ($vs) { '(v)' } else { '' }) }
          if ($u -and -not $u.make -and $mSrc -and $script:costSrc[$id] -in @($mSrc, 'live') -and $have -lt $q * $Batch) { $lt = LowTxt $id ($q * $Batch); if ($lt) { $lowTxt += $lt } } }
      $made = ([double]$r['minMade'] + [double]$r['maxMade']) / 2
      $si = if ($r['output']) { SellInfo ([string][int]$r['output']) } else { $null }
      $profit = if ($si -and -not $miss) { $si.price * $made * $AhKeep - $cost } else { $null }
      $flag = ''
      if ($si -and $si.med -and $si.price -lt 0.7 * $si.med) { $flag = 'min<<median' }
      if ($si -and $si.n -eq 1) { $flag = ($flag + ' 1-listing').Trim() }
      if ($si -and $si.src -eq 'Auct' -and $mSrc) { $flag = ($flag + ' not-listed-now(stale Auct price)').Trim() }
      if ($stale) { $flag = ($flag + " stale-reagent:" + ($stale -join '/')).Trim() }
      if ($thinTxt) { $flag = ($flag + " thin-reagent:" + ($thinTxt -join '/')).Trim() }
      if ($lowTxt) { $flag = ($flag + " LOW-reagent:" + ($lowTxt -join '/')).Trim() }
      $tr = if ($r['output']) { Trend ([string][int]$r['output']) } else { $null }
      if ($tr -and $tr.flood -and $si -and $si.src -eq 'API') { $flag = ($flag + ' FLOOD').Trim() }
      if ($r['output']) { $sf = SalesFlags ([string][int]$r['output']) $si; if ($sf) { $flag = ($flag + ' ' + ($sf -join ' ')).Trim() } }
      if ($si -and $si.src -ne $mSrc) { $flag = ($flag + " src=$($si.src)").Trim() }
      if ($miss) { $flag = ($flag + " noPrice:" + ($miss -join '/')).Trim() }
      $nowTxt = if ($now -ge 999) { '-' } elseif ($nowV -ne $now) { "$now ($(if ($nowV -ge 999) { 'any' } else { $nowV })v)" } else { "$now" }
      $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }
      [pscustomobject]@{ char = $ck; prof = "$pk $([int]$p['rank'])/$([int]$p['maxRank'])"; recipe = $r['name']; diff = $r['difficulty']
        cost = $cost; sell = if ($si) { $si.price } else { $null }; med = if ($si) { $si.med } else { $null }
        profit = $profit; margin = if ($null -ne $profit -and $cost -gt 0) { [Math]::Round(100 * $profit / $cost) } else { $null }
        be = if ($made -gt 0 -and -not $miss) { $cost / ($made * $AhKeep) } else { $null }; vend = if ($oid) { VendSell $oid } else { $null }
        depth = if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" + $(if ($si.s) { "/$($si.s)S" } else { '' }) } else { '' }
        trend = if ($tr) { $tr.txt } else { '' }; oid = $oid; now = $nowTxt; toBuy = ($buy -join ', '); noPrice = ($miss -join ', '); flag = $flag
        make = ($makeTxt -join ', '); made = $made; output = $r['output']; reagents = $r['reagents']; rec = $r; pk = $pk; rank = [int]$p['rank']; maxRank = [int]$p['maxRank'] } } } }

"Columns: cost = reagents for 1 craft, each bought up the AH ladder for $Batch craft(s) (-Batch), or crafted when cheaper (see 'make'); sell = AH min per unit;"
"med = shown if >10% above min; BE = break-even AH price per unit (after 5% cut); vend = vendor sell price; depth = qty/Listings[/Sellers];"
"3h = listed qty ~3h>2h>1h ago>now and min-price change over that time; now = crafts from bags+bank of all chars, (Nv) = if you also buy vendor reagents;"
"N10 = crafts until one more craft costs >10% more than the first (reagent price tiers), '?' = known price tiers ran out first, 40+ = no rise within 40; (v) in toBuy = sold by a vendor."
"Flags: FLOOD = listed qty more than doubled vs the 3h low (dumping); LOW-reagent = AH reagent: < 10x the need listed, or < 100x and qty -40% from 3h max;"
"thin-reagent = cheapest 8 price tiers don't hold enough, the rest priced at >= p25. Losing recipes are collapsed (-All lists them); plan several crafts with -Plan."
"s2h/s7h/s24h/s7d = estimated units sold in the last 2 h / 7 h / 24 h / 7 days, sold@ = avg price they sold at (24 h, else 7 d); diff of API snapshots, ah.ps1 sales <item> for detail;"
"  sales data really covers: $(SalesCovTxt);"
"NO-SALES = listed but nothing sold in 6+ h of data; ASK>SOLD(x) = AH min is 25%+ above the avg price that really sold (x): expect to sell nearer x."
"profit = sell x made - cost, after the 5% AH cut; make = reagents cheaper to craft than to buy (make-cost<buy-cost, other char in brackets); toBuy = shortfall for 1 craft after bags+bank."
"Other flags: min<<median = one cheap lot; 1-listing; not-listed-now / stale-reagent / src=Auct = an Auctionator fallback price (may be stale); noPrice:<reagents> = no price anywhere."
$sortKey = @{ e = { if ($null -eq $_.profit) { -1e12 } else { $_.profit } }; Descending = $true }
foreach ($g in ($rows | Group-Object char, prof)) {
    ""
    "== $($g.Group[0].char) - $($g.Group[0].prof)"
    $show = if ($All) { $g.Group } else { @($g.Group | Where-Object { $null -ne $_.profit -and $_.profit -gt 0 }) }
    $show | Sort-Object $sortKey | ForEach-Object { [pscustomobject][ordered]@{
        recipe = $_.recipe; diff = $_.diff; cost = Fmt $_.cost; sell = Fmt $_.sell
        med = if ($_.med -and $_.sell -and $_.med -gt 1.1 * $_.sell) { Fmt $_.med } else { '' }
        profit = Fmt $_.profit; 'margin%' = $_.margin; BE = Fmt $_.be; vend = Fmt $_.vend; depth = $_.depth; '3h' = $_.trend
        s2h = SoldTxt $_.oid '2sc'; s7h = SoldTxt $_.oid '7h'; s24h = SoldTxt $_.oid '24h'; s7d = SoldTxt $_.oid '7d'; 'sold@' = SoldAvg $_.oid
        now = $_.now; N10 = $(if ($null -ne $_.profit -and $_.profit -gt 0) { CraftsUntil $_.rec } else { '' }); flag = $_.flag; make = $_.make; toBuy = $_.toBuy } } | Out-Rows
    if (-not $All) {
        $lose = @($g.Group | Where-Object { $null -ne $_.profit -and $_.profit -le 0 } | Sort-Object profit -Descending)
        $np = @($g.Group | Where-Object { $null -eq $_.profit })
        if ($lose.Count) { "  + $($lose.Count) losing (closest: " + (($lose | Select-Object -First 3 | ForEach-Object { "$($_.recipe) $(Fmt $_.profit)" }) -join ', ') + ")" }
        if ($np.Count) { "  + $($np.Count) without AH price: " + (($np | ForEach-Object { $_.recipe }) -join ', ') }
    }

    # skill-up: net cost of one craft (after selling the result) divided by the expected skill points
    ""
    "  SKILL-UP, cheapest per expected point (chance at your skill from the Mastercraft colours: orange 100%, yellow/green (grey - skill) / (grey - yellow);"
    "  without them approx.: optimal 100%, medium ~60%, easy ~20%; result sold at AH min, else to vendor; colours = when the recipe changes colour):"
    $chance = @{ optimal = 1.0; medium = 0.6; easy = 0.2 }
    $g.Group | Where-Object { $chance.ContainsKey([string]$_.diff) -and -not $_.noPrice } | ForEach-Object {
        $oid = [string][int]$_.output
        $back = if ($null -ne $_.sell) { $_.sell * $_.made * $AhKeep } elseif ($items[$oid] -and $items[$oid]['vendorSell']) { [double]$items[$oid]['vendorSell'] * $_.made } else { 0 }
        $net = $_.cost - $back; $cl = McColours $_.pk $_.rec
        $ch = if ($cl) { Get-SkillChance $cl $_.rank } else { $chance[[string]$_.diff] }
        if ($ch -le 0) { return }
        [pscustomobject]@{ recipe = $_.recipe; diff = $_.diff; ch = $ch; net = $net; per = $(if ($net -gt 0) { $net / $ch } else { $net }); depth = $_.depth; flag = $_.flag; make = $_.make; toBuy = $_.toBuy; cols = ColTxt $cl $_.rank } } |
        Sort-Object per | Select-Object -First 6 | ForEach-Object { [pscustomobject][ordered]@{
            recipe = $_.recipe; diff = $_.diff; chance = '{0:P0}' -f $_.ch; 'net/craft' = Fmt $_.net; 'per point' = Fmt $_.per; colours = $_.cols; depth = $_.depth; flag = $_.flag; make = $_.make; toBuy = $_.toBuy } } | Out-Rows
    "  (negative = you earn while levelling)"
    # recipes still to learn that make levelling cheaper (the full route: -Learn)
    $g0 = $g.Group[0]
    if ($mc -and $mc.recipes[$g0.pk] -and $g0.rank -lt $g0.maxRank) {
        $tipTo = [Math]::Min($g0.maxRank, $g0.rank + 40); $rp = PlanRoute $g0.char $g0.pk $tipTo
        foreach ($a in @($rp.added | Select-Object -First 3)) {
            "  TIP: get $($a.o.name) (learn at $($a.o.s); $($a.o.how)): " + $(if ($a.txt -like 'needed*') { "without it some levels before $tipTo have no usable recipe" } else { "saves ~$($a.txt) on the way to $tipTo" }) + $(if ($a.o.note) { " [$($a.o.note)]" } else { '' }) }
        if ($rp.added) { "  (route with these: analyze.ps1 -Learn -Char $($g0.char) -Prof $($g0.pk) -Target $tipTo)" }
    }
}

# make-vs-buy for intermediates used by the recipes above
$inter = @{}
foreach ($rw in $rows) { foreach ($rg in $rw.reagents.Values) { $id = [string][int]$rg['id']; if ($makers[$id]) { $inter[$id] = $true } } }
if ($inter.Count) {
    ""
    "== MAKE vs BUY (intermediates used by these recipes; unit prices, buying 1 unit)"
    $inter.Keys | ForEach-Object { $b = BuyCost $_ 1; $mc = MakeCost $_ 1 2
        [pscustomobject]@{ item = Name $_; buy = $b; make = if ($mc) { $mc.cost } else { $null }; via = if ($mc) { "$($mc.recipe) ($($mc.char))" } else { '' } } } |
        Sort-Object item | ForEach-Object { [pscustomobject][ordered]@{
            item = $_.item; buy = Fmt $_.buy; make = Fmt $_.make
            verdict = if ($null -eq $_.make) { '-' } elseif ($null -eq $_.buy -or $_.make -lt $_.buy) { 'MAKE, saves ' + (Fmt ($(if ($null -ne $_.buy) { $_.buy - $_.make } else { 0 }))) } else { 'BUY, saves ' + (Fmt ($_.make - $_.buy)) }
            via = $_.via } } | Out-Rows
}
