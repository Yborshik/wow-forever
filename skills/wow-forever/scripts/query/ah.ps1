# ah.ps1 - compact queries over the collected AH data (Battle.net API snapshots).
# Designed for Claude: few rows, one line per item, names and ids both accepted.
#
#   ah.ps1 index                         build/update the item name index (items.json) from the Blizzard API
#   ah.ps1 find <text> [-Top N]          item ids by (part of) name, with current AH min/qty
#   ah.ps1 price <item> [<item> ...]     min/p25/median, qty, listings, change vs 1h and 24h, vendor sell
#   ah.ps1 history <item> [-Days N]      hourly history (daily rows for older days)
#   ah.ps1 lots <item> [-Top N]          individual auctions in the newest raw snapshot
#   ah.ps1 sales <item> [-Days N]        estimated sales per snapshot (sold/cancelled/expired, avg sold price)
#   ah.ps1 sales [-Hours N] [-Class text] [-Top N]   items with the most estimated sales by value
#   ah.ps1 movers [-Hours N] [-MinValue copper] [-Top N]   biggest price moves vs N hours ago
#   ah.ps1 deals [-Top N]                lots below vendor sell price; min far below p25
#   ah.ps1 top [-By value|qty|listings] [-Class text] [-Top N]   biggest markets
#
# <item> = item id, or a name (exact match wins, otherwise a unique partial match).
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][object[]]$Args2,
    [int]$Top = 20, [int]$Days = 2, [int]$Hours = 24, [long]$MinValue = 100000,
    [ValidateSet('value', 'qty', 'listings')][string]$By = 'value', [string]$Class,
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json')
)
$ErrorActionPreference = 'Stop'
# `& ah.ps1 price "A","B"` arrives as one array argument: flatten it so each name is resolved separately
$Args2 = @($Args2 | ForEach-Object { $_ } | ForEach-Object { [string]$_ })

# ---------------- common ----------------
$cfg = Get-Content $Settings -Raw | ConvertFrom-Json
$dataDir = [Environment]::ExpandEnvironmentVariables($cfg.dataDir)
$indexPath = Join-Path $dataDir 'items.json'
$hourDir = Join-Path $dataDir 'history\hourly'
$dayDir = Join-Path $dataDir 'history\daily'

function Fmt($c) {
    if ($null -eq $c -or $c -eq '') { return '-' }
    $c = [double]$c; $neg = $c -lt 0; $c = [Math]::Abs([Math]::Round($c))
    $g = [Math]::Floor($c / 10000); $s = [Math]::Floor(($c % 10000) / 100); $cu = $c % 100
    $r = if ($g) { "{0}g{1:00}s" -f $g, $s } elseif ($s) { "{0}s{1:00}c" -f $s, $cu } else { "{0}c" -f $cu }
    if ($neg) { "-$r" } else { $r }
}
function Pct($new, $old) { if (-not $old -or $null -eq $new) { return '' }; $p = ([double]$new - [double]$old) / [double]$old; '{0:+0;-0;0}%' -f ($p * 100) }
# Plain aligned table that never drops columns (Format-Table does in narrow hosts)
function Out-Rows {
    param([Parameter(ValueFromPipeline = $true)]$InputObject)
    begin { $list = New-Object System.Collections.Generic.List[object] }
    process { if ($null -ne $InputObject) { $list.Add($InputObject) } }
    end {
        if ($list.Count -eq 0) { '  (none)'; return }
        $cols = @($list[0].PSObject.Properties | ForEach-Object { $_.Name })
        $w = @{}; foreach ($c in $cols) { $w[$c] = $c.Length }
        foreach ($r in $list) { foreach ($c in $cols) { $l = ([string]$r.$c).Length; if ($l -gt $w[$c]) { $w[$c] = $l } } }
        '  ' + (($cols | ForEach-Object { $_.PadRight($w[$_]) }) -join '  ')
        foreach ($r in $list) { '  ' + (($cols | ForEach-Object { ([string]$r.$_).PadRight($w[$_]) }) -join '  ').TrimEnd() }
    }
}
function LocalT($unix) { '{0:dd.MM HH:mm}' -f [DateTimeOffset]::FromUnixTimeSeconds([long]$unix).LocalDateTime }

