Import-Module PSScriptAnalyzer -ErrorAction SilentlyContinue
$files = Get-ChildItem -Path 'C:\Users\TajPr\Scripts' -Filter '*.ps1' -Recurse
foreach ($f in $files) {
    Write-Output '---'
    Write-Output $f.FullName
    $errs = $null
    [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    if ($errs) {
        foreach ($e in $errs) {
            Write-Output ('PARSE_ERROR: ' + $e.Message + ' (Line:' + $e.Extent.StartLineNumber + ')')
        }
    } else {
        Write-Output 'PARSE_OK'
    }
    $an = Invoke-ScriptAnalyzer -Path $f.FullName -ErrorAction SilentlyContinue
    if ($an) {
        foreach ($r in $an) {
            Write-Output ('ANALYZER: ' + $r.RuleName + ' ' + $r.Severity + ' Line:' + $r.Line + ' ' + $r.Message)
        }
    } else {
        Write-Output 'ANALYZER_OK'
    }
}
