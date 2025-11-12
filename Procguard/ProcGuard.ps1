<#
ProcGuard.ps1  (interactive)
- List + interactively select startup items to disable
- Interactively select running processes to block, then kill-and-keep-down
- Persist a blocklist to %ProgramData%\ProcGuard\blocklist.txt and reuse it
#>

[CmdletBinding(SupportsShouldProcess=$true)]
param(
  [switch] $ListStartup,
  [string] $OutJson = "$env:ProgramData\ProcGuard\startup-inventory.json",

  [string[]] $Blocklist,                 # e.g. 'OneDrive.exe','Teams.exe'
  [switch]   $Enforce,                   # start watcher + poller

  [string[]] $DisableStartupIds,         # non-interactive disable
  [switch]   $WhatIfDisable,

  [switch]   $SelectStartup,             # interactive: pick startup entries to disable
  [switch]   $SelectBlocklist,           # interactive: pick running EXEs to block

  [switch]   $UseSavedBlocklist,         # read from file if -Blocklist not provided
  [switch]   $SaveBlocklist,             # save current blocklist to file

  [int]      $PollSeconds = 3,

  [switch] $InstallSelfTask,
  [switch] $RemoveSelfTask
)

# ---------- helpers ----------
function New-DirectoryIfMissing { param([string]$Path) if (-not (Test-Path $Path)) { New-Item -ItemType Directory -Path $Path | Out-Null } }
function Write-Info($m){ Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Warn($m){ Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err ($m){ Write-Host "[X] $m" -ForegroundColor Red }

$ErrorActionPreference = 'Stop'
$AppRoot = "$env:ProgramData\ProcGuard"
$BlocklistFile = Join-Path $AppRoot 'blocklist.txt'
New-DirectoryIfMissing $AppRoot
New-DirectoryIfMissing (Split-Path $OutJson -Parent)

function Test-GridViewExists { return [bool](Get-Command Out-GridView -ErrorAction SilentlyContinue) }

function Select-FromList {
  param(
    [Parameter(Mandatory)] $InputObjects,
    [string] $Title = "Select",
    [string[]] $Properties = @(),
    [switch] $Multi
  )
  if ((@($InputObjects)).Count -eq 0) { return @() }

  if (Test-GridViewExists) {
    $gridViewOptions = @{ Title = $Title; PassThru = $true }
    if ($Multi) { $gridViewOptions['OutputMode'] = 'Multiple' } else { $gridViewOptions['OutputMode'] = 'Single' }
    if ($Properties -and $Properties.Count -gt 0) {
      $InputObjects | Select-Object $Properties | Out-GridView @gridViewOptions
    } else {
      $InputObjects | Out-GridView @gridViewOptions
    }
  } else {
    # Console fallback: list with numbers, comma ranges accepted
    $list = $InputObjects | Select-Object *
    $i = 1
    $list | ForEach-Object {
      $line = if ($_.PSObject.Properties.Match('Id')) { $_.Id } else { $_.ToString() }
      Write-Host ("[{0}] {1}" -f $i, $line)
      $i++
    }
  $mode = if ($Multi) { "multiple (e.g., 1,3-5)" } else { "one index" }
    $sel = Read-Host "Select $mode for '$Title' or Enter to cancel"
    if (-not $sel) { return @() }
    $idx = @()
    foreach ($token in $sel -split '\s*,\s*') {
      if ($token -match '^\d+$') { $idx += [int]$token }
      elseif ($token -match '^(\d+)-(\d+)$') { $idx += ([int]$matches[1]..[int]$matches[2]) }
    }
    $idx = $idx | Where-Object { $_ -ge 1 -and $_ -le $list.Count } | Sort-Object -Unique
    $out = foreach ($n in $idx) { $list[$n-1] }
    if ($Multi) { $out } else { ,$out[0] }
  }
}

# ---------- inventory ----------
function Get-StartupRegistryItems {
  $paths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
  )
  foreach ($rk in $paths) {
    if (Test-Path $rk) {
      $key = Get-Item $rk
      foreach ($v in $key.GetValueNames()) {
        [pscustomobject]@{
          Kind    = 'RegistryRun'
          Id      = "REG:$($rk):$($v)"
          Scope   = if ($rk -like 'HKCU:*') {'User'} else {'Machine'}
          Name    = $v
          Command = $key.GetValue($v)
          Source  = $rk
        }
      }
    }
  }
}
function Get-StartupFolderItems {
  $user = [Environment]::GetFolderPath('Startup')
  $common = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp"
  foreach ($p in @($user,$common)) {
    if (Test-Path $p) {
      Get-ChildItem $p -File -Force | ForEach-Object {
        [pscustomobject]@{
          Kind    = 'StartupFolder'
          Id      = "STARTUP:$($_.FullName)"
          Scope   = if ($p -eq $user) {'User'} else {'Machine'}
          Name    = $_.Name
          Command = $_.FullName
          Source  = $p
        }
      }
    }
  }
}
function Get-LogonScheduledTasks {
  try {
    Get-ScheduledTask | ForEach-Object {
      $t = $_
      $trigs = ($t.Triggers | Where-Object { $_.TriggerType -eq 'Logon' })
      if ($trigs) {
        [pscustomobject]@{
          Kind    = 'ScheduledTaskLogon'
          Id      = "TASK:$($t.TaskPath.Trim())$($t.TaskName)"
          Scope   = if ($t.Principal.LogonType -eq 'InteractiveToken' -or $t.Principal.UserId) {'User'} else {'Machine'}
          Name    = $t.TaskName
          Command = ($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() }) -join ' | '
          Source  = 'TaskScheduler'
        }
      }
    }
  } catch {}
}
function Get-AutoServices {
  Get-CimInstance Win32_Service |
    Where-Object { $_.StartMode -in @('Auto','Automatic') } |
    ForEach-Object {
      [pscustomobject]@{
        Kind    = 'ServiceAuto'
        Id      = "SVC:$($_.Name)"
        Scope   = if ($_.StartName -like 'LocalSystem' -or $_.StartName -like 'NT*') {'Machine'} else {'User'}
        Name    = $_.Name
        Command = $_.PathName
        Source  = 'Win32_Service'
      }
    }
}
function Get-StartupInventory {
  @( Get-StartupRegistryItems
     Get-StartupFolderItems
     Get-LogonScheduledTasks
     Get-AutoServices )
}

