<#
.SYNOPSIS
    Apply network-throttling and QoS registry tweaks, then restart dependent services.

.DESCRIPTION
    - Sets NetworkThrottlingIndex to 0xFFFFFFFF (disable throttling)
    - Sets NonBestEffortLimit to 0 (remove bandwidth cap)
    - Restarts Audio, DHCP, NSI and WLAN services

.NOTES
    Requires elevation.
#>

function Assert-Admin {
    $isAdmin = ([Security.Principal.WindowsPrincipal] `
        [Security.Principal.WindowsIdentity]::GetCurrent()`
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Throw "Script must be run as Administrator."
    }
}

function Set-RegistryDword {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][uint32] $Value
    )
    try {
        $current = Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop |
                   Select-Object -ExpandProperty $Name
        if ($current -eq $Value) {
            Write-Verbose "[$Name] already set to 0x{0:X8}" -f $Value
            return
        }
        Write-Verbose "Updating [$Name]: 0x{0:X8} → 0x{1:X8}" -f $current, $Value
    } catch {
        Write-Verbose "Creating new property [$Name] with value 0x{0:X8}" -f $Value
    }

    $target = "$Path\$Name"
    if ($PSCmdlet.ShouldProcess($target, "Set DWORD to 0x{0:X8}" -f $Value)) {
        New-Item -Path $Path -Force | Out-Null
        New-ItemProperty -Path $Path -Name $Name `
            -PropertyType DWord -Value $Value -Force -ErrorAction Stop
    } else {
        Write-Verbose "WhatIf: would set $target to 0x{0:X8}" -f $Value
    }
}

function Restart-ServicesSafely {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string[]] $ServiceNames
    )
    foreach ($svc in $ServiceNames) {
        Write-Verbose "Restarting service '$svc'..."
        Try {
            if ($PSCmdlet.ShouldProcess($svc, 'Restart service')) {
                Restart-Service -Name $svc -Force -ErrorAction Stop
            } else {
                Write-Verbose "WhatIf: would restart service '$svc'."
            }
        } catch {
            Write-Warning "Could not restart '$svc': $_"
        }
    }
}

# === Main ===
Assert-Admin
$VerbosePreference = "Continue"

$registryEdits = @(
    @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"
       Name = "NetworkThrottlingIndex"
       Value = 0xFFFFFFFF },     # disable network throttling
    @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched"
       Name = "NonBestEffortLimit"
       Value = 0 }               # remove QoS cap
)

foreach ($edit in $registryEdits) {
    Set-RegistryDword @edit
}

# Services whose restart makes the tweaks take effect
$servicesToRestart = "AudioSrv","DHCP","nsi","WlanSvc"
Restart-ServicesSafely -ServiceNames $servicesToRestart

Write-Output "All tweaks applied successfully."
Write-Verbose "All tweaks applied successfully."


