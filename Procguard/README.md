# ProcGuard

Lightweight interactive startup/process manager for Windows (PowerShell)

This repository contains `ProcGuard.ps1` — a small interactive utility for discovering and managing Windows startup items and keeping selected processes blocked.

## What it does

- Enumerates startup items from registry Run keys, Startup folders, logon scheduled tasks, and auto-start services.
- Lets you interactively select startup entries to disable (moves shortcuts into a quarantine folder, removes Run values, disables tasks/services).
- Lets you pick running executables (EXE names) to create a blocklist and persist it to `%ProgramData%\ProcGuard\blocklist.txt`.
- Enforces the blocklist by killing matching processes on an initial sweep, watching for new processes and killing on start, and periodically polling.
- Can install itself as a scheduled task at logon to run enforcement automatically.

Files of interest
- `ProcGuard.ps1` — the main script.
- `startup-inventory.json` (created by `-ListStartup`) — JSON snapshot of discovered startup items (written to `%ProgramData%\ProcGuard`).
- `%ProgramData%\ProcGuard\blocklist.txt` — persisted blocklist when using `-SaveBlocklist`.
- `%ProgramData%\ProcGuard\StartupQuarantine` — where startup shortcuts are moved when disabled.

## Quick usage
Open a PowerShell (pwsh) prompt and run the script with the flags below. Prefer running as Administrator for operations that modify system-wide registry, services, or install scheduled tasks.

Examples

- Write a startup inventory JSON (safe, non-destructive):

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -ListStartup
```

- Interactively pick startup items to disable (dry-run):

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -SelectStartup -WhatIfDisable
```

- Interactively pick running EXEs to block and save the blocklist:

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -SelectBlocklist -SaveBlocklist
```

- Enforce the saved blocklist (will run indefinitely until stopped):

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -UseSavedBlocklist -Enforce
```

- Install the script as a scheduled task named `ProcGuard` (runs at logon with `-Enforce`):

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -InstallSelfTask
```

- Uninstall the scheduled task:

```powershell
pwsh -NoProfile -File .\ProcGuard.ps1 -RemoveSelfTask
```

## Parameters (summary)
- `-ListStartup` — write inventory JSON to `%ProgramData%\ProcGuard\startup-inventory.json`.
- `-SelectStartup` — interactive selection to disable startup items.
- `-DisableStartupIds <id>` — non-interactive disable of given startup Ids (IDs are reported in the inventory JSON or console listing).
- `-SelectBlocklist` — interactive process picker to create a blocklist.
- `-Blocklist <names>` — provide a blocklist non-interactively (e.g., `-Blocklist 'OneDrive.exe','Teams.exe'`).
- `-UseSavedBlocklist` — load blocklist from `%ProgramData%\ProcGuard\blocklist.txt` if `-Blocklist` not provided.
- `-SaveBlocklist` — write current blocklist to `%ProgramData%\ProcGuard\blocklist.txt`.
- `-Enforce` — run the enforcer (initial kill sweep, event watcher, and poll loop).
- `-WhatIfDisable` — when used with disable operations, performs a dry-run.

## Safety & important notes
- Many operations are destructive: registry edits, moving/removing files, disabling services, and killing processes. Back up your system or test in a VM first.
- `-WhatIfDisable` is available for startup-disabling actions — use it to preview changes.
- `-Enforce` runs indefinitely (until you stop it) and kills processes that match the blocklist. Do not run `-Enforce` on a production machine without verifying the blocklist.
- Installing as a scheduled task runs the script at logon with `-Enforce` — ensure that is what you want.
- Some operations require Administrator privileges (scheduled task registration, disabling machine-wide Run keys or services).

## Diagnostics / linting
If you want to check the script for syntax errors or style warnings locally, you can run the following checks (PowerShell commands):

- Syntax-only parse (detect parse errors without executing anything):

```powershell
pwsh -NoProfile -Command {
  $errs = $null
  [Management.Automation.Language.Parser]::ParseFile('$PWD\ProcGuard.ps1',[ref]$null,[ref]$errs)
  if ($errs) { $errs | ForEach-Object { "PARSE_ERROR: $($_.Message) (StartLine=$($_.Extent.StartLineNumber))" } }
}
```

- Static analyzer (PSScriptAnalyzer) — install once then analyze:

```powershell
pwsh -NoProfile -Command {
  Install-Module -Name PSScriptAnalyzer -Scope CurrentUser -Force
  Import-Module PSScriptAnalyzer
  Invoke-ScriptAnalyzer -Path .\ProcGuard.ps1 | Format-Table -AutoSize
}
```

## Implementation notes (what was changed)
- The script previously had a parse error in a scheduled-task Id expression and some analyzer warnings. Minor refactors were made to resolve the parse issue and reduce analyzer complaints (renamed a few helper functions and variables). The logical behavior of the script is unchanged.

## Suggestions / next steps
- Inspect the inventory (`-ListStartup`) and review the output JSON before disabling entries.
- Use `-WhatIfDisable` first to ensure the right items are targeted.
- Consider changing `Write-Host` wrappers to `Write-Information`/`Write-Verbose` for better captureability and replacing empty `catch {}` blocks with minimal logging (the script currently swallows some errors).
- If you'd like, I can apply these small, safe improvements (replace `Write-Host`, add logging in catch blocks, remove `global:` scope) and re-run the analyzer.

## License & disclaimer
Use at your own risk. The script performs system changes and may cause data loss if misused. Always back up critical data and test in a safe environment before running on important systems.