# sellers.ps1 - -Sellers / -Seller <name>: who lists what in the last in-game scan.
# Part of analyze.ps1 (dot-sourced into its scope; see the header of analyze.ps1). ASCII only.

$ss = if ($mk) { $mk['sellers'] } else { $null }
if (-not $ss) { "No seller data: in game open CraftAdvisor (minimap icon or /ca), tick 'Save seller names in market scans', then Scan market + Reload."; return }
$scanT = [DateTimeOffset]::FromUnixTimeSeconds([long]$mk['time']).LocalDateTime
if ($Seller) {
    "== $Seller in scan $scanT"
    $g = $ss[$Seller]
    if (-not $g) { "  not found in the last scan (names are case-sensitive)" }
    else { "  listings $([int]$g['listings'])  qty $([int]$g['qty'])  listed value $(Fmt $g['value'])  items $([int]$g['items'])" }
    $rows = foreach ($id in $gameItems.Keys) { $sv = $gameItems[$id]['sellers']; if (-not $sv) { continue }
        foreach ($e in ($sv -split ',')) { $f = $e -split ':'
            if ($f[0] -eq $Seller) { [pscustomobject]@{ item = Name $id; id = $id; qty = [int]$f[1]; min = Fmt ([double]$f[2]); listings = [int]$f[3]
                marketMin = Fmt $gameItems[$id]['min']; marketQty = [int]$gameItems[$id]['q']; share = '{0:P0}' -f ([double]$f[1] / [double]$gameItems[$id]['q']) } } } }
    $rows | Sort-Object qty -Descending | Out-Rows
    $sh = @(Get-ScanHistory 'sellers' $Seller)
    if ($sh) { "  history from archived game scans (time listings qty value items):"; foreach ($f in $sh) {
        "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, $f[2], $f[3], (Fmt ([double]$f[4])), $f[5] } }
    "  (only items where this seller is among the top $(10) sellers by quantity are listed)"
    return
}
"Top sellers by listed value, scan $scanT ($($ss.Count) sellers)"
$ss.Keys | ForEach-Object { $g = $ss[$_]; [pscustomobject]@{ seller = SellerTag $_; value = [double]$g['value']; listings = [int]$g['listings']; qty = [int]$g['qty']; items = [int]$g['items'] } } |
    Sort-Object value -Descending | Select-Object -First $Top seller, @{ n = 'listed value'; e = { Fmt $_.value } }, listings, qty, items | Out-Rows
return
