# Requires: Windows PowerShell 5.1+ or PowerShell 7+
# File: Invoke-RunspaceParallel.ps1

using namespace System.Collections.Concurrent
using namespace System.Management.Automation
using namespace System.Management.Automation.Runspaces
using namespace System.Threading

function Invoke-RunspaceParallel {
    [CmdletBinding()]
    param(
        # Items to process
        [Parameter(Mandatory, ValueFromPipeline)]
        [object[]]$InputObject,

        # Your work as a ScriptBlock that accepts: param($item, $token)
        [Parameter(Mandatory)]
        [ScriptBlock]$ScriptBlock,

        # Max concurrent workers
        [int]$ThrottleLimit = [Environment]::ProcessorCount,

        # Optional variables to copy into each runspace (names only)
        [string[]]$UsingVariables = @(),

        # Show Write-Progress
        [switch]$ShowProgress,

        # Cancellation token source to allow external cancel control (optional)
        [System.Threading.CancellationTokenSource]$CancellationTokenSource
    )

    begin {
        # Create or adopt a CTS
        $cts = $CancellationTokenSource
        if (-not $cts) { $cts = [CancellationTokenSource]::new() }
        $token = $cts.Token

        # Build an InitialSessionState to copy selected variables safely
        $iss = [InitialSessionState]::CreateDefault()
        foreach ($name in $UsingVariables) {
            if (Get-Variable -Name $name -Scope 0 -ea SilentlyContinue) {
                $val = (Get-Variable -Name $name -Scope 0).Value
                $var = New-Object System.Management.Automation.Runspaces.SessionStateVariableEntry($name, $val, "Copied for parallel")
                $null = $iss.Variables.Add($var)
            } else {
                Write-Verbose "Variable '$name' not found; skipping."
            }
        }

        # MTA is usually best; STA only if you must touch COM/STA objects
        $pool = [RunspaceFactory]::CreateRunspacePool(1, [Math]::Max(1,$ThrottleLimit), $iss, $Host)
        $pool.ApartmentState = 'MTA'
        $pool.Open()

        $results = [System.Collections.Concurrent.ConcurrentBag[object]]::new()
        $errors  = [System.Collections.Concurrent.ConcurrentBag[ErrorRecord]]::new()
        $handles = New-Object System.Collections.Generic.List[System.IAsyncResult]
        $powers  = New-Object System.Collections.Generic.List[System.Management.Automation.PowerShell]

        $total = 0
        $done  = 0
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    }

    process {
        foreach ($item in $InputObject) {
            if ($token.IsCancellationRequested) { break }

            $ps = [PowerShell]::Create()
            $ps.RunspacePool = $pool

            # Wrap user script with param signature + robust error capture
            $sb = {
                param($item, [System.Threading.CancellationToken]$token, [scriptblock]$user)
                if ($token.IsCancellationRequested) { return }

                try {
                    & $user.InvokeReturnAsIs($item, $token)
                }
                catch {
                    # Bubble up as a structured error object so we don’t lose it
                    $err = $_
                    $e = [System.Management.Automation.ErrorRecord]::new($err.Exception, $err.FullyQualifiedErrorId, $err.CategoryInfo.Category, $item)
                    $PSCmdlet = $null # not available here; we just return the error
                    # Tag it so the parent can separate errors from results
                    [pscustomobject]@{
                        __isError = $true
                        Error     = $e
                        Item      = $item
                    }
                }
            }

            $ps.AddScript($sb).AddArgument($item).AddArgument($token).AddArgument($ScriptBlock) | Out-Null

            $async = $ps.BeginInvoke()
            $null = $handles.Add($async)
            $null = $powers.Add($ps)
            $total++
        }
    }

    end {
        try {
            $lastPct = -1
            for ($i = 0; $i -lt $handles.Count; $i++) {
                if ($token.IsCancellationRequested) { break }

                $async = $handles[$i]
                $ps    = $powers[$i]
                try {
                    $output = $ps.EndInvoke($async)
                    foreach ($o in $output) {
                        if ($null -ne $o -and ($o -is [psobject]) -and $o.PSObject.Properties.Name -contains '__isError') {
                            # Structured error payload from worker
                            $errors.Add($o.Error)
                        } else {
                            $results.Add($o)
                        }
                    }
                } catch {
                    $errors.Add($_)
                } finally {
                    $ps.Dispose()
                }

                $done++
                if ($ShowProgress) {
                    $pct = [int](100 * $done / [Math]::Max(1,$total))
                    if ($pct -ne $lastPct) {
                        Write-Progress -Activity "Parallel work ($done/$total)" -Status "Elapsed $($stopwatch.Elapsed.ToString())" -PercentComplete $pct
                        $lastPct = $pct
                    }
                }
            }
        } finally {
            if ($ShowProgress) { Write-Progress -Activity "Parallel work" -Completed -Status "Done" }
            $pool.Close(); $pool.Dispose()
            $stopwatch.Stop()
        }

        # Surface errors without losing pipeline success
        foreach ($e in $errors) {
            Write-Error $e
        }

        # Emit results in the original pipeline order? That costs memory + sorting.
        # Here we choose throughput: emit as completed (already collected).
        return $results
    }
}

# Helper to create a CTS you can cancel from another scope (Ctrl+C won’t stop runspaces).
function New-CancellationTokenSource {
    [CmdletBinding()]
    param()
    return [System.Threading.CancellationTokenSource]::new()
}
