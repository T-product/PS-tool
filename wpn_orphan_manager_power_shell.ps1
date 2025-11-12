<#
WinForms WPN & Orphan Manager (PowerShell)

Purpose
- Visual tool to audit and clean Windows Push Notifications (WPN) database and Backup registry keys,
  plus adjacent orphan stores: %LOCALAPPDATA%\Packages and Win32 Uninstall entries.
- Safe by default: Dry‑Run toggle; exports .reg backups; copies DB; writes CSV reports.
- Actions: Stop/Start WpnService, delete selected orphan Backup keys, purge WPN DB, remove orphaned Packages folders,
  export selected keys, open in regedit / explorer.

Notes
- Run as Administrator for full functionality.
- Designed for Windows PowerShell 5.1 (Win10/11). Works in pwsh with WindowsCompatibility, but 5.1 is recommended.
- System Protection must be enabled if you want automatic restore points.

#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# -------------------- Utilities --------------------
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function New-LogDir {
  $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
  $dir = Join-Path $env:USERPROFILE "Desktop\\WPN-GUI-$ts"
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  return $dir
}

function Safe-Checkpoint($Desc) {
  try {
    Checkpoint-Computer -Description $Desc -RestorePointType MODIFY_SETTINGS | Out-Null
    return $true
  } catch {
    return $false
  }
}

function Export-Reg($Path,$OutFile){
  try { & reg.exe export $Path $OutFile /y | Out-Null; return $true } catch { return $false }
}

function Open-RegEditAt($Path){
  # Launch regedit focused on the key by writing LastKey
  try {
    Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Applets\Regedit' -Name LastKey -Value $Path -Force
  } catch {}
  Start-Process regedit.exe
}

function SizeOfDirMB($dir){
  try {
    $sum = (Get-ChildItem -Path $dir -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if (-not $sum) { return 0 }
    [math]::Round($sum/1MB,2)
  } catch { 0 }
}

# -------------------- Domain logic --------------------

$BackupRoot = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications\Backup'
$NotifDir   = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Notifications'
$PackagesRoot = Join-Path $env:LOCALAPPDATA 'Packages'

function Get-InstalledPFNs {
  $mine = Get-AppxPackage | ForEach-Object PackageFamilyName
  $all  = Get-AppxPackage -AllUsers | ForEach-Object PackageFamilyName
  @($mine + $all) | Sort-Object -Unique
}

function Get-WpnBackupItems {
  if (-not (Test-Path $BackupRoot)) { return @() }
  $pfns = Get-InstalledPFNs
  Get-ChildItem $BackupRoot | ForEach-Object {
    $name = $_.PSChildName
    $pfn  = $name.Split('!')[0]
    [pscustomobject]@{
      KeyName     = $_.Name
      PFN         = $pfn
      IsInstalled = ($pfns -contains $pfn)
    }
  }
}

function Get-PackagesOrphans {
  $pfns = Get-InstalledPFNs
  if (-not (Test-Path $PackagesRoot)) { return @() }
  Get-ChildItem $PackagesRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $pfn = $_.Name
    [pscustomobject]@{
      Folder   = $_.FullName
      PFN      = $pfn
      IsInstalled = ($pfns -contains $pfn)
      SizeMB   = SizeOfDirMB $_.FullName
    }
  }
}

function Get-Win32UninstallAudit {
  $roots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
  )
  $list = foreach($r in $roots){
    if (Test-Path $r) {
      Get-ChildItem $r | ForEach-Object {
        $p = Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue
        if (-not $p.DisplayName) { return }
        $loc = $p.InstallLocation
        $un  = $p.UninstallString
        $exe = $null
        if ($un){ $exe = ($un -split '"|\s' | Where-Object { $_ } | Select-Object -First 1) }
        [pscustomobject]@{
          HiveKey         = $_.Name
          DisplayName     = $p.DisplayName
          Publisher       = $p.Publisher
          InstallLocation = $loc
          LocationExists  = [bool]($loc -and (Test-Path $loc))
          UninstallString = $un
          UninstallPathOK = [bool]($exe -and (Test-Path $exe))
        }
      }
    }
  }
  $list
}

