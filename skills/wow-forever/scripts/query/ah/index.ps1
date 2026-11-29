# index.ps1 - Update-Index: builds items.json (names, class, vendor prices) from the Blizzard API and game data.
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

function Update-Index {
    # dataSource = cloud: items.json comes from the cloud job (cloud-sync.ps1); only add names seen in game
    $useApi = $cfg.dataSource -ne 'cloud'
    if ($useApi) {
        $api = Get-BnetApi $cfg
        $tok = Get-BnetToken $api
        $hdr = @{ Authorization = "Bearer $tok" }
        $ns = $api.namespace -replace '^dynamic-', 'static-'
    }
    $idx = Get-Index
    # ids we care about: everything in the latest snapshot + CraftAdvisor items
    $need = New-Object System.Collections.Generic.HashSet[int]
    foreach ($p in (Get-Latest).items.PSObject.Properties) { [void]$need.Add([int]$p.Name) }
    $ca = Find-CraftAdvisorFile $cfg.wowPath
    if ($ca) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($ca.FullName), '\[(\d+)\] = \{')) { [void]$need.Add([int]$m.Groups[1].Value) } }
    # Sources, in order (src field): forever = static-forever namespace; classic = static-classic1x
    # (old items Forever didn't re-publish, e.g. 647 Destiny; vendor prices may differ in Forever);
    # game = names CraftAdvisor saw in game (also brand-new Forever items the API doesn't have);
    # miss = not found anywhere yet (not re-fetched until 'index -Full').
    $full = $Args2 -contains '-Full' -or $Args2 -contains 'full'
    function Get-Missing { @($need | Where-Object { $e = $idx[[string]$_]; -not $e -or (-not $e.n -and ($full -or -not $e.miss)) } | Sort-Object) }
    function Search-Ranges($namespace, $src, [int[]]$ids) {
        if ($ids.Count -eq 0) { return 0 }
        $chunks = New-Object System.Collections.Generic.List[object]; $start = 0
        for ($i = 1; $i -le $ids.Count; $i++) {
            if ($i -eq $ids.Count -or ($ids[$i] - $ids[$start]) -gt 2000 -or ($i - $start) -ge 400) { $chunks.Add(@($ids[$start], $ids[$i - 1])); $start = $i }
        }
        $want = New-Object System.Collections.Generic.HashSet[int]; foreach ($x in $ids) { [void]$want.Add($x) }
        $added = 0; $n = 0
        foreach ($ch in $chunks) {
            $n++; $page = 1
            do {
                $u = "https://$($api.region).api.blizzard.com/data/wow/search/item?namespace=$namespace&orderby=id&_pageSize=1000&_page=$page&id=[$($ch[0]),$($ch[1])]"
                $r = Invoke-RestMethod -Uri $u -Headers $hdr
                foreach ($res in $r.results) {
                    $d = $res.data; $k = [string]$d.id
                    $cur = $idx[$k]
                    if ($cur -and $cur.n -and $cur.src -ne 'game' -and $null -ne $cur.rl) { continue }   # keep what we have (re-read entries made before 'rl' existed)
                    $idx[$k] = [ordered]@{ n = $d.name.en_US; q = $d.quality.type; c = $d.item_class.name.en_US; s = $d.item_subclass.name.en_US
                        sell = $d.sell_price; buy = $d.purchase_price; lvl = $d.level; rl = [int]$d.required_level; src = $src }
                    if ($want.Contains([int]$d.id)) { $added++ }
                }
                $page++
            } while ($page -le $r.pageCount)
            Write-Progress -Activity "item index ($src)" -Status "chunk $n / $($chunks.Count)" -PercentComplete (100 * $n / $chunks.Count)
        }
        Write-Progress -Activity "item index ($src)" -Completed
        $added
    }
    $m0 = Get-Missing
    Write-Output "index: $($idx.Count) known, $($m0.Count) needed ids without a name"
    $a1 = 0; $a2 = 0; $a2b = 0; $direct = @(); $k = 0
    if ($useApi) {
        $a1 = Search-Ranges $ns 'forever' $m0
        $a2 = Search-Ranges ($ns -replace 'forever', 'classic1x') 'classic' (Get-Missing)
        # some items are missing from the search index but answer a direct lookup
        $direct = Get-Missing
        # backfill rl (required level) into entries indexed before it existed: once, about 100 search calls
        $noRl = @($idx.Keys | Where-Object { $e = $idx[$_]; $e.n -and $e.src -ne 'game' -and $null -eq $e.rl } | ForEach-Object { [int]$_ } | Sort-Object)
        if ($noRl.Count) {
            Write-Output "index: reading the required level of $($noRl.Count) items"
            $null = Search-Ranges $ns 'forever' @($noRl | Where-Object { $idx[[string]$_].src -ne 'classic' })
            $null = Search-Ranges ($ns -replace 'forever', 'classic1x') 'classic' @($noRl | Where-Object { $null -eq $idx[[string]$_].rl })
            # not in either search index (direct lookups only): mark as unknown so they are not searched again
            foreach ($id in $noRl) { $e = $idx[[string]$id]; if ($null -eq $e.rl) { $e | Add-Member -NotePropertyName rl -NotePropertyValue 0 -Force } }
        }
    }
    foreach ($id in $direct) {
        $k++; if ($k % 50 -eq 0) { Write-Progress -Activity 'item index (direct lookups)' -Status "$k / $($direct.Count)" -PercentComplete (100 * $k / $direct.Count) }
        foreach ($pair2 in @(@($ns, 'forever'), @(($ns -replace 'forever', 'classic1x'), 'classic'))) {
            try {
                $d = Invoke-RestMethod -Uri "https://$($api.region).api.blizzard.com/data/wow/item/$($id)?namespace=$($pair2[0])" -Headers $hdr
                $idx[[string]$id] = [ordered]@{ n = $d.name.en_US; q = $d.quality.type; c = $d.item_class.name.en_US; s = $d.item_subclass.name.en_US
                    sell = $d.sell_price; buy = $d.purchase_price; lvl = $d.level; rl = [int]$d.required_level; src = $pair2[1] }
                $a2b++; break
            } catch { }
        }
    }
    Write-Progress -Activity 'item index (direct lookups)' -Completed
    $a2 += $a2b
    # names CraftAdvisor saw in game (own market scan names + Auctionator item names)
    $a3 = 0
    if ($ca) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($ca.FullName), '\[(\d+)\] = \{([^{}]*)\}')) {
            $nm = [regex]::Match($m.Groups[2].Value, '\["name"\] = "([^"]+)"'); if (-not $nm.Success) { continue }
            $k = $m.Groups[1].Value; $cur = $idx[$k]
            if ($cur -and $cur.n) { continue }
            $vs = [regex]::Match($m.Groups[2].Value, '\["vendorSell"\] = (\d+)')
            $idx[$k] = [ordered]@{ n = $nm.Groups[1].Value; sell = if ($vs.Success) { [int]$vs.Groups[1].Value } else { $null }; src = 'game' }
            $a3++
        }
    }
    $left = Get-Missing
    if ($useApi) { foreach ($id in $left) { $idx[[string]$id] = [ordered]@{ n = $null; miss = 1 } } }
    $idx | ConvertTo-Json -Depth 3 -Compress | Set-Content $indexPath -Encoding UTF8
    Write-Output "index: named $a1 from Forever API, $a2 from Classic API, $a3 from game data; $($left.Count) still unknown (new Forever items - names appear after an in-game 'Scan market')"
}
