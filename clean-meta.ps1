# Require admin
if (-not ([Security.Principal.WindowsPrincipal] `
  [Security.Principal.WindowsIdentity]::GetCurrent() `
  ).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
  Write-Warning "Run this script as Administrator."
  exit 1
}

# Stop apps that lock caches
$procs = "chrome","msedge","firefox","iexplore"
foreach ($n in $procs) { Get-Process $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }

# Temp locations
$cleanPaths = @(
  "$env:TEMP\*",
  "$env:LOCALAPPDATA\Temp\*",
  "$env:SystemRoot\Temp\*",
  "$env:APPDATA\Microsoft\Windows\Recent\*"
  # Prefetch intentionally omitted
)
foreach ($p in $cleanPaths) {
  Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue
}

# Thumbnail cache: restart Explorer to release locks
$explorer = Get-Process explorer -ErrorAction SilentlyContinue
if ($explorer) { Stop-Process -Id $explorer.Id -Force -ErrorAction SilentlyContinue }
$thumbDir = "$env:LOCALAPPDATA\Microsoft\Windows\Explorer"
Remove-Item "$thumbDir\thumbcache_*" -Force -ErrorAction SilentlyContinue
# Restart Explorer
Start-Process explorer.exe

# Empty Recycle Bin (all drives)
Clear-RecycleBin -Force -ErrorAction SilentlyContinue

# Flush DNS
ipconfig /flushdns | Out-Null

function Clear-Chromium {
  param(
    [Parameter(Mandatory=$true)][string]$UserDataDir  # e.g. ...\Google\Chrome\User Data
  )
  if (-not (Test-Path $UserDataDir)) { return }
  Get-ChildItem $UserDataDir -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notin @("System Profile","Crashpad","SwReporter") } |
    ForEach-Object {
      $p = $_.FullName
      foreach ($cache in @("Cache","Code Cache","GPUCache")) {
        Remove-Item -Path (Join-Path $p $cache) -Recurse -Force -ErrorAction SilentlyContinue
      }
      # Cookies DB (Chromium v80+)
      Remove-Item -Path (Join-Path $p "Network\Cookies") -Force -ErrorAction SilentlyContinue
      # Optional: History/Local Storage (comment out if undesired)
      # Remove-Item -Path (Join-Path $p "History") -Force -ErrorAction SilentlyContinue
      # Remove-Item -Path (Join-Path $p "Local Storage\leveldb\*") -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Clear-Chrome { Clear-Chromium -UserDataDir "$env:LOCALAPPDATA\Google\Chrome\User Data" }
function Clear-Edge   { Clear-Chromium -UserDataDir "$env:LOCALAPPDATA\Microsoft\Edge\User Data" }

function Clear-Firefox {
  $root = "$env:APPDATA\Mozilla\Firefox\Profiles"
  if (-not (Test-Path $root)) { return }
  Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    Remove-Item (Join-Path $_.FullName "cache2\*") -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $_.FullName "cookies.sqlite") -Force -ErrorAction SilentlyContinue
    # Optional: site data
    # Remove-Item (Join-Path $_.FullName "storage\default\*") -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Clear-Chrome
Clear-Edge
Clear-Firefox

Write-Output "Cleanup complete."