$script:latest = $null
function Get-Latest {
    if (-not $script:latest) {
        $p = Join-Path $dataDir 'latest.json'
        if (-not (Test-Path $p)) { throw 'No latest.json - run fetch-ah.ps1 first.' }
        $script:latest = Get-Content $p -Raw | ConvertFrom-Json
    }
    $script:latest
}
function Get-Mkt($id) { (Get-Latest).items.PSObject.Properties[[string]$id].Value }

$script:index = $null
function Get-Index {
    if ($null -eq $script:index) {
        $script:index = @{}
        if (Test-Path $indexPath) {
            foreach ($p in (Get-Content $indexPath -Raw | ConvertFrom-Json).PSObject.Properties) { $script:index[$p.Name] = $p.Value }
        } elseif ($Command -ne 'index' -and (Test-Path (Join-Path $dataDir 'latest.json'))) {
            # first use on a fresh install: build the index now
            Write-Host 'No item index yet - building it once (about a minute)...'
            Update-Index | ForEach-Object { Write-Host $_ }
        }
    }
    $script:index
}
function Name($id) { $e = (Get-Index)[[string]$id]; if ($e -and $e.n) { $e.n } else { "#$id" } }

function Resolve-Item([string]$q) {
    if ($q -match '^\d+$') { return @([int]$q) }
    $idx = Get-Index
    if ($idx.Count -eq 0) { throw "No item index - run: ah.ps1 index" }
    $exact = @($idx.Keys | Where-Object { $idx[$_].n -and $idx[$_].n -eq $q })
    if ($exact.Count) { return @($exact | ForEach-Object { [int]$_ }) }
    $part = @($idx.Keys | Where-Object { $idx[$_].n -and $idx[$_].n -like "*$q*" })
    if ($part.Count -eq 1) { return @([int]$part[0]) }
    if ($part.Count -eq 0) { throw "no item matches '$q' (try: ah.ps1 find <part of name>)" }
    # short hint: items currently on the AH first (by qty), then the rest
    $ranked = $part | Sort-Object @{ e = { $m = Get-Mkt $_; if ($m) { [int]$m.q } else { -1 } }; Descending = $true }, @{ e = { $idx[$_].n.Length } }
    $list = ($ranked | Select-Object -First 6 | ForEach-Object { "$_ $($idx[$_].n)" }) -join '; '
    $more = if ($part.Count -gt 6) { "; +$($part.Count - 6) more" } else { '' }
    throw "'$q' is ambiguous: $list$more - use an id or the exact name"
}

# hourly history rows for given ids: returns hashtable id -> list of [time,min,p25,med,qty,listings]
function Get-HourlyRows([int[]]$ids, [int]$days) {
    $want = @{}; foreach ($i in $ids) { $want[[string]$i] = New-Object System.Collections.Generic.List[object] }
    $cut = (Get-Date).Date.AddDays(-$days)
    foreach ($f in (Get-ChildItem $hourDir -Filter '*.csv' -ErrorAction SilentlyContinue | Where-Object { [datetime]::ParseExact($_.BaseName, 'yyyy-MM-dd', $null) -ge $cut } | Sort-Object Name)) {
        foreach ($line in [IO.File]::ReadLines($f.FullName)) {
            $c1 = $line.IndexOf(','); if ($c1 -lt 0) { continue }
            $c2 = $line.IndexOf(',', $c1 + 1); if ($c2 -lt 0) { continue }
            $id = $line.Substring($c1 + 1, $c2 - $c1 - 1)
            if ($want.ContainsKey($id)) { $want[$id].Add($line.Split(',')) }
        }
    }
    $want
}

# all items at one snapshot time closest to $target (unix): id -> [min,p25,med,qty,listings]
function Get-SnapshotAt([long]$target) {
    $files = Get-ChildItem $hourDir -Filter '*.csv' -ErrorAction SilentlyContinue | Sort-Object Name
    $times = New-Object System.Collections.Generic.HashSet[long]
    foreach ($f in $files) { foreach ($line in [IO.File]::ReadLines($f.FullName)) { $c = $line.IndexOf(','); if ($c -gt 0 -and $line[0] -ne 't') { [void]$times.Add([long]$line.Substring(0, $c)) } } }
    if ($times.Count -eq 0) { return $null }
    $best = $times | Sort-Object { [Math]::Abs($_ - $target) } | Select-Object -First 1
    $prefix = "$best,"; $res = @{}
    foreach ($f in $files) { foreach ($line in [IO.File]::ReadLines($f.FullName)) { if ($line.StartsWith($prefix)) { $p = $line.Split(','); $res[$p[1]] = $p } } }
    @{ time = $best; items = $res }
}

