$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$extensions = @('.ps1','.psm1','.psd1')
$files = @(Get-ChildItem -LiteralPath $sourceRoot -File -Recurse -Force |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() } |
    Sort-Object FullName)

if ($files.Count -lt 1) { throw 'No PowerShell source files were discovered for syntax validation.' }

$strictUtf8 = New-Object System.Text.UTF8Encoding($false,$true)
$strictUtf16Le = New-Object System.Text.UnicodeEncoding($false,$true,$true)
$strictUtf16Be = New-Object System.Text.UnicodeEncoding($true,$true,$true)
$failures = New-Object 'System.Collections.Generic.List[string]'

foreach ($file in $files) {
    $tokens = $null
    $parseErrors = $null
    try {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
            if ((($bytes.Length - 2) % 2) -ne 0) { throw 'Malformed UTF-16LE byte count.' }
            $sourceText = $strictUtf16Le.GetString($bytes,2,$bytes.Length - 2)
        }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
            if ((($bytes.Length - 2) % 2) -ne 0) { throw 'Malformed UTF-16BE byte count.' }
            $sourceText = $strictUtf16Be.GetString($bytes,2,$bytes.Length - 2)
        }
        else {
            $offset = 0
            if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
                $offset = 3
            }
            $sourceText = $strictUtf8.GetString($bytes,$offset,$bytes.Length - $offset)
        }

        [void][System.Management.Automation.Language.Parser]::ParseInput(
            $sourceText,
            $file.FullName,
            [ref]$tokens,
            [ref]$parseErrors
        )
    }
    catch {
        $failures.Add(('{0}: source decoding or parser invocation failed: {1}' -f $file.FullName,$_.Exception.Message))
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
    foreach ($failure in $failures) { Write-Host $failure -ForegroundColor Red }
    throw ("PowerShell syntax validation failed: {0} error(s) across {1} file(s)." -f $failures.Count,$files.Count)
}

Write-Host ("PASS: Windows PowerShell 5.1 parser accepted all {0} PowerShell source files (.ps1/.psm1/.psd1) after strict encoding-aware decoding." -f $files.Count)
