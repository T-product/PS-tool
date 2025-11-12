param(
    [switch]$Reindex
)

$BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$IndexPath = Join-Path $BaseDir 'scripts.json'

function New-ScriptIndex {
    param(
        [string]$Dir,
        [string]$OutPath
    )

    $patterns = @('*.ps1','*.cmd','*.bat','*.py')
    $files = Get-ChildItem -Path $Dir -File -Include $patterns -ErrorAction SilentlyContinue

    $i = 1
    $items = foreach ($f in $files | Sort-Object Name) {
        $type = switch ($f.Extension.ToLower()) {
            '.ps1' { 'powershell' }
            '.cmd' { 'cmd' }
            '.bat' { 'cmd' }
            '.py'  { 'python' }
            default { 'unknown' }
        }
        [pscustomobject]@{
            id           = $i++
            name         = $f.BaseName
            file         = $f.Name
            ext          = $f.Extension
            type         = $type
            path         = $f.FullName
            size         = $f.Length
            lastModified = $f.LastWriteTime
        }
    }

    $items | ConvertTo-Json -Depth 4 | Set-Content -Path $OutPath -Encoding UTF8
    return $items
}

function Load-Index {
    if ((Test-Path $IndexPath -PathType Leaf) -and -not $Reindex) {
        try {
            $data = Get-Content $IndexPath -Raw | ConvertFrom-Json
            if ($data) { return $data }
        } catch {
            Write-Warning "Failed to read scripts.json, rebuilding..."
        }
    }
    return New-ScriptIndex -Dir $BaseDir -OutPath $IndexPath
}

function Show-Menu {
    param([array]$Index)
    Write-Host "====================" -ForegroundColor DarkGray
    Write-Host " Script Menu" -ForegroundColor Cyan
    Write-Host " Dir: $BaseDir" -ForegroundColor DarkGray
    Write-Host " R) Refresh index    Q) Quit" -ForegroundColor DarkGray
    Write-Host "--------------------" -ForegroundColor DarkGray
    foreach ($item in $Index) {
        $label = "[{0}] {1} ({2})" -f $item.id, $item.name, $item.file
        Write-Host $label
    }
}

function Get-PwshPath {
    $pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue)?.Path
    if ($pwsh) { return $pwsh }
    $ps = (Get-Command powershell -ErrorAction SilentlyContinue)?.Path
    if ($ps) { return $ps }
    return 'pwsh'
}

function Invoke-Entry {
    param($item)
    if (-not $item) { return }

    $fullPath = if ($item.path -and (Test-Path -LiteralPath $item.path)) {
        $item.path
    } else {
        Join-Path $BaseDir $item.file
    }

    if (-not (Test-Path -LiteralPath $fullPath)) {
        Write-Warning "File not found: $fullPath"
        return
    }

    Write-Host "\nRunning: $($item.file)" -ForegroundColor Yellow

    try {
        switch ($item.type) {
            'powershell' {
                $pwsh = Get-PwshPath
                & $pwsh -NoProfile -ExecutionPolicy Bypass -File $fullPath
            }
            'cmd' {
                & cmd.exe /c $fullPath
            }
            'python' {
                $py = (Get-Command py -ErrorAction SilentlyContinue)
                if ($py) {
                    & $py.Source -3 $fullPath
                } else {
                    $python = (Get-Command python -ErrorAction SilentlyContinue)
                    if ($python) {
                        & $python.Source $fullPath
                    } else {
                        Write-Warning 'Python not found in PATH.'
                    }
                }
            }
            default {
                Write-Warning "Unsupported type: $($item.type)"
            }
        }
    } catch {
        Write-Error $_
    }
}

$index = Load-Index
if (-not $index -or $index.Count -eq 0) {
    Write-Warning 'No scripts found. Refreshing the index.'
    $index = New-ScriptIndex -Dir $BaseDir -OutPath $IndexPath
}

while ($true) {
    Clear-Host
    Show-Menu -Index $index
    Write-Host
    $choice = Read-Host 'Enter number, R to refresh, or Q to quit'
    if ([string]::IsNullOrWhiteSpace($choice)) { continue }
    if ($choice -match '^[Qq]$') { break }
    if ($choice -match '^[Rr]$') { $index = New-ScriptIndex -Dir $BaseDir -OutPath $IndexPath; continue }
    if ($choice -match '^[0-9]+$') {
        $sel = $index | Where-Object { $_.id -eq [int]$choice }
        if (-not $sel) {
            Write-Host 'Invalid selection.' -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }
        Invoke-Entry -item $sel
        Write-Host
        Read-Host 'Press Enter to return to menu'
    }
}

