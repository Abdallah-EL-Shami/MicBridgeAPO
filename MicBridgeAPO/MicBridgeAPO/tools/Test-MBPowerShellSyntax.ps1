$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$extensions = @('.ps1','.psm1','.psd1')
$files = @(Get-ChildItem -LiteralPath $sourceRoot -File -Recurse -Force |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() } |
    Sort-Object FullName)

if ($files.Count -lt 1) { throw 'No PowerShell source files were discovered for syntax validation.' }

$failures = New-Object 'System.Collections.Generic.List[string]'
foreach ($file in $files) {
    $tokens = $null
    $parseErrors = $null
    try {
        [void][System.Management.Automation.Language.Parser]::ParseFile(
            $file.FullName,
            [ref]$tokens,
            [ref]$parseErrors
        )
    }
    catch {
        $failures.Add(('{0}: parser invocation failed: {1}' -f $file.FullName,$_.Exception.Message))
        continue
    }

    foreach ($parseError in @($parseErrors)) {
        $extent = $parseError.Extent
        $failures.Add(('{0}:{1}:{2}: {3} [{4}]' -f
            $file.FullName,
            $extent.StartLineNumber,
            $extent.StartColumnNumber,
            $parseError.Message,
            $parseError.ErrorId))
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Error -Message $_ -ErrorAction Continue }
    throw ("PowerShell syntax validation failed: {0} error(s) across {1} file(s)." -f $failures.Count,$files.Count)
}

Write-Host ("PASS: Windows PowerShell parser accepted all {0} PowerShell source files (.ps1/.psm1/.psd1)." -f $files.Count)
