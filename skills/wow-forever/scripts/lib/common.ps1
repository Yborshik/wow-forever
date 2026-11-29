# common.ps1 - helpers shared by every script of the wow-forever skill.
# Dot-source it:  . (Join-Path $PSScriptRoot '..\lib\common.ps1')
# Keep this file ASCII-only (see docs\dev.md).

$WfLibDir = $PSScriptRoot

# Share of the buyout the seller keeps after the auction house cut (5%).
$AhKeep = 0.95

# settings.json with every missing key filled in from settings.template.json, so a settings file
# created by an older version keeps working. wowPath / apiConfig / dataDir come back expanded.
function Get-WfSettings([string]$Path) {
    if (-not (Test-Path $Path)) { throw "No settings at $Path - run setup first (scripts\setup\setup.ps1)." }
    $cfg = Get-Content $Path -Raw | ConvertFrom-Json
    # settings from before dataSource existed (1.6.0): whoever has their own API key keeps collecting locally;
    # the template default (cloud) applies to everyone else
    if (-not $cfg.PSObject.Properties['dataSource'] -and $cfg.apiConfig -and (Test-Path ([Environment]::ExpandEnvironmentVariables([string]$cfg.apiConfig)))) {
        $cfg | Add-Member -NotePropertyName dataSource -NotePropertyValue 'local'
    }
    $tplPath = Join-Path $WfLibDir '..\setup\settings.template.json'
    if (Test-Path $tplPath) {
        $tpl = Get-Content $tplPath -Raw | ConvertFrom-Json
        foreach ($p in $tpl.PSObject.Properties) {
            if ($p.Name -like '_*') { continue }
            $cur = $cfg.PSObject.Properties[$p.Name]
            if (-not $cur -or $null -eq $cur.Value) { $cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force; continue }
            if ($p.Value -is [System.Management.Automation.PSCustomObject] -and $cur.Value -is [System.Management.Automation.PSCustomObject]) {
                foreach ($q in $p.Value.PSObject.Properties) {
                    if ($q.Name -like '_*') { continue }
                    if (-not $cur.Value.PSObject.Properties[$q.Name]) { $cur.Value | Add-Member -NotePropertyName $q.Name -NotePropertyValue $q.Value }
                }
            }
        }
    }
    foreach ($k in 'wowPath', 'apiConfig', 'dataDir') { $cfg.$k = [Environment]::ExpandEnvironmentVariables([string]$cfg.$k) }
    $cfg
}

# Snapshot time (unix) of dataDir\latest.json, 0 when there is none. Reads only the header (the file is ~1 MB).
function Get-WfSnapshotUnix([string]$DataDir) {
    $p = Join-Path $DataDir 'latest.json'
    if (-not (Test-Path $p)) { return 0 }
    $sr = New-Object IO.StreamReader($p)
    try { $buf = New-Object char[] 400; $n = $sr.Read($buf, 0, 400); $head = New-Object string($buf, 0, $n) } finally { $sr.Dispose() }
    $m = [regex]::Match($head, '"snapshotUnix":\s*(\d+)')
    if ($m.Success) { [long]$m.Groups[1].Value } else { 0 }
}

