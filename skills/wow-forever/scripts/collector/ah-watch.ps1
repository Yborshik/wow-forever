# WoW Forever AH watcher - console app that refreshes auction data every hour.
# Start: double-click ah-watch.cmd (or run this script). Stop: Ctrl+C or close the window.
# Schedule comes from settings.json: fetchMinute (default 25), retryMinutes (default 5).
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
if (-not (Test-Path $Settings)) { Write-Host "No settings at $Settings - run setup.cmd first." -ForegroundColor Red; exit 1 }
$ErrorActionPreference = 'Stop'
$fetch = Join-Path $PSScriptRoot 'fetch-ah.ps1'
try { $Host.UI.RawUI.WindowTitle = 'WoW Forever AH watcher' } catch {}

. (Join-Path $PSScriptRoot '..\lib\common.ps1')

function Read-Settings {
    $c = Get-WfSettings $Settings
    $cloud = $c.dataSource -eq 'cloud'
    # cloud: the job publishes some minutes after the API snapshot (~:22 UTC), so sync later in the hour
    [pscustomobject]@{ DataDir = $c.dataDir; Cloud = $cloud; Minute = $(if ($cloud) { [int]$c.cloud.syncMinute } else { [int]$c.fetchMinute }); Retry = [int]$c.retryMinutes
        Source = $(if ($cloud) { "cloud ($($c.cloud.repo), house $($c.cloud.house))" } else { 'Battle.net API (this PC)' }) }
}
# The launcher next to settings.json points at the skill version that ran setup last.
# If that is not this copy, a newer version was installed while this window kept running.
function Test-Launcher {
    try {
        $l = Join-Path (Split-Path $Settings) 'ah-watch.cmd'
        if (-not (Test-Path $l)) { return }
        $m = [regex]::Match((Get-Content $l -Raw), 'set "TARGET=([^"]+)"')
        if (-not $m.Success) { return }
        $t = (Split-Path ([Environment]::ExpandEnvironmentVariables($m.Groups[1].Value))).TrimEnd('\')
        $me = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path.TrimEnd('\')
        if ($t -ne $me) { Write-Host ''; Write-Host "   another skill version is installed at $t - close this window and start ah-watch again to use it" -ForegroundColor Yellow }
    } catch { }
}
function Get-NextRun($minute) {
    $now = Get-Date
    $t = $now.Date.AddHours($now.Hour).AddMinutes($minute)
    if ($t -le $now) { $t = $t.AddHours(1) }
    $t
}
function Invoke-Fetch {
    Write-Host ''
    Write-Host ("[{0:HH:mm:ss}] $(if ($s.Cloud) { 'syncing from the cloud...' } else { 'fetching...' })" -f (Get-Date)) -ForegroundColor Cyan
    $ErrorActionPreference = 'Continue'   # PS 5.1: redirected stderr of a child process must not throw here
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $fetch -Settings $Settings 2>&1
    $ok = $LASTEXITCODE -eq 0
    foreach ($l in $out) { Write-Host "   $l" -ForegroundColor $(if ($ok) { 'Gray' } else { 'Red' }) }
    $ok
}
function Wait-Until($when, $label) {
    while ($true) {
        $left = $when - (Get-Date)
        if ($left.TotalSeconds -le 0) { break }
        $line = "   next {0} at {1:HH:mm}  (in {2:hh\:mm\:ss})   Ctrl+C to stop" -f $label, $when, $left
        Write-Host -NoNewline ("`r" + $line.PadRight(70))
        Start-Sleep -Seconds 1
    }
    Write-Host -NoNewline ("`r" + ''.PadRight(70) + "`r")
}

Write-Host 'WoW Forever AH watcher' -ForegroundColor Green
Write-Host "settings: $Settings"
$s = Read-Settings
Write-Host "data:     $($s.DataDir)"
Write-Host "source:   $($s.Source)"
Write-Host "schedule: every hour at :$('{0:00}' -f $s.Minute), retry every $($s.Retry) min if the snapshot is late"

$errors = 0
while ($true) {
    $s = Read-Settings          # pick up settings edits without restarting
    Test-Launcher
    try {
        $arch = @(& (Join-Path $PSScriptRoot 'archive-scans.ps1') -Settings $Settings | Where-Object { $_ -like 'game scan archived*' })
        foreach ($a in $arch) { Write-Host ''; Write-Host "   $a" -ForegroundColor Green }
    } catch { Write-Host "   game scan archive failed: $_" -ForegroundColor Red }
    $before = Get-WfSnapshotUnix $s.DataDir
    $ok = $false
    try { $ok = Invoke-Fetch } catch { Write-Host "   $_" -ForegroundColor Red }
    $after = Get-WfSnapshotUnix $s.DataDir
    $next = Get-NextRun $s.Minute

    if (-not $ok) {
        $errors++
        # network / API trouble: back off, but never longer than the next scheduled run
        $retryAt = (Get-Date).AddMinutes([Math]::Min(30, $s.Retry * $errors))
        if ($retryAt -lt $next) { $next = $retryAt; $label = "retry after error #$errors" } else { $label = 'fetch' }
    } else {
        $errors = 0
        if ($after -gt $before) {
            $snap = [DateTimeOffset]::FromUnixTimeSeconds($after).LocalDateTime
            Write-Host ("   new snapshot {0:dd.MM HH:mm}" -f $snap) -ForegroundColor Green
            $label = 'fetch'
        } else {
            # no new data yet: if the newest snapshot is over an hour old, Blizzard is late - retry soon
            $age = (Get-Date).ToUniversalTime() - [DateTimeOffset]::FromUnixTimeSeconds($after).UtcDateTime
            $retryAt = (Get-Date).AddMinutes($s.Retry)
            if ($after -gt 0 -and $age.TotalMinutes -gt 62 -and $retryAt -lt $next) { $next = $retryAt; $label = 'retry (snapshot late)' }
            else { $label = 'fetch' }
        }
    }
    Wait-Until $next $label
}
