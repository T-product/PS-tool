param(
    [switch]$ForceElevate # if you want to force elevation on launch
)

# When set to '1', the script will not show the UI or prompt for elevation. Used by automated tests.
$SkipUI = ($env:UNINSTALL_MANAGER_NOUI -eq '1')

# -----------------------------
# Prereqs & helpers
# -----------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-ElevatedProcess {
    $exe = (Get-Process -Id $PID).Path
    $startArgs = @("-NoProfile","-ExecutionPolicy","Bypass","-STA")
    if ($PSCommandPath) { $startArgs += @("-File","`"$PSCommandPath`"") }
    if ($ForceElevate) { $startArgs += "-ForceElevate" }
    Start-Process -FilePath $exe -Verb RunAs -ArgumentList $startArgs | Out-Null
    exit
}

# Self-elevation: prompt unless $ForceElevate used. Skip in test/no-ui mode.
if (-not $SkipUI) {
    if (-not (Test-IsAdmin)) {
        if ($ForceElevate) { Invoke-ElevatedProcess }
        $res = [System.Windows.Forms.MessageBox]::Show(
            "Some uninstall operations require administrator rights. Elevate now?",
            "Uninstall Manager",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($res -eq [System.Windows.Forms.DialogResult]::Yes) { Invoke-ElevatedProcess }
    }
}

[System.Windows.Forms.Application]::EnableVisualStyles()

$AppName    = "UninstallManager"
$AppDataDir = Join-Path $env:APPDATA $AppName
$LogsDir    = Join-Path $AppDataDir "logs"
$CfgPath    = Join-Path $AppDataDir "settings.json"
$IgnorePath = Join-Path $AppDataDir "ignore.json"
New-Item -Type Directory -Force -Path $AppDataDir, $LogsDir | Out-Null

# Default ignore patterns (safe shared/system-ish; editable)
if (-not (Test-Path $IgnorePath)) {
    @(
      "Visual C\+\+","Microsoft Visual C\+\+","Microsoft .NET","Microsoft Edge","Microsoft OneDrive",
      "NVIDIA .* Driver","AMD Software","Realtek .* Driver","Intel\(R\) .* Driver",
      "Redistributable","Runtime","UCRT","VC Runtime","Microsoft Visual Studio.*Build Tools"
    ) | ConvertTo-Json | Set-Content -Encoding UTF8 $IgnorePath
}

# Settings model
$DefaultSettings = @{
  Window = @{ Width=1100; Height=760; X=$null; Y=$null }
  Columns = @{} # name->width, saved at runtime
  Filters = @{
    Query = ""
    Winget = $true; Registry = $true; Store = $true; Provisioned = $false
    ShowSystem = $false
  }
  Toggles = @{
    PreferSilent = $true
    DryRun = $false
    AllUsers = $false
  }
  Profiles = @{
    "Default" = @{
      Query = ""
      Winget = $true; Registry = $true; Store = $true; Provisioned = $false
      ShowSystem = $false
      PreferSilent = $true; DryRun=$false; AllUsers=$false
    }
  }
}

function Get-Settings {
    if (Test-Path $CfgPath) {
        try { return Get-Content $CfgPath -Raw | ConvertFrom-Json -ErrorAction Stop } catch { return $DefaultSettings }
    } else { return $DefaultSettings }
}
function Set-Settings($s) {
    ($s | ConvertTo-Json -Depth 6) | Set-Content -Encoding UTF8 $CfgPath
}

$Settings = Get-Settings

# Logging
function Write-LogText {
    param([string]$Text)
    $msg = ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Text)
    if ($global:txtLog -ne $null -and $global:txtLog -ne $null) {
        try {
            $global:txtLog.AppendText($msg + [Environment]::NewLine)
            $global:txtLog.SelectionStart = $global:txtLog.Text.Length
            $global:txtLog.ScrollToCaret()
        } catch {
            # If appending to the UI fails, fallback to host output
            Write-Host $msg
        }
    } else {
        Write-Host $msg
    }
}
function Write-LogJson {
    param([Hashtable]$Object)
    $file = Join-Path $LogsDir ("{0:yyyyMMdd}.jsonl" -f (Get-Date))
    ($Object | ConvertTo-Json -Compress) | Add-Content -Encoding UTF8 $file
}

# Process helper
function Start-Proc {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Arguments = "",
        [switch]$Wait,
        [int]$TimeoutSec = 0,
        [switch]$NoWindow
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $NoWindow.IsPresent
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()
    if ($Wait) {
        if ($TimeoutSec -gt 0) { [void]$proc.WaitForExit($TimeoutSec*1000) } else { [void]$proc.WaitForExit() }
    }
    [pscustomobject]@{
        Process  = $proc
        StdOut   = $proc.StandardOutput.ReadToEnd()
        StdErr   = $proc.StandardError.ReadToEnd()
        ExitCode = try { $proc.ExitCode } catch { $null }
    }
}

function Test-Winget { try { (Start-Proc "winget.exe" "--version" -Wait -NoWindow).ExitCode -eq 0 } catch { $false } }
function Test-DISM   { try { (Start-Proc "dism.exe" "/Online /?" -Wait -NoWindow).ExitCode -eq 0 } catch { $false } }

# -----------------------------
# Parallel helpers (runspace pool)
# -----------------------------
Add-Type -AssemblyName System.Core | Out-Null
$RunspacePool = [runspacefactory]::CreateRunspacePool(1, [Environment]::ProcessorCount)
$RunspacePool.Open()

function Invoke-InParallel {
    param([ScriptBlock[]]$ScriptBlocks)
    $handles = @()
    foreach ($sb in $ScriptBlocks) {
        $ps = [PowerShell]::Create().AddScript($sb)
        $ps.RunspacePool = $RunspacePool
        $handles += [pscustomobject]@{ PS=$ps; Handle=$ps.BeginInvoke() }
    }
    $results = @()
    foreach ($h in $handles) {
        $out = $h.PS.EndInvoke($h.Handle)
        $h.PS.Dispose()
        $results += $out
    }
    return $results
}

# -----------------------------
# Inventory (Winget/Registry/Store/Provisioned)
# -----------------------------

function Get-WingetList {
    if (-not (Test-Winget)) { return @() }
    $items = @()
    foreach ($src in @("winget","msstore")) {
        try {
            $r = Start-Proc "winget.exe" "list --source $src --accept-source-agreements --disable-interactivity --output json" -Wait -NoWindow
            if ($r.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($r.StdOut)) { continue }
            $json = $r.StdOut | ConvertFrom-Json
            foreach ($p in $json) {
                $id = $p.PackageIdentifier; if (-not $id) { $id = $p.Id }
                if ($p.Name) {
                    $items += [pscustomobject]@{
                        Name=$p.Name; Version=$p.Version; Publisher=$p.Publisher
                        Source=$src; Id=$id; UninstallType="winget"; UninstallCmd=$null
                        PackageFullName=$null; InstallLocation=$null; EstimatedSize=$null; InstallDate=$null
                    }
                }
            }
        } catch {}
    }
    return $items
}

function Get-RegistryUninstall {
    $roots = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"
    )
    $items=@()
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        Get-ChildItem $root | ForEach-Object {
            try {
                $p = Get-ItemProperty $_.PsPath
                $name = $p.DisplayName
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                $quiet = $p.QuietUninstallString
                $unist = $p.UninstallString
                if ($quiet -or $unist) {
                    if (($quiet -and $quiet -match "msiexec") -or ($unist -and $unist -match "msiexec")) { $type = "msi" } else { $type = "exe" }
                } else { $type = "unknown" }
                $uninstallCmd = if ($quiet) { $quiet } else { $unist }
                $items += [pscustomobject]@{
                    Name=$name; Version=$p.DisplayVersion; Publisher=$p.Publisher;
                    Source="registry"; Id=$null; UninstallType=$type; UninstallCmd=$uninstallCmd;
                    PackageFullName=$null; InstallLocation=$p.InstallLocation; EstimatedSize=$p.EstimatedSize; InstallDate=$p.InstallDate
                }
            } catch {}
        }
    }
    return $items
}

function Get-StorePackages {
    $items=@()
    try {
        Get-AppxPackage | ForEach-Object {
            $items += [pscustomobject]@{
                Name=$_.Name; Version=$_.Version.ToString(); Publisher=$_.PublisherDisplayName
                Source="store"; Id=$_.Name; UninstallType="appx"; UninstallCmd=$null
                PackageFullName=$_.PackageFullName; InstallLocation=$_.InstallLocation; EstimatedSize=$null; InstallDate=$null
            }
        }
    } catch {}
    $items
}

function Get-ProvisionedPackages {
    if (-not (Test-DISM)) { return @() }
    $items=@()
    try {
        $r = Start-Proc "dism.exe" "/Online /Get-ProvisionedAppxPackages" -Wait -NoWindow
        if ($r.ExitCode -eq 0 -and $r.StdOut) {
            # Parse naive: look for "PackageName : ..." and "DisplayName : ..."
            $pkgName=""; $dispName=""
            $r.StdOut -split "`r?`n" | ForEach-Object {
                if ($_ -match "^\s*PackageName\s*:\s*(.+)$") { $pkgName = $Matches[1].Trim() }
                elseif ($_ -match "^\s*DisplayName\s*:\s*(.+)$") { $dispName = $Matches[1].Trim() }
                elseif ($_ -match "^\s*$") {
                    if ($pkgName) {
                        $items += [pscustomobject]@{
                            Name = if ($dispName){$dispName}else{$pkgName}
                            Version = $null; Publisher = "Provisioned (DISM)"
                            Source="provisioned"; Id=$pkgName; UninstallType="provisioned"; UninstallCmd=$null
                            PackageFullName=$pkgName; InstallLocation=$null; EstimatedSize=$null; InstallDate=$null
                        }
                        $pkgName=""; $dispName=""
                    }
                }
            }
            # Catch trailing record
            if ($pkgName) {
                $items += [pscustomobject]@{
                    Name = if ($dispName){$dispName}else{$pkgName}
                    Version = $null; Publisher = "Provisioned (DISM)"
                    Source="provisioned"; Id=$pkgName; UninstallType="provisioned"; UninstallCmd=$null
                    PackageFullName=$pkgName; InstallLocation=$null; EstimatedSize=$null; InstallDate=$null
                }
            }
        }
    } catch {}
    $items
}

function Get-SoftwareInventory {
    $jobs = @{
        Winget      = { Get-WingetList }
        Registry    = { Get-RegistryUninstall }
        Store       = { Get-StorePackages }
        Provisioned = { Get-ProvisionedPackages }
    }
    $blocks=@()
    if ($global:chkWinget.Checked)      { $blocks += $jobs.Winget }
    if ($global:chkRegistry.Checked)    { $blocks += $jobs.Registry }
    if ($global:chkStore.Checked)       { $blocks += $jobs.Store }
    if ($global:chkProvisioned.Checked) { $blocks += $jobs.Provisioned }
    if ($blocks.Count -eq 0) { return @() }

    $outs = Invoke-InParallel -ScriptBlocks $blocks
    $all = @()
    foreach ($o in $outs) { $all += $o }
    # De-dup by (Name, Source, Version/Id)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $uniq=@()
    foreach ($x in $all) {
        $n = if ($null -ne $x.Name) { $x.Name } else { "" }
        $s = if ($null -ne $x.Source) { $x.Source } else { "" }
        $i = if ($null -ne $x.Id) { $x.Id } elseif ($null -ne $x.Version) { $x.Version } else { "" }
        $key = "{0}|{1}|{2}" -f $n,$s,$i
        if ($seen.Add($key)) { $uniq += $x }
    }
    $uniq
}

# -----------------------------
# Uninstall runners + reboot/lock handling
# -----------------------------

function Test-ExitCode {
    param([int]$Code,[string]$StdOut,[string]$StdErr)
    $reboot = $false
    if ($Code -in 3010,1641) { $reboot = $true }
    elseif ($StdOut -match "(?i)reboot\s+required" -or $StdErr -match "(?i)reboot\s+required") { $reboot = $true }
    return [pscustomobject]@{ Reboot=$reboot }
}

function Close-ProcessesUsingPath {
    param([string]$PathRoot)
    if ([string]::IsNullOrWhiteSpace($PathRoot)) { return 0 }
    $killed=0
    try {
        Get-Process | Where-Object {
            try { $_.Path -and $_.Path.StartsWith($PathRoot,[System.StringComparison]::OrdinalIgnoreCase) } catch { $false }
        } | ForEach-Object {
            try { $_.CloseMainWindow() | Out-Null; Start-Sleep -Milliseconds 500; if (-not $_.HasExited) { $_.Kill(); $killed++ } } catch {}
        }
    } catch {}
    return $killed
}

function Invoke-UninstallWinget {
    param([string]$Id,[string]$Source,[switch]$SilentPreferred,[switch]$DryRun)
    $argList = @("uninstall","--id",$Id,"--source",$Source,"--accept-source-agreements","--disable-interactivity")
    if ($SilentPreferred) { $argList += "--silent" }
    $argStr = $argList -join ' '
    if ($DryRun) { return [pscustomobject]@{ExitCode=0;StdOut="[DRYRUN] winget $argStr";StdErr="";Reboot=$false} }
    $r = Start-Proc "winget.exe" $argStr -Wait
    $class = Classify-ExitCode $r.ExitCode $r.StdOut $r.StdErr
    [pscustomobject]@{ ExitCode=$r.ExitCode; StdOut=$r.StdOut; StdErr=$r.StdErr; Reboot=$class.Reboot }
}

function Invoke-UninstallRegistry {
    param([string]$UninstallCmd,[string]$UninstallType,[switch]$SilentPreferred,[switch]$DryRun)
    if (-not $UninstallCmd) { return [pscustomobject]@{ExitCode=999;StdOut="";StdErr="No uninstall command";Reboot=$false} }
    $exe = $UninstallCmd; $argStr = ""
    if ($UninstallCmd.StartsWith('"')) {
        $m=[regex]::Match($UninstallCmd,'^"([^"]+)"\s*(.*)$'); if ($m.Success){ $exe=$m.Groups[1].Value; $argStr=$m.Groups[2].Value }
    } else {
        $m=[regex]::Match($UninstallCmd,'^(\S+)\s*(.*)$'); if ($m.Success){ $exe=$m.Groups[1].Value; $argStr=$m.Groups[2].Value }
    }
    $argsSilent = $argStr
    if ($SilentPreferred) {
        if ($UninstallType -eq "msi") {
            if ($exe -notmatch 'msiexec') {
                $guid=[regex]::Match($UninstallCmd,'{[0-9A-Fa-f-]+}')
                if ($guid.Success) { $exe="msiexec.exe"; $argsSilent="/x $($guid.Value) /qn /norestart" }
            } else {
                if ($argsSilent -notmatch '/q') { $argsSilent += " /qn" }
                if ($argsSilent -notmatch '/norestart') { $argsSilent += " /norestart" }
            }
        } else {
            if ($argsSilent -notmatch '(/S|/silent|/quiet|/verysilent)') { $argsSilent += " /S" }
        }
    }
    if ($SilentPreferred -and $argsSilent -ne $argStr) {
        if ($DryRun) { return [pscustomobject]@{ExitCode=0;StdOut="[DRYRUN] $exe $argsSilent";StdErr="";Reboot=$false} }
        $r = Start-Proc $exe $argsSilent -Wait
        if ($r.ExitCode -eq 0) { $class=Classify-ExitCode $r.ExitCode $r.StdOut $r.StdErr; return [pscustomobject]@{ExitCode=$r.ExitCode;StdOut=$r.StdOut;StdErr=$r.StdErr;Reboot=$class.Reboot} }
        # fall through to interactive
    }
    if ($DryRun) { return [pscustomobject]@{ExitCode=0;StdOut="[DRYRUN] $exe $argStr";StdErr="";Reboot=$false} }
    $ri = Start-Proc $exe $argStr -Wait
    $class=Classify-ExitCode $ri.ExitCode $ri.StdOut $ri.StdErr
    [pscustomobject]@{ExitCode=$ri.ExitCode;StdOut=$ri.StdOut;StdErr=$ri.StdErr;Reboot=$class.Reboot}
}

function Invoke-UninstallStore {
    param([string]$PackageFullName,[switch]$AllUsers,[switch]$DryRun)
    if ($DryRun) {
        $suffix = if ($AllUsers) { ' -AllUsers' } else { '' }
        return [pscustomobject]@{ExitCode=0;StdOut="[DRYRUN] Remove-AppxPackage $PackageFullName$suffix";StdErr="";Reboot=$false}
    }
    try {
        if ($AllUsers) { Remove-AppxPackage -AllUsers -Package $PackageFullName -ErrorAction Stop }
        else { Remove-AppxPackage -Package $PackageFullName -ErrorAction Stop }
        [pscustomobject]@{ExitCode=0;StdOut="Removed $PackageFullName";StdErr="";Reboot=$false}
    } catch {
        [pscustomobject]@{ExitCode=1;StdOut="";StdErr=$_.Exception.Message;Reboot=$false}
    }
}

function Invoke-UninstallProvisioned {
    param([string]$PackageName,[switch]$DryRun)
    if (-not (Test-DISM)) { return [pscustomobject]@{ExitCode=2;StdOut="";StdErr="DISM not available";Reboot=$false} }
    $cmd = "/Online /Remove-ProvisionedAppxPackage /PackageName:$PackageName"
    if ($DryRun) { return [pscustomobject]@{ExitCode=0;StdOut="[DRYRUN] dism $cmd";StdErr="";Reboot=$false} }
    $r = Start-Proc "dism.exe" $cmd -Wait -NoWindow
    $class=Classify-ExitCode $r.ExitCode $r.StdOut $r.StdErr
    [pscustomobject]@{ExitCode=$r.ExitCode;StdOut=$r.StdOut;StdErr=$r.StdErr;Reboot=$class.Reboot}
}

# -----------------------------
# Filter parsing (advanced)
# -----------------------------

function ConvertTo-RowFilterEscaped([string]$s) {
    if ($null -eq $s) { return "" }
    $s -replace "'","''" -replace "\[","[[]" -replace "%","[%]" -replace "\*","[*]"
}
function New-RowFilter([string]$query) {
    # Simple grammar:
    # src:(winget|registry|store|provisioned) pub:"microsoft" name:"visual c++" !runtime plainterms
    # Convert to DataView.RowFilter across columns (Name,Publisher,Id)
    $tokens = @()
    # Tokenize: quoted terms or key:value or !negation
    $pattern = '("[^"]+"|\S+)'
    foreach ($t in [regex]::Matches($query,$pattern)) { $tokens += $t.Value }
    if ($tokens.Count -eq 0) { return "" }

    $clauses=@()
    foreach ($t in $tokens) {
        $neg=$false; $k=""; $v=""
        if ($t.StartsWith('!')) { $neg=$true; $t=$t.Substring(1) }
        if ($t -match '^(src|source|pub|publisher|name|id):(.*)$') {
            $k=$Matches[1].ToLower(); $v=$Matches[2].Trim('"')
            $v = Escape-RowFilter $v
            switch ($k) {
                'src' { $c = "Source = '$v'" }
                'source' { $c = "Source = '$v'" }
                'pub' { $c = "Publisher LIKE '%$v%'" }
                'publisher' { $c = "Publisher LIKE '%$v%'" }
                'name' { $c = "Name LIKE '%$v%'" }
                'id' { $c = "Id LIKE '%$v%'" }
            }
        } else {
            $v = $t.Trim('"'); $v = Escape-RowFilter $v
            $c = "(Name LIKE '%$v%' OR Publisher LIKE '%$v%' OR Id LIKE '%$v%')"
        }
        if ($neg) { $c = "NOT ($c)" }
        $clauses += $c
    }
    return ($clauses -join " AND ")
}

# -----------------------------
# Leftover scanning (paths, tasks, services, COM)
# -----------------------------

function Find-Leftovers {
    param([string]$InstallLocation,[string]$ProductName,[string]$Publisher)
    $results = @()
    $cands = @()

    if ($InstallLocation -and (Test-Path $InstallLocation)) { $cands += $InstallLocation }

    # Guess common directories by name
    $pf86 = ${env:ProgramFiles(x86)}
    foreach ($root in @($env:ProgramFiles,$pf86,$env:ProgramData,(Join-Path $env:LOCALAPPDATA ""),$env:APPDATA)) {
        if (-not $root) { continue }
        foreach ($n in @($ProductName,$Publisher)) {
            if ([string]::IsNullOrWhiteSpace($n)) { continue }
            $p = Join-Path $root $n
            if (Test-Path $p) { $cands += $p }
        }
    }

    # Start menu shortcuts
    $startDirs = @(
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
        "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
    )
    foreach ($sd in $startDirs) {
        if (Test-Path $sd) {
            $lnks = Get-ChildItem $sd -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*$ProductName*" -or $_.DirectoryName -like "*$ProductName*" }
            foreach ($l in $lnks) { $results += [pscustomobject]@{ Type="Shortcut"; Path=$l.FullName } }
        }
    }

    # Services referencing install path
    try {
        $svcRoot = "HKLM:\SYSTEM\CurrentControlSet\Services"
        Get-ChildItem $svcRoot | ForEach-Object {
            try {
                $img=(Get-ItemProperty $_.PsPath -ErrorAction Stop).ImagePath
                foreach ($cand in $cands) {
                    if ($img -and $img -like "$cand*") {
                        $results += [pscustomobject]@{ Type="Service"; Path=$_.PSChildName; Extra=$img }
                    }
                }
            } catch {}
        }
    } catch {}

    # Scheduled tasks
    try {
        $tasks = Get-ScheduledTask -ErrorAction SilentlyContinue
        foreach ($t in $tasks) {
            foreach ($a in $t.Actions) {
                foreach ($cand in $cands) {
                    if ($a.Execute -and $a.Execute -like "$cand*") {
                        $results += [pscustomobject]@{ Type="Task"; Path=($t.TaskPath + $t.TaskName); Extra=$a.Execute }
                    }
                }
            }
        }
    } catch {}

    # COM/Shell extensions: CLSID -> InprocServer32 points inside InstallLocation
    try {
        $roots = @("HKLM:\Software\Classes\CLSID","HKCU:\Software\Classes\CLSID")
        foreach ($root in $roots) {
            Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
                $inproc = Join-Path $_.PsPath "InprocServer32"
                if (Test-Path $inproc) {
                    $dll = (Get-ItemProperty $inproc -ErrorAction SilentlyContinue).'(default)'
                    foreach ($cand in $cands) {
                        if ($dll -and $dll -like "$cand*") {
                            $results += [pscustomobject]@{ Type="COM"; Path=$_.PSChildName; Extra=$dll }
                        }
                    }
                }
            }
        }
    } catch {}

    # Dedup
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $out=@()
    foreach ($r in $results) {
        $key="$($r.Type)|$($r.Path)|$($r.Extra)"
        if ($seen.Add($key)) { $out += $r }
    }

    # Represent candidate directories explicitly
    foreach ($cand in ($cands | Select-Object -Unique)) {
        $out += [pscustomobject]@{ Type="Directory"; Path=$cand; Extra=$null }
    }
    return $out
}

function Show-LeftoverDialog {
    param([string]$Title,[object[]]$Items)
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Leftover Cleanup - $Title"
    $dlg.Size = New-Object System.Drawing.Size(720,420)
    $dlg.StartPosition = "CenterParent"

    $chk = New-Object System.Windows.Forms.CheckedListBox
    $chk.Location = New-Object System.Drawing.Point(10,10)
    $chk.Size = New-Object System.Drawing.Size(680,320)
    $chk.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
    foreach ($it in $Items) { [void]$chk.Items.Add( ("{0}: {1} {2}" -f $it.Type,$it.Path, (if($it.Extra){"-> $($it.Extra)"}else{""})) ) }

    $btnDelete = New-Object System.Windows.Forms.Button
    $btnDelete.Text = "Delete Selected"
    $btnDelete.Location = New-Object System.Drawing.Point(10,340)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Location = New-Object System.Drawing.Point(600,340)
    $btnClose.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right

    $deleted=@()
    $btnDelete.Add_Click({
        for ($i=0;$i -lt $chk.Items.Count;$i++) {
            if ($chk.GetItemChecked($i)) {
                $line=$chk.Items[$i]
                if ($line -match '^(?<type>\w+):\s+(?<path>[^>]+)(?:\s+->\s+(?<extra>.*))?$') {
                    $type=$matches.type; $path=$matches.path.Trim(); $extra=$matches.extra
                    try {
                        switch ($type) {
                            "Directory" { if (Test-Path $path) { Remove-Item -Recurse -Force -LiteralPath $path } }
                            "Shortcut"  { if (Test-Path $path) { Remove-Item -Force -LiteralPath $path } }
                            "Service"   { sc.exe delete $path | Out-Null }
                            "Task"      { Unregister-ScheduledTask -TaskName (Split-Path $path -Leaf) -TaskPath (Split-Path $path -Parent) -Confirm:$false -ErrorAction SilentlyContinue }
                            "COM"       { # cautious: remove registration only if dll missing; otherwise skip
                                          if ($extra -and -not (Test-Path $extra)) {
                                              Remove-Item -Recurse -Force -Path "HKLM:\Software\Classes\CLSID\$path","HKCU:\Software\Classes\CLSID\$path" -ErrorAction SilentlyContinue
                                          }
                                        }
                        }
                        $deleted += $line
                    } catch {
                        [System.Windows.Forms.MessageBox]::Show("Failed to delete: $line`n$($_.Exception.Message)","Cleanup",0,48) | Out-Null
                    }
                }
            }
        }
        [System.Windows.Forms.MessageBox]::Show("Deleted: `n$($deleted -join "`n")","Cleanup",0,64) | Out-Null
    })
    $btnClose.Add_Click({ $dlg.DialogResult=[System.Windows.Forms.DialogResult]::OK; $dlg.Close() })

    $dlg.Controls.AddRange(@($chk,$btnDelete,$btnClose))
    [void]$dlg.ShowDialog($global:form)
}

# -----------------------------
# UI
if (-not $SkipUI) {
# -----------------------------

$form              = New-Object System.Windows.Forms.Form
$form.Text         = "Uninstall Manager — Enhanced"
$form.StartPosition= "CenterScreen"
$form.KeyPreview   = $true
$form.Size         = New-Object System.Drawing.Size($Settings.Window.Width,$Settings.Window.Height)

# Top bar

# Menu (File -> Refresh, Exit)
$menu = New-Object System.Windows.Forms.MenuStrip
$mFile = New-Object System.Windows.Forms.ToolStripMenuItem "File"
$miRefresh = New-Object System.Windows.Forms.ToolStripMenuItem "Refresh"
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem "Exit"
$miRefresh.Add_Click({ Load-Packages })
$miExit.Add_Click({ $form.Close() })
$mFile.DropDownItems.AddRange(@($miRefresh,$miExit)) | Out-Null
$menu.Items.Add($mFile) | Out-Null
$menu.Dock = 'Top'
$form.MainMenuStrip = $menu
# Ensure the menu is actually part of the form controls so it is visible
$form.Controls.Add($menu)

$lblFilter = New-Object System.Windows.Forms.Label
$lblFilter.Text="Filter:"; $lblFilter.AutoSize=$true; $lblFilter.Location=New-Object System.Drawing.Point(10,36)

$txtFilter = New-Object System.Windows.Forms.TextBox
$txtFilter.Location=New-Object System.Drawing.Point(60,32); $txtFilter.Width=330; $txtFilter.Text=$Settings.Filters.Query

$chkWinget = New-Object System.Windows.Forms.CheckBox
$chkWinget.Text="Winget"; $chkWinget.Checked=$Settings.Filters.Winget; $chkWinget.Location=New-Object System.Drawing.Point(410,34)

$chkRegistry = New-Object System.Windows.Forms.CheckBox
$chkRegistry.Text="Registry"; $chkRegistry.Checked=$Settings.Filters.Registry; $chkRegistry.Location=New-Object System.Drawing.Point(485,34)

$chkStore = New-Object System.Windows.Forms.CheckBox
$chkStore.Text="Store"; $chkStore.Checked=$Settings.Filters.Store; $chkStore.Location=New-Object System.Drawing.Point(570,34)

$chkProvisioned = New-Object System.Windows.Forms.CheckBox
$chkProvisioned.Text="Provisioned (DISM)"; $chkProvisioned.Checked=$Settings.Filters.Provisioned; $chkProvisioned.Location=New-Object System.Drawing.Point(630,34)

$chkShowSystem = New-Object System.Windows.Forms.CheckBox
$chkShowSystem.Text="Show System/Shared"; $chkShowSystem.Checked=$Settings.Filters.ShowSystem; $chkShowSystem.Location=New-Object System.Drawing.Point(780,34)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text="Refresh"; $btnRefresh.Location=New-Object System.Drawing.Point(960,30); $btnRefresh.Width=80

# Toggles
$chkSilent = New-Object System.Windows.Forms.CheckBox
$chkSilent.Text="Prefer silent"; $chkSilent.Checked=$Settings.Toggles.PreferSilent; $chkSilent.Location=New-Object System.Drawing.Point(10,64)

$chkDryRun = New-Object System.Windows.Forms.CheckBox
$chkDryRun.Text="Dry run"; $chkDryRun.Checked=$Settings.Toggles.DryRun; $chkDryRun.Location=New-Object System.Drawing.Point(120,64)

$chkAllUsers = New-Object System.Windows.Forms.CheckBox
$chkAllUsers.Text="All users (Appx)"; $chkAllUsers.Checked=$Settings.Toggles.AllUsers; $chkAllUsers.Location=New-Object System.Drawing.Point(200,64)

$btnUninstall = New-Object System.Windows.Forms.Button
$btnUninstall.Text="Uninstall Selected"; $btnUninstall.Location=New-Object System.Drawing.Point(320,62); $btnUninstall.Width=150

$btnCancel = New-Object System.Windows.Forms.Button
$btnCancel.Text="Cancel"; $btnCancel.Location=New-Object System.Drawing.Point(480,62); $btnCancel.Width=80; $btnCancel.Enabled=$false

# Profiles
$cmbProfile = New-Object System.Windows.Forms.ComboBox
$cmbProfile.Location=New-Object System.Drawing.Point(580,62); $cmbProfile.Width=180; $cmbProfile.DropDownStyle="DropDownList"
$Settings.Profiles.PSObject.Properties.Name | ForEach-Object { [void]$cmbProfile.Items.Add($_) }
$cmbProfile.SelectedItem = if ($cmbProfile.Items.Contains("Default")) {"Default"} else {$cmbProfile.Items[0]}

$btnSaveProfile = New-Object System.Windows.Forms.Button
$btnSaveProfile.Text="Save Profile"; $btnSaveProfile.Location=New-Object System.Drawing.Point(770,62); $btnSaveProfile.Width=100

# Grid
$grid              = New-Object System.Windows.Forms.DataGridView
$grid.Location     = New-Object System.Drawing.Point(10,94)
$grid.Size         = New-Object System.Drawing.Size(1065,470)
$grid.Anchor       = "Top,Left,Right,Bottom"
$grid.ReadOnly     = $false
$grid.MultiSelect  = $false
$grid.AllowUserToAddRows    = $false
$grid.AllowUserToDeleteRows = $false
$grid.AllowUserToOrderColumns= $true
$grid.AllowUserToResizeColumns= $true
$grid.AutoGenerateColumns   = $false
$grid.SelectionMode         = "FullRowSelect"

$colSelect = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
$colSelect.HeaderText="Select"; $colSelect.DataPropertyName="Select"; $colSelect.Width=55; $colSelect.SortMode="Automatic"

$colName = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colName.HeaderText="Name"; $colName.DataPropertyName="Name"; $colName.AutoSizeMode="Fill"; $colName.SortMode="Automatic"

$colVersion = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colVersion.HeaderText="Version"; $colVersion.DataPropertyName="Version"; $colVersion.Width=130; $colVersion.SortMode="Automatic"

$colPublisher = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colPublisher.HeaderText="Publisher"; $colPublisher.DataPropertyName="Publisher"; $colPublisher.Width=200; $colPublisher.SortMode="Automatic"

$colSource = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colSource.HeaderText="Source"; $colSource.DataPropertyName="Source"; $colSource.Width=110; $colSource.SortMode="Automatic"

$colId = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colId.HeaderText="Id / Package"; $colId.DataPropertyName="Id"; $colId.Width=240; $colId.SortMode="Automatic"

$colResult = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colResult.HeaderText="Result"; $colResult.DataPropertyName="Result"; $colResult.Width=120; $colResult.SortMode="NotSortable"

$cols = [System.Windows.Forms.DataGridViewColumn[]]@($colSelect,$colName,$colVersion,$colPublisher,$colSource,$colId,$colResult)
$grid.Columns.AddRange($cols)

# Details pane
$grpDetails = New-Object System.Windows.Forms.GroupBox
$grpDetails.Text="Details"; $grpDetails.Location=New-Object System.Drawing.Point(10,569); $grpDetails.Size=New-Object System.Drawing.Size(1065,120)
$grpDetails.Anchor="Left,Right,Bottom"

$lblD1 = New-Object System.Windows.Forms.Label; $lblD1.Location=New-Object System.Drawing.Point(10,20); $lblD1.Size=New-Object System.Drawing.Size(1000,18)
$lblD2 = New-Object System.Windows.Forms.Label; $lblD2.Location=New-Object System.Drawing.Point(10,40); $lblD2.Size=New-Object System.Drawing.Size(1000,18)
$lblD3 = New-Object System.Windows.Forms.Label; $lblD3.Location=New-Object System.Drawing.Point(10,60); $lblD3.Size=New-Object System.Drawing.Size(1000,18)
$lblD4 = New-Object System.Windows.Forms.Label; $lblD4.Location=New-Object System.Drawing.Point(10,80); $lblD4.Size=New-Object System.Drawing.Size(1000,18)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline=$true; $txtLog.ScrollBars="Vertical"; $txtLog.ReadOnly=$true
$txtLog.Location=New-Object System.Drawing.Point(10,694); $txtLog.Size=New-Object System.Drawing.Size(1065,60)
$txtLog.Anchor="Left,Right,Bottom"

$status            = New-Object System.Windows.Forms.StatusStrip
$statusLabel       = New-Object System.Windows.Forms.ToolStripStatusLabel
$status.Items.Add($statusLabel) | Out-Null

$form.Controls.AddRange(@(
    $lblFilter,$txtFilter,$chkWinget,$chkRegistry,$chkStore,$chkProvisioned,$chkShowSystem,
    $btnRefresh,$chkSilent,$chkDryRun,$chkAllUsers,$btnUninstall,$btnCancel,$cmbProfile,$btnSaveProfile,
    $grid,$grpDetails,$txtLog,$status
))
$grpDetails.Controls.AddRange(@($lblD1,$lblD2,$lblD3,$lblD4))

# Expose key UI controls to the global scope so background runspaces and helper functions can access them
$global:form = $form
$global:txtLog = $txtLog
$global:chkWinget = $chkWinget
$global:chkRegistry = $chkRegistry
$global:chkStore = $chkStore
$global:chkProvisioned = $chkProvisioned
$global:grid = $grid

# Data model
$table = New-Object System.Data.DataTable "Packages"
[void]$table.Columns.Add((New-Object System.Data.DataColumn("Select",[bool])))
foreach ($c in @("Name","Version","Publisher","Source","Id","Result")) {
    [void]$table.Columns.Add((New-Object System.Data.DataColumn($c,[string])))
}
# hidden columns
[void]$table.Columns.Add((New-Object System.Data.DataColumn("UninstallType",[string])))
[void]$table.Columns.Add((New-Object System.Data.DataColumn("UninstallCmd",[string])))
[void]$table.Columns.Add((New-Object System.Data.DataColumn("PackageFullName",[string])))
[void]$table.Columns.Add((New-Object System.Data.DataColumn("InstallLocation",[string])))
[void]$table.Columns.Add((New-Object System.Data.DataColumn("EstimatedSize",[string])))
[void]$table.Columns.Add((New-Object System.Data.DataColumn("InstallDate",[string])))

$view = New-Object System.Data.DataView($table)
$bind = New-Object System.Windows.Forms.BindingSource
$bind.DataSource = $view
$grid.DataSource = $bind

# -----------------------------
# Filtering (ignore + query)
# -----------------------------

$IgnorePatterns = @()
try { $IgnorePatterns = (Get-Content $IgnorePath -Raw | ConvertFrom-Json) } catch { $IgnorePatterns=@() }

function Set-Filter {
    $q = $txtFilter.Text
    $rf = if ([string]::IsNullOrWhiteSpace($q)) { "" } else { Build-RowFilter $q }
    if (-not $chkShowSystem.Checked -and $IgnorePatterns.Count -gt 0) {
        # Build "NOT Name LIKE" for ignores
        $notClauses = @()
        foreach ($p in $IgnorePatterns) {
            $ep = Escape-RowFilter $p
            $notClauses += "Name NOT LIKE '%$ep%'"
        }
        $ignoreExpr = "(" + ($notClauses -join " AND ") + ")"
        if ($rf) { $rf = "($rf) AND $ignoreExpr" } else { $rf = $ignoreExpr }
    }
    $view.RowFilter = $rf
    $statusLabel.Text = "Showing $($view.Count) items"
}

# -----------------------------
# Background workers
# -----------------------------

$bgLoad = New-Object System.ComponentModel.BackgroundWorker
$bgLoad.WorkerSupportsCancellation = $true

$bgUninstall = New-Object System.ComponentModel.BackgroundWorker
$bgUninstall.WorkerSupportsCancellation = $true

function Get-Packages {
    if ($bgLoad.IsBusy) { return }
    $btnRefresh.Enabled=$false; $btnUninstall.Enabled=$false; $btnCancel.Enabled=$true
    $statusLabel.Text="Refreshing packages…"; $form.Cursor='WaitCursor'
    $bgLoad.RunWorkerAsync()
}

$bgLoad.Add_DoWork({
    $table.Rows.Clear()
    # Preflight checks (#25)
    if (-not (Test-Winget)) { Log-Text "winget not available; Winget listings/actions will be skipped." }
    if ($chkProvisioned.Checked -and -not (Test-DISM)) { Log-Text "DISM not available; provisioned packages will be skipped." }

    $inv = Get-SoftwareInventory
    foreach ($p in $inv) {
        if ($bgLoad.CancellationPending) { return }
        $row = $table.NewRow()
        $row["Select"] = $false
        $row["Name"] = $p.Name
        $row["Version"] = $p.Version
        $row["Publisher"] = $p.Publisher
        $row["Source"] = $p.Source
        $row["Id"] = if ($p.Source -in @("store","provisioned")) { $p.PackageFullName } else { $p.Id }
        $row["UninstallType"] = $p.UninstallType
        $row["UninstallCmd"]  = $p.UninstallCmd
        $row["PackageFullName"]= $p.PackageFullName
        $row["InstallLocation"]= $p.InstallLocation
        $row["EstimatedSize"]  = $p.EstimatedSize
        $row["InstallDate"]    = $p.InstallDate
        $row["Result"]         = ""
        [void]$table.Rows.Add($row)
    }
})

$bgLoad.Add_RunWorkerCompleted({
    $form.Cursor='Default'
    $btnRefresh.Enabled=$true; $btnUninstall.Enabled=$true; $btnCancel.Enabled=$false
    Apply-Filter
    Log-Text "Inventory: $($table.Rows.Count) entries loaded."
    $statusLabel.Text="Ready"
})

$btnCancel.Add_Click({
    if ($bgLoad.IsBusy) { $bgLoad.CancelAsync() }
    if ($bgUninstall.IsBusy) { $bgUninstall.CancelAsync() }
})

# -----------------------------
# Uninstall workflow (async with retry & reboot tracking)
# -----------------------------

function Get-CheckedRows { $table.Select("Select = true") }

$bgUninstall.Add_DoWork({
    $targets = Get-CheckedRows
    $rebootCount = 0
    foreach ($r in $targets) {
        if ($bgUninstall.CancellationPending) { return }
        $name=$r["Name"]; $src=$r["Source"]
        Log-Text "Uninstall: $name ($src)…"

        $res=$null
        switch ($src) {
            "winget" {
                $res = Invoke-UninstallWinget -Id $r["Id"] -Source "winget" -SilentPreferred:$chkSilent.Checked -DryRun:$chkDryRun.Checked
            }
            "registry" {
                $res = Invoke-UninstallRegistry -UninstallCmd $r["UninstallCmd"] -UninstallType $r["UninstallType"] -SilentPreferred:$chkSilent.Checked -DryRun:$chkDryRun.Checked
                if ($res.ExitCode -ne 0 -and -not $chkDryRun.Checked) {
                    # Retry after closing processes under InstallLocation (rate limiting/retry #26)
                    $k = Close-ProcessesUsingPath -PathRoot $r["InstallLocation"]
                    if ($k -gt 0) {
                        Log-Text "Closed $k process(es) locking $($r["InstallLocation"]). Retrying…"
                        $res = Invoke-UninstallRegistry -UninstallCmd $r["UninstallCmd"] -UninstallType $r["UninstallType"] -SilentPreferred:$chkSilent.Checked
                    }
                }
            }
            "store" {
                $res = Invoke-UninstallStore -PackageFullName $r["PackageFullName"] -AllUsers:$chkAllUsers.Checked -DryRun:$chkDryRun.Checked
            }
            "provisioned" {
                $res = Invoke-UninstallProvisioned -PackageName $r["PackageFullName"] -DryRun:$chkDryRun.Checked
            }
        }

        $r["Result"] = if ($res.ExitCode -eq 0) { if ($res.Reboot) {"OK (reboot)"} else {"OK"} } else {"ERR $($res.ExitCode)"}
        if ($res.Reboot) { $rebootCount++ }
    if ($res.ExitCode -eq 0) { Log-Text "OK: $name" } else { Log-Text "FAIL: $name (code=$($res.ExitCode)) $($res.StdErr)" }

        # Post-uninstall leftovers (#15, #16) — only if not dry run
        if (-not $chkDryRun.Checked) {
            $left = Find-Leftovers -InstallLocation $r["InstallLocation"] -ProductName $r["Name"] -Publisher $r["Publisher"]
            if ($left.Count -gt 0) { Show-LeftoverDialog -Title $r["Name"] -Items $left }
        }

        # Log
        Log-Json @{
            time=(Get-Date).ToString("o"); name=$name; source=$src; id=$r["Id"]; exit=$res.ExitCode; reboot=$res.Reboot
        }
    }

    if ($rebootCount -gt 0) {
        Log-Text "Note: $rebootCount item(s) require a reboot to complete removal."
    }
})

$bgUninstall.Add_RunWorkerCompleted({
    $btnUninstall.Enabled=$true; $btnRefresh.Enabled=$true; $btnCancel.Enabled=$false
    # Refresh inventory after batch
    Load-Packages
})

$btnUninstall.Add_Click({
    $targets = Get-CheckedRows
    if ($targets.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("No items selected.","Uninstall Manager",0,64) | Out-Null
        return
    }
    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "Uninstall selected $($targets.Count) item(s)?",
        "Confirm Uninstall",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $btnUninstall.Enabled=$false; $btnRefresh.Enabled=$false; $btnCancel.Enabled=$true
    $bgUninstall.RunWorkerAsync()
})

# -----------------------------
# Details panel & selection
# -----------------------------

function Update-Details {
    $row = $grid.CurrentRow
    if ($null -eq $row) { return }
    $data = $row.DataBoundItem.Row
    $lblD1.Text = "Name: {0}   Version: {1}   Publisher: {2}" -f $data["Name"],$data["Version"],$data["Publisher"]
    $lblD2.Text = "Source: {0}   Id: {1}" -f $data["Source"],$data["Id"]
    $inst = if ($null -ne $data["InstallLocation"] -and -not [string]::IsNullOrWhiteSpace($data["InstallLocation"])) { $data["InstallLocation"] } else { "(unknown)" }
    $un = if ($null -ne $data["UninstallCmd"] -and -not [string]::IsNullOrWhiteSpace($data["UninstallCmd"])) { $data["UninstallCmd"] } else { "(winget/appx/provisioned)" }
    $lblD3.Text = "InstallLocation: {0}" -f $inst
    $lblD4.Text = "Uninstall: {0}" -f $un
}
$grid.SelectionChanged.Add({ Update-Details })

# Keyboard flows (#20)
$form.Add_KeyDown({
    param($s,$e)
    if ($e.Control -and $e.KeyCode -eq "F") { $txtFilter.Focus(); $txtFilter.SelectAll(); $e.Handled=$true }
    elseif ($e.KeyCode -eq "Space") {
        if ($grid.CurrentRow) {
            $r=$grid.CurrentRow.DataBoundItem.Row
            $r["Select"] = -not [bool]$r["Select"]
            $grid.Refresh()
        }
        $e.Handled=$true
    } elseif ($e.KeyCode -eq "Enter") {
        Update-Details; $e.Handled=$true
    } elseif ($e.KeyCode -eq "Delete") {
        $btnUninstall.PerformClick(); $e.Handled=$true
    }
})

# Events
$btnRefresh.Add_Click({ Load-Packages })
$chkWinget.Add_CheckedChanged({ Apply-Filter })
$chkRegistry.Add_CheckedChanged({ Apply-Filter })
$chkStore.Add_CheckedChanged({ Apply-Filter })
$chkProvisioned.Add_CheckedChanged({ Apply-Filter })
$chkShowSystem.Add_CheckedChanged({ Apply-Filter })
$txtFilter.Add_TextChanged({ Apply-Filter })

# Profiles save/load (#18)
$btnSaveProfile.Add_Click({
    $name = $cmbProfile.SelectedItem
    if (-not $name) { return }
    $Settings.Profiles.$name = @{
        Query=$txtFilter.Text
        Winget=$chkWinget.Checked; Registry=$chkRegistry.Checked; Store=$chkStore.Checked; Provisioned=$chkProvisioned.Checked
        ShowSystem=$chkShowSystem.Checked
        PreferSilent=$chkSilent.Checked; DryRun=$chkDryRun.Checked; AllUsers=$chkAllUsers.Checked
    }
    Save-Settings $Settings
    Log-Text "Profile '$name' saved."
})
$cmbProfile.Add_SelectedIndexChanged({
    $name = $cmbProfile.SelectedItem
    if (-not $name) { return }
    $p = $Settings.Profiles.$name
    if ($null -ne $p) {
        $txtFilter.Text=$p.Query
        $chkWinget.Checked=$p.Winget; $chkRegistry.Checked=$p.Registry; $chkStore.Checked=$p.Store; $chkProvisioned.Checked=$p.Provisioned
        $chkShowSystem.Checked=$p.ShowSystem
        $chkSilent.Checked=$p.PreferSilent; $chkDryRun.Checked=$p.DryRun; $chkAllUsers.Checked=$p.AllUsers
        Apply-Filter
    }
})

# Persist window size on close
$form.Add_FormClosing({
    $Settings.Window.Width=$form.Width; $Settings.Window.Height=$form.Height
    Save-Settings $Settings
})

# Initial load
$form.Shown.Add({
    Load-Packages
    Apply-Filter
    $statusLabel.Text="Ready"
})

[void] $form.ShowDialog()
}