function Stop-Wpn { try { Stop-Service WpnService -Force -ErrorAction SilentlyContinue } catch {} }
function Start-Wpn { try { Start-Service WpnService -ErrorAction SilentlyContinue } catch {} }

function Purge-WpnDB($LogDir,[switch]$DryRun){
  $files = 'wpndatabase.db','wpndatabase.db-wal','wpndatabase.db-shm' | ForEach-Object { Join-Path $NotifDir $_ }
  $bak = Join-Path $LogDir 'WPN-DB-Backup'
  if (-not (Test-Path $bak)) { New-Item -ItemType Directory -Path $bak | Out-Null }
  foreach($f in $files){
    if (Test-Path $f){ Copy-Item $f $bak -Force }
  }
  if (-not $DryRun){ foreach($f in $files){ if (Test-Path $f){ Remove-Item $f -Force -ErrorAction SilentlyContinue } } }
  return $bak
}

function Remove-BackupKeys($Items,$LogDir,[switch]$DryRun){
  $export = Join-Path $LogDir 'PushNotifications-Backup.reg'
  Export-Reg 'HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications\Backup' $export | Out-Null
  $removed = 0
  foreach($it in $Items){
    if (-not $it.IsInstalled){
      if (-not $DryRun){ Remove-Item -Path $it.KeyName -Recurse -Force -ErrorAction SilentlyContinue }
      $removed++
    }
  }
  return @{ Export=$export; Removed=$removed }
}

function Remove-PackagesFolders($Items,[switch]$DryRun){
  $count=0
  foreach($it in $Items){
    if (-not $it.IsInstalled){ if (-not $DryRun){ try { Remove-Item $it.Folder -Recurse -Force -ErrorAction Stop } catch {} } $count++ }
  }
  return $count
}

# -------------------- UI --------------------

$form = New-Object System.Windows.Forms.Form
$form.Text = 'WPN & Orphan Manager'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(1100,700)
$form.MinimumSize = New-Object System.Drawing.Size(900,600)

$menu = New-Object System.Windows.Forms.MenuStrip
$miFile = New-Object System.Windows.Forms.ToolStripMenuItem('File')
$miExport = New-Object System.Windows.Forms.ToolStripMenuItem('Export Reports to CSV')
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem('Exit')
$miFile.DropDownItems.AddRange(@($miExport,$miExit))
$miActions = New-Object System.Windows.Forms.ToolStripMenuItem('Actions')
$miStop = New-Object System.Windows.Forms.ToolStripMenuItem('Stop WpnService')
$miStart = New-Object System.Windows.Forms.ToolStripMenuItem('Start WpnService')
$miRestore = New-Object System.Windows.Forms.ToolStripMenuItem('Create Restore Point')
$miActions.DropDownItems.AddRange(@($miStop,$miStart,$miRestore))
$menu.Items.AddRange(@($miFile,$miActions))
$form.MainMenuStrip = $menu
$form.Controls.Add($menu)

$panelTop = New-Object System.Windows.Forms.Panel
$panelTop.Dock = 'Top'
$panelTop.Height = 40

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = 'Refresh'
$btnRefresh.Width = 90
$btnRefresh.Location = New-Object System.Drawing.Point(10,8)

$chkDry = New-Object System.Windows.Forms.CheckBox
$chkDry.Text = 'Dry-Run'
$chkDry.Checked = $true
$chkDry.AutoSize = $true
$chkDry.Location = New-Object System.Drawing.Point(110,12)

$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Text = 'Log: (pending)'
$lblLog.AutoSize = $true
$lblLog.Location = New-Object System.Drawing.Point(200,12)

$panelTop.Controls.AddRange(@($btnRefresh,$chkDry,$lblLog))
$form.Controls.Add($panelTop)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$form.Controls.Add($tabs)

