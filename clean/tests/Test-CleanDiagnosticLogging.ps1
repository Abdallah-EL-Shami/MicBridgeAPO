$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
function Read-RepoText([string]$relativePath) {
    $path = Join-Path $repoRoot $relativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required diagnostic source is missing: $relativePath" }
    return [IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)
}

$legacyUi = Read-RepoText 'MicBridgeAPO\MicBridgeAPO\MicBridgeDeviceManager.ps1'
$cleanUi = Read-RepoText 'clean\ui\MicBridgeDeviceManager.ps1'
$legacyEvents = @([regex]::Matches($legacyUi,"Write-UiLog\s+-Stage\s+'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
$cleanEvents = @([regex]::Matches($cleanUi,"Write-UiLog\s+-Stage\s+'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
$requiredLegacyOperationalEvents = @(
    'UI.Startup','UI.Tabs.NativeTheme','DeviceDiscovery.Refresh','DeviceDiscovery.GetCaptureEndpoints',
    'DeviceDiscovery.Endpoint','DeviceDisconnected','DeviceReconnected','DeviceDiscovery.Selection',
    'DeviceDiscovery.Verification','Detach.Request','Detach.Refusal','DeviceSelection.AutoDeselect',
    'DeviceSelection.Change','EndpointVerification.Timeout','DeviceVerification.Result',
    'DeviceVerification.Request','ApplyButton.State','Apply.Preflight',
    'Apply.Preflight.Refresh','Apply.Preflight.EndpointResolution','Apply.Preflight.EndpointState',
    'Apply.Preflight.VerificationBinding','Apply.UserConsent','Apply.Exception',
    'DeviceWatch.Baseline','DeviceWatch.InventoryChanged','DeviceWatch.Enumeration'
)
foreach ($event in $requiredLegacyOperationalEvents) {
    if ($event -notin $legacyEvents) { throw "Legacy reference does not contain expected event: $event" }
    if ($event -notin $cleanEvents) { throw "Operational UI diagnostic event was lost: $event" }
}
$expectedOperationStage = '$operationStage = if ($operation -eq ''detach'') { ''Detach.Operation'' } else { ''Apply.Operation'' }'
$expectedOperationStart = 'Write-UiLog -Stage $operationStage -Outcome ''START'''
if (-not $cleanUi.Contains($expectedOperationStage) -or
    -not $cleanUi.Contains($expectedOperationStart)) {
    throw 'Apply.Operation / Detach.Operation lifecycle event mapping is missing.'
}
foreach ($retired in @('Apply.LaunchInstaller','Apply.Installer','Apply.PublisherConsent','Status.Bootstrap')) {
    if ($retired -in $cleanEvents) { throw "Retired installer/security/bootstrap event was unexpectedly restored: $retired" }
}
foreach ($replacement in @('Apply.CleanBackend','Apply.PostAttachVerification','Detach.CleanBackend','Detach.PostVerification')) {
    if (-not $cleanUi.Contains($replacement)) { throw "New backend lifecycle diagnostic event is missing: $replacement" }
}
if ($cleanUi -notmatch '\$script:uiLogPrimaryPath\s*=\s*Join-Path.*''Logs''\)\s+''MicBridge-UI[.]log''') {
    throw 'UI log path is not preserved under ProgramData\MicBridgeAPO\Logs.'
}

$requiredInstallLogMarkers = @(
    "Join-Path (Join-Path (Join-Path `$env:ProgramData 'MicBridgeAPO') 'Logs') 'Install.log'",
    'function Write-MBInstallLog',
    'ATTACH.VERIFIED',
    'DETACH.VERIFIED',
    'BACKEND_FAILED',
    '.START operationId='
)
foreach ($marker in $requiredInstallLogMarkers) {
    if (-not $cleanUi.Contains($marker)) { throw "Legacy Install.log operational event/path is missing: $marker" }
}
foreach ($forbidden in @('ApplicationReceipts','InstallTransactionId','PublisherSignatureVerified','CreateReceipt','Provenance')) {
    if ($cleanUi.Contains($forbidden)) { throw "Excluded receipt/security installer mechanism entered clean UI: $forbidden" }
}

$legacyApo = Read-RepoText 'MicBridgeAPO\MicBridgeAPO\src\MicBridgeAPO.cpp'
$cleanApo = Read-RepoText 'clean\src\apo\micbridge_apo.cpp'
# Compare the ordered legacy APO diagnostic messages, not physical source-line positions.
# Endpoint-control helpers and the redesigned per-endpoint status publisher legitimately
# add/reorder source lines, so full-file line comparison is not a valid parity measure.
$legacyApo = Read-RepoText 'MicBridgeAPO\MicBridgeAPO\src\MicBridgeAPO.cpp'
$cleanApo = Read-RepoText 'clean\src\apo\micbridge_apo.cpp'
if ($cleanApo.Contains('DisableProtectedAudioDG')) {
    throw 'Excluded DisableProtectedAudioDG registry diagnostic remains in the clean APO.'
}
function Get-ApoLogFormats([string]$source) {
    return @([regex]::Matches($source, '(?s)\bLog\s*\(\s*"((?:\\.|[^"\\])*)"') |
        ForEach-Object { $_.Groups[1].Value })
}
$legacyApoLogFormats = @(Get-ApoLogFormats $legacyApo | Where-Object {
    $_ -ne 'DisableProtectedAudioDG: present=%d value=%lu' -and
    $_ -ne 'UI control changed: Enabled=%d'
})
$cleanApoLogFormats = @(Get-ApoLogFormats $cleanApo | Where-Object {
    # These two messages are new, intentional diagnostics for the per-endpoint
    # status publisher. Validate them separately below; do not count them as
    # migrated legacy lifecycle messages.
    $_ -ne 'UI processing control changed: globalEnabled=%d endpointEnabled=%d' -and
    $_ -ne 'WriteStatus failed: %s | win32=%lu hr=0x%08lX' -and
    $_ -ne 'WriteStatus published endpoint status path=%ls'
})
if ($legacyApoLogFormats.Count -ne $cleanApoLogFormats.Count) {
    throw ("APO diagnostic parity count mismatch. LEGACY={0} CLEAN={1}" -f
        $legacyApoLogFormats.Count, $cleanApoLogFormats.Count)
}
for ($logIndex = 0; $logIndex -lt $legacyApoLogFormats.Count; $logIndex++) {
    if (-not [string]::Equals($legacyApoLogFormats[$logIndex],
        $cleanApoLogFormats[$logIndex], [StringComparison]::Ordinal)) {
        throw ("APO diagnostic parity mismatch at message {0}. LEGACY: [{1}] CLEAN: [{2}]" -f
            ($logIndex + 1), $legacyApoLogFormats[$logIndex], $cleanApoLogFormats[$logIndex])
    }
}
if (-not $cleanApo.Contains('Log("UI processing control changed: globalEnabled=%d endpointEnabled=%d"')) {
    throw 'New global/per-endpoint processing-control diagnostic is missing.'
}
if (-not $cleanApo.Contains('Log("WriteStatus failed: %s | win32=%lu hr=0x%08lX"') -or
    -not $cleanApo.Contains('Log("WriteStatus published endpoint status path=%ls"')) {
    throw 'New per-endpoint status failure/success diagnostics are missing.'
}
if (-not $cleanApo.Contains('DataPath(path, MAX_PATH, L"Logs\\MicBridge.log");') -or
    -not $cleanApo.Contains('DataPath(oldPath, MAX_PATH, L"Logs\\MicBridge.log.1");')) {
    throw 'APO engine log and rolling backup are not located under ProgramData\\MicBridgeAPO\\Logs.'
}
$apoEvents = @('MicBridge.log','APO object CONSTRUCT','APO object DESTRUCT','Initialize ENTER',
    'IsInputFormatSupported','IsOutputFormatSupported','GetEffectsList','LockForProcess ENTER',
    'UnlockForProcess ENTER','APOProcess summary','Started:','Stopped:','send:','recv:',
    'DllGetClassObject','DLL_CAN_UNLOAD_NOW','WriteStatus')
foreach ($event in $apoEvents) {
    if (-not $cleanApo.Contains($event)) { throw "Legacy APO diagnostic event is missing: $event" }
}

# APO diagnostics must be mirrored to the independent backend log, including
# primary MicBridge.log failures and the exact Win32 failure reason.
foreach ($marker in @(
    'static bool AppendBackendDiagnostic(const char* message)',
    'Logs\\MicBridge-Backend.log',
    'CreateFileW(MicBridge-Backend.log) failed',
    'Backend diagnostic append failed',
    'AppendBackendDiagnostic(line)',
    'AppendBackendDiagnostic(utf8)',
    'LogDebugFailure',
    'CreateFileW(MicBridge.log)',
    'WriteFile(MicBridge.log)',
    'FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE'
)) {
    if (-not $cleanApo.Contains($marker)) {
        throw "APO-to-backend diagnostic forwarding contract is missing: $marker"
    }
}
# The forwarding classifier must recognize warning/error/failure variants
# without depending on a leading space, and runtime smoke coverage must prove
# that a real StartBridge rejection reaches the independent backend log.
foreach ($marker in @(
    'static bool IsBackendDiagnosticMessage(const char* message)',
    '"WARNING", "Warning", "warning"',
    '"ERROR", "Error", "error"',
    '"FAILED", "Failed", "failed"',
    '"REJECT", "Reject", "reject", "rejected"',
    '"INVALID", "Invalid", "invalid"',
    '"DEGRADED", "Degraded", "degraded"',
    '"REFUSED", "Refused", "refused"',
    '"TIMEOUT", "Timeout", "timeout"',
    '"bad ", "Bad "',
    'if (!IsBackendDiagnosticMessage(message)) return true;'
)) {
    if (-not $cleanApo.Contains($marker)) {
        throw "APO warning/error forwarding classifier is incomplete: $marker"
    }
}
if ($cleanApo.Contains('" failed", " FAIL", " REJECT", " WARNING:"')) {
    throw 'Legacy whitespace-sensitive APO diagnostic filter is still present.'
}

$apoSmoke = Read-RepoText 'clean\\tests\\windows_apo_com_smoke.cpp'
foreach ($marker in @(
    'Force StartBridge through its invalid-configuration branch',
    'Port=0',
    '"Invalid bridge configuration:"',
    'CHECK_TRUE(std::strstr(backendDiagnosticText,'
)) {
    if (-not $apoSmoke.Contains($marker)) {
        throw "Runtime backend forwarding regression assertion is missing: $marker"
    }
}

$apoDllMain = [regex]::Match($cleanApo,'(?s)BOOL APIENTRY DllMain\(.*?\n\}')
if (-not $apoDllMain.Success -or
    $apoDllMain.Value -match '\bLog\s*\(|CreateFile|WriteFile|AppendBackendDiagnostic') {
    throw 'DllMain must remain free of file I/O under the Windows loader lock.'
}

$logger = Read-RepoText 'clean\src\diagnostics\diagnostic_log.cpp'
$header = Read-RepoText 'clean\src\diagnostics\diagnostic_log.h'
foreach ($marker in @('MicBridge-Backend.log','GetEnvironmentVariableW','ProgramData',
    'const std::wstring root = std::wstring(program_data, length)',
    'const std::wstring logs = root +','L"\\Logs"',
    'FILE_APPEND_DATA','FlushFileBuffers','GetLocalTime','GetCurrentProcessId','GetCurrentThreadId',
    'g_log_mutex','g_sequence','MOVEFILE_REPLACE_EXISTING','WideCharToMultiByte(CP_UTF8,',
    'GetFileAttributesW(logs.c_str())','FILE_ATTRIBUTE_REPARSE_POINT')) {
    if (-not $logger.Contains($marker)) { throw "Backend logger capability missing: $marker" }
}
foreach ($api in @('InitializeDiagnosticLog','WriteDiagnosticLog')) {
    if (-not $header.Contains($api) -or -not $logger.Contains($api)) { throw "Backend diagnostic API missing: $api" }
}

$header = Read-RepoText 'clean\src\diagnostics\diagnostic_log.h'
if ($header.Contains('TEMP is used') -or $header.Contains('LocalAppData')) { throw 'Forbidden TEMP/LocalAppData fallback documentation remains.' }
$endpointRegistry = Read-RepoText 'clean\src\platform\windows\windows_endpoint_registry.cpp'
foreach ($marker in @('LogRegistryFailure','ReadValue.QueryData','WriteValue.Set','DeleteValue.Delete','win32=')) {
    if (-not $endpointRegistry.Contains($marker)) { throw "Endpoint Registry native error diagnostics are missing: $marker" }
}
$registration = Read-RepoText 'clean\src\platform\windows\windows_apo_registration.cpp'
foreach ($marker in @('Register.ReadInproc','IsRegisteredFor.ReadInproc','Unregister.ReadInproc','COM.Baseline.Save','rollbackWin32=')) {
    if (-not $registration.Contains($marker)) { throw "COM native error diagnostics are missing: $marker" }
}
$mainEarlyExit = Read-RepoText 'clean\src\app\micbridge_clean_main.cpp'
foreach ($marker in @('Verify.CoInitializeEx','Command.CoInitializeEx','Elevation.OpenProcessToken','win32=','hr=')) {
    if (-not $mainEarlyExit.Contains($marker)) { throw "CLI early-exit native error diagnostic is missing: $marker" }
}
$command = Read-RepoText 'clean\src\app\apo_command_service.cpp'
$verification = Read-RepoText 'clean\src\app\apo_verification_service.cpp'
$registration = Read-RepoText 'clean\src\platform\windows\windows_apo_registration.cpp'
$bindingManager = Read-RepoText 'clean\src\device\endpoint_binding_manager.cpp'
$baselineRestorer = Read-RepoText 'clean\src\device\endpoint_baseline_restorer.cpp'
# Detach lifecycle diagnostics now belong to EndpointBaselineRestorer; combine
# the implementation texts so parity checks cover both sides of the boundary.
$binding = $bindingManager + "`n" + $baselineRestorer
$main = Read-RepoText 'clean\src\app\micbridge_clean_main.cpp'
foreach ($pair in @(
    @{ Text=$command; Markers=@('Attach.Start','Attach.RegistrationQuery','Attach.Register','Attach.Binding','Attach.RollbackRegistration','Detach.Start','Detach.Binding','Detach.Complete') },
    @{ Text=$verification; Markers=@('Verify','CompositeFX.Read','COM.Metadata','Complete') },
    @{ Text=$registration; Markers=@('Register.Start','COM.Baseline.Save','COM.Value.Write','COM.Register.Rollback','Unregister.Start','COM.Baseline.Restore','COM.Baseline.RestoreTree') },
    @{ Text=$binding; Markers=@('Attach.Start','Attach.Capture','Attach.Save','Attach.Association.Write','Attach.CompositeFX.Write','Attach.Association.Rollback','Detach.Start','Detach.Load','Detach.CompositeFX.Restore','Detach.Association.Restore','Detach.CompositeFX.Rollback','Detach.RegistryRestore') },
    @{ Text=$main; Markers=@('InitializeDiagnosticLog','Command.Start','Verify.Complete','Command.Complete') }
)) {
    foreach ($marker in $pair.Markers) {
        if (-not ($pair.Text.Contains($marker))) { throw "Backend lifecycle diagnostic stage missing: $marker" }
    }
}
foreach ($runtimeText in @($cleanUi,(Read-RepoText 'clean\installer\Install-MicBridge.ps1'),(Read-RepoText 'clean\installer\Update-MicBridge.ps1'),(Read-RepoText 'clean\installer\Uninstall-MicBridge.ps1'),$logger)) {
    if ($runtimeText.Contains('$env:TEMP') -or $runtimeText.Contains('GetTempPathW')) { throw 'A clean runtime logging path still falls back to TEMP/LocalAppData.' }
}
$uninstallerText = Read-RepoText 'clean\installer\Uninstall-MicBridge.ps1'
if ($uninstallerText.Contains('[void](Ensure-MBLogsDirectory)')) { throw 'Uninstaller must not let log-directory initialization block detach/restore/cleanup.' }
$installerText = Read-RepoText 'clean\installer\Install-MicBridge.ps1'
foreach ($marker in @('S-1-5-32-545','FileSystemRights]::Modify','ContainerInherit','ObjectInherit')) {
    if (-not $installerText.Contains($marker)) { throw ('Logs-only Users ACL contract missing: '+$marker) }
}
Write-Host 'PASS: legacy operational UI event parity, unchanged APO diagnostics, backend lifecycle logging, ProgramData Logs-only ACL, and no TEMP runtime fallback.'


# APO file diagnostics: preserve the per-endpoint status contract and expose
# every previously silent publication failure with a bounded diagnostic.
$apoDiagnosticMarkers = @(
    'LogDebugFailure',
    'CreateDirectoryW(ProgramData product root)',
    'CreateDirectoryW(ProgramData Logs)',
    'GetFileAttributesW(ProgramData Logs)',
    'CreateFileW(MicBridge.log)',
    'WriteFile(MicBridge.log)',
    'LogStatusFailureOnce',
    'endpoint identity unavailable; per-endpoint status was not published',
    'WideCharToMultiByte(endpoint ID)',
    'CryptAcquireContextW(SHA-256)',
    'CryptCreateHash(SHA-256)',
    'CryptHashData(endpoint ID)',
    'CryptGetHashParam(SHA-256)',
    'SHA-256 digest length validation',
    'CreateDirectoryW(status)',
    'status path exists but is not a directory',
    'status path formatting',
    'temporary status path formatting',
    'status body formatting',
    'CreateFileW(status temp)',
    'WriteFile(status temp)',
    'FlushFileBuffers(status temp)',
    'MoveFileExW(status temp)',
    'WriteStatus published endpoint status path=%ls',
    'm_statusFailureMask',
    'm_statusPublishedLogged'
)
foreach ($marker in $apoDiagnosticMarkers) {
    if (-not $cleanApo.Contains($marker)) {
        throw "APO file diagnostic marker is missing: $marker"
    }
}
if ($cleanApo.Contains('status.txt')) {
    throw 'Retired shared status.txt design must not be referenced by the clean APO.'
}
if ($cleanApo -notmatch 'L"%s\\\\%s[.]status"') {
    throw 'Per-endpoint SHA-256 .status filename contract is missing.'
}
if ($cleanApo -notmatch 'std::atomic<uint32_t>\s+m_statusFailureMask') {
    throw 'Status failure diagnostic suppression is not bounded per APO instance.'
}
if ($cleanApo -notmatch 'std::atomic<bool>\s+m_statusPublishedLogged') {
    throw 'Successful status publication diagnostic is not bounded per APO instance.'
}

$apoSmoke = Read-RepoText 'clean\\tests\\windows_apo_com_smoke.cpp'
foreach ($marker in @(
    'WriteStatus failed: endpoint identity unavailable',
    'statusDir',
    'MicBridge.log',
    'status file was published',
    'status.txt'
)) {
    if (-not $apoSmoke.Contains($marker)) {
        throw "Windows APO smoke diagnostic assertion is missing: $marker"
    }
}