# ---------- disable logic ----------
function Disable-StartupItem {
  param([string]$Id,[switch]$WhatIfDisable)
  if ($Id -like 'REG:*') {
    $parts = $Id.Substring(4).Split(':')
    $rk = ($parts[0..($parts.Length-2)] -join ':')
    $name = $parts[-1]
    if ($WhatIfDisable) { Write-Info "WHATIF remove Run value: $rk -> $name"; return }
    Remove-ItemProperty -Path $rk -Name $name -ErrorAction SilentlyContinue
  }
  elseif ($Id -like 'STARTUP:*') {
    $file = $Id.Substring(8)
    $q = "$env:ProgramData\ProcGuard\StartupQuarantine"
    New-DirectoryIfMissing $q
    if ($WhatIfDisable) { Write-Info "WHATIF move $file -> $q"; return }
    if (Test-Path $file) { Move-Item -Path $file -Destination $q -Force }
  }
  elseif ($Id -like 'TASK:*') {
    $name = $Id.Substring(5)
    if ($WhatIfDisable) { Write-Info "WHATIF Disable-ScheduledTask $name"; return }
    Disable-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
  }
  elseif ($Id -like 'SVC:*') {
    $svc = $Id.Substring(4)
    if ($WhatIfDisable) { Write-Info "WHATIF Disable service $svc"; return }
    try { Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue } catch {}
    try { Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue } catch {}
  }
}

# ---------- enforcement ----------
$global:ProcGuard_Registered = $false
$global:ProcGuard_EventSub = $null

function Start-ProcEnforcer {
  param([string[]]$Names,[int]$PollSeconds)
  $namesLower = $Names | ForEach-Object { $_.ToLower() } | Sort-Object -Unique
  if (-not $namesLower) { Write-Err "Empty blocklist"; return }
  Write-Info "Blocklist: $($namesLower -join ', ')"

  # initial sweep
  Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $namesLower -contains ($_.ProcessName + '.exe').ToLower()
  } | ForEach-Object {
    try { Stop-Process -Id $_.Id -Force -ErrorAction Stop; Write-Info "Killed $_.Name (PID=$($_.Id))" } catch {}
  }

  # watcher
  $query = "SELECT * FROM __InstanceCreationEvent WITHIN 1 WHERE TargetInstance ISA 'Win32_Process'"
  $global:ProcGuard_EventSub = Register-CimIndicationEvent -Query $query -ClassName __InstanceCreationEvent -SourceIdentifier 'ProcGuardWatcher'
  $global:ProcGuard_Registered = $true
  Write-Info "Watcher on. Poll every $PollSeconds s."

  $lastPoll = [datetime]::MinValue
  while ($true) {
    $e = Wait-Event -SourceIdentifier 'ProcGuardWatcher' -Timeout 1
    while ($e) {
      try {
        $proc = $e.SourceEventArgs.NewEvent.TargetInstance
        $exe  = $proc.Name
        if ($exe -and ($namesLower -contains $exe.ToLower())) {
          try { Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop; Write-Info "Killed on start: $exe PID=$($proc.ProcessId)" } catch {}
        }
      } finally {
        Remove-Event -EventIdentifier $e.EventIdentifier -ErrorAction SilentlyContinue
      }
      $e = Get-Event -SourceIdentifier 'ProcGuardWatcher' | Select-Object -First 1
    }
    if ((Get-Date) -gt $lastPoll.AddSeconds($PollSeconds)) {
      $lastPoll = Get-Date
      Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
        $exe = ($_.ProcessName + '.exe').ToLower()
        if ($namesLower -contains $exe) {
          try { Stop-Process -Id $_.Id -Force -ErrorAction Stop; Write-Info "Polled kill: $exe PID=$($_.Id)" } catch {}
        }
      }
    }
  }
}

