# learn.ps1 - -Learn: levelling route with recipes still to learn.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Target = skill to reach (0 = the current max of the profession); -Brief = without the list of every learnable recipe.
function Show-Learn($ctx, [string]$Char, [string]$Prof, [int]$Target, [bool]$Brief) {
    if (-not $ctx.cat) { "ERROR: no recipe catalog - run scripts\data\catalog.ps1 (needs the network once; see the CATALOG line above)"; return }
    "Catalog: the game's client tables (recipes, reagents, colours, pattern skill and price) + CraftLib / Recipe Registry (trainer learn skill) + QuestieDB (pattern vendors)."
    "learn [source]: client = pattern item (exact), CraftLib / RR = trainer recipe from those lists, override = data\trainer-overrides.json, ~N [est] = estimated (yellow - $($ctx.cat.estGap))."
    "Chance per craft: orange 100%, yellow/green (grey - skill) / (grey - yellow); crafts below $([int]($MinChance * 100))% chance are not used. net = reagents - result sold at min(AH min, avg really sold)"
    "after the cut, else to a vendor. Trainer fees are known only from the overrides file ('cost ?' = unknown, counted as 0)."
    foreach ($ck in $ctx.db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
        foreach ($pk in $ctx.db['chars'][$ck]['professions'].Keys) { if ($Prof -and $pk.IndexOf($Prof, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $p = $ctx.db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $maxR = [int]$p['maxRank']
            if (-not $ctx.cat.recipes[$pk]) { if ($Prof) { ""; "== $ck - $pk $rank/$($maxR): no recipes (gathering profession)" }; continue }
            $to = if ($Target -gt 0) { [Math]::Min($Target, $maxR) } else { $maxR }
            ""; "== $ck - $pk $rank/$maxR -> $to" + $(if ($Target -gt $maxR) { "  (capped at $($maxR): learn the next rank at a trainer first)" } else { '' })
            if ($rank -ge $to) { "  nothing to level"; continue }
            $rp = PlanRoute $ctx $ck $pk $to
            $segs = @(RouteSegments $rp); $craftTot = 0.0; $gap = 0
            "  ROUTE:"
            $segs | ForEach-Object { $o = $_.o
                if (-not $o) { $gap += $_.to - $_.from
                    return [pscustomobject][ordered]@{ skill = "$($_.from)-$($_.to)"; recipe = '(no priced recipe - gap)'; lvl = ''; colour = ''; 'crafts~' = ''; 'cost~' = ''; 'per point' = ''; get = ''; depth = ''; s24h = ''; 'sold@' = '' } }
                $cr = [Math]::Ceiling($_.crafts - 0.01); $cost = $_.cost; $craftTot += $cost
                $si = if ($o.oid) { SellInfo $ctx $o.oid } else { $null }
                [pscustomobject][ordered]@{ skill = "$($_.from)-$($_.to)"; recipe = $o.name; lvl = ReqLvl $ctx $o.oid; colour = ($_.cols -join '>'); 'crafts~' = $cr; 'cost~' = Fmt $cost
                    'per point' = Fmt ($cost / ($_.to - $_.from)); get = $(if ($o.known) { 'known' } else { "learn at $(SkillTxt $o.s $o.ss): $($o.how)" })
                    depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }); s24h = SoldTxt $ctx $o.oid '24h'; 'sold@' = SoldAvg $ctx $o.oid } } | Out-Rows
            $acqTot = 0.0; foreach ($a in $rp.added) { $acqTot += $a.o.acq }
            "  Total ~$(Fmt ($craftTot + $acqTot)): crafting ~$(Fmt $craftTot) + recipes $(Fmt $acqTot)" + $(if ($gap) { "; $gap point(s) without a priced recipe (see the list below)" } else { '' }) + "  (negative = you earn)"
            if ($rp.added) {
                "  RECIPES TO GET (each one saves this much on the route, its price included):"
                $rp.added | ForEach-Object { [pscustomobject][ordered]@{ recipe = $_.o.name; learn = SkillTxt $_.o.s $_.o.ss; get = $_.o.how; saves = $_.txt; note = $_.o.note } } | Out-Rows }
            if ($Brief) { "  (-Brief: the list of every learnable recipe is left out)"; continue }
            $learnable = @($rp.all | Where-Object { -not $_.known -and -not $_.grey -and $_.s -lt $to } | Sort-Object { $_.s }, { $_.name })
            $okL = @($learnable | Where-Object { $_.ok }); $noL = @($learnable | Where-Object { -not $_.ok })
            "  RECIPES YOU CAN STILL LEARN before $to, obtainable now ($($okL.Count)):"
            $okL | ForEach-Object { [pscustomobject][ordered]@{ recipe = $_.name; lvl = ReqLvl $ctx $_.oid; learn = SkillTxt $_.s $_.ss; 'o/y/g/grey' = ($_.c -join '/'); get = $_.how; cost = Fmt $_.cost
                'sell-5%' = $(if ($_.sell.src -eq 'vendor') { "$(Fmt $_.sell.unit) vend" } else { Fmt $_.sell.unit }); 'net/craft' = Fmt $_.net
                s24h = SoldTxt $ctx $_.oid '24h'; 'sold@' = SoldAvg $ctx $_.oid; note = $_.note } } | Out-Rows
            if ($noL) { "  + $($noL.Count) not obtainable now (drop/quest/world pattern not on the AH, or no price): " + (($noL | Select-Object -First 12 | ForEach-Object { "$($_.name) ($($_.s), $($_.t))" }) -join ', ') + $(if ($noL.Count -gt 12) { ', ...' } else { '' }) }
        } }
}
