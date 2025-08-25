#region Settings
# Set this to the folder that contains your scripts
$ScriptsRoot = Join-Path $env:USERPROFILE 'Scripts'
#endregion

#region Core Menu
function Show-Menu {
    param(
        [Parameter(Mandatory)]
        [object[]] $Items,  # objects with Label, Kind, Path
        [string]   $Prompt = '← Back · ↑/↓ Navigate · PgUp/PgDn Page · Home/End Jump · →/Enter Select · D Drives · S Scripts · P Preview · E Edit · X Exit'
    )

    [Console]::CursorVisible = $false
    try {
        Clear-Host
        Write-Host $Prompt -ForegroundColor Yellow
        $startRow = [Console]::CursorTop

        function Get-Visible {
            $h = [Console]::WindowHeight
            $v = $h - $startRow - 1
            if ($v -le 0) { 1 } else { $v }
        }

        $visible     = Get-Visible
        $windowStart = 0
        $selected    = 0
        $lastWidth   = [Console]::WindowWidth
        $lastHeight  = [Console]::WindowHeight

        function Show-Line([int]$rowIdx, [int]$itemIndex) {
            [Console]::SetCursorPosition(0, $startRow + $rowIdx)
            $width = [Console]::WindowWidth
            if ($itemIndex -ge $Items.Count) {
                [Console]::Write("".PadRight($width))
                return
            }
            $item = $Items[$itemIndex]
            $icon = switch ($item.Kind) { 'Dir' {'📁'} 'File' {'📄'} default {'•'} }
            $text = " $icon  $($item.Label)"
            if ($itemIndex -eq $selected) {
                [Console]::BackgroundColor = 'DarkCyan'
                [Console]::ForegroundColor = 'White'
            }
            $line = $text
            if ($line.Length -gt $width) { $line = $line.Substring(0,$width) }
            [Console]::Write($line.PadRight($width))
            [Console]::ResetColor()
        }

        function Show-Page {
            for ($i = 0; $i -lt $visible; $i++) {
                Show-Line -rowIdx $i -itemIndex ($windowStart + $i)
            }
        }

        Show-Page

        while ($true) {
            if ($lastWidth -ne [Console]::WindowWidth -or $lastHeight -ne [Console]::WindowHeight) {
                $lastWidth  = [Console]::WindowWidth
                $lastHeight = [Console]::WindowHeight
                $visible    = Get-Visible
                if     ($selected -lt $windowStart)            { $windowStart = $selected }
                elseif ($selected -ge $windowStart + $visible) { $windowStart = [Math]::Max(0, $selected - $visible + 1) }
                Show-Page
            }

            $key = [Console]::ReadKey($true)

            switch ($key.Key) {
                'UpArrow'   { if ($selected -gt 0) { $selected-- } }
                'DownArrow' { if ($selected -lt $Items.Count - 1) { $selected++ } }
                'PageUp'    { $selected = [Math]::Max(0, $selected - $visible); if ($selected -lt $windowStart) { $windowStart = $selected } }
                'PageDown'  { $selected = [Math]::Min($Items.Count - 1, $selected + $visible); if ($selected -ge $windowStart + $visible) { $windowStart = [Math]::Max(0, $selected - $visible + 1) } }
                'Home'      { $selected = 0; $windowStart = 0 }
                'End'       { $selected = [Math]::Max(0,$Items.Count-1); $windowStart = [Math]::Max(0, $Items.Count - $visible) }
                'LeftArrow' { return @{ Key='Back';    Index=$null } }
                'RightArrow'{ return @{ Key='Select';  Index=$selected } }
                'Enter'     { return @{ Key='Select';  Index=$selected } }
                'S'         { return @{ Key='Scripts'; Index=$null } }
                'D'         { return @{ Key='Drive';   Index=$null } }
                'P'         { return @{ Key='Preview'; Index=$selected } }
                'E'         { return @{ Key='Edit';    Index=$selected } }
                'X'         { return @{ Key='Exit';    Index=$null } }
                'Escape'    { return @{ Key='Exit';    Index=$null } }
                default     { continue }
            }

            if     ($selected -lt $windowStart)            { $windowStart = $selected }
            elseif ($selected -ge $windowStart + $visible) { $windowStart = $selected - $visible + 1 }

            Show-Page
        }
    }
    finally {
        [Console]::ResetColor()
        [Console]::CursorVisible = $true
    }
}
#endregion

