# report.ps1 - the default craft-profit report: per profession profit table, skill-up, TIP lines, make vs buy.
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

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
