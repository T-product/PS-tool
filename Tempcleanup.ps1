[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [int]$Days = 1
)

$Temp = [System.IO.Path]::GetTempPath()
if (-not (Test-Path -LiteralPath $Temp)) { return }

$items = Get-ChildItem -LiteralPath $Temp -Force
if ($Days -gt 0) {
    $cutoff = (Get-Date).AddDays(-[double]$Days)
    $items = $items | Where-Object { $_.LastWriteTime -lt $cutoff }
}

foreach ($i in $items) {
    $isLink = ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)
    $splat = @{ LiteralPath = $i.FullName; Force = $true; ErrorAction = 'SilentlyContinue'; WhatIf = $WhatIfPreference }
    if ($i.PSIsContainer -and -not $isLink) { $splat.Recurse = $true }
    Remove-Item @splat
}
