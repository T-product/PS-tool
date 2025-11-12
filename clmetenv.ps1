# =================================================================
# self-elevate.ps1
# =================================================================

# Enable advanced parameters (-WhatIf/-Confirm) and support confirmation
[CmdletBinding(SupportsShouldProcess=$true)]
# If not running as admin, relaunch elevated with Bypass policy
$winPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $winPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = "powershell.exe"
    $psi.Arguments              = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $psi.Verb                   = "runas"
    try {
        [Diagnostics.Process]::Start($psi) | Out-Null
    } catch {
        Write-Error "Elevation declined; exiting."
    }
    exit
}

# =================================================================
# Begin cleanup logic
# =================================================================

# Define all target paths
$paths = @(
    "$env:SystemRoot\SoftwareDistribution\Download\*",
    "$env:SystemRoot\SoftwareDistribution\DataStore\*",
    "$env:SystemRoot\Temp\*",
    "$env:TEMP\*",
    "$env:LOCALAPPDATA\Temp\*",
    "$env:LOCALAPPDATA\Microsoft\Windows\WER\*",
    "$env:LOCALAPPDATA\Microsoft\Windows\INetCache\*",
    "$env:LOCALAPPDATA\Microsoft\Windows\Explorer\thumbcache*.db",
    "$env:SystemRoot\Prefetch\*",
    "$env:APPDATA\Temp\*",
    "$env:USERPROFILE\AppData\LocalLow\Temp\*",
    "$env:APPDATA\Microsoft\Windows\Recent\*",
    "$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations\*",
    "$env:APPDATA\Microsoft\Windows\Recent\CustomDestinations\*",
    "$env:ProgramData\Temp\*",
    "$env:ProgramData\Microsoft\Windows\WER\*",
    "$env:ProgramData\Microsoft\Windows\Tracing\*",
    "$env:SystemDrive\Users\Public\Downloads\*"
)

# Prompt for confirmation before performing destructive cleanup
if (-not $PSBoundParameters.ContainsKey('Force')) {
    $ok = Read-Host "This will permanently delete many system/temp files. Type YES to proceed"
    if ($ok -ne 'YES') { Write-Output 'Aborted by user.'; exit }
}

foreach ($p in $paths) {
    # Use LiteralPath to avoid wildcard surprises
    if ($PSCmdlet.ShouldProcess($p, 'Remove files and folders')) {
        Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Verbose "Would remove: $p"
    }
}

# Clear all event logs (guarded)
if ($PSCmdlet.ShouldProcess('EventLogs','Clear all event logs')) {
    wevtutil el | ForEach-Object { wevtutil cl $_ }
} else { Write-Verbose 'Would clear event logs' }

# Empty all Recycle Bins (guarded)
if ($PSCmdlet.ShouldProcess('RecycleBin','Empty recycle bins')) {
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
} else { Write-Verbose 'Would empty recycle bins' }

Write-Output "Extended cleanup complete (or dry-run if -WhatIf)."

