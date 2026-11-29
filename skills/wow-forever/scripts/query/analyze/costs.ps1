# costs.ps1 - reagent and craft costs: AH ladder, vendor, make-vs-buy, sell prices, cost of N crafts.
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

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