# One writer at a time for the collector (ah-watch and an "analyze -Refresh" can start fetch-ah together,
# and both would append the same snapshot to history and sales). Named mutex, per Windows session;
# re-entrant for the same thread, so fetch-ah -> diff-ah in one process is fine. Released when the process
# ends even without Exit-WfLock (the next one gets AbandonedMutexException, which counts as acquired).
function Enter-WfLock([string]$Name = 'wow-forever-collector', [int]$TimeoutSec = 600) {
    $m = New-Object System.Threading.Mutex($false, "Local\$Name")
    try { $got = $m.WaitOne([TimeSpan]::FromSeconds($TimeoutSec)) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    if (-not $got) { $m.Dispose(); throw "another collector run has held the lock for over $TimeoutSec s - try again later" }
    $m
}
function Exit-WfLock($Lock) { if ($Lock) { try { $Lock.ReleaseMutex() } catch { }; $Lock.Dispose() } }

# Battle.net API credentials file (never print its secret).
function Get-BnetApi($cfg) {
    if (-not (Test-Path $cfg.apiConfig)) { throw "No Battle.net API credentials at $($cfg.apiConfig) - a human runs setup.cmd -ApiOnly." }
    Get-Content $cfg.apiConfig -Raw | ConvertFrom-Json
}
function Get-BnetToken($api) {
    $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($api.id):$($api.secret)"))
    (Invoke-RestMethod -Method Post -Uri 'https://oauth.battle.net/token' -Headers @{ Authorization = "Basic $pair" } -Body @{ grant_type = 'client_credentials' }).access_token
}

# Newest CraftAdvisor SavedVariables file of any account (FileInfo), or $null.
function Find-CraftAdvisorFile([string]$WowPath) {
    if (-not $WowPath) { return $null }
    Get-ChildItem (Join-Path $WowPath 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

# ---------- Lua SavedVariables parser (compiled C#; ~100x faster than a char-by-char PowerShell loop) ----------
# Tables become case-insensitive OrderedDictionary (like [ordered]@{}) with string keys; array parts get
# keys "1","2",...; numbers are [double], plus strings, booleans and $null.
if (-not ('WfLua' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Text; using System.Globalization; using System.Collections.Specialized;
public static class WfLua {
    public static object ParseVar(string s, string name) {
        var m = System.Text.RegularExpressions.Regex.Match(s, "(?m)^\\s*" + System.Text.RegularExpressions.Regex.Escape(name) + "\\s*=\\s*");
        if (!m.Success) return null;
        int i = m.Index + m.Length; return Val(s, ref i);
    }
    static void Ws(string s, ref int i) {
        while (i < s.Length) {
            char c = s[i];
            if (char.IsWhiteSpace(c) || c == ',' || c == ';') i++;
            else if (c == '-' && i + 1 < s.Length && s[i + 1] == '-') { while (i < s.Length && s[i] != '\n') i++; }
            else break;
        }
    }
    static string Str(string s, ref int i) {
        char q = s[i++]; var sb = new StringBuilder();
        while (i < s.Length) {
            char c = s[i];
            if (c == q) { i++; break; }
            if (c != '\\') { sb.Append(c); i++; continue; }
            char n = s[i + 1]; i += 2;
            switch (n) {
                case 'n': sb.Append('\n'); break;
                case 't': sb.Append('\t'); break;
                case 'r': sb.Append('\r'); break;
                case '\n': sb.Append('\n'); break;
                default:
                    if (char.IsDigit(n)) {   // \ddd decimal byte
                        int v = n - '0', k = 1;
                        while (k < 3 && i < s.Length && char.IsDigit(s[i])) { v = v * 10 + (s[i] - '0'); i++; k++; }
                        sb.Append((char)v);
                    } else sb.Append(n);
                    break;
            }
        }
        return sb.ToString();
    }
    static object Val(string s, ref int i) {
        Ws(s, ref i);
        if (i >= s.Length) throw new FormatException("unexpected end of file");
        char c = s[i];
        if (c == '{') return Table(s, ref i);
        if (c == '"' || c == '\'') return Str(s, ref i);
        int st = i;
        while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '.' || s[i] == '-' || s[i] == '+')) i++;
        string w = s.Substring(st, i - st);
        if (w == "true") return true; if (w == "false") return false; if (w == "nil") return null;
        double d;
        if (w.Length > 0 && double.TryParse(w, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
        throw new FormatException("bad Lua value '" + w + "' at offset " + st);
    }
    static OrderedDictionary Table(string s, ref int i) {
        i++; var t = new OrderedDictionary(StringComparer.OrdinalIgnoreCase); int arr = 1;
        while (true) {
            Ws(s, ref i);
            if (i >= s.Length) throw new FormatException("unclosed table");
            char c = s[i];
            if (c == '}') { i++; return t; }
            if (c == '[') {
                i++; Ws(s, ref i);
                object k = Val(s, ref i);
                string key = k is double ? ((long)Math.Round((double)k)).ToString(CultureInfo.InvariantCulture) : Convert.ToString(k, CultureInfo.InvariantCulture);
                Ws(s, ref i); i++;   // ']'
                Ws(s, ref i); i++;   // '='
                t[key] = Val(s, ref i);
            } else {
                t[arr.ToString(CultureInfo.InvariantCulture)] = Val(s, ref i); arr++;
            }
        }
    }
}
'@
}
# Parses one global (e.g. CraftAdvisorDB) out of a SavedVariables file; $null if it isn't there.
function Read-LuaSavedVar([string]$Path, [string]$Name) { [WfLua]::ParseVar([IO.File]::ReadAllText($Path), $Name) }

# ---------- archive of in-game market scans ----------
# The addon keeps only its last few scans (market.latest + market.older). Every scan found there is
# written once into <dataDir>\game-scans\:
#   scans\<yyyy-MM-ddTHH-mm-ss>.tsv.gz          the full scan: item, name, n, q, s, min, p25, med, ladder, sellers
#   scans\<yyyy-MM-ddTHH-mm-ss>-sellers.tsv.gz  per-seller totals (only when seller names were saved)
#   items-<yyyy-MM>.csv     time,item,min,p25,med,qty,listings,sellers   one line per item per scan (price history)
#   sellers-<yyyy-MM>.csv   time,seller,listings,qty,value,items         one line per seller per scan
# Full scan files are kept gameScanDays, the monthly CSVs historyDailyDays. Returns status lines.
function Write-GzipText([string]$Path, [string]$Text) {
    $fs = [IO.File]::Create($Path)
    try { $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Compress)
        $b = [Text.Encoding]::UTF8.GetBytes($Text); $gz.Write($b, 0, $b.Length); $gz.Dispose() } finally { $fs.Dispose() }
}
function Get-GameScanDir([string]$DataDir) { Join-Path $DataDir 'game-scans' }
function Save-GameScans($Db, $Cfg) {
    $m = $Db['market']; if (-not $m) { return }
    $scans = @(); if ($m['older']) { $scans += @($m['older'].Values) }; if ($m['latest']) { $scans += , $m['latest'] }
    $dir = Get-GameScanDir $Cfg.dataDir; $sdir = Join-Path $dir 'scans'
    New-Item -ItemType Directory -Force -Path $sdir | Out-Null
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $cut = [DateTimeOffset]::UtcNow.AddDays(-[double]$Cfg.gameScanDays).ToUnixTimeSeconds()
    $donePath = Join-Path $dir 'archived.txt'   # unix times of scans already archived, one per line
    $done = @{}; if (Test-Path $donePath) { foreach ($l in [IO.File]::ReadAllLines($donePath)) { if ($l) { $done[$l.Trim()] = $true } } }
    foreach ($sc in $scans) {
        $t = [long]$sc['time']; if (-not $t -or -not $sc['items'] -or $done["$t"]) { continue }
        $stamp = [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString('yyyy-MM-ddTHH-mm-ss')
        $file = Join-Path $sdir "$stamp.tsv.gz"
        $its = $sc['items']; $sel = $sc['sellers']
        $full = New-Object Text.StringBuilder; $hist = New-Object Text.StringBuilder
        [void]$full.AppendLine("item`tname`tn`tq`ts`tmin`tp25`tmed`tladder`tsellers")
        foreach ($id in $its.Keys) { $v = $its[$id]
            $c = foreach ($k in 'n', 'q', 's', 'min', 'p25', 'med') { if ($null -eq $v[$k]) { '' } else { ([double]$v[$k]).ToString($inv) } }
            [void]$full.AppendLine(("{0}`t{1}`t{2}`t{3}`t{4}" -f $id, ([string]$v['name'] -replace '[\t\r\n]', ' '), ($c -join "`t"), $v['ladder'], $v['sellers']))
            [void]$hist.AppendLine(("{0},{1},{2},{3},{4},{5},{6},{7}" -f $t, $id, $c[3], $c[4], $c[5], $c[1], $c[0], $c[2])) }
        $month = [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString('yyyy-MM')
        if ($t -ge $cut) { Write-GzipText $file $full.ToString() }   # older than gameScanDays: history lines only
        $hf = Join-Path $dir "items-$month.csv"
        if (-not (Test-Path $hf)) { Set-Content $hf 'time,item,min,p25,med,qty,listings,sellers' -Encoding ASCII }
        [IO.File]::AppendAllText($hf, $hist.ToString())
        if ($sel -and $sel.Count) {
            $sf = New-Object Text.StringBuilder; $sh = New-Object Text.StringBuilder
            [void]$sf.AppendLine("seller`tlistings`tqty`tvalue`titems")
            foreach ($n in $sel.Keys) { $g = $sel[$n]
                $c = foreach ($k in 'listings', 'qty', 'value', 'items') { ([Math]::Round([double]$g[$k])).ToString($inv) }
                [void]$sf.AppendLine("$n`t$($c -join "`t")"); [void]$sh.AppendLine("$t,$n,$($c -join ',')") }
            if ($t -ge $cut) { Write-GzipText (Join-Path $sdir "$stamp-sellers.tsv.gz") $sf.ToString() }
            $shf = Join-Path $dir "sellers-$month.csv"
            if (-not (Test-Path $shf)) { Set-Content $shf 'time,seller,listings,qty,value,items' -Encoding UTF8 }
            [IO.File]::AppendAllText($shf, $sh.ToString(), (New-Object Text.UTF8Encoding($false)))
        }
        [IO.File]::AppendAllText($donePath, "$t`r`n")
        "game scan archived: $stamp ($($its.Count) items$(if ($sel) { ", $($sel.Count) sellers" }))"
    }
    # retention: full scans gameScanDays, monthly CSVs historyDailyDays
    $old = (Get-Date).AddDays(-[double]$Cfg.gameScanDays)
    Get-ChildItem $sdir -Filter '*.gz' | Where-Object { $_.LastWriteTime -lt $old } | Remove-Item -Force
    $mcut = (Get-Date).AddDays(-[double]$Cfg.historyDailyDays)
    Get-ChildItem $dir -Filter '*-????-??.csv' | Where-Object { [datetime]::ParseExact($_.BaseName.Substring($_.BaseName.Length - 7), 'yyyy-MM', $null).AddMonths(1) -lt $mcut } |
        ForEach-Object { Remove-Item $_.FullName -Force; "game scan history pruned: $($_.Name)" }
}

function Read-GzipFile([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
    $sr = New-Object IO.StreamReader($gz, [Text.Encoding]::UTF8)
    try { $sr.ReadToEnd() } finally { $sr.Dispose() }
}

# Mastercraft recipe catalog (Interface\AddOns\Mastercraft, generated from Wowhead Forever; see reference.md):
#   .recipes[profession][name] = @{ name; s = skill to learn; t = source type; w = where; d = details; i = spell id;
#                                   p = recipe item; q = alt recipe items (ids; the file has "item:skill"); o = output; n = made; r = reagents "id:qty,..." }
#   .skillup[spell id] = int[4] { orange, yellow, green, grey } (the skill it turns that colour at; 0 = skips it)
# $null when the addon is not installed.
function Read-MastercraftData([string]$WowPath) {
    $dir = Join-Path $WowPath 'Interface\AddOns\Mastercraft'
    $rf = Join-Path $dir 'RecipeData.lua'; $sf = Join-Path $dir 'SkillUpData.lua'
    if (-not (Test-Path $rf) -or -not (Test-Path $sf)) { return $null }
    $rec = @{}; $prof = $null
    foreach ($l in [IO.File]::ReadLines($rf)) {
        if ($l -match '^    \["([^"]+)"\] = \{\s*$') { $prof = $Matches[1]; $rec[$prof] = @{}; continue }
        if (-not $prof -or $l -notmatch '^\s+\["((?:[^"\\]|\\.)+)"\] = \{ (.*)\},?\s*$') { continue }
        $name = $Matches[1] -replace '\\(.)', '$1'; $body = $Matches[2]; $e = @{ name = $name }
        foreach ($k in 't', 'w', 'd', 'r', 'q') { if ($body -match "(?:^|, )$k = `"((?:[^`"\\]|\\.)*)`"") { $e[$k] = $Matches[1] -replace '\\n', "`n" -replace '\\(.)', '$1' } }
        $bare = $body -replace '"(?:[^"\\]|\\.)*"', '""'   # numbers only outside strings
        foreach ($k in 's', 'i', 'p', 'o', 'n') { if ($bare -match "(?:^|, )$k = (\d+)") { $e[$k] = [long]$Matches[1] } }
        if ($e['q']) { $e['q'] = @($e['q'] -split ',' | ForEach-Object { [long]($_ -split ':')[0] }) }   # "item:skill,..."
        $rec[$prof][$name] = $e }
    $su = @{}
    foreach ($l in [IO.File]::ReadLines($sf)) {
        if ($l -match '^\s+\[(\d+)\] = \{ (\d+), (\d+), (\d+), (\d+) \}') { $su[[long]$Matches[1]] = [int[]]@($Matches[2], $Matches[3], $Matches[4], $Matches[5]) } }
    @{ recipes = $rec; skillup = $su }
}
# colour of a recipe at a skill from its Mastercraft thresholds: optimal | medium | easy | trivial
function Get-SkillColour([int[]]$c, [int]$skill) {
    if ($c[3] -gt 0 -and $skill -ge $c[3]) { 'trivial' } elseif ($c[2] -gt 0 -and $skill -ge $c[2]) { 'easy' }
    elseif ($c[0] -eq 0 -or $skill -ge $c[1]) { if ($c[1] -gt 0 -or $c[0] -gt 0) { 'medium' } else { 'easy' } } else { 'optimal' }
}
# chance of a skill point (classic rule): orange 100%, yellow/green (grey - skill) / (grey - yellow), grey 0
function Get-SkillChance([int[]]$c, [int]$skill) {
    switch (Get-SkillColour $c $skill) { 'optimal' { return 1.0 } 'trivial' { return 0.0 } }
    $y = if ($c[1] -gt 0) { $c[1] } elseif ($c[0] -gt 0) { $c[0] } else { $c[2] }
    if ($c[3] -le $y) { return 0.0 }
    [Math]::Min(1.0, ($c[3] - $skill) / [double]($c[3] - $y))
}

# copper -> "12g34s" / "5s06c" / "7c"; '-' for no value
function Fmt($c) {
    if ($null -eq $c -or ($c -is [string] -and $c -eq '')) { return '-' }
    $c = [double]$c; $neg = $c -lt 0; $c = [Math]::Abs([Math]::Round($c))
    $g = [Math]::Floor($c / 10000); $s = [Math]::Floor(($c % 10000) / 100); $cu = $c % 100
    $r = if ($g) { "{0}g{1:00}s" -f $g, $s } elseif ($s) { "{0}s{1:00}c" -f $s, $cu } else { "{0}c" -f $cu }
    if ($neg) { "-$r" } else { $r }
}
function Pct($new, $old) { if (-not $old -or $null -eq $new) { return '' }; '{0:+0;-0;0}%' -f (100 * ([double]$new - [double]$old) / [double]$old) }
function LocalT($unix) { '{0:dd.MM HH:mm}' -f [DateTimeOffset]::FromUnixTimeSeconds([long]$unix).LocalDateTime }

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
