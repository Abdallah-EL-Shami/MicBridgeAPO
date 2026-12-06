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

$watchStart = $device.IndexOf('$deviceWatchTimer.Add_Tick({',[StringComparison]::Ordinal)
$watchEnd = $device.IndexOf('$form.Add_Shown({ Refresh-Devices })',$watchStart,[StringComparison]::Ordinal)
if ($watchStart -lt 0 -or $watchEnd -le $watchStart) {
    throw 'FAIL: periodic device watcher callback could not be isolated.'
}
$watchBody = $device.Substring($watchStart,$watchEnd-$watchStart)
foreach ($required in @(
    'GetCaptureEndpoints(0xF)',
    '$script:lastDeviceWatchActiveIds',
    'DeviceWatch.InventoryChanged',
    'Refresh-Devices',
    'registryChanged=false'
)) {
    if (-not $watchBody.Contains($required)) {
        throw "FAIL: periodic device watcher is missing inventory polling or safe refresh behavior: $required"
    }
}
$baselineMarker = 'if ($null -eq $script:lastDeviceWatchActiveIds)'
$refreshIndex = $watchBody.IndexOf('Refresh-Devices',[StringComparison]::Ordinal)
if (-not $watchBody.Contains($baselineMarker) -or
    -not $watchBody.Contains('Establish both baselines') -or
    $refreshIndex -lt 0) {
    throw 'FAIL: device watcher must establish a startup baseline and invoke the observational refresh on inventory changes.'
}
$refreshStart = $device.IndexOf('function Refresh-Devices',[StringComparison]::Ordinal)
$refreshEnd = $device.IndexOf('$progress = New-Object Windows.Forms.ProgressBar',$refreshStart)
if ($refreshStart -lt 0 -or $refreshEnd -le $refreshStart) {
    throw 'FAIL: device discovery refresh routine could not be isolated for inspection.'
}
$refreshBody = $device.Substring($refreshStart,$refreshEnd-$refreshStart)
$disconnectIndex = $refreshBody.IndexOf('DeviceDisconnected',[StringComparison]::Ordinal)
$reconnectIndex = $refreshBody.IndexOf('DeviceReconnected',[StringComparison]::Ordinal)
if ($disconnectIndex -lt 0 -or $reconnectIndex -le $disconnectIndex -or
    -not $refreshBody.Contains('device-inventory-refresh') -or
    -not $refreshBody.Contains('registryChanged=false')) {
    throw 'FAIL: observational refresh must log selected endpoint disconnect/reconnect transitions without Registry mutation.'
}
if ($refreshBody -notmatch '(?s)try\s*\{.*GetCaptureEndpoints.*\}\s*catch\s*\{.*\$notice\.Text\s*=.*\}\s*finally\s*\{') {
    throw 'FAIL: device discovery failures must be caught and reported without terminating the UI.'
}