# ---- TAB 1: WPN Backup keys ----
$tabBackup = New-Object System.Windows.Forms.TabPage
$tabBackup.Text = 'WPN Backup Keys'
$lvBackup = New-Object System.Windows.Forms.ListView
$lvBackup.View = 'Details'
$lvBackup.CheckBoxes = $true
$lvBackup.FullRowSelect = $true
$lvBackup.GridLines = $true
$lvBackup.Dock = 'Fill'
$lvBackup.Columns.Add('PFN',350) | Out-Null
$lvBackup.Columns.Add('Installed',80) | Out-Null
$lvBackup.Columns.Add('Registry Key',600) | Out-Null

$panelBtm1 = New-Object System.Windows.Forms.Panel
$panelBtm1.Dock = 'Bottom'
$panelBtm1.Height = 40

$btnOpenReg = New-Object System.Windows.Forms.Button
$btnOpenReg.Text = 'Open in Regedit'
$btnOpenReg.Width = 130
$btnOpenReg.Location = New-Object System.Drawing.Point(10,8)

$btnDelSel = New-Object System.Windows.Forms.Button
$btnDelSel.Text = 'Delete SELECTED (Orphans)'
$btnDelSel.Width = 200
$btnDelSel.Location = New-Object System.Drawing.Point(150,8)

$btnPurgeDB = New-Object System.Windows.Forms.Button
$btnPurgeDB.Text = 'Purge WPN DB'
$btnPurgeDB.Width = 130
$btnPurgeDB.Location = New-Object System.Drawing.Point(360,8)

$tabBackup.Controls.Add($lvBackup)
$tabBackup.Controls.Add($panelBtm1)
$panelBtm1.Controls.AddRange(@($btnOpenReg,$btnDelSel,$btnPurgeDB))
$tabs.TabPages.Add($tabBackup)

# ---- TAB 2: %LOCALAPPDATA%\Packages ----
$tabPkgs = New-Object System.Windows.Forms.TabPage
$tabPkgs.Text = '%LOCALAPPDATA%\Packages'
$lvPkgs = New-Object System.Windows.Forms.ListView
$lvPkgs.View = 'Details'
$lvPkgs.CheckBoxes = $true
$lvPkgs.FullRowSelect = $true
$lvPkgs.GridLines = $true
$lvPkgs.Dock = 'Fill'
$lvPkgs.Columns.Add('PFN',350) | Out-Null
$lvPkgs.Columns.Add('Installed',80) | Out-Null
$lvPkgs.Columns.Add('Size (MB)',90) | Out-Null
$lvPkgs.Columns.Add('Folder',550) | Out-Null

$panelBtm2 = New-Object System.Windows.Forms.Panel
$panelBtm2.Dock = 'Bottom'
$panelBtm2.Height = 40

$btnOpenFolder = New-Object System.Windows.Forms.Button
$btnOpenFolder.Text = 'Open Folder'
$btnOpenFolder.Width = 110
$btnOpenFolder.Location = New-Object System.Drawing.Point(10,8)

$btnDelFolders = New-Object System.Windows.Forms.Button
$btnDelFolders.Text = 'Delete SELECTED (Orphans)'
$btnDelFolders.Width = 200
$btnDelFolders.Location = New-Object System.Drawing.Point(130,8)

$tabPkgs.Controls.Add($lvPkgs)
$tabPkgs.Controls.Add($panelBtm2)
$panelBtm2.Controls.AddRange(@($btnOpenFolder,$btnDelFolders))
$tabs.TabPages.Add($tabPkgs)

# ---- TAB 3: Win32 Uninstall Audit ----
$tabWin32 = New-Object System.Windows.Forms.TabPage
$tabWin32.Text = 'Win32 Uninstall (Audit)'
$lvWin32 = New-Object System.Windows.Forms.ListView
$lvWin32.View = 'Details'
$lvWin32.FullRowSelect = $true
$lvWin32.GridLines = $true
$lvWin32.Dock = 'Fill'
$lvWin32.Columns.Add('Display Name',300) | Out-Null
$lvWin32.Columns.Add('Location Exists',110) | Out-Null
$lvWin32.Columns.Add('Uninstall Path OK',120) | Out-Null
$lvWin32.Columns.Add('Install Location',300) | Out-Null
$lvWin32.Columns.Add('Uninstall String',500) | Out-Null

