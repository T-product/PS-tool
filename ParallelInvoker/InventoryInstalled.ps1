# Gather items to process (programs with uninstall metadata)
$items = foreach ($root in 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
                           'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                           'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
    if (Test-Path $root) {
        Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue
            if ($p.DisplayName) {
                [pscustomobject]@{
                    DisplayName     = $p.DisplayName
                    DisplayVersion  = $p.DisplayVersion
                    Publisher       = $p.Publisher
                    UninstallString = $p.UninstallString
                    QuietUninstall  = $p.QuietUninstallString
                    KeyPath         = $_.PsPath
                }
            }
        }
    }
}

$cts = New-CancellationTokenSource

$results = $items |
    Invoke-RunspaceParallel -ThrottleLimit 8 -ShowProgress `
        -UsingVariables @() `
        -CancellationTokenSource $cts `
        -ScriptBlock {
            param($app, $token)

            if ($token.IsCancellationRequested) { return }

            # Resolve uninstall path if possible (very approximate)
            $exe = $null
            if ($app.UninstallString) {
                # Strip quotes and args
                $raw = $app.UninstallString
                $candidate = $raw -replace '^\s*"?([^"]+)"?.*$', '$1'
                try {
                    $exe = if (Test-Path $candidate) { (Resolve-Path $candidate).Path } else { $candidate }
                } catch { $exe = $candidate }
            }

            # Check file existence/lightweight info
            $exists = $false
            $size   = $null
            if ($exe -and (Test-Path $exe)) {
                $exists = $true
                try { $size = (Get-Item $exe).Length } catch {}
            }

            [pscustomobject]@{
                Name            = $app.DisplayName
                Version         = $app.DisplayVersion
                Publisher       = $app.Publisher
                UninstallEXE    = $exe
                UninstallExists = $exists
                UninstallBytes  = $size
                RegistryKey     = $app.KeyPath
            }
        }

$results | Sort-Object Name | Format-Table -Auto
