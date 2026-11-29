# CraftAdvisor analyzer: craft profit table using the CraftAdvisor SavedVariables.
# Usage: & analyze.ps1 -File <CraftAdvisor.lua> [-Char Name] [-Market <itemID,...>]
#   -Market: print market depth / ladder / history for given item IDs instead of recipes.
#   -File is optional: by default the newest WTF\Account\*\SavedVariables\CraftAdvisor.lua under settings.wowPath.
#   -Sellers [-Top N]: biggest sellers in the last in-game scan (needs seller tracking on in the addon).
#   -Seller <name>: what one seller lists (items, qty, prices) and their history.
#   -Plan "Recipe A:3,Recipe B x6": one shopping list for several crafts (bags used first, vendor/AH/craft split, cash, profit).
#      Names: exact or a unique part of the name. Without a count = 1 craft.
#   -Refresh: run fetch-ah.ps1 first (instant when the API snapshot is < 1 h old).
#   -All: also list losing recipes in full (by default they are collapsed into one line).
#   -MySales [-Days N]: own AH activity per item: posted, sold (avg price), expired, cancelled, bought, deposits.
#   -Journal [-Days N] [-Top N]: the same events one by one, newest first (incl. gold/items taken from mail).
#   -Learn [-Char Name] [-Prof text] [-Target N]: levelling route to skill N (default the profession's max) with known recipes
#      plus recipes still to learn (trainer, vendor, patterns on the AH), from the Mastercraft recipe catalog.
#      -Brief: only the route and the recipes to get (without the long list of every learnable recipe).
#   -NoLegend: the default report without the column/flag legend (for repeat runs in one conversation).
#   -Inventory [-Char Name] [-Top N]: what is in bags+bank and where it sells best (AH / vendor); reagents of own recipes are marked.
param([string]$File, [string]$Char, [string[]]$Market, [switch]$Sellers, [string]$Seller, [int]$Top = 25, [int]$Batch = 1,
      [string[]]$Plan, [switch]$Refresh, [switch]$All, [switch]$MySales, [switch]$Journal, [int]$Days = 30,
      [switch]$Learn, [string]$Prof, [int]$Target, [switch]$Brief, [switch]$NoLegend, [switch]$Inventory,
      [string]$AhSettings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'   # a failed read must stop the report, not print numbers from partial data
#
# The code lives in query\analyze\ (dot-sourced, so all modules share this script's variables):
#   data.ps1 (load + price sources) -> sellers | mysales | market   (modes that need nothing else)
#   costs.ps1, skillup.ps1, history.ps1 (pricing engine)            -> plan | learn | report
$ScriptsDir = Split-Path $PSScriptRoot -Parent
. (Join-Path $ScriptsDir 'lib\common.ps1')   # Get-WfSettings, Fmt, Pct, LocalT, Out-Rows, $AhKeep
$mod = Join-Path $PSScriptRoot 'analyze'

. "$mod\data.ps1"
if ($Sellers -or $Seller) { . "$mod\sellers.ps1"; return }
if ($MySales -or $Journal) { . "$mod\mysales.ps1"; return }
if ($Market) { . "$mod\market.ps1"; return }

. "$mod\costs.ps1"
. "$mod\skillup.ps1"   # before history.ps1: the catalog adds the ids whose history is read
. "$mod\history.ps1"
if ($Plan) { . "$mod\plan.ps1"; return }
if ($Learn) { . "$mod\learn.ps1"; return }
if ($Inventory) { . "$mod\inventory.ps1"; return }
. "$mod\report.ps1"
