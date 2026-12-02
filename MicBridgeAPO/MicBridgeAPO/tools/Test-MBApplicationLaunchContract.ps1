$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$packageRoot = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO'
$uiPath = Join-Path $packageRoot 'MicBridgeUI.ps1'
$uiLauncherPath = Join-Path $packageRoot 'MicBridgeUI.bat'
$devicePath = Join-Path $packageRoot 'MicBridgeDeviceManager.ps1'
$deviceLauncherPath = Join-Path $packageRoot 'MicBridgeDeviceManager.bat'

foreach ($path in @($uiPath,$uiLauncherPath,$devicePath,$deviceLauncherPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "FAIL: required independent UI entrypoint is missing: $path"
    }
}

$ui = [IO.File]::ReadAllText($uiPath)
$device = [IO.File]::ReadAllText($devicePath)
$uiLauncher = [IO.File]::ReadAllText($uiLauncherPath)
$deviceLauncher = [IO.File]::ReadAllText($deviceLauncherPath)

foreach ($item in @(
    @{Name='MicBridgeUI.ps1';Path=$uiPath},
    @{Name='MicBridgeDeviceManager.ps1';Path=$devicePath}
)) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($item.Path,[ref]$tokens,[ref]$errors)
    if (@($errors).Count -gt 0) {
        throw ("FAIL: {0} has PowerShell parser errors: {1}" -f $item.Name,(@($errors | ForEach-Object { $_.Message }) -join '; '))
    }
}

if ($uiLauncher -notmatch '(?im)^\s*start\s+""\s+powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-WindowStyle\s+Hidden\s+-File\s+"%~dp0MicBridgeUI\.ps1"\s*$' -or
    $uiLauncher -match '(?i)ExecutionPolicy\s+Bypass') {
    throw 'FAIL: status UI launcher must start its package-relative PowerShell entrypoint with AllSigned.'
}
if ($deviceLauncher -notmatch '(?im)^\s*start\s+""\s+powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-WindowStyle\s+Hidden\s+-File\s+"%~dp0MicBridgeDeviceManager\.ps1"\s*$' -or
    $deviceLauncher -match '(?i)ExecutionPolicy\s+Bypass') {
    throw 'FAIL: device manager launcher must start its package-relative PowerShell entrypoint with AllSigned.'
}

if ($ui -match '(?i)GetCaptureEndpoints|IMMDeviceEnumerator|MicBridgeDeviceManager') {
    throw 'FAIL: status UI must not depend on capture endpoint discovery or the device manager.'
}
if ($ui -notmatch '(?s)Refresh-Ui\s*\r?\n\[void\]\$form\.ShowDialog\(\)') {
    throw 'FAIL: status UI must initialize and display its independent form.'
}
if ($device -notmatch '(?s)\$form\.Add_Shown\(\{\s*Refresh-Devices;\s*Show-StatusWindow\s*\}\)') {
    throw 'FAIL: device manager must display its form and status window on startup, independent of successful discovery.'
}
$refreshStart = $device.IndexOf('function Refresh-Devices',[StringComparison]::Ordinal)
$refreshEnd = $device.IndexOf('$progress = New-Object Windows.Forms.ProgressBar',$refreshStart)
if ($refreshStart -lt 0 -or $refreshEnd -le $refreshStart) {
    throw 'FAIL: device discovery refresh routine could not be isolated for inspection.'
}
$refreshBody = $device.Substring($refreshStart,$refreshEnd-$refreshStart)
if ($refreshBody -notmatch '(?s)try\s*\{.*GetCaptureEndpoints.*\}\s*catch\s*\{.*\$notice\.Text\s*=.*\}\s*finally\s*\{') {
    throw 'FAIL: device discovery failures must be caught and reported without terminating the UI.'
}
if ($device -notmatch '(?s)\$apply\.Enabled\s*=\s*\$false') {
    throw 'FAIL: apply control must default to disabled.'
}
if ($device -notmatch '(?s)Status\s*-ne\s*''Verified''') {
    throw 'FAIL: applying processing must remain gated on successful endpoint verification.'
}