$tabWin32.Controls.Add($lvWin32)
$tabs.TabPages.Add($tabWin32)

# ---- Status bar ----
$status = New-Object System.Windows.Forms.StatusStrip
$lblStatus = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatus.Text = 'Ready'
$status.Items.Add($lblStatus) | Out-Null
$form.Controls.Add($status)

# -------------------- Data loading --------------------

$Global:LogDir = New-LogDir
$lblLog.Text = "Log: $Global:LogDir"

function Load-BackupList {
  $lvBackup.Items.Clear()
  foreach($it in Get-WpnBackupItems){
    $lvi = New-Object System.Windows.Forms.ListViewItem($it.PFN)
    $lvi.SubItems.Add([string]$it.IsInstalled) | Out-Null
    $lvi.SubItems.Add($it.KeyName) | Out-Null
    if (-not $it.IsInstalled) { $lvi.Checked = $true }
    $lvBackup.Items.Add($lvi) | Out-Null
  }
  $lblStatus.Text = "Loaded WPN Backup keys: $($lvBackup.Items.Count)"
}

function Load-PackagesList {
  $lvPkgs.Items.Clear()
  foreach($it in Get-PackagesOrphans){
    $lvi = New-Object System.Windows.Forms.ListViewItem($it.PFN)
    $lvi.SubItems.Add([string]$it.IsInstalled) | Out-Null
    $lvi.SubItems.Add([string]$it.SizeMB) | Out-Null
    $lvi.SubItems.Add($it.Folder) | Out-Null
    if (-not $it.IsInstalled) { $lvi.Checked = $true }
    $lvPkgs.Items.Add($lvi) | Out-Null
  }
  $lblStatus.Text = "Loaded Packages folders: $($lvPkgs.Items.Count)"
}

function Load-Win32List {
  $lvWin32.Items.Clear()
  foreach($it in Get-Win32UninstallAudit){
    $lvi = New-Object System.Windows.Forms.ListViewItem($it.DisplayName)
    $lvi.SubItems.Add([string]$it.LocationExists) | Out-Null
    $lvi.SubItems.Add([string]$it.UninstallPathOK) | Out-Null
    $lvi.SubItems.Add([string]$it.InstallLocation) | Out-Null
    $lvi.SubItems.Add([string]$it.UninstallString) | Out-Null
    if (-not $it.LocationExists -or -not $it.UninstallPathOK) { $lvi.ForeColor = [System.Drawing.Color]::DarkRed }
    $lvWin32.Items.Add($lvi) | Out-Null
  }
  $lblStatus.Text = "Loaded Win32 audit entries: $($lvWin32.Items.Count)"
}

function Refresh-All { Load-BackupList; Load-PackagesList; Load-Win32List }

# Initial load
Refresh-All

# -------------------- Handlers --------------------

$btnRefresh.Add_Click({ Refresh-All })

$btnOpenReg.Add_Click({
  if ($lvBackup.SelectedItems.Count -gt 0){
    $key = $lvBackup.SelectedItems[0].SubItems[2].Text
    Open-RegEditAt ($key -replace '^HKEY_CURRENT_USER','HKCU')
  }
})

$btnDelSel.Add_Click({
  $DryRun = $chkDry.Checked
  $items = @()
  foreach($i in $lvBackup.Items){
    if ($i.Checked){
      $items += [pscustomobject]@{ PFN=$i.SubItems[0].Text; IsInstalled=[bool]::Parse($i.SubItems[1].Text); KeyName=$i.SubItems[2].Text }
    }
  }
  if ($items.Count -eq 0){ $lblStatus.Text = 'No items selected.'; return }
  $lblStatus.Text = "Processing $($items.Count) backup keys (DryRun=$DryRun) ..."
  $res = Remove-BackupKeys -Items $items -LogDir $Global:LogDir -DryRun:$DryRun
  Refresh-All
  $lblStatus.Text = "Removed (or would remove) $($res.Removed) orphan backup keys. Export: $($res.Export)"
})

