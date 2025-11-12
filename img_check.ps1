#  (Optional) After DISM repairs, verify and repair system files:
sfc.exe /scannow

# Quick check if the image is flagged as corrupted/unserviceable:
dism.exe /Online /Cleanup-Image /CheckHealth

# Deep scan to detect component store corruption (can take several minutes):
dism.exe /Online /Cleanup-Image /ScanHealth

# Repair the Windows component store from Windows Update (or alternate source):
dism.exe /Online /Cleanup-Image /RestoreHealth 

Get-ComputerInfo | select WindowsProductName,WindowsEditionId,WindowsVersion, OSDisplayVersion

# powershell version of repairing component store 
Repair-WindowsImage -Online –ScanHealth

To repair Windows Component Store files, run:

Repair-WindowsImage -Online -RestoreHealth


