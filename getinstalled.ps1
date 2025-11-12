$roots = @(
  'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
  'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
  'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
)

$apps = foreach ($r in $roots) {
  if (Test-Path $r) {
    Get-ItemProperty $r\* | Where-Object { $_.DisplayName } | Select-Object `
      @{n='DisplayName';e={$_.DisplayName}},
      @{n='Version';e={$_.DisplayVersion}},
      @{n='Publisher';e={$_.Publisher}},
      @{n='InstallLocation';e={$_.InstallLocation}},
      @{n='UninstallString';e={$_.UninstallString}},
      @{n='QuietUninstallString';e={$_.QuietUninstallString}},
      @{n='SystemComponent';e={$_.SystemComponent}},
      @{n='ReleaseType';e={$_.ReleaseType}},
      PSChildName
  }
}
$apps | Sort-Object DisplayName | Format-Table -Auto