#region Helpers
function Get-DirItems([string]$dir) {
    $list = @()
    try {
        $dirs  = Get-ChildItem -Path $dir -Directory -ErrorAction Stop | Sort-Object Name
        $files = Get-ChildItem -Path $dir -File      -ErrorAction Stop | Sort-Object Name
        foreach ($d in $dirs)  { $list += [pscustomobject]@{ Label=$d.Name; Kind='Dir';  Path=$d.FullName } }
        foreach ($f in $files) { $list += [pscustomobject]@{ Label=$f.Name; Kind='File'; Path=$f.FullName } }
    } catch {
        Write-Host "Access denied: $dir" -ForegroundColor Red
    }
    return $list
}

function Show-FilePreview([string]$path) {
    if (-not (Test-Path $path -PathType Leaf)) { return }
    Clear-Host
    Write-Host "Preview: $path" -ForegroundColor Cyan
    $lines = Get-Content -LiteralPath $path -TotalCount 200
    $lines | ForEach-Object { $_ }
    Write-Host "`n(Showing up to first 200 lines). Press any key..." -ForegroundColor Yellow
    [Console]::ReadKey($true) > $null
}

function Invoke-Edit([string]$path) {
    if (-not (Test-Path $path -PathType Leaf)) { return }
    if (Get-Command edit -ErrorAction SilentlyContinue) {
        & edit $path
    } else {
        Start-Process -FilePath "cmd.exe" -ArgumentList "/c","edit `"$path`"" -Wait
    }
}
#endregion

#region File Browser
$RootDir    = (Get-Location).Path
$CurrentDir = $RootDir
$ScriptsRoot = $PSScriptRoot

while ($true) {
    Write-Host "Current Directory: $CurrentDir`n" -ForegroundColor Cyan
    $items = Get-DirItems -dir $CurrentDir
    $result = Show-Menu -Items $items

    switch ($result.Key) {
    'Exit' {
        Set-Location $CurrentDir
        return
    }
    'Drive' {
        $drives = Get-PSDrive -PSProvider FileSystem | Select-Object -ExpandProperty Name
        $driveItems = $drives | ForEach-Object { [pscustomobject]@{ Label = "${_}:"; Kind='Dir'; Path = "${_}:" } }
        $chosen = Show-Menu -Items $driveItems -Prompt "Select a drive"
        if ($chosen.Key -eq 'Select' -and $null -ne $chosen.Index) {
            $CurrentDir = "$($drives[$chosen.Index]):\"
        }
        continue
    }
          'Scripts' {
           if (-not (Test-Path -LiteralPath $ScriptsRoot)) {
                Write-Host "Scripts directory not found: $ScriptsRoot" -ForegroundColor Yellow
                Start-Sleep -Milliseconds 900
                continue
    }
    $CurrentDir = (Resolve-Path -LiteralPath $ScriptsRoot).Path
    continue
}

        'Back' {
            $parent = Split-Path $CurrentDir -Parent
            if ($parent -and ($parent -ne $CurrentDir)) { $CurrentDir = $parent }
            continue
        }
        'Preview' {
            if ($null -ne $result.Index -and $result.Index -lt $items.Count) {
                $item = $items[$result.Index]
                if ($item.Kind -eq 'File') { Show-FilePreview -path $item.Path }
            }
            continue
        }
        'Edit' {
            if ($null -ne $result.Index -and $result.Index -lt $items.Count) {
                $item = $items[$result.Index]
                if ($item.Kind -eq 'File') { Invoke-Edit -path $item.Path }
            }
            continue
        }
        'Select' {
            if ($null -eq $result.Index -or $result.Index -ge $items.Count) { continue }
            $choice = $items[$result.Index]
            switch ($choice.Kind) {
                'Dir'  { $CurrentDir = $choice.Path }
                'File' { Invoke-Edit -path $choice.Path }  # open Edit on file selection
            }
            continue
        }
        default {
            continue
        }
    }
}
#endregion
