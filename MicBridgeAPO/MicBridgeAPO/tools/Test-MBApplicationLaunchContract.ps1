$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$packageRoot = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO'
$uiPath = Join-Path $packageRoot 'MicBridgeUI.ps1'
$uiLauncherPath = Join-Path $packageRoot 'MicBridgeUI.bat'
$uiSetupLauncherPath = Join-Path $packageRoot 'setup-ui.bat'
$devicePath = Join-Path $packageRoot 'MicBridgeDeviceManager.ps1'
$deviceLauncherPath = Join-Path $packageRoot 'MicBridgeDeviceManager.bat'

foreach ($path in @($uiPath,$uiLauncherPath,$devicePath,$deviceLauncherPath,$uiSetupLauncherPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "FAIL: required UI entrypoint or launcher is missing: $path"
    }
}

$ui = [IO.File]::ReadAllText($uiPath)
$device = [IO.File]::ReadAllText($devicePath)
$uiLauncher = [IO.File]::ReadAllText($uiLauncherPath)
$deviceLauncher = [IO.File]::ReadAllText($deviceLauncherPath)
$uiSetupLauncher = [IO.File]::ReadAllText($uiSetupLauncherPath)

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

if ($ui -notmatch '(?s)\$appVersion\s*=\s*''[^'']+''.*?\$manager\s*=\s*Join-Path\s+\$PSScriptRoot\s+''MicBridgeDeviceManager\.ps1''.*?Test-Path\s+-LiteralPath\s+\$manager.*?&\s*\$manager') {
    throw 'FAIL: legacy status UI entrypoint must validate and launch the unified Device Manager.'
}
if ($device -notmatch '(?s)\$tabs\s*=\s*New-Object\s+Windows\.Forms\.TabControl.*?\$deviceTab\.Text\s*=\s*''اختيار الأجهزة''.*?\$statusTab\.Text\s*=\s*''الحالة''.*?\$tabs\.TabPages\.Add\(\$statusTab\).*?\$tabs\.TabPages\.Add\(\$deviceTab\).*?\$form\.Controls\.Add\(\$tabs\)') {
    throw 'FAIL: unified Device Manager must host the device-selection and live-status views as tabs in one form.'
}
if ($device -notmatch '(?s)\$form\.Add_Shown\(\{\s*Refresh-Devices\s*\}\)' -or
    $device -notmatch '(?s)\[void\]\$form\.ShowDialog\(\)') {
    throw 'FAIL: unified Device Manager must refresh devices when shown and display both tabs in its main form.'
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
$uiModeMatch = [regex]::Match($installer,'(?m)^if \(\$ApplicationSetupOnly\) \{')
$uiModeIndex = if ($uiModeMatch.Success) { $uiModeMatch.Index } else { -1 }
$uiInstallDirIndex = if ($uiModeIndex -ge 0) { $installer.IndexOf("`$installDir = Join-Path `$env:ProgramFiles 'MicBridgeAPO'",$uiModeIndex,[StringComparison]::Ordinal) } else { -1 }
$manifestIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$uiCopyIndex = $installer.IndexOf('foreach ($record in @($verifiedPackage.VerifiedFiles))',[StringComparison]::Ordinal)
$shortcutIndex = $installer.IndexOf('$shell.CreateShortcut($temporaryPath)',[StringComparison]::Ordinal)
$uiExitIndex = -1
if ($uiModeIndex -ge 0) {
    $uiExitIndex = $installer.IndexOf('No microphone discovery, APO binding', $uiModeIndex, [StringComparison]::Ordinal)
}
$lockIndex = $installer.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
foreach ($required in @('ApplicationSetupOnly','Join-Path $env:ProgramFiles ''MicBridgeAPO''','MicBridgeUI.ps1','Get-FileHash -LiteralPath $destination','Close-MBInstallProvenanceLeases -Verification $verifiedPackage','[IO.File]::Move($temporaryPath,$shortcutPath)')) {
    if (-not $installer.Contains($required)) { throw "FAIL: application setup contract is missing: $required" }
}
foreach ($required in @('install.ps1','MicBridgeAPO.dll','install-manifest.json','install-manifest.p7s','tools/MicBridge.InstallProvenanceManifest.psm1','Copy-Item -LiteralPath ([string]$record.Path)','Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $packageInstallDir','Close-MBInstallProvenanceLeases -Verification $copiedPackageVerification','Join-Path $installDir ''packages''','Join-Path $packageRoot $packageIdentity')) {
    if (-not $installer.Contains($required)) { throw "FAIL: versioned application package preservation/verification contract is missing: $required" }
}
$uiFilesStart = $installer.IndexOf('$uiFiles = @(',[StringComparison]::Ordinal)
$uiFilesEnd = if ($uiFilesStart -ge 0) { $installer.IndexOf('foreach ($uiFile in $uiFiles)', $uiFilesStart, [StringComparison]::Ordinal) } else { -1 }
$uiFilesBlock = if ($uiFilesStart -ge 0 -and $uiFilesEnd -gt $uiFilesStart) { $installer.Substring($uiFilesStart,$uiFilesEnd-$uiFilesStart) } else { '' }
if ($uiFilesBlock -notmatch '(?s)^\$uiFiles\s*=\s*@\(\s*@\{\s*RelativePath=''MicBridgeUI\.ps1'';\s*ShortcutName=\(''MicBridge ''\s*\+\s*\[string\]\$verifiedPackage\.ProductVersion\s*\+\s*''\.lnk''\).*?\}\s*\)\s*
if ($device -notmatch '(?s)\$releaseManifest\s*=\s*Get-Content.*?ConvertFrom-Json.*?\$appVersion\s*=\s*\[string\]\$releaseManifest\.ProductVersion.*?\$form\.Text\s*=\s*\(''MicBridge · ''\s*\+\s*\$appVersion\)') {
    throw 'FAIL: main window title must display the ProductVersion from its signed package manifest.'
}
if ($device -notmatch '(?s)\$titleText\.Text\s*=\s*\(''◉  MicBridge APO · ''\s*\+\s*\$appVersion\)') {
    throw 'FAIL: visible custom title bar must display the package version beside MicBridge.'
}
if ($installer -match '(?s)if \(\$ApplicationSetupOnly\).*?\$destination\s*=\s*Join-Path\s+\$installDir\s+\$relativePath') {
    throw 'FAIL: Application setup must not copy a newer package over receipt-bound active install files.'
}
if ($installer -notmatch '(?s)\$packageDirectoryCreated\s*=\s*\$true.*?foreach\s*\(\$record\s+in\s+@\(\$verifiedPackage\.VerifiedFiles\)\).*?\$destination\s*=\s*Join-Path\s+\$packageInstallDir\s+\$relativePath') {
    throw 'FAIL: package files must be copied only into a newly created version-specific directory.'
}
if ($installer -notmatch '(?s)\$shortcut\.WorkingDirectory\s*=\s*\$packageInstallDir.*?\$replacedFiles\.Add\(\[pscustomobject\]@\{ Destination=\$shortcutPath.*?Remove-Item\s+-LiteralPath\s+\$shortcutPath.*?\[IO\.File\]::Move\(\$temporaryPath,\$shortcutPath\)') {
    throw 'FAIL: shortcuts must target the verified versioned package and persist their rollback record before replacement.'
}
if ($installer -notmatch '(?s)if \(\$packageDirectoryCreated.*?Remove-Item\s+-LiteralPath\s+\$packageInstallDir\s+-Recurse\s+-Force') {
    throw 'FAIL: a failed application setup must remove only its newly created versioned package directory.'
}
if ($installer -notmatch '(?s)foreach\s*\(\$record\s+in\s+@\(\$verifiedPackage\.VerifiedFiles\)\).*?Copy-Item\s+-LiteralPath\s+\(\[string\]\$record\.Path\).*?Get-FileHash\s+-LiteralPath\s+\$destination') {
    throw 'FAIL: Application setup must copy and hash-check every manifest-listed package file.'
}
if ($manifestIndex -lt 0 -or $elevationIndex -le $manifestIndex -or $uiModeIndex -le $elevationIndex -or
    $uiInstallDirIndex -le $uiModeIndex -or $uiCopyIndex -le $uiModeIndex -or $shortcutIndex -le $uiCopyIndex -or $uiExitIndex -le $shortcutIndex -or $lockIndex -le $uiExitIndex) {
    throw 'FAIL: Application setup must verify the signed package, elevate, copy/hash-check the complete signed package and create shortcuts before exiting without entering the APO recovery lock.'
}
$setupLoggerStart = $installer.IndexOf('function Write-MBApplicationSetupLog',[StringComparison]::Ordinal)
$setupLoggerInit = $installer.IndexOf('function Initialize-MBApplicationSetupLog',[StringComparison]::Ordinal)
$setupLogFlush = $installer.IndexOf('$writer.Flush()',$setupLoggerStart,[StringComparison]::Ordinal)
$setupLogDispose = $installer.IndexOf('$writer.Dispose()',$setupLoggerStart,[StringComparison]::Ordinal)
foreach ($required in @(
    'Install.log',
    'MicBridgeAPO-Install.log',
    'Logging.PathSelected',
    'Logging.Failover',
    'ApplicationSetup.Start',
    'ApplicationSetup.Preflight',
    'ApplicationSetup.CopyFile',
    'ApplicationSetup.CopyManifestMetadata',
    'ApplicationSetup.VerifyCopiedPackage',
    'ApplicationSetup.UpdateShortcuts',
    'ApplicationSetup.Shortcut',
    'ApplicationSetup.Complete',
    'ApplicationSetup.Rollback',
    'ApplicationSetup.CleanupTemporaryBackup',
    'ApplicationSetup.ReleaseSourceLeases',
    'WriteLine($line)',
    'ApplicationSetup log write failed at both destinations'
)) {
    if (-not $installer.Contains($required)) { throw "FAIL: ApplicationSetup diagnostic contract is missing: $required" }
}
if ($setupLoggerStart -lt 0 -or $setupLoggerInit -le $setupLoggerStart -or
    $uiModeIndex -le $setupLoggerInit -or $setupLogFlush -le $setupLoggerStart -or
    $setupLogDispose -le $setupLogFlush) {
    throw 'FAIL: ApplicationSetup logging must be defined before use and synchronously flushed/disposed for each event.'
}
if ($installer -notmatch '(?s)function Initialize-MBApplicationSetupLog.*?ProgramData.*?TEMP.*?Write-MBApplicationSetupLog\s+-Stage\s+''Logging\.PathSelected''.*?Logging.Failover') {
    throw 'FAIL: ApplicationSetup must record its selected log path and explicit TEMP failover.'
}
if ($installer -notmatch '(?s)Set-MBApplicationSetupStage\s+-Stage\s+''ApplicationSetup\.CopyFile''.*?Get-FileHash.*?Write-MBApplicationSetupLog\s+-Stage\s+''ApplicationSetup\.CopyFile''\s+-Outcome\s+''SUCCESS''') {
    throw 'FAIL: every copied package file must have a start event and a hash-verified success event.'
}
if ($installer -notmatch '(?s)catch\s*\{\s*\$applicationSetupFailure\s*=\s*\$_.*?ApplicationSetup\.Rollback.*?throw\s*\}') {
    throw 'FAIL: ApplicationSetup failures must be logged before the existing rollback is rethrown.'
}

Write-Host 'PASS: both UI launchers are package-relative and AllSigned; the legacy status entrypoint forwards to the unified manager.'
Write-Host 'PASS: the unified manager hosts status and device selection in one two-tab form using native TabControl navigation.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; Apply is hidden and disabled until the selected endpoint is verified.'
Write-Host 'PASS: Application setup installs the complete signed package, creates one versioned unified-UI shortcut, retires recognized legacy shortcuts, and re-verifies the package for Apply.'
Write-Host 'PASS: the main window and visible custom title bar display ProductVersion from the signed package manifest.'
) {
    throw 'FAIL: application setup must define exactly one version-tagged shortcut to the unified MicBridgeUI entrypoint.'
}
if ($installer -notmatch '(?s)\$shortcut\.Arguments\s*=\s*''-NoProfile -ExecutionPolicy AllSigned -WindowStyle Hidden -File "''\s*\+\s*\$destination\s*\+\s*''"''') {
    throw 'FAIL: the versioned unified shortcut must launch its verified package-relative UI script with AllSigned.'
}
if ($installer -notmatch '(?s)foreach \(\$legacyName in @\(''MicBridge - الحالة\.lnk'',''MicBridge - اختيار الأجهزة\.lnk'',''MicBridge\.lnk''\)\)') {
    throw 'FAIL: application setup must retire only the three recognized legacy MicBridge shortcuts.'
}
if ($device -notmatch '(?s)\$releaseManifest\s*=\s*Get-Content.*?ConvertFrom-Json.*?\$appVersion\s*=\s*\[string\]\$releaseManifest\.ProductVersion.*?\$form\.Text\s*=\s*\(''MicBridge · ''\s*\+\s*\$appVersion\)') {
    throw 'FAIL: main window title must display the ProductVersion from its signed package manifest.'
}
if ($device -notmatch '(?s)\$titleText\.Text\s*=\s*\(''◉  MicBridge APO · ''\s*\+\s*\$appVersion\)') {
    throw 'FAIL: visible custom title bar must display the package version beside MicBridge.'
}
if ($installer -match '(?s)if \(\$ApplicationSetupOnly\).*?\$destination\s*=\s*Join-Path\s+\$installDir\s+\$relativePath') {
    throw 'FAIL: Application setup must not copy a newer package over receipt-bound active install files.'
}
if ($installer -notmatch '(?s)\$packageDirectoryCreated\s*=\s*\$true.*?foreach\s*\(\$record\s+in\s+@\(\$verifiedPackage\.VerifiedFiles\)\).*?\$destination\s*=\s*Join-Path\s+\$packageInstallDir\s+\$relativePath') {
    throw 'FAIL: package files must be copied only into a newly created version-specific directory.'
}
if ($installer -notmatch '(?s)\$shortcut\.WorkingDirectory\s*=\s*\$packageInstallDir.*?\$replacedFiles\.Add\(\[pscustomobject\]@\{ Destination=\$shortcutPath.*?Remove-Item\s+-LiteralPath\s+\$shortcutPath.*?\[IO\.File\]::Move\(\$temporaryPath,\$shortcutPath\)') {
    throw 'FAIL: shortcuts must target the verified versioned package and persist their rollback record before replacement.'
}
if ($installer -notmatch '(?s)if \(\$packageDirectoryCreated.*?Remove-Item\s+-LiteralPath\s+\$packageInstallDir\s+-Recurse\s+-Force') {
    throw 'FAIL: a failed application setup must remove only its newly created versioned package directory.'
}
if ($installer -notmatch '(?s)foreach\s*\(\$record\s+in\s+@\(\$verifiedPackage\.VerifiedFiles\)\).*?Copy-Item\s+-LiteralPath\s+\(\[string\]\$record\.Path\).*?Get-FileHash\s+-LiteralPath\s+\$destination') {
    throw 'FAIL: Application setup must copy and hash-check every manifest-listed package file.'
}
if ($manifestIndex -lt 0 -or $elevationIndex -le $manifestIndex -or $uiModeIndex -le $elevationIndex -or
    $uiInstallDirIndex -le $uiModeIndex -or $uiCopyIndex -le $uiModeIndex -or $shortcutIndex -le $uiCopyIndex -or $uiExitIndex -le $shortcutIndex -or $lockIndex -le $uiExitIndex) {
    throw 'FAIL: Application setup must verify the signed package, elevate, copy/hash-check the complete signed package and create shortcuts before exiting without entering the APO recovery lock.'
}
$setupLoggerStart = $installer.IndexOf('function Write-MBApplicationSetupLog',[StringComparison]::Ordinal)
$setupLoggerInit = $installer.IndexOf('function Initialize-MBApplicationSetupLog',[StringComparison]::Ordinal)
$setupLogFlush = $installer.IndexOf('$writer.Flush()',$setupLoggerStart,[StringComparison]::Ordinal)
$setupLogDispose = $installer.IndexOf('$writer.Dispose()',$setupLoggerStart,[StringComparison]::Ordinal)
foreach ($required in @(
    'Install.log',
    'MicBridgeAPO-Install.log',
    'Logging.PathSelected',
    'Logging.Failover',
    'ApplicationSetup.Start',
    'ApplicationSetup.Preflight',
    'ApplicationSetup.CopyFile',
    'ApplicationSetup.CopyManifestMetadata',
    'ApplicationSetup.VerifyCopiedPackage',
    'ApplicationSetup.UpdateShortcuts',
    'ApplicationSetup.Shortcut',
    'ApplicationSetup.Complete',
    'ApplicationSetup.Rollback',
    'ApplicationSetup.CleanupTemporaryBackup',
    'ApplicationSetup.ReleaseSourceLeases',
    'WriteLine($line)',
    'ApplicationSetup log write failed at both destinations'
)) {
    if (-not $installer.Contains($required)) { throw "FAIL: ApplicationSetup diagnostic contract is missing: $required" }
}
if ($setupLoggerStart -lt 0 -or $setupLoggerInit -le $setupLoggerStart -or
    $uiModeIndex -le $setupLoggerInit -or $setupLogFlush -le $setupLoggerStart -or
    $setupLogDispose -le $setupLogFlush) {
    throw 'FAIL: ApplicationSetup logging must be defined before use and synchronously flushed/disposed for each event.'
}
if ($installer -notmatch '(?s)function Initialize-MBApplicationSetupLog.*?ProgramData.*?TEMP.*?Write-MBApplicationSetupLog\s+-Stage\s+''Logging\.PathSelected''.*?Logging.Failover') {
    throw 'FAIL: ApplicationSetup must record its selected log path and explicit TEMP failover.'
}
if ($installer -notmatch '(?s)Set-MBApplicationSetupStage\s+-Stage\s+''ApplicationSetup\.CopyFile''.*?Get-FileHash.*?Write-MBApplicationSetupLog\s+-Stage\s+''ApplicationSetup\.CopyFile''\s+-Outcome\s+''SUCCESS''') {
    throw 'FAIL: every copied package file must have a start event and a hash-verified success event.'
}
if ($installer -notmatch '(?s)catch\s*\{\s*\$applicationSetupFailure\s*=\s*\$_.*?ApplicationSetup\.Rollback.*?throw\s*\}') {
    throw 'FAIL: ApplicationSetup failures must be logged before the existing rollback is rethrown.'
}

Write-Host 'PASS: both UI launchers are package-relative and AllSigned; the legacy status entrypoint forwards to the unified manager.'
Write-Host 'PASS: the unified manager hosts status and device selection in one two-tab form using native TabControl navigation.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; Apply is hidden and disabled until the selected endpoint is verified.'
Write-Host 'PASS: Application setup installs the complete signed package, creates one versioned unified-UI shortcut, retires recognized legacy shortcuts, and re-verifies the package for Apply.'
Write-Host 'PASS: the main window and visible custom title bar display ProductVersion from the signed package manifest.'
