param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("Enable", "Disable")]
    [string]$Action
)

function Set-RemoteDesktop {
    param (
        [string]$Mode  # "Enable" or "Disable"
    )

    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server"
    $firewallRule = "RemoteDesktop-UserMode-In-TCP"
    $rdpPort = 3389

    if ($Mode -eq "Enable") {
        Set-ItemProperty -Path $regPath -Name "fDenyTSConnections" -Value 0
        Enable-NetFirewallRule -DisplayGroup "Remote Desktop"
        Write-Output "✅ Remote Desktop ENABLED on port $rdpPort."
    }
    elseif ($Mode -eq "Disable") {
        Set-ItemProperty -Path $regPath -Name "fDenyTSConnections" -Value 1
        Disable-NetFirewallRule -DisplayGroup "Remote Desktop"
        Write-Output "❌ Remote Desktop DISABLED."
    }
    else {
        throw "Invalid action. Use 'Enable' or 'Disable'."
    }
}

Set-RemoteDesktop -Mode $Action