# Reconnection must preserve the selected endpoint, invalidate stale confirmation,
# and automatically start a fresh verification after the active endpoint is rebuilt.
$reconnectRefreshIndex = $refreshBody.IndexOf('if ($enumerationSucceeded -and $script:selectedIds.Count -eq 1)',[StringComparison]::Ordinal)
$reconnectActiveIndex = $refreshBody.IndexOf('$script:activeIds.Contains($selectedEndpointId)',$reconnectRefreshIndex,[StringComparison]::Ordinal)
$reconnectVerifyIndex = $refreshBody.IndexOf('Start-EndpointVerification',$reconnectRefreshIndex,[StringComparison]::Ordinal)
if ($reconnectRefreshIndex -lt 0 -or $reconnectActiveIndex -le $reconnectRefreshIndex -or
    $reconnectVerifyIndex -le $reconnectActiveIndex -or
    $refreshBody.IndexOf('Status=''Disconnected''',[StringComparison]::Ordinal) -lt 0 -or
    -not $refreshBody.Contains("-ne 'Verified'") -or
    $refreshBody.IndexOf('تم العثور على الميكروفون المحدد مجدداً؛ جارٍ تجديد التحقق',[StringComparison]::Ordinal) -lt 0) {
    throw 'FAIL: a reconnected selected endpoint must trigger fresh verification instead of retaining a stale disconnected/applied confirmation.'
}
if ($refreshBody -match '(?i)Set-ItemProperty|New-ItemProperty|Remove-ItemProperty|Set-Acl|RegistryKey\\]::OpenSubKey\([^\r\n]*Writable') {
    throw 'FAIL: device inventory refresh and reconnect handling must remain read-only; no Registry or ACL mutation is allowed.'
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
$applyStateStart = $device.IndexOf('function Update-ApplyButtonState',[StringComparison]::Ordinal)
$applyStateEnd = $device.IndexOf('$apply.Add_Click({',$applyStateStart,[StringComparison]::Ordinal)
if ($applyStateStart -lt 0 -or $applyStateEnd -le $applyStateStart) {
    throw 'FAIL: Apply button state routine could not be isolated.'
}
$applyStateBody = $device.Substring($applyStateStart,$applyStateEnd-$applyStateStart)
$requiredApplyState = @(
    'Test-AppliedEndpointBinding -EndpointId $endpointId',
    'if ($binding.Success)',
    'Outcome ''ALREADY_APPLIED''',
    'if ($presence.State -eq ''Absent'')',
    'Outcome ''READY_TO_APPLY''',
    'Outcome ''BLOCKED_UNCERTAIN''',
    '$apply.Enabled = $false',
    'حالة APO غير مؤكدة',
    'APO مطبق على هذا الميكروفون'
)
foreach ($required in $requiredApplyState) {
    if (-not $applyStateBody.Contains($required)) {
        throw "FAIL: Apply button state routine is missing required behavior: $required"
    }
}
if ($device -notmatch '(?s)Update-ApplyButtonState\s*\n\s*Write-UiLog -Stage \(\[string\]\$result\.FailureStage\)') {
    throw 'FAIL: verification completion must refresh the Apply button state.'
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




# Status-tab stale-confirmation regression contract.
$statusStart = $device.IndexOf('function Update-StatusWindow {',[StringComparison]::Ordinal)
$statusEnd = $device.IndexOf('$header = New-Object Windows.Forms.Panel',$statusStart,[StringComparison]::Ordinal)
if ($statusStart -lt 0 -or $statusEnd -le $statusStart) {
    throw 'FAIL: status-tab update routine could not be isolated.'
}
$statusBody = $device.Substring($statusStart,$statusEnd-$statusStart)
$verifyingBranch = $statusBody.IndexOf('elseif ($null -ne $result -and [string]$result.Status -eq ''Verifying'')',[StringComparison]::Ordinal)
$appliedBranch = $statusBody.IndexOf('} elseif ($sameEndpointApplied) {',[StringComparison]::Ordinal)
if ($verifyingBranch -lt 0 -or $appliedBranch -le $verifyingBranch -or
    -not $statusBody.Contains('حالة APO: جارٍ إعادة قراءة ربط الجهاز؛ لم يصدر تأكيد جديد بعد') -or
    -not $statusBody.Contains('حالة APO: تم تطبيقه وتأكيد ربطه بالجهاز المحدد')) {
    throw 'FAIL: an in-progress verification must override any previous Applied confirmation in the status tab.'
}
$verificationStart = $device.IndexOf('function Start-EndpointVerification {',[StringComparison]::Ordinal)
$verificationEnd = $device.IndexOf('function ConvertTo-MBMMDeviceCaptureRegistryId',[StringComparison]::Ordinal)
if ($verificationStart -lt 0 -or $verificationEnd -le $verificationStart) {
    throw 'FAIL: endpoint verification start routine could not be isolated.'
}
$verificationBody = $device.Substring($verificationStart,$verificationEnd-$verificationStart)
$verifyingStateIndex = $verificationBody.IndexOf('Status=''Verifying''; EndpointId=$requestedId',[StringComparison]::Ordinal)
$statusRefreshIndex = $verificationBody.IndexOf('Update-StatusWindow',[StringComparison]::Ordinal)
$workerBeginIndex = $verificationBody.IndexOf('[MicBridge.EndpointVerification]::Begin(',[StringComparison]::Ordinal)
if ($verifyingStateIndex -lt 0 -or $statusRefreshIndex -le $verifyingStateIndex -or
    $workerBeginIndex -le $statusRefreshIndex) {
    throw 'FAIL: a new endpoint check must publish Verifying state and refresh the status tab before starting the asynchronous worker.'
}



# Selected-endpoint lifecycle logging and checkbox transition safety.
foreach ($required in @(
    '$script:suppressSelectionEvents = $false',
    'function Get-MBEndpointMicBridgePresence',
    "Write-UiLog -Stage 'Detach.Request'",
    "Write-UiLog -Stage 'Detach.Refusal' -Outcome 'BLOCKED'",
    "Write-UiLog -Stage 'DeviceSelection.AutoDeselect' -Outcome 'SELECTION_ONLY'",
    "Write-UiLog -Stage 'Apply.Operation' -Outcome 'START'",
    "Write-UiLog -Stage 'Apply.Exception' -Outcome 'FAIL'",
    'MicBridge-UI.log',
    'Install.log'
)) {
    if (-not $device.Contains($required)) { throw "FAIL: selected microphone lifecycle diagnostic contract is missing: $required" }
}
$selectionStart = $device.IndexOf('$check.Add_CheckedChanged({',[StringComparison]::Ordinal)
$selectionEnd = $device.IndexOf('$card.Controls.Add($check)',$selectionStart,[StringComparison]::Ordinal)
if ($selectionStart -lt 0 -or $selectionEnd -le $selectionStart) { throw 'FAIL: selection event handler cannot be isolated for lifecycle review.' }
$selectionBody = $device.Substring($selectionStart,$selectionEnd-$selectionStart)
if ($selectionBody -notmatch '\$script:suppressSelectionEvents\s*\)\s*\{\s*return\s*\}' -or
    $selectionBody -notmatch 'Get-MBEndpointMicBridgePresence' -or
    $selectionBody -notmatch 'Detach.Refusal' -or
    $selectionBody -notmatch 'Safe endpoint detach executor is not implemented' -or
    $selectionBody -notmatch '\$sender\.Checked\s*=\s*\$true') {
    throw 'FAIL: unchecking a microphone with present/unknown MicBridge state must be logged, refused, and visually restored until safe detach exists.'
}
if ($selectionBody -match '(?i)uninstall\.ps1|Start-Process|install\.ps1') {
    throw 'FAIL: checkbox deselection must not invoke application uninstall or a non-existent detach executor.'
}
$autoDeselectStart = $device.IndexOf("Write-UiLog -Stage 'DeviceSelection.AutoDeselect'",[StringComparison]::Ordinal)
$autoDeselectEnd = $device.IndexOf('[void]$script:selectedIds.Add',[Math]::Max(0,$autoDeselectStart),[StringComparison]::Ordinal)
if ($autoDeselectStart -lt 0 -or $autoDeselectEnd -le $autoDeselectStart) {
    throw 'FAIL: automatic selection transition block cannot be isolated.'
}
$autoDeselectBody = $device.Substring($autoDeselectStart,$autoDeselectEnd-$autoDeselectStart)
if ($autoDeselectBody -notmatch 'Outcome ''SELECTION_ONLY''' -or
    $autoDeselectBody -notmatch '(?s)\$script:suppressSelectionEvents\s*=\s*\$true.*?CheckBox\.Checked\s*=\s*\$false.*?\$script:suppressSelectionEvents\s*=\s*\$false') {
    throw 'FAIL: automatic uncheck while switching microphones must be suppressed and logged as selection-only, never detach.'
}
$applyStart = $device.IndexOf('$apply.Add_Click({',[StringComparison]::Ordinal)
$applyEnd = $device.IndexOf('$form.Add_Shown',$applyStart,[StringComparison]::Ordinal)
$applyBody = $device.Substring($applyStart,$applyEnd-$applyStart)
foreach ($required in @('Apply.Operation','Apply.Preflight','Apply.LaunchInstaller','Apply.Installer','Apply.PostInstallVerification','Apply.Exception','operationId=')) {
    if (-not $applyBody.Contains($required)) { throw "FAIL: apply lifecycle log is missing stage/correlation field: $required" }
}
if ($device -notmatch '(?s)function Write-UiLog.*?Add-Content\s+-LiteralPath\s+\$script:uiLogPath.*?throw\s+"MicBridge diagnostic logging failed') {
    throw 'FAIL: UI lifecycle log must fail closed if both primary and fallback logging destinations fail.'
}

$signedWorkflowPath = Join-Path $repoRoot '.github/workflows/signed-release.yml'
$signedWorkflow = [IO.File]::ReadAllText($signedWorkflowPath)
if ($signedWorkflow -notmatch "'setup-ui\.bat'") {
    throw 'FAIL: signed release workflow does not stage the UI-only setup bootstrap.'
}
$installerPath = Join-Path $packageRoot 'install.ps1'
$installer = [IO.File]::ReadAllText($installerPath)
$setupLauncherPattern = '(?im)^\s*powershell(?:\.exe)?\s+-NoProfile\s+-ExecutionPolicy\s+AllSigned\s+-File\s+"%~dp0install\.ps1"\s+-InstallApplication\s*$'
if ($uiSetupLauncher -notmatch $setupLauncherPattern -or $uiSetupLauncher -match '(?i)ExecutionPolicy\s+Bypass') {
    throw 'FAIL: UI setup bootstrap must invoke the signed installer using its supported InstallApplication switch and AllSigned.'
}
$setupMarker = $installer.IndexOf('# Application setup is completed before APO/Registry diagnostics or device operations.',[StringComparison]::Ordinal)
$setupStart = if ($setupMarker -ge 0) { $installer.IndexOf('if ($InstallApplication) {',$setupMarker,[StringComparison]::Ordinal) } else { -1 }
$setupEnd = $installer.IndexOf('# Initialize operation-specific diagnostics before acquiring locks or running preflight.',$setupStart,[StringComparison]::Ordinal)
$setupBlock = if ($setupStart -ge 0 -and $setupEnd -gt $setupStart) { $installer.Substring($setupStart,$setupEnd-$setupStart) } else { '' }
foreach ($required in @(
    "Join-Path `$env:ProgramFiles 'MicBridgeAPO'",
    "Join-Path `$env:ProgramData 'MicBridgeAPO'",
    'New-MBApplicationFileTransaction',
    'Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $installDir',
    'New-MBApplicationInstallReceipt',
    'Test-MBApplicationInstallReceipt',
    'Restore-MBApplicationFileTransaction',
    'application-install.receipt',
    'MicBridgeUI.ps1',
    'Close-MBInstallProvenanceLeases -Verification $verifiedPackage'
)) {
    if (-not $setupBlock.Contains($required)) { throw "FAIL: single-root application transaction contract is missing: $required" }
}
if ($setupStart -lt 0 -or $setupEnd -le $setupStart -or
    $setupBlock -match '(?i)ApplicationSetupOnly|Join-Path\s+\$installDir\s+''packages''|packageInstallDir|packageRoot') {
    throw 'FAIL: application setup must be one direct install-root transaction, not a versioned packages installation.'
}
if ($setupBlock -notmatch '(?s)New-MBApplicationFileTransaction.*?State\s+-ne\s+''Published''.*?Test-MBInstallProvenanceManifest.*?PackageFilesPinnedForUse.*?New-MBApplicationInstallReceipt.*?Test-MBApplicationInstallReceipt') {
    throw 'FAIL: application setup must publish transactionally, re-verify the installed signed manifest, then create and independently verify its receipt.'
}
if ($setupBlock -notmatch '(?s)catch\s*\{.*?Restore-MBApplicationFileTransaction.*?finally\s*\{.*?Close-MBInstallProvenanceLeases') {
    throw 'FAIL: application setup must preserve rollback recovery and always release source provenance leases.'
}
if ($setupBlock -match '(?i)Remove-Item\s+.*-Recurse|Remove-Item\s+.*packages') {
    throw 'FAIL: application setup must not delete unknown files or legacy package data.'
}
if ($setupBlock -notmatch '(?s)CreateShortcut\(\$shortcutPath\).*?Join-Path\s+\$installDir\s+''MicBridgeUI\.ps1''.*?\$shortcut\.WorkingDirectory\s*=\s*\$installDir') {
    throw 'FAIL: the single application shortcut must target the unified UI directly in the install root.'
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
    'ApplicationSetup.PublishTransaction',
    'ApplicationSetup.VerifyPublishedManifest',
    'ApplicationSetup.CreateReceipt',
    'ApplicationSetup.Shortcut',
    'ApplicationSetup.Complete',
    'ApplicationSetup.Rollback',
    'durableBackup=',
    'ApplicationSetup.ReleaseSourceLeases',
    'WriteLine($line)',
    'ApplicationSetup log write failed at both destinations'
)) {
    if (-not $installer.Contains($required)) { throw "FAIL: ApplicationSetup diagnostic contract is missing: $required" }
}
if ($setupLoggerStart -lt 0 -or $setupLoggerInit -le $setupLoggerStart -or
    $setupStart -le $setupLoggerInit -or $setupLogFlush -le $setupLoggerStart -or
    $setupLogDispose -le $setupLogFlush) {
    throw 'FAIL: ApplicationSetup logging must be defined before use and synchronously flushed/disposed for each event.'
}
if ($installer -notmatch '(?s)function Initialize-MBApplicationSetupLog.*?ProgramData.*?TEMP.*?Write-MBApplicationSetupLog\s+-Stage\s+''Logging\.PathSelected''.*?Logging.Failover') {
    throw 'FAIL: ApplicationSetup must record its selected log path and explicit TEMP failover.'
}
if ($installer -match '(?is)Remove-Item\s+[^\r\n]*transactionDirectory[^\r\n]*backup|Remove-Item\s+[^\r\n]*ApplicationTransactions[^\r\n]*-Recurse') {
    throw 'FAIL: durable application transaction backups must be preserved; only independently verified recovery retention may remove them.'
}
if ($setupBlock -notmatch '(?s)Set-MBApplicationSetupStage\s+-Stage\s+''ApplicationSetup\.PublishTransaction''.*?New-MBApplicationFileTransaction.*?Write-MBApplicationSetupLog\s+-Stage\s+''ApplicationSetup\.PublishTransaction''\s+-Outcome\s+''SUCCESS''.*?Set-MBApplicationSetupStage\s+-Stage\s+''ApplicationSetup\.VerifyPublishedManifest''.*?Write-MBApplicationSetupLog\s+-Stage\s+''ApplicationSetup\.VerifyPublishedManifest''\s+-Outcome\s+''SUCCESS''') {
    throw 'FAIL: the file transaction and published-manifest verification must each have explicit success events.'
}
if ($installer -notmatch '(?s)catch\s*\{\s*\$applicationSetupFailure\s*=\s*\$_.*?ApplicationSetup\.Rollback.*?throw\s*\}') {
    throw 'FAIL: ApplicationSetup failures must be logged before the existing rollback is rethrown.'
}

Write-Host 'PASS: both UI launchers are package-relative and AllSigned; the legacy status entrypoint forwards to the unified manager.'
Write-Host 'PASS: the unified manager hosts status and device selection in one two-tab form using native TabControl navigation.'
Write-Host 'PASS: device manager opens even when discovery fails or returns no endpoints; Apply is hidden and disabled until the selected endpoint is verified.'
Write-Host 'PASS: Application setup installs the complete signed package, creates one versioned unified-UI shortcut, retires recognized legacy shortcuts, and re-verifies the package for Apply.'
Write-Host 'PASS: the main window and visible custom title bar display ProductVersion from the signed package manifest.'
