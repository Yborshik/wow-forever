# Writes the "addon" section of settings.json into the installed addon as Config.lua
# (the addon can't read files itself). The game picks it up on /reload.
# Called by setup.ps1 and every ah-watch cycle. Prints "changed" when the file was rewritten.
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'
$cfg = Get-Content $Settings -Raw | ConvertFrom-Json
$wow = [Environment]::ExpandEnvironmentVariables([string]$cfg.wowPath)
$dir = Join-Path $wow 'Interface\AddOns\CraftAdvisor'
if (-not $wow -or -not (Test-Path $dir)) { Write-Output 'addon not installed - run setup.cmd'; return }

function ConvertTo-Lua($v) {
    if ($v -is [bool]) { if ($v) { 'true' } else { 'false' } }
    elseif ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $v) }
    else { '"' + ([string]$v -replace '\\', '\\\\' -replace '"', '\"') + '"' }
}
$lines = @(
    '-- Generated from %USERPROFILE%\wow-forever-ah\settings.json ("addon" section) by sync-config.ps1.',
    '-- Edit settings.json, not this file: it is overwritten by setup.cmd and ah-watch.',
    'CraftAdvisor_Config = {'
)
$addon = $cfg.addon
if (-not $addon) { $addon = [pscustomobject]@{ trackSellers = $false } }
foreach ($p in $addon.PSObject.Properties) {
    if ($p.Name -like '_*') { continue }   # "_comment" style keys
    $lines += "    $($p.Name) = $(ConvertTo-Lua $p.Value),"
}
$lines += '}'
$text = ($lines -join "`r`n") + "`r`n"
$path = Join-Path $dir 'Config.lua'
$old = if (Test-Path $path) { [IO.File]::ReadAllText($path) } else { '' }
if ($old -ne $text) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
    Write-Output 'addon config changed - /reload in game to apply'
} else { Write-Output 'addon config up to date' }