# ---------- scheduled task ----------
function Install-ProcGuardTask {
  $me = $MyInvocation.MyCommand.Path
  if (-not $me) { throw "Save script to disk first." }
  $taskName = 'ProcGuard'
  $argBlock = @()
  if ($Blocklist -and $Blocklist.Count -gt 0) { $argBlock += "-Blocklist `"$($Blocklist -join ',')`"" }
  else { $argBlock += "-UseSavedBlocklist" }
  $action = New-ScheduledTaskAction -Execute 'pwsh.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$me`" $($argBlock -join ' ') -Enforce"
  $trigger = New-ScheduledTaskTrigger -AtLogOn
  $principal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Administrators' -RunLevel Highest
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
  Write-Info "Installed Scheduled Task '$taskName'."
}
function Remove-ProcGuardTask {
  Unregister-ScheduledTask -TaskName 'ProcGuard' -Confirm:$false -ErrorAction SilentlyContinue
  Write-Info "Removed Scheduled Task 'ProcGuard'."
}

# ---------- I/O helpers ----------
function Get-BlocklistFile {
  if (Test-Path $BlocklistFile) {
    Get-Content -Path $BlocklistFile | Where-Object { $_ -match '\S' } | ForEach-Object {
      $_.Trim().ToLower()
    } | Sort-Object -Unique
  } else { @() }
}
function Set-BlocklistFile([string[]]$names) {
  New-DirectoryIfMissing $AppRoot
  $names | Sort-Object -Unique | Set-Content -Path $BlocklistFile -Encoding UTF8
  Write-Info "Saved blocklist: $BlocklistFile"
}

# ---------- main ----------
try {
  if ($ListStartup) {
    $inv = Get-StartupInventory
    $inv | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 -Path $OutJson
    Write-Info "Startup inventory written: $OutJson"
  }

  if ($SelectStartup) {
    $inv = Get-StartupInventory | Sort-Object Kind, Scope, Name
  $picked = Select-FromList -InputObjects $inv -Title "Disable these startup items" -Properties @('Kind','Scope','Id','Name','Command') -Multi
    if ($picked) {
      foreach ($p in $picked) { Disable-StartupItem -Id $p.Id -WhatIfDisable:$WhatIfDisable }
      if ($WhatIfDisable) { Write-Info "Dry-run complete. Re-run without -WhatIfDisable to apply." }
      else { Write-Info "Selected startup items disabled." }
    } else { Write-Info "No items selected." }
  }

  if ($DisableStartupIds) {
    foreach ($id in $DisableStartupIds) { Disable-StartupItem -Id $id -WhatIfDisable:$WhatIfDisable }
    if ($WhatIfDisable) { Write-Info "Dry-run only. Re-run without -WhatIfDisable to apply." }
  }

  # interactive process picker
  if ($SelectBlocklist) {
    $procs = Get-Process -ErrorAction SilentlyContinue |
      Sort-Object ProcessName -Unique |
      ForEach-Object { [pscustomobject]@{ EXE = ($_.ProcessName + '.exe') } }
  $chosen = Select-FromList -InputObjects $procs -Title "Select EXEs to block" -Properties @('EXE') -Multi
    if ($chosen) {
      $Blocklist = ($chosen | Select-Object -ExpandProperty EXE | Sort-Object -Unique)
      Write-Info "Chosen blocklist: $($Blocklist -join ', ')"
    } else {
      Write-Info "No processes selected."
    }
  }

  if ($UseSavedBlocklist -and (-not $Blocklist -or $Blocklist.Count -eq 0)) {
  $Blocklist = Get-BlocklistFile
    if ($Blocklist.Count -gt 0) { Write-Info "Loaded saved blocklist: $($Blocklist -join ', ')" }
    else { Write-Warn "Saved blocklist empty or missing at $BlocklistFile" }
  }

  if ($SaveBlocklist -and $Blocklist -and $Blocklist.Count -gt 0) {
  Set-BlocklistFile -names $Blocklist
  }

  if ($InstallSelfTask) { Install-ProcGuardTask }
  if ($RemoveSelfTask)  { Remove-ProcGuardTask  }

  if ($Enforce) {
    if (-not $Blocklist -or $Blocklist.Count -eq 0) {
      Write-Err "Provide -Blocklist, or use -SelectBlocklist, or -UseSavedBlocklist"
      exit 1
    }
    Start-ProcEnforcer -Names $Blocklist -PollSeconds $PollSeconds
  }

} finally {
  if ($global:ProcGuard_Registered -and $global:ProcGuard_EventSub) {
    Unregister-Event -SourceIdentifier 'ProcGuardWatcher' -ErrorAction SilentlyContinue
    $global:ProcGuard_EventSub = $null
    $global:ProcGuard_Registered = $false
  }
}
