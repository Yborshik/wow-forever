# cloud-ci.ps1 - one run of the cloud collector, for the GitHub Actions workflow of the data repo
# (github.com/<owner>/wow-forever-data, .github/workflows/collect.yml; see docs\reference.md "Cloud data source").
#   1. restore the data and collector state from the release (cloud-sync.ps1 -Collector)
#   2. fetch-ah.ps1 (Battle.net API -> latest.json, history, sales estimate, item index)
#   3. publish what changed back to the release (cloud-publish.ps1)
# Environment: BNET_API = contents of the .bnet-api.json credentials file (repo secret, never printed),
#              GH_TOKEN (contents: write), GITHUB_REPOSITORY, RUNNER_TEMP. Windows runner (PowerShell 5.1).
$ErrorActionPreference = 'Stop'
if (-not $env:BNET_API) { throw 'BNET_API secret is not set (Settings > Secrets and variables > Actions)' }
$work = Join-Path $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }) 'wow-forever'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$apiPath = Join-Path $work 'bnet-api.json'
[IO.File]::WriteAllText($apiPath, $env:BNET_API, (New-Object Text.UTF8Encoding($false)))
$api = $env:BNET_API | ConvertFrom-Json
$settingsPath = Join-Path $work 'settings.json'
[ordered]@{
    wowPath = ''; apiConfig = $apiPath; dataDir = (Join-Path $work 'data'); dataSource = 'local'
    cloud = [ordered]@{ repo = $env:GITHUB_REPOSITORY; tag = 'ah-latest'; house = [int]$api.house; region = $api.region }
} | ConvertTo-Json | Set-Content $settingsPath -Encoding UTF8   # other keys come from settings.template.json

$c = $PSScriptRoot
Write-Output '== restore'
$global:LASTEXITCODE = 0
& (Join-Path $c 'cloud-sync.ps1') -Settings $settingsPath -Collector -Force
if ($LASTEXITCODE) { throw "restore failed ($LASTEXITCODE)" }
Write-Output '== fetch'
$global:LASTEXITCODE = 0
& (Join-Path $c 'fetch-ah.ps1') -Settings $settingsPath
if ($LASTEXITCODE) { throw "fetch failed ($LASTEXITCODE)" }
Write-Output '== publish'
& (Join-Path $c 'cloud-publish.ps1') -Settings $settingsPath
