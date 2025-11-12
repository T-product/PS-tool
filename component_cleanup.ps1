# Define the choices
$yes  = New-Object System.Management.Automation.Host.ChoiceDescription "&Yes","Proceed with cleanup"
$no   = New-Object System.Management.Automation.Host.ChoiceDescription "&No","Skip cleanup and exit"
$choices = [System.Management.Automation.Host.ChoiceDescription[]]($yes, $no)

# Prompt the user
$selection = $Host.UI.PromptForChoice(
    "Confirm DISM Cleanup",            # title
    "This will remove superseded components and optionally reset the base. Continue?",  # message
    $choices,                          # choices array
    1                                  # default index (1 = No)
)

if ($selection -eq 0) {
    # User chose Yes
    Write-Output "Starting component cleanup…"

    if ($PSCmdlet.ShouldProcess('ComponentStore','Analyze component store')) {
        dism.exe /Online /Cleanup-Image /AnalyzeComponentStore
    } else { Write-Verbose 'Would run AnalyzeComponentStore' }

    if ($PSCmdlet.ShouldProcess('ComponentStore','Start component cleanup')) {
        dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet
    } else { Write-Verbose 'Would run StartComponentCleanup' }

    # If you also want to reset base—irreversible, but reclaims more space:
    if ($PSCmdlet.ShouldProcess('ComponentStore','Reset base (irreversible)')) {
        dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase /Quiet
    } else { Write-Verbose 'Would run StartComponentCleanup /ResetBase' }

    Write-Output "DISM cleanup complete (or dry-run)."
}
else {
    Write-Output "Operation aborted by user."
    exit 1
}
