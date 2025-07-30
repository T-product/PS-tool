function Show-Menu {
    param(
        [string[]]$Items,
        [string]  $Prompt = '← Back · ↑/↓ Navigate · →/Enter Select · D Disks · X Exit · C Open VS Code'
    )

    # 1) Initial draw of prompt
    Clear-Host
    Write-Host $Prompt -ForegroundColor Yellow
    $startRow = [Console]::CursorTop

    # 2) Compute how many lines fit below the prompt
    $visible = [Console]::WindowHeight - $startRow - 1
    if ($visible -le 0) { $visible = 1 }

    # 3) State
    $windowStart = 0
    $selected    = 0

    # 4) Helper to redraw just the visible slice
    function Show-Page {
        for ($i = 0; $i -lt $visible; $i++) {
            $itemIndex = $windowStart + $i
            [Console]::SetCursorPosition(0, $startRow + $i)

            if ($itemIndex -ge $Items.Count) {
                # blank line
                [Console]::Write("".PadRight([Console]::WindowWidth))
            }
            else {
                $text = "  " + $Items[$itemIndex]
                if ($itemIndex -eq $selected) {
                    [Console]::BackgroundColor = 'DarkCyan'
                    [Console]::ForegroundColor = 'White'
                }
                [Console]::Write($text.PadRight([Console]::WindowWidth))
                [Console]::ResetColor()
            }
        }
    }

    # 5) Initial paint
    Show-Page

    # 6) Key loop
    while ($true) {
        $key = [Console]::ReadKey($true)

        switch ($key.Key) {
            'UpArrow'   { if ($selected   -gt 0)                  { $selected-- } }
            'DownArrow' { if ($selected   -lt $Items.Count - 1)   { $selected++ } }
            'LeftArrow' { return @{ Key='Back';   Index=$null } }
            'RightArrow' { return @{ Key='Select'; Index=$selected } }
            'Enter'     { return @{ Key='Select'; Index=$selected } }
            'X'         { return @{ Key='Exit';   Index=$null } }
            'C'         { return @{ Key='Code';   Index=$null } }
            'D'         { return @{ Key='Drive';  Index=$null } }
            'P'         { return @{ Key='Preview'; Index=$selected } }
            'E'         { return @{ Key='Edit';    Index=$selected } }
            default     { continue }
        }   

        # adjust window start if we moved off the page
        if ($selected -lt $windowStart) {
            $windowStart = $selected
        }
        elseif ($selected -ge $windowStart + $visible) {
            $windowStart = $selected - $visible + 1
        }

        Show-Page
    }
}


# -------------------------------------------------------
$RootDir    = (Get-Location).Path
$CurrentDir = $RootDir

while ($true) {
    $dirs  = Get-ChildItem -Path $CurrentDir -Directory | Sort-Object Name
    $files = Get-ChildItem -Path $CurrentDir -File | Sort-Object Name

    $menuItems = @(); $actions = @()
    foreach ($d in $dirs)  { $menuItems += "$($d.Name)";    $actions += @{ Type='Dir';    Path=$d.FullName } }
    foreach ($f in $files) { $menuItems += "[S] $($f.Name)";    $actions += @{ Type='Script'; Path=$f.FullName } }
    # $menuItems += '[X] Exit';      $actions += @{ Type='Exit' }

    Write-Host "Current Directory: $CurrentDir`n" -ForegroundColor Cyan
    $result = Show-Menu -Items $menuItems

        # Drive switch
    if ($result.Key -eq 'Drive') {
        $drives = Get-PSDrive -PSProvider FileSystem | Select-Object -ExpandProperty Name
        $driveMenu = $drives | ForEach-Object { "$_`:" }
        $chosen = Show-Menu -Items $driveMenu -Prompt "Select a drive"
        if ($chosen.Key -eq 'Select' -and $null -ne $chosen.Index) {
            $CurrentDir = "$($drives[$chosen.Index]):\"
        }
        continue
    }


    # Immediate exit on X
    if ($result.Key -eq 'Exit') {
        Set-Location $CurrentDir
        return
    }
        # Open VS Code on C
    if ($result.Key -eq 'Code') {
        Set-Location $CurrentDir
        code .
        continue
    }
    # Back one level
    if ($result.Key -eq 'Back') {
        $parent = Split-Path $CurrentDir -Parent
        if ($parent -and ($parent -ne $CurrentDir)) {
            $CurrentDir = $parent
        }
        continue
    }

    # Select dir or script
    $choice = $actions[$result.Index]
    switch ($choice.Type) {
        'Dir' {
            $CurrentDir = $choice.Path
        }
        'Script' {
        if ($result.Key -eq 'Run' -or $result.Key -eq 'Select') {
            Clear-Host
            Write-Host "Running: $($choice.Path)`n" -ForegroundColor Green
            & $choice.Path
            Write-Host "`nPress any key to continue..." -ForegroundColor Yellow
            [Console]::ReadKey($true) > $null
            continue
            }
        }
    }
}
