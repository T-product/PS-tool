# Dot-source the main script (load functions only, avoid UI start)
. 'C:\Users\TajPr\Scripts\Uninstall-Manager\Uninstall-Manager-Enhanced.ps1'

# Run a few non-destructive functions to exercise parsing/runtime
Write-Output "--- Environment ---"
Write-Output "PSVersion: $($PSVersionTable.PSVersion)"
Write-Output "CLR: $([System.Environment]::Version)"

Write-Output "--- Test Build-RowFilter ---"
try { Write-Output (Build-RowFilter 'name:"Visual C++" pub:Microsoft !runtime') } catch { Write-Output "Build-RowFilter ERROR: $_" }

Write-Output "--- Test Escape-RowFilter ---"
try { Write-Output (Escape-RowFilter "Visual%") } catch { Write-Output "Escape-RowFilter ERROR: $_" }

Write-Output "--- Test Find-Leftovers (non-destructive) ---"
try { $left = Find-Leftovers -InstallLocation "$env:ProgramFiles\DoesNotExist" -ProductName 'NonExist' -Publisher 'NoOne'; Write-Output "Find-Leftovers returned $($left.Count) items" } catch { Write-Output "Find-Leftovers ERROR: $_" }

Write-Output "--- Test Get-RegistryUninstall (non-destructive) ---"
try { $reg = Get-RegistryUninstall; Write-Output "Get-RegistryUninstall returned $($reg.Count) items" } catch { Write-Output "Get-RegistryUninstall ERROR: $_" }

Write-Output "--- Done ---"