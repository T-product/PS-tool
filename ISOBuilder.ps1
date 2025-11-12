<#
Custom Windows ISO Builder
Author: Travis (modular, reproducible, reversible build)
#>

# === SETTINGS ===
$ISO_Source   = "D:\OS_Original\Win11.iso"
$Build_Folder = "D:\ISO_Build"
$Mount_Folder = "C:\Mount"
$Driver_Folder = "D:\Drivers"      # Signed drivers
$App_Folder    = "D:\AppPayload"   # Silent installers
$Final_ISO     = "D:\CustomOS.iso"

# =================
[CmdletBinding(SupportsShouldProcess=$true)]
param()

function Step1_PrepWorkspace {
    Write-Output "== Step 1: Prep Workspace =="
    if ($PSCmdlet.ShouldProcess($Build_Folder, 'Create workspace directory')) {
        New-Item -ItemType Directory -Force -Path $Build_Folder | Out-Null
    }

    if ($PSCmdlet.ShouldProcess($ISO_Source, 'Mount ISO')) {
        Mount-DiskImage -ImagePath $ISO_Source
    }

    $vol = Get-Volume -DiskImage $ISO_Source

    if ($PSCmdlet.ShouldProcess("$($vol.DriveLetter):\ -> $Build_Folder", 'Copy files from mounted ISO')) {
        robocopy "$($vol.DriveLetter):\" $Build_Folder /E
    }

    if ($PSCmdlet.ShouldProcess($ISO_Source, 'Dismount ISO')) {
        Dismount-DiskImage -ImagePath $ISO_Source
    }
}

function Step2_MountAndInjectDrivers {
    Write-Output "== Step 2: Mount and Inject Drivers =="
    if ($PSCmdlet.ShouldProcess("$Build_Folder\sources\install.wim", 'Mount WIM')) {
        dism /Mount-WIM /WimFile:"$Build_Folder\sources\install.wim" /index:1 /MountDir:$Mount_Folder
    }

    if ($PSCmdlet.ShouldProcess($Mount_Folder, 'Add drivers to image')) {
        dism /Image:$Mount_Folder /Add-Driver /Driver:$Driver_Folder /Recurse
    }

    if ($PSCmdlet.ShouldProcess($Mount_Folder, 'Unmount and commit WIM')) {
        dism /Unmount-WIM /MountDir:$Mount_Folder /Commit
    }
}

function Step3_StageApplications {
    Write-Output "== Step 3: Stage Applications =="
    # Use a literal path for the special $OEM$ folder name (avoid variable interpolation)
    $OEMPath = Join-Path $Build_Folder 'sources\$OEM$\$\Setup\Scripts'

    if ($PSCmdlet.ShouldProcess($OEMPath, 'Create OEM scripts folder')) {
        New-Item -ItemType Directory -Force -Path $OEMPath | Out-Null
    }

    if ($PSCmdlet.ShouldProcess($App_Folder, "Copy applications to $OEMPath")) {
        Copy-Item "$App_Folder\*" $OEMPath -Recurse
    }

    $SetupComplete = @'
@echo off
start /wait "%~dp0app1.exe" /S
start /wait "%~dp0app2.exe" /VERYSILENT
exit /b 0
'@

    if ($PSCmdlet.ShouldProcess((Join-Path $OEMPath 'SetupComplete.cmd'), 'Write SetupComplete.cmd')) {
        Set-Content -Path (Join-Path $OEMPath "SetupComplete.cmd") -Value $SetupComplete -Encoding ASCII
    }
}

function Step4_AddConfigs {
    Write-Output "== Step 4: Add Configs & Tweaks =="
    if ($PSCmdlet.ShouldProcess('D:\Tweaks\tweaks.reg', 'Copy tweaks.reg into build folder')) {
        Copy-Item "D:\Tweaks\tweaks.reg" $Build_Folder -Force
    }
    # Example: reg import tweaks.reg post‑install via SetupComplete
}

function Step5_TestVM {
    Write-Output "== Step 5: Test in VM =="
    Write-Output "Import $Final_ISO into your Hyper‑V/VMware/VirtualBox for validation."
}

function Step6_RepackISO {
    Write-Output "== Step 6: Repack ISO =="
    if ($PSCmdlet.ShouldProcess($Final_ISO, 'Repack folder into ISO')) {
        oscdimg -m -o -u2 -udfver102 $Build_Folder $Final_ISO
    }
}

# ==== MENU ====
$menu = @"
Select step(s) to run:
1. Prep Workspace
2. Mount & Inject Drivers
3. Stage Applications
4. Add Configs/Tweaks
5. Test in VM (manual)
6. Repack ISO
7. Run All
"@
Write-Output $menu
$choice = Read-Host "Enter choice(s), comma separated"

foreach ($c in $choice -split ",") {
    switch ($c.Trim()) {
        "1" { Step1_PrepWorkspace }
        "2" { Step2_MountAndInjectDrivers }
        "3" { Step3_StageApplications }
        "4" { Step4_AddConfigs }
        "5" { Step5_TestVM }
        "6" { Step6_RepackISO }
        "7" {
            Step1_PrepWorkspace
            Step2_MountAndInjectDrivers
            Step3_StageApplications
            Step4_AddConfigs
            Step5_TestVM
            Step6_RepackISO
        }
    }
}
