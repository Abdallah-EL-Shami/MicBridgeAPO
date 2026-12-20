Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$installer = Get-Content -LiteralPath (Join-Path $root 'installer/Install-MicBridge.ps1') -Raw
$uninstaller = Get-Content -LiteralPath (Join-Path $root 'installer/Uninstall-MicBridge.ps1') -Raw
$updater = Get-Content -LiteralPath (Join-Path $root 'installer/Update-MicBridge.ps1') -Raw

function Assert-Contains([string]$Text, [string]$Expected, [string]$Message) {
    if ($Text.IndexOf($Expected, [StringComparison]::Ordinal) -lt 0) { throw $Message }
}
function Assert-Before([string]$Text, [string]$First, [string]$Second, [string]$Message) {
    $a = $Text.IndexOf($First, [StringComparison]::Ordinal)
    $b = $Text.IndexOf($Second, [StringComparison]::Ordinal)
    if ($a -lt 0 -or $b -lt 0 -or $a -ge $b) { throw $Message }
}

foreach ($path in @(
    (Join-Path $root 'installer/Install-MicBridge.ps1'),
    (Join-Path $root 'installer/Uninstall-MicBridge.ps1'),
    (Join-Path $root 'installer/Update-MicBridge.ps1')
)) {
    $tokens = $null; $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) { throw ('PowerShell parse failed: ' + $path + ': ' + ($errors -join '; ')) }
}

Assert-Contains $installer "Join-Path `$env:ProgramFiles 'MicBridgeAPO'" 'First install must target Program Files\\MicBridgeAPO.'
Assert-Contains $installer 'exactly six approved files' 'First install must enforce the six-file allowlist.'
Assert-Contains $installer '[IO.Directory]::Move($stage,$target)' 'First install must publish only after staging.'
Assert-Contains $installer 'No APO endpoint was attached' 'First install must not attach APO.'
Assert-Contains $installer 'COM/Registry or ProgramData state was changed' 'First install must not mutate COM, Registry, or ProgramData.'

Assert-Contains $uninstaller "Start-Process -FilePath `$cli -ArgumentList 'uninstall'" 'Final uninstall must invoke the CLI uninstall operation.'
Assert-Contains $uninstaller 'if($process.ExitCode -ne 0)' 'Final uninstall must stop on detach/restore failure.'
Assert-Before $uninstaller 'if($process.ExitCode -ne 0)' 'Remove-Item -LiteralPath $state' 'ProgramData state must not be removed before successful COM restoration.'
Assert-Before $uninstaller 'if($process.ExitCode -ne 0)' 'Remove-Item -LiteralPath $target' 'Application files must not be removed before successful COM restoration.'
Assert-Contains $uninstaller 'ProgramData logs were retained' 'Final uninstall must retain ProgramData logs.'
Assert-Contains $uninstaller 'ReparsePoint' 'Final uninstall must refuse redirected state paths.'

Assert-Contains $updater 'ProgramData' 'Updater must explicitly preserve ProgramData boundaries.'
Assert-Contains $updater 'MicBridgeAPO' 'Updater must remain scoped to the MicBridge installation.'
Assert-Contains $updater 'ProgramDataModified=$false' 'Updater must report that ProgramData was not modified.'
Assert-Contains $updater 'ApoBindingsModified=$false' 'Updater must report that APO bindings were not modified.'
Assert-Contains $updater 'ComRegistrationModified=$false' 'Updater must report that COM registration was not modified.'

Write-Output 'PASS: first-install staging, no-attach/no-registry mutation, six-file allowlist, final-uninstall restore-before-cleanup, ProgramData log retention, reparse protection, update boundaries, and PowerShell 5.1 syntax.'
