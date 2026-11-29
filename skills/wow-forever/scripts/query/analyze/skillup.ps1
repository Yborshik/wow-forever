# skillup.ps1 - Mastercraft recipe catalog and the skill-up route (known recipes + recipes to learn). Load before history.ps1 (it fills $mcWant).
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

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
        $c = $mc.skillup[[long]$e['i']]; $grey = (-not $c -or ($c[3] -gt 0 -and $c[3] -le $rank))   # gives no skill points any more: kept only for WORTH LEARNING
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
        $o = SkillOption $r $c @{ s = [int]$e['s']; known = $false; grey = $grey; acq = $acq; how = $how; t = $e['t']; w = $w }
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
            if ($o.ok -and -not $o.grey -and $L -ge $o.s) { $chs[$i] = Get-SkillChance $o.c $L; if ($chs[$i] -ge $minChance) { $any = $true } } }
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