$signedWorkflowPath = Join-Path $repoRoot '.github/workflows/signed-release.yml'
$signedWorkflow = [IO.File]::ReadAllText($signedWorkflowPath)
if ($signedWorkflow -notmatch "'setup-ui\.bat'") {
    throw 'FAIL: signed release workflow does not stage the UI-only setup bootstrap.'
}
if ($uiSetupLauncher -notmatch '(?im)^\s*powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-File\s+"%~dp0install\.ps1"\s+-ApplicationSetupOnly\s*
Write-Host 'PASS: status UI has no endpoint-discovery dependency.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; apply remains verification-gated.'

$installerPath = Join-Path $packageRoot 'install.ps1'
$installer = [IO.File]::ReadAllText($installerPath)
$uiModeMatch = [regex]::Match($installer,'(?m)^if \(\$ApplicationSetupOnly\) \{\r?\n\s*\$createdUiRoot\s*=')
$uiModeIndex = if ($uiModeMatch.Success) { $uiModeMatch.Index } else { -1 }
$manifestIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$uiCopyIndex = $installer.IndexOf('Copy-Item -LiteralPath $uiFile.SourcePath',[StringComparison]::Ordinal)
$shortcutIndex = $installer.IndexOf('$shell.CreateShortcut($temporaryPath)',[StringComparison]::Ordinal)
$uiExitIndex = -1
if ($uiModeIndex -ge 0) {
    $uiExitIndex = $installer.IndexOf('No microphone discovery, APO binding', $uiModeIndex, [StringComparison]::Ordinal)
}
$lockIndex = $installer.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
foreach ($required in @('ApplicationSetupOnly','MicBridgeAPO-UI','MicBridge - الحالة.lnk','MicBridge - اختيار الأجهزة.lnk','Get-FileHash -LiteralPath $destination','Close-MBInstallProvenanceLeases -Verification $verifiedPackage','refusing to overwrite it','[IO.File]::Move($temporaryPath,$shortcutPath)','Remove-Item -LiteralPath $uiVersionRoot -Recurse')) {
    if (-not $installer.Contains($required)) { throw "FAIL: UI-only installation contract is missing: $required" }
}
if ($manifestIndex -lt 0 -or $elevationIndex -le $manifestIndex -or $uiModeIndex -le $elevationIndex -or
    $uiCopyIndex -le $uiModeIndex -or $shortcutIndex -le $uiCopyIndex -or $uiExitIndex -le $shortcutIndex -or $lockIndex -le $uiExitIndex) {
    throw 'FAIL: UI-only setup must verify the signed package, elevate, copy/hash-check UI files and create shortcuts before exiting without entering the APO recovery lock.'
}
) {
    throw 'FAIL: UI-only bootstrap must call the signed installer in UI-only mode with AllSigned.'
}
Write-Host 'PASS: both independent UI launchers are package-relative and AllSigned.'
Write-Host 'PASS: status UI has no endpoint-discovery dependency.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; apply remains verification-gated.'

$installerPath = Join-Path $packageRoot 'install.ps1'
$installer = [IO.File]::ReadAllText($installerPath)
$uiModeMatch = [regex]::Match($installer,'(?m)^if \(\$ApplicationSetupOnly\) \{\r?\n\s*\$createdUiRoot\s*=')
$uiModeIndex = if ($uiModeMatch.Success) { $uiModeMatch.Index } else { -1 }
$manifestIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$uiCopyIndex = $installer.IndexOf('Copy-Item -LiteralPath $uiFile.SourcePath',[StringComparison]::Ordinal)
$shortcutIndex = $installer.IndexOf('$shell.CreateShortcut($temporaryPath)',[StringComparison]::Ordinal)
$uiExitIndex = -1
if ($uiModeIndex -ge 0) {
    $uiExitIndex = $installer.IndexOf('No microphone discovery, APO binding', $uiModeIndex, [StringComparison]::Ordinal)
}
$lockIndex = $installer.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
foreach ($required in @('ApplicationSetupOnly','MicBridgeAPO-UI','MicBridge - الحالة.lnk','MicBridge - اختيار الأجهزة.lnk','Get-FileHash -LiteralPath $destination','Close-MBInstallProvenanceLeases -Verification $verifiedPackage','refusing to overwrite it','[IO.File]::Move($temporaryPath,$shortcutPath)','Remove-Item -LiteralPath $uiVersionRoot -Recurse')) {
    if (-not $installer.Contains($required)) { throw "FAIL: UI-only installation contract is missing: $required" }
}
if ($manifestIndex -lt 0 -or $elevationIndex -le $manifestIndex -or $uiModeIndex -le $elevationIndex -or
    $uiCopyIndex -le $uiModeIndex -or $shortcutIndex -le $uiCopyIndex -or $uiExitIndex -le $shortcutIndex -or $lockIndex -le $uiExitIndex) {
    throw 'FAIL: UI-only setup must verify the signed package, elevate, copy/hash-check UI files and create shortcuts before exiting without entering the APO recovery lock.'
}
