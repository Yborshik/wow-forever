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

function Read-GzipFile([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
    $sr = New-Object IO.StreamReader($gz, [Text.Encoding]::UTF8)
    try { $sr.ReadToEnd() } finally { $sr.Dispose() }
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