function Read-GzText($path) {
    $fs = [IO.File]::OpenRead($path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
    $sr = New-Object IO.StreamReader($gz)
    try { $sr.ReadToEnd() } finally { $sr.Dispose() }
}

# ---------------- index ----------------
function Update-Index {
    $api = Get-Content ([Environment]::ExpandEnvironmentVariables($cfg.apiConfig)) -Raw | ConvertFrom-Json
    $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($api.id):$($api.secret)"))
    $tok = (Invoke-RestMethod -Method Post -Uri 'https://oauth.battle.net/token' -Headers @{ Authorization = "Basic $pair" } -Body @{ grant_type = 'client_credentials' }).access_token
    $hdr = @{ Authorization = "Bearer $tok" }
    $ns = $api.namespace -replace '^dynamic-', 'static-'
    $idx = Get-Index
    # ids we care about: everything in the latest snapshot + CraftAdvisor items
    $need = New-Object System.Collections.Generic.HashSet[int]
    foreach ($p in (Get-Latest).items.PSObject.Properties) { [void]$need.Add([int]$p.Name) }
    $wow = [Environment]::ExpandEnvironmentVariables([string]$cfg.wowPath)
    if ($wow) {
        $ca = Get-ChildItem (Join-Path $wow 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($ca) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($ca.FullName), '\[(\d+)\] = \{')) { [void]$need.Add([int]$m.Groups[1].Value) } }
    }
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
                    if ($cur -and $cur.n -and $cur.src -ne 'game') { continue }   # keep what we have
                    $idx[$k] = [ordered]@{ n = $d.name.en_US; q = $d.quality.type; c = $d.item_class.name.en_US; s = $d.item_subclass.name.en_US
                        sell = $d.sell_price; buy = $d.purchase_price; lvl = $d.level; src = $src }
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
    $a1 = Search-Ranges $ns 'forever' $m0
    $a2 = Search-Ranges ($ns -replace 'forever', 'classic1x') 'classic' (Get-Missing)
    # some items are missing from the search index but answer a direct lookup
    $a2b = 0; $direct = Get-Missing; $k = 0
    foreach ($id in $direct) {
        $k++; if ($k % 50 -eq 0) { Write-Progress -Activity 'item index (direct lookups)' -Status "$k / $($direct.Count)" -PercentComplete (100 * $k / $direct.Count) }
        foreach ($pair2 in @(@($ns, 'forever'), @(($ns -replace 'forever', 'classic1x'), 'classic'))) {
            try {
                $d = Invoke-RestMethod -Uri "https://$($api.region).api.blizzard.com/data/wow/item/$($id)?namespace=$($pair2[0])" -Headers $hdr
                $idx[[string]$id] = [ordered]@{ n = $d.name.en_US; q = $d.quality.type; c = $d.item_class.name.en_US; s = $d.item_subclass.name.en_US
                    sell = $d.sell_price; buy = $d.purchase_price; lvl = $d.level; src = $pair2[1] }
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
    foreach ($id in $left) { $idx[[string]$id] = [ordered]@{ n = $null; miss = 1 } }
    $idx | ConvertTo-Json -Depth 3 -Compress | Set-Content $indexPath -Encoding UTF8
    Write-Output "index: named $a1 from Forever API, $a2 from Classic API, $a3 from game data; $($left.Count) still unknown (new Forever items - names appear after an in-game 'Scan market')"
}

# ---------------- commands ----------------
# errors: one short line, no PowerShell stack trace (saves tokens), exit code 1
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }

switch ($Command) {
    'index' { Update-Index }

    'find' {
        $q = ($Args2 -join ' '); if (-not $q) { throw 'Usage: ah.ps1 find <text>' }
        $idx = Get-Index; if ($idx.Count -eq 0) { throw 'No item index - run: ah.ps1 index' }
        $hits = @($idx.Keys | Where-Object { $idx[$_].n -like "*$q*" })
        $rows = foreach ($id in $hits) { $m = Get-Mkt $id; $e = $idx[$id]
            [pscustomobject]@{ id = [int]$id; name = $e.n; class = "$($e.c)/$($e.s)"; min = if ($m) { Fmt $m.min } else { '-' }; qty = if ($m) { $m.q } else { 0 }; listings = if ($m) { $m.n } else { 0 } } }
        "$($hits.Count) matches (listed first, by qty):"
        $rows | Sort-Object @{ e = { $_.qty }; Descending = $true }, name | Select-Object -First $Top | Out-Rows
    }

    'price' {
        if (-not $Args2) { throw 'Usage: ah.ps1 price <item> [<item> ...]' }
        # resolve each query separately: one bad name must not hide the others
        $ids = @(); $problems = @()
        foreach ($a in $Args2) {
            $parts = if ($a -match '^[\d,\s]+$') { $a -split '[,\s]+' } else { $a -split ',' }   # "1,2 3" or "Name A,Name B"
            foreach ($x in $parts) { if ($x.Trim()) {
                try { $ids += Resolve-Item $x.Trim() } catch { $problems += "  ? $($_.Exception.Message)" } } } }
        if ($ids.Count -eq 0) { $problems; break }
        $L = Get-Latest; $now = [long]$L.snapshotUnix
        $hist = Get-HourlyRows $ids 2
        "snapshot $(LocalT $now) local"
        $rows = foreach ($id in $ids) {
            $m = Get-Mkt $id; $h = $hist[[string]$id]
            $h1 = $h | Where-Object { [long]$_[0] -le $now - 3000 } | Select-Object -Last 1
            $h24 = $h | Where-Object { [long]$_[0] -le $now - 23 * 3600 } | Select-Object -Last 1
            $e = (Get-Index)[[string]$id]
            [pscustomobject]@{
                id = $id; name = Name $id
                min = if ($m) { Fmt $m.min } else { 'not listed' }; p25 = if ($m) { Fmt $m.p25 } else { '' }; med = if ($m) { Fmt $m.med } else { '' }
                qty = if ($m) { $m.q } else { 0 }; lots = if ($m) { $m.n } else { 0 }
                'min1h' = if ($m -and $h1) { Pct $m.min $h1[2] } else { '' }; 'qty1h' = if ($m -and $h1) { Pct $m.q $h1[5] } else { '' }
                'min24h' = if ($m -and $h24) { Pct $m.min $h24[2] } else { 'n/a' }; 'qty24h' = if ($m -and $h24) { Pct $m.q $h24[5] } else { 'n/a' }
                vendor = if ($e -and $null -ne $e.sell) { (Fmt $e.sell) + $(if ($e.src -eq 'classic') { '*' } else { '' }) } else { '?' }
            } }
        $rows | Out-Rows
        if ($problems) { 'not resolved:'; $problems }
    }

    'history' {
        $id = (Resolve-Item ($Args2 -join ' '))[0]
        "$(Name $id) ($id) - local time"
        if ($Days -gt [int]$cfg.historyHourlyDays) {
            $d = Get-ChildItem $dayDir -Filter '*.csv' -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line.Split(',') }
            if ($d) { 'daily (date min medAvg qtyAvg listingsAvg):'; $d | Select-Object -Last $Days | ForEach-Object { '  {0}  {1,8}  {2,8}  {3,7}  {4,5}' -f $_[0], (Fmt $_[2]), (Fmt $_[3]), $_[4], $_[5] } }
        }
        $h = (Get-HourlyRows @($id) $Days)[[string]$id]
        'hourly (time min p25 med qty listings):'
        $h | ForEach-Object { '  {0}  {1,8}  {2,8}  {3,8}  {4,7}  {5,5}' -f (LocalT $_[0]), (Fmt $_[2]), (Fmt $_[3]), (Fmt $_[4]), $_[5], $_[6] }
    }

    'lots' {
        $id = (Resolve-Item ($Args2 -join ' '))[0]
        $rawDir = Join-Path $dataDir 'raw'
        $rows = New-Object System.Collections.Generic.List[object]; $snap = ''
        foreach ($ep in 'commodities', 'items') {
            $f = Get-ChildItem $rawDir -Filter "*Z_$ep.json.gz" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
            if (-not $f) { continue }; $snap = $f.Name.Substring(0, 16)
            $txt = Read-GzText $f.FullName
            $needle = '"item":{"id":' + $id
            $pos = 0
            while (($pos = $txt.IndexOf($needle, $pos)) -ge 0) {
                $after = $txt[$pos + $needle.Length]
                if ($after -ne ',' -and $after -ne '}') { $pos++; continue }   # 2318 vs 23180
                $start = $txt.LastIndexOf('{"id":', $pos)
                $tl = $txt.IndexOf('"time_left":"', $pos); $end = $txt.IndexOf('"', $tl + 13)
                $chunk = $txt.Substring($start, $end - $start + 1)
                $q = [int]([regex]::Match($chunk, '"quantity":(\d+)').Groups[1].Value)
                $up = [regex]::Match($chunk, '"unit_price":(\d+)'); $bo = [regex]::Match($chunk, '"buyout":(\d+)'); $bid = [regex]::Match($chunk, '"bid":(\d+)')
                $unit = if ($up.Success) { [double]$up.Groups[1].Value } elseif ($bo.Success) { [double]$bo.Groups[1].Value / $q } else { $null }
                $rows.Add([pscustomobject]@{ auction = [long]([regex]::Match($chunk, '^\{"id":(\d+)').Groups[1].Value); qty = $q; unit = $unit
                    bidOnly = (-not $up.Success -and -not $bo.Success); bid = if ($bid.Success) { [double]$bid.Groups[1].Value } else { $null }
                    timeLeft = $txt.Substring($tl + 13, $end - $tl - 13) })
                $pos = $end
            }
        }
        $tq = ($rows | Measure-Object qty -Sum).Sum
        "$(Name $id) ($id): $($rows.Count) auctions, $tq units, raw snapshot ${snap}Z (UTC). Cheapest first:"
        $rows | Sort-Object @{ e = { if ($null -eq $_.unit) { 1e15 } else { $_.unit } } } | Select-Object -First $Top auction, qty,
            @{ n = 'unit'; e = { if ($_.bidOnly) { 'bid ' + (Fmt ($_.bid / $_.qty)) } else { Fmt $_.unit } } }, timeLeft | Out-Rows
    }

    'sales' {
        # estimates written by collector\diff-ah.ps1 (see the header of that file for the rules)
        $sDir = Join-Path $dataDir 'history\sales'
        $files = @(Get-ChildItem $sDir -Filter '*.csv' -ErrorAction SilentlyContinue | Sort-Object Name)
        if (-not $files) { throw 'No sales data yet - it needs two API snapshots (fetch-ah.ps1 runs diff-ah.ps1).' }
        $legend = 'sold = most likely bought (estimate; certain = commodity lot shrank); cancel = vanished early while a cheaper lot stayed; ended = vanished near expiry (expired or sold); new = units posted'
        if ($Args2) {
            $id = (Resolve-Item ($Args2 -join ' '))[0]
            $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Days * 86400
            $times = @{}; $mine = @{}
            foreach ($f in $files) { foreach ($line in [IO.File]::ReadLines($f.FullName)) {
                $c1 = $line.IndexOf(','); if ($c1 -lt 1 -or $line[0] -eq 't') { continue }
                $t = [long]$line.Substring(0, $c1); if ($t -lt $cut) { continue }
                $hr = [long]([math]::Floor($t / 3600)); $times[$hr] = $t
                $c2 = $line.IndexOf(',', $c1 + 1)
                if ($line.Substring($c1 + 1, $c2 - $c1 - 1) -eq [string]$id) { $mine[$hr] = $line.Split(',') } } }
            "$(Name $id) ($id): estimated sales per snapshot, local time. $legend"
            if ($Days -gt [int]$cfg.historyHourlyDays) {
                $d = Get-ChildItem (Join-Path $dataDir 'history\sales-daily') -Filter '*.csv' -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line.Split(',') }
                if ($d) { 'daily:'; $d | Select-Object -Last $Days | ForEach-Object { [pscustomobject][ordered]@{ date = $_[0]; sold = [double]$_[2]
                    avg = if ([double]$_[2]) { Fmt ([double]$_[3] / [double]$_[2]) } else { '' }; certain = $_[4]; cancel = $_[5]; ended = $_[6]; new = $_[7] } } | Out-Rows } }
            $tot = New-Object double[] 6
            $rows = foreach ($hr in ($times.Keys | Sort-Object)) { $v = $mine[$hr]
                if ($v) { for ($k = 0; $k -lt 6; $k++) { $tot[$k] += [double]$v[3 + $k] } }
                [pscustomobject][ordered]@{ time = LocalT $times[$hr]; sold = if ($v) { [double]$v[3] } else { 0 }
                    avg = if ($v -and [double]$v[3]) { Fmt ([double]$v[4] / [double]$v[3]) } else { '' }
                    certain = if ($v) { [double]$v[5] } else { 0 }; cancel = if ($v) { [double]$v[6] } else { 0 }
                    ended = if ($v) { [double]$v[7] } else { 0 }; new = if ($v) { [double]$v[8] } else { 0 } } }
            $rows | Out-Rows
            $m = Get-Mkt $id
            "total over $($times.Count) snapshot(s): sold ~$($tot[0])" + $(if ($tot[0]) { " at avg $(Fmt ($tot[1] / $tot[0]))" } else { '' }) +
                ", certain $($tot[2]), cancelled $($tot[3]), ended $($tot[4]), posted $($tot[5]); listed now: " + $(if ($m) { "$($m.q) at min $(Fmt $m.min)" } else { 'none' })
        } else {
            $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Hours * 3600 - 600
            $agg = @{}; $times = @{}
            foreach ($f in ($files | Select-Object -Last ([math]::Ceiling($Hours / 24) + 1))) { foreach ($line in [IO.File]::ReadLines($f.FullName)) {
                if ($line[0] -eq 't') { continue }; $v = $line.Split(','); if ([long]$v[0] -lt $cut) { continue }
                $times[[math]::Floor([long]$v[0] / 3600)] = 1
                $a = $agg[$v[1]]; if (-not $a) { $a = New-Object double[] 5; $agg[$v[1]] = $a }
                $a[0] += [double]$v[3]; $a[1] += [double]$v[4]; $a[2] += [double]$v[5]; $a[3] += [double]$v[6]; $a[4] += [double]$v[8] } }
            $cls = if ($Class) { Get-Index } else { $null }
            "Top items by estimated sold value over the last $Hours h ($($times.Count) snapshot(s))$(if ($Class) { ", class ~ $Class" }). $legend"
            $agg.Keys | Where-Object { $agg[$_][0] -gt 0 -and (-not $Class -or ($cls[$_] -and "$($cls[$_].c)/$($cls[$_].s)" -like "*$Class*")) } |
                Sort-Object { $agg[$_][1] } -Descending | Select-Object -First $Top | ForEach-Object { $a = $agg[$_]; $m = Get-Mkt $_
                    [pscustomobject][ordered]@{ id = [int]$_; name = Name $_; sold = $a[0]; avg = Fmt ($a[1] / $a[0]); value = Fmt $a[1]; certain = $a[2]; cancel = $a[3]; posted = $a[4]
                        listed = if ($m) { $m.q } else { 0 }; min = if ($m) { Fmt $m.min } else { '-' } } } | Out-Rows
        }
    }

    'movers' {
        $L = Get-Latest; $now = [long]$L.snapshotUnix
        $old = Get-SnapshotAt ($now - $Hours * 3600)
        if (-not $old -or $old.time -eq $now) { "Not enough history for $Hours h yet (need an older snapshot)."; break }
        "Changes $(LocalT $old.time) -> $(LocalT $now) local, ranked by p25 (robust to single odd lots);"
        "only markets worth >= $(Fmt $MinValue) (med x qty) with >= 5 listings at both times"
        $rows = foreach ($p in $L.items.PSObject.Properties) {
            $m = $p.Value; $o = $old.items[$p.Name]
            if (-not $o -or [double]$o[3] -le 0) { continue }
            if ([double]$m.med * [double]$m.q -lt $MinValue -or [int]$m.n -lt 5 -or [int]$o[6] -lt 5) { continue }
            [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; p25Old = [double]$o[3]; p25 = [double]$m.p25; minOld = [double]$o[2]; min = [double]$m.min
                qtyOld = [int]$o[5]; qty = [int]$m.q; d = ([double]$m.p25 - [double]$o[3]) / [double]$o[3] }
        }
        $fmt = { $_ | Select-Object id, name, @{ n = 'p25'; e = { "$(Fmt $_.p25Old) -> $(Fmt $_.p25)" } }, @{ n = 'dP25'; e = { '{0:+0;-0}%' -f ($_.d * 100) } },
            @{ n = 'min'; e = { "$(Fmt $_.minOld) -> $(Fmt $_.min)" } }, @{ n = 'qty'; e = { "$($_.qtyOld) -> $($_.qty)" } } }
        'UP:'; $rows | Where-Object { $_.d -gt 0 } | Sort-Object d -Descending | Select-Object -First ([Math]::Ceiling($Top / 2)) | ForEach-Object $fmt | Out-Rows
        'DOWN:'; $rows | Where-Object { $_.d -lt 0 } | Sort-Object d | Select-Object -First ([Math]::Ceiling($Top / 2)) | ForEach-Object $fmt | Out-Rows
    }

    'deals' {
        $L = Get-Latest; $idx = Get-Index
        if ($idx.Count -eq 0) { throw 'No item index - run: ah.ps1 index' }
        "snapshot $(LocalT $L.snapshotUnix) local. Buy-and-vendor = units listed below vendor sell price (profit after buying, no AH cut)."
        $vend = foreach ($p in $L.items.PSObject.Properties) {
            $e = $idx[$p.Name]; if (-not $e -or -not $e.sell) { continue }
            $sell = [double]$e.sell; $units = 0; $profit = 0
            foreach ($lv in ($p.Value.ladder -split ',')) { $pq = $lv.Split(':'); if ([double]$pq[0] -lt $sell) { $units += [int]$pq[1]; $profit += ([double]$sell - [double]$pq[0]) * [int]$pq[1] } }
            if ($units -gt 0) { [pscustomobject]@{ id = [int]$p.Name; name = $e.n; min = Fmt $p.Value.min; vendor = Fmt $sell; units = $units; profit = $profit } }
        }
        $vend | Sort-Object profit -Descending | Select-Object -First $Top id, name, min, vendor, units, @{ n = 'profit'; e = { Fmt $_.profit } } | Out-Rows
        'Cheap lots: min < 60% of p25 (possible underpriced listings or a single dumped lot):'
        $cheap = foreach ($p in $L.items.PSObject.Properties) { $m = $p.Value
            if ($m.n -ge 3 -and [double]$m.p25 -gt 0 -and [double]$m.min -lt 0.6 * [double]$m.p25) {
                $first = ($m.ladder -split ',')[0].Split(':')
                [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; min = Fmt $m.min; p25 = Fmt $m.p25; med = Fmt $m.med; qtyAtMin = [int]$first[1]; gain = ([double]$m.p25 * 0.95 - [double]$m.min) * [int]$first[1] } } }
        $cheap | Sort-Object gain -Descending | Select-Object -First $Top id, name, min, p25, med, qtyAtMin, @{ n = 'resell@p25'; e = { Fmt $_.gain } } | Out-Rows
    }

    'top' {
        $L = Get-Latest; $idx = Get-Index
        $rows = foreach ($p in $L.items.PSObject.Properties) { $m = $p.Value; $e = $idx[$p.Name]
            if ($Class -and -not ($e -and ("$($e.c)/$($e.s)" -like "*$Class*"))) { continue }
            [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; class = if ($e) { "$($e.c)/$($e.s)" } else { '?' }; min = [double]$m.min; med = [double]$m.med; qty = [int]$m.q; listings = [int]$m.n; value = [double]$m.med * [int]$m.q } }
        "snapshot $(LocalT $L.snapshotUnix) local; by $By$(if ($Class) { ", class ~ $Class" })"
        $rows | Sort-Object $By -Descending | Select-Object -First $Top id, name, class, @{ n = 'min'; e = { Fmt $_.min } }, @{ n = 'median'; e = { Fmt $_.med } }, qty, listings, @{ n = 'value~'; e = { Fmt $_.value } } | Out-Rows
    }

    default {
        foreach ($l in (Get-Content $PSCommandPath | Select-Object -Skip 1)) { if ($l -notmatch '^#') { break }; $l -replace '^# ?', '' }
    }
}
