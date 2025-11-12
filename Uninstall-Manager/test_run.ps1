$ErrorActionPreference = 'Stop'
$env:UNINSTALL_MANAGER_NOUI='1'
. 'c:\Users\TajPr\Scripts\Uninstall-Manager\Uninstaller.ps1'
try {
    $has = Test-Winget
    Write-Output "WINGET_AVAILABLE:$has"
    $list = Get-WingetList
    $count = 0
    if ($list) { $count = ($list | Measure-Object).Count }
    Write-Output "WINGET_COUNT:$count"
    if ($count -gt 0) { $list | Select-Object -First 5 | ConvertTo-Json -Depth 4 | Write-Output }
    # Registry enumeration smoke test
    $reg = Get-RegistryUninstall
    $rc = 0
    if ($reg) { $rc = ($reg | Measure-Object).Count }
    Write-Output "REGISTRY_COUNT:$rc"
    if ($rc -gt 0) { $reg | Select-Object -First 5 | ConvertTo-Json -Depth 4 | Write-Output }
} catch {
    Write-Output "ERROR:$($_.Exception.Message)"
}
