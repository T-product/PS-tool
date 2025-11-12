<#  
.SYNOPSIS  
  Day-one Windows optimizations: power plan, remove bloat, install Scoop & your dev tools.  
#>

function Assert-Admin {
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentUser)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Must be run as Administrator."
    }
}
    $highPerf = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
    powercfg /S $highPerf
    Write-Host " done."


function Remove-AppxBloat {
    param([string[]] $PackageNames)
    foreach ($pkg in $PackageNames) {
        Write-Host "→ Removing Appx package '$pkg'…" -NoNewline
        Get-AppxPackage -Name $pkg -AllUsers -ErrorAction SilentlyContinue |
            Remove-AppxPackage -Verbose:$false -ErrorAction SilentlyContinue
        # remove provisioned package so it won’t re-install for new users
        Get-AppxProvisionedPackage -Online |
            Where-Object DisplayName -EQ $pkg |
            Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
        Write-Host " done."
    }
}

function Uninstall-ProgramByName {
    param([string] $NameMatch)
    Write-Host "→ Uninstalling programs matching '$NameMatch'…"
    # Use winget if available, otherwise fallback to WMI
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget uninstall --name "$NameMatch" --silent --accept-source-agreements --accept-package-agreements |
            Out-Null
    } else {
        Get-WmiObject -Class Win32_Product |
            Where-Object Name -Match $NameMatch |
            ForEach-Object { $_.Uninstall() | Out-Null }
    }
    Write-Host "   done."
}

function Install-ScoopAndBuckets {
    if (-not (Test-Path "$env:USERPROFILE\scoop")) {
        Write-Host "→ Installing Scoop…"
        Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force
        Invoke-Expression (New-Object Net.WebClient).DownloadString('https://get.scoop.sh')
    } else {
        Write-Host "→ Scoop already installed."
    }

    Write-Host "→ Adding Scoop buckets: extras, versions…"
    scoop bucket add extras      2>$null
    scoop bucket add versions    2>$null
    Write-Host "   done."
}

function Install-DevPackages {
    param([string[]] $Packages)
    foreach ($pkg in $Packages) {
        Write-Host "→ Installing '$pkg' via Scoop…" -NoNewline
        scoop install $pkg --global 2>$null
        Write-Host " done."
    }
}

# === MAIN ===
Assert-Admin

# 1. Power plan
Set-HighPerfPowerPlan

# 2. Remove UWP bloat + TeamViewer
$bloat = @(
  "Microsoft.SolitaireCollection",
  "Microsoft.GetHelp",
  "Microsoft.Microsoft3DViewer",
  "Microsoft.People",
  "Microsoft.WindowsCamera"
)
Remove-AppxBloat -PackageNames $bloat
Uninstall-ProgramByName -NameMatch "TeamViewer"

# 3. Scoop & buckets
Install-ScoopAndBuckets

# 4. Your dev tools (customize this list)
$devTools = @(
  "git",
  "python313",
  "nodejs",
  "vscode",
  "7zip",
  "firefox"
  
  
)
Install-DevPackages -Packages $devTools

Write-Host "`n✅ First-pass setup complete." -ForegroundColor Green
