$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$packageRoot = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO'
$uiPath = Join-Path $packageRoot 'MicBridgeUI.ps1'
$uiLauncherPath = Join-Path $packageRoot 'MicBridgeUI.bat'
$uiSetupLauncherPath = Join-Path $packageRoot 'setup-ui.bat'
$installerLauncherPath = Join-Path $packageRoot 'install.bat'
$devicePath = Join-Path $packageRoot 'MicBridgeDeviceManager.ps1'
$deviceLauncherPath = Join-Path $packageRoot 'MicBridgeDeviceManager.bat'

foreach ($path in @($uiPath,$uiLauncherPath,$devicePath,$deviceLauncherPath,$uiSetupLauncherPath,$installerLauncherPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "FAIL: required independent UI entrypoint is missing: $path"
    }
}

$ui = [IO.File]::ReadAllText($uiPath)
$device = [IO.File]::ReadAllText($devicePath)
$uiLauncher = [IO.File]::ReadAllText($uiLauncherPath)
$deviceLauncher = [IO.File]::ReadAllText($deviceLauncherPath)
$uiSetupLauncher = [IO.File]::ReadAllText($uiSetupLauncherPath)
$installerLauncher = [IO.File]::ReadAllText($installerLauncherPath)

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
if ($device -notmatch '(?s)\$form\.Add_Shown\(\{\s*Refresh-Devices\s*\}\)' -or
    $device -match '(?s)\$form\.Add_Shown\(\{[^}]*Show-StatusWindow') {
    throw 'FAIL: device manager must start independently; status is opened only on explicit request.'
}
if ($device -notmatch '(?s)\$statusButton\.Add_Click\(\{\s*Show-StatusWindow\s*\}\)' -or
    $device -notmatch '(?s)\$script:statusForm\.Show\(\)' -or
    $device -match '(?s)\$script:statusForm\.Show\(\$form\)') {
    throw 'FAIL: status dashboard must remain an independent top-level window available from its dedicated button.'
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
if ($device -notmatch '(?s)\$script:lastVerificationResult\s*=\s*\$null.*?\$apply\.Enabled\s*=\s*\$false.*?\$apply\.Visible\s*=\s*\$false') {
    throw 'FAIL: changing device selection must invalidate prior verification and hide/disable Apply.'
}
if ($device -notmatch '(?s)\$apply\.Visible\s*=\s*\(\[string\]\$result\.Status\s*-eq\s*''Verified''\).*?\$apply\.Enabled\s*=\s*\(\[string\]\$result\.Status\s*-eq\s*''Verified''') {
    throw 'FAIL: Apply must become visible and enabled only after the asynchronous verification result is Verified.'
}

$selectionStart = $device.IndexOf('$check.Add_CheckedChanged({',[StringComparison]::Ordinal)
$selectionEnd = $device.IndexOf('$card.Controls.Add($check)',$selectionStart,[StringComparison]::Ordinal)
if ($selectionStart -lt 0 -or $selectionEnd -le $selectionStart) {
    throw 'FAIL: per-device selection handler could not be isolated.'
}
$selectionBody = $device.Substring($selectionStart,$selectionEnd-$selectionStart)
if ($selectionBody -notmatch 'Start-EndpointVerification' -or
    $selectionBody -notmatch 'جارٍ التحميل والتحقق') {
    throw 'FAIL: selecting exactly one endpoint must show progress and automatically start asynchronous identity/state verification.'
}

$applyStart = $device.IndexOf('$apply.Add_Click({',[StringComparison]::Ordinal)
$applyEnd = $device.IndexOf('$form.Add_Shown',$applyStart,[StringComparison]::Ordinal)
if ($applyStart -lt 0 -or $applyEnd -le $applyStart) {
    throw 'FAIL: Apply handler could not be isolated.'
}
$applyBody = $device.Substring($applyStart,$applyEnd-$applyStart)
if ($applyBody -notmatch '\[MicBridge\.DeviceDiscovery\]::GetCaptureEndpoints\(' -or
    $applyBody -notmatch '\$applyMatches\[0\]\.State\s*-ne\s*1' -or
    $applyBody -notmatch 'لم يتم تشغيل المثبّت') {
    throw 'FAIL: Apply must freshly enumerate the selected endpoint and fail closed unless its current MMDevice state is ACTIVE.'
}


$signedWorkflowPath = Join-Path $repoRoot '.github/workflows/signed-release.yml'
$signedWorkflow = [IO.File]::ReadAllText($signedWorkflowPath)
if ($signedWorkflow -notmatch "'setup-ui\.bat'") {
    throw 'FAIL: signed release workflow does not stage the UI-only setup bootstrap.'
}
if ($uiSetupLauncher -notmatch '(?im)^\s*powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-File\s+"%~dp0install\.ps1"\s+-ApplicationSetupOnly\s*$' -or
    $uiSetupLauncher -match '(?i)ExecutionPolicy\s+Bypass') {
    throw 'FAIL: UI-only bootstrap must call the signed installer in UI-only mode with AllSigned.'
}

$installerPath = Join-Path $packageRoot 'install.ps1'
$installer = [IO.File]::ReadAllText($installerPath)
$uiModeMatch = [regex]::Match($installer,'(?m)^if \(\$ApplicationSetupOnly\) \{\r?\n\s*\$installDir\s*=')
$uiModeIndex = if ($uiModeMatch.Success) { $uiModeMatch.Index } else { -1 }
$manifestIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$uiCopyIndex = $installer.IndexOf('foreach ($record in @($verifiedPackage.VerifiedFiles))',[StringComparison]::Ordinal)
$shortcutIndex = $installer.IndexOf('$shell.CreateShortcut($temporaryPath)',[StringComparison]::Ordinal)
$uiExitIndex = -1
if ($uiModeIndex -ge 0) {
    $uiExitIndex = $installer.IndexOf('No microphone discovery, APO binding', $uiModeIndex, [StringComparison]::Ordinal)
}
$lockIndex = $installer.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
foreach ($required in @('ApplicationSetupOnly',"Join-Path \$env:ProgramFiles 'MicBridgeAPO'","MicBridge - الحالة.lnk","MicBridge - اختيار الأجهزة.lnk",'Get-FileHash -LiteralPath $destination','Close-MBInstallProvenanceLeases -Verification $verifiedPackage','[IO.File]::Move($temporaryPath,$shortcutPath)','MicBridge application and both UIs installed in the same folder')) {
    if (-not $installer.Contains($required)) { throw "FAIL: same-directory application installation contract is missing: $required" }
}
if ($installer -match 'MicBridgeAPO-UI|uiVersionRoot|uiRoot') {
    throw 'FAIL: application installer must not create a separate UI installation directory.'
}
if ($installerLauncher -notmatch '(?im)^\s*powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-File\s+"%~dp0install\.ps1"\s+-ApplicationSetupOnly\s*$' -or
    $installerLauncher -match '(?i)ExecutionPolicy\s+Bypass') {
    throw 'FAIL: standard install.bat must install the complete application package and both UIs without requiring an endpoint.'
}
foreach ($required in @('install.ps1','MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeDeviceManager.ps1','install-manifest.json','install-manifest.p7s','tools/MicBridge.InstallProvenanceManifest.psm1','Copy-Item -LiteralPath ([string]$record.Path)','Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $installDir','Close-MBInstallProvenanceLeases -Verification $copiedPackageVerification')) {
    if (-not $installer.Contains($required)) { throw "FAIL: same-directory package preservation/verification contract is missing: $required" }
}
if ($installer -notmatch '(?s)foreach\s*\(\$record\s+in\s+@\(\$verifiedPackage\.VerifiedFiles\)\).*?Copy-Item\s+-LiteralPath\s+\(\[string\]\$record\.Path\).*?Get-FileHash\s+-LiteralPath\s+\$destination') {
    throw 'FAIL: setup must copy and hash-check every manifest-listed package file into the application directory.'
}
if ($manifestIndex -lt 0 -or $elevationIndex -le $manifestIndex -or $uiModeIndex -le $elevationIndex -or
    $uiCopyIndex -le $uiModeIndex -or $shortcutIndex -le $uiCopyIndex -or $uiExitIndex -le $shortcutIndex -or $lockIndex -le $uiExitIndex) {
    throw 'FAIL: UI-only setup must verify the signed package, elevate, copy/hash-check the complete signed package and create shortcuts before exiting without entering the APO recovery lock.'
}
Write-Host 'PASS: both independent UI launchers are package-relative and AllSigned.'
Write-Host 'PASS: status UI has no endpoint-discovery dependency.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; Apply is hidden and disabled until the selected endpoint is verified.'
Write-Host 'PASS: standard setup installs the application and both UIs together under Program Files without microphone discovery or APO binding.'