$btnPurgeDB.Add_Click({
  $DryRun = $chkDry.Checked
  $lblStatus.Text = "Purging WPN DB (DryRun=$DryRun) ..."
  Stop-Wpn
  $bak = Purge-WpnDB -LogDir $Global:LogDir -DryRun:$DryRun
  Start-Wpn
  $lblStatus.Text = "WPN DB purged (or would purge). Backup: $bak"
})

$btnOpenFolder.Add_Click({
  if ($lvPkgs.SelectedItems.Count -gt 0){
    $path = $lvPkgs.SelectedItems[0].SubItems[3].Text
    if (Test-Path $path) { Start-Process explorer.exe "$path" }
  }
})

$btnDelFolders.Add_Click({
  $DryRun = $chkDry.Checked
  $items = @()
  foreach($i in $lvPkgs.Items){ if ($i.Checked){ $items += [pscustomobject]@{ PFN=$i.SubItems[0].Text; IsInstalled=[bool]::Parse($i.SubItems[1].Text); Folder=$i.SubItems[3].Text } } }
  if ($items.Count -eq 0){ $lblStatus.Text = 'No folders selected.'; return }
  $lblStatus.Text = "Deleting $($items.Count) package folders (DryRun=$DryRun) ..."
  $cnt = Remove-PackagesFolders -Items $items -DryRun:$DryRun
  Refresh-All
  $lblStatus.Text = "Deleted (or would delete) $cnt package folders."
})

$miStop.Add_Click({ Stop-Wpn; $lblStatus.Text = 'WpnService stopped.' })
$miStart.Add_Click({ Start-Wpn; $lblStatus.Text = 'WpnService started.' })
$miRestore.Add_Click({ if (Safe-Checkpoint 'WPN-GUI'){ $lblStatus.Text = 'Restore point created.' } else { $lblStatus.Text = 'Restore point NOT created (System Protection disabled?).' } })

$miExport.Add_Click({
  $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
  $csv1 = Join-Path $Global:LogDir "WPN-Backup-Audit-$ts.csv"
  $csv2 = Join-Path $Global:LogDir "Packages-Audit-$ts.csv"
  $csv3 = Join-Path $Global:LogDir "Win32-Uninstall-Audit-$ts.csv"

  # Rebuild data from current UI
  $b = foreach($i in $lvBackup.Items){ [pscustomobject]@{ PFN=$i.SubItems[0].Text; IsInstalled=$i.SubItems[1].Text; RegistryKey=$i.SubItems[2].Text; Checked=$i.Checked } }
  $p = foreach($i in $lvPkgs.Items){ [pscustomobject]@{ PFN=$i.SubItems[0].Text; IsInstalled=$i.SubItems[1].Text; SizeMB=$i.SubItems[2].Text; Folder=$i.SubItems[3].Text; Checked=$i.Checked } }
  $w = foreach($i in $lvWin32.Items){ [pscustomobject]@{ DisplayName=$i.SubItems[0].Text; LocationExists=$i.SubItems[1].Text; UninstallPathOK=$i.SubItems[2].Text; InstallLocation=$i.SubItems[3].Text; UninstallString=$i.SubItems[4].Text } }

  $b | Export-Csv -NoTypeInformation -Path $csv1
  $p | Export-Csv -NoTypeInformation -Path $csv2
  $w | Export-Csv -NoTypeInformation -Path $csv3
  $lblStatus.Text = "Exported CSVs to: $Global:LogDir"
})

$miExit.Add_Click({ $form.Close() })

# Show window
[void]$form.ShowDialog()
