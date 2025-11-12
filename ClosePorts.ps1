[CmdletBinding(SupportsShouldProcess=$true)]
# Specify the list of ports to block
$portsToBlock = @("7", "9", "13", "17", "19", "135", "445", "5040")

if (-not $PSBoundParameters.ContainsKey('Force')) {
    $ok = Read-Host "This will add firewall rules to block several ports. Type YES to proceed"
    if ($ok -ne 'YES') { Write-Output 'Aborted by user.'; exit }
}

foreach ($port in $portsToBlock) {
    $ruleName = "Block Port $port"
    if ($PSCmdlet.ShouldProcess($ruleName, "Create firewall rule to block TCP port $port")) {
        New-NetFirewallRule -DisplayName $ruleName `
                            -Direction Inbound `
                            -LocalPort $port `
                            -Protocol TCP `
                            -Action Block
        Write-Output "Blocked Port $port"
    } else {
        Write-Verbose "Would block port $port"
    }
}
