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
$legacyApoComparable = [regex]::Replace($legacyApo,
    '(?ms)^[ \t]*DWORD protectedDg = 0;.*?^[ \t]*Log\("DisableProtectedAudioDG: present=%d value=%lu", protectedOk, protectedDg\);\r?\n?',
    '', 1)
function Remove-StatusPublisher([string]$source) {
    $start = $source.IndexOf('    void WriteStatus() {',[StringComparison]::Ordinal)
    if ($start -lt 0) { throw 'APO WriteStatus implementation was not found for parity isolation.' }
    $end = $source.IndexOf('    std::mutex m_statusMutex;',$start,[StringComparison]::Ordinal)
    if ($end -lt 0) { throw 'APO status member boundary was not found for parity isolation.' }
    return $source.Remove($start,$end - $start)
}
$legacyApoComparable = Remove-StatusPublisher $legacyApoComparable
if ($legacyApoComparable -eq $legacyApo) {
    throw 'Legacy comparison fixture did not contain the excluded protected-audio registry diagnostic.'
}
if ($cleanApo.Contains('DisableProtectedAudioDG')) {
    throw 'Excluded DisableProtectedAudioDG registry diagnostic remains in the clean APO.'
}
function Normalize-ApoSource([string]$source) {
    $lines = $source -replace "`r`n?", "`n" -split "`n"
    $normalized = [Collections.Generic.List[string]]::new()
    $previousBlank = $false
    foreach ($line in $lines) {
        $trimmed = $line.TrimEnd()
        $blank = [string]::IsNullOrWhiteSpace($trimmed)
        if ($blank -and $previousBlank) { continue }
        $normalized.Add($trimmed)
        $previousBlank = $blank
    }
    return [string]::Join("`n",$normalized).Trim()
}
# Compare legacy diagnostics/runtime while excluding only the redesigned per-endpoint
# status publisher and the two intentional global-bypass queue guards.
$cleanApoComparable = $cleanApo.Replace("#include <wincrypt.h>", '')
$cleanApoComparable = Remove-StatusPublisher $cleanApoComparable
$bypassGuard1 = @'
                // Bypass drops queued microphone frames before any further network send.
                if (!m_userEnabled.load(std::memory_order_acquire)) {
                    const uint64_t pending = m_sendRing.available();
                    if (pending) m_sendRing.skip(pending);
                    break;
                }
'@
$bypassGuard2 = @'
                // A bypass that races with pop must not send the chunk already removed.
                if (!m_userEnabled.load(std::memory_order_acquire)) continue;
'@
# Normalize only the approved diagnostic-path delta before comparing APO runtime behavior.
$cleanApoComparable = $cleanApoComparable.Replace('DataPath(path, MAX_PATH, L"Logs\\MicBridge.log");','DataPath(path, MAX_PATH, L"MicBridge.log");')
$cleanApoComparable = $cleanApoComparable.Replace('DataPath(oldPath, MAX_PATH, L"Logs\\MicBridge.log.1");','DataPath(oldPath, MAX_PATH, L"MicBridge.log.1");')
$cleanApoComparable = $cleanApoComparable.Replace('wchar_t dir[MAX_PATH], logDir[MAX_PATH], path[MAX_PATH], oldPath[MAX_PATH];','wchar_t dir[MAX_PATH], path[MAX_PATH], oldPath[MAX_PATH];')
$logDirectoryBlock = @'
    DataPath(logDir, MAX_PATH, L"Logs");
    if (!CreateDirectoryW(logDir, nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
        OutputDebugStringW(L"[MicBridge] unable to create ProgramData\\MicBridgeAPO\\Logs directory\n");
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }
    const DWORD logDirAttributes = GetFileAttributesW(logDir);
    if (logDirAttributes == INVALID_FILE_ATTRIBUTES ||
        (logDirAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
        OutputDebugStringW(L"[MicBridge] ProgramData\\MicBridgeAPO\\Logs is not a directory\n");
        ReleaseSRWLockExclusive(&g_logLock);
        return false;
    }
'@
$cleanApoComparable = [regex]::Replace($cleanApoComparable, "\r\n?", "\`n")
$logDirectoryBlock = [regex]::Replace($logDirectoryBlock, "\r\n?", "\`n")
if (-not $cleanApoComparable.Contains($logDirectoryBlock)) { throw 'APO Logs path delta missing for parity normalization.' }
$cleanApoComparable = $cleanApoComparable.Replace($logDirectoryBlock, '')
# Normalize line endings before removing the two explicitly excluded bypass blocks.
$cleanApoComparable = [regex]::Replace($cleanApoComparable, "\r\n?", "`n")
foreach ($guard in @($bypassGuard1, $bypassGuard2)) {
    $normalizedGuard = [regex]::Replace($guard, "\r\n?", "`n").TrimEnd("`n") + "`n"
    if (-not $cleanApoComparable.Contains($normalizedGuard)) { throw 'Expected exact global-bypass block was not found in clean APO source.' }
    $cleanApoComparable = $cleanApoComparable.Replace($normalizedGuard, '')
}
if ($cleanApoComparable -eq $cleanApo) {
    throw 'Global-bypass comparison exclusions did not match the clean APO source.'
}
 $legacyNormalized = Normalize-ApoSource $legacyApoComparable
$cleanNormalized = Normalize-ApoSource $cleanApoComparable
if (-not [string]::Equals(
    $legacyNormalized,
    $cleanNormalized,
    [StringComparison]::Ordinal)) {
    $legacyLines = $legacyNormalized -split "`n"
    $cleanLines = $cleanNormalized -split "`n"
    $lineLimit = [Math]::Max($legacyLines.Count, $cleanLines.Count)
    for ($lineIndex = 0; $lineIndex -lt $lineLimit; $lineIndex++) {
        $legacyLine = if ($lineIndex -lt $legacyLines.Count) { $legacyLines[$lineIndex] } else { '<EOF>' }
        $cleanLine = if ($lineIndex -lt $cleanLines.Count) { $cleanLines[$lineIndex] } else { '<EOF>' }
        if (-not [string]::Equals($legacyLine, $cleanLine, [StringComparison]::Ordinal)) {
            throw ("Clean APO parity mismatch at normalized line {0}. LEGACY: [{1}] CLEAN: [{2}]" -f ($lineIndex + 1), $legacyLine, $cleanLine)
        }
    }
    throw 'Clean APO normalized strings differ although no differing line was found.'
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
$binding = Read-RepoText 'clean\src\device\endpoint_binding_manager.cpp'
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
