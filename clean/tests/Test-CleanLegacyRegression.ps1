$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$uiPath = Join-Path $PSScriptRoot '..\ui\MicBridgeDeviceManager.ps1'
$uiPath = (Resolve-Path -LiteralPath $uiPath).Path
$strictUtf8 = New-Object System.Text.UTF8Encoding($false,$true)
$bytes = [IO.File]::ReadAllBytes($uiPath)
$uiText = $strictUtf8.GetString($bytes)
if ($uiText.Length -gt 0 -and $uiText[0] -eq [char]0xFEFF) { $uiText = $uiText.Substring(1) }
if ($uiText -notmatch '[\u0600-\u06FF]') { throw 'Legacy UI Arabic text was not preserved.' }

# Compile the UI's embedded C# interop source without launching the form or
# touching any device/Registry state. This ports the meaningful Add-Type check
# from the legacy UI encoding test into the clean UI source.
$sourceMarker = '$source = @' + [char]39
$sourceStart = $uiText.IndexOf($sourceMarker,[StringComparison]::Ordinal)
if ($sourceStart -lt 0) { throw 'Embedded Core Audio/verification C# source declaration is missing.' }
$sourceContentStart = $sourceStart + $sourceMarker.Length
$sourceEnd = $uiText.IndexOf(([char]39 + '@'),$sourceContentStart,[StringComparison]::Ordinal)
if ($sourceEnd -lt 0) { throw 'Embedded C# source here-string is not terminated.' }
if ($uiText.IndexOf($sourceMarker,$sourceContentStart,[StringComparison]::Ordinal) -ge 0) {
    throw 'Unexpected duplicate embedded C# source declaration.'
}
$embeddedCSharp = $uiText.Substring($sourceContentStart,$sourceEnd-$sourceContentStart).Trim()
if ([string]::IsNullOrWhiteSpace($embeddedCSharp)) { throw 'Embedded C# source is empty.' }
Add-Type -TypeDefinition $embeddedCSharp -Language CSharp -ErrorAction Stop

# Port of the legacy endpoint-ID regression test. Only the pure resolver is
# extracted; no installer, registry mutation, receipt, or security code runs.
$functionMatch = [regex]::Match($uiText,'(?ms)^function ConvertTo-MBMMDeviceCaptureRegistryId \{.*?^\}')
if (-not $functionMatch.Success) { throw 'Clean UI is missing the legacy capture EndpointId resolver.' }
. ([scriptblock]::Create($functionMatch.Value))

$valid = '{0.0.1.00000000}.{11111111-2222-4333-8444-555555555555}'
$expected = '{11111111-2222-4333-8444-555555555555}'
$actual = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $valid
if ($actual -ne $expected) { throw "Valid capture EndpointId resolved incorrectly: $actual" }
foreach ($invalid in @(
    '',
    'not-an-endpoint',
    '{0.0.0.00000000}.{11111111-2222-4333-8444-555555555555}',
    '{0.0.1.00000000}.11111111-2222-4333-8444-555555555555',
    '{0.0.1.00000000}.{not-a-guid}',
    '{0.0.1.00000000}.{11111111-2222-4333-8444-555555555555}#extra'
)) {
    $rejected = $false
    try { ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $invalid | Out-Null } catch { $rejected = $true }
    if (-not $rejected) { throw "Malformed or non-capture EndpointId was accepted: '$invalid'" }
}

# Ported regression coverage for the old WinForms manager's user-visible
# behaviors: manual refresh, single selection, verification, hot-plug polling,
# status refresh/control, and a selected-device-only Apply action.
$required = @(
    '$refresh.Add_Click({ Refresh-Devices })',
    'function Refresh-Devices',
    'function Start-EndpointVerification',
    '[MicBridge.EndpointVerification]::Begin',
    '[MicBridge.EndpointVerification]::TryTakeResult',
    'function Get-MBDeviceSnapshotSignature',
    '$deviceWatchTimer.Interval = 2500',
    '$timer.Interval = 1000',
    'function Refresh-Ui',
    '$globalBypassButton.Add_Click({',
    'function Get-Enabled',
    'function Set-Enabled',
    'function Update-ApplyButtonState',
    '$apply.Visible = $false',
    'DeviceSelection.AutoDeselect',
    'SELECTION_ONLY',
    'function Test-AppliedEndpointBinding',
    'function Get-MBEndpointMicBridgePresence',
    'function Read-Status'
)
foreach ($marker in $required) {
    if (-not $uiText.Contains($marker)) { throw "Legacy UI behavior was lost during port: $marker" }
}

# The shared global BYPASS owns control.ini; the in-card button is reserved
# for future per-endpoint control and must not change the global setting.
$cardButtonStart = $uiText.IndexOf('$btn = New-Object Windows.Forms.Button',[StringComparison]::Ordinal)
$globalButtonStart = $uiText.IndexOf('$globalBypassButton = New-Object Windows.Forms.Button',[StringComparison]::Ordinal)
$globalHandlerStart = $uiText.IndexOf('$globalBypassButton.Add_Click({',[StringComparison]::Ordinal)
$globalHandlerEnd = $uiText.IndexOf('$script:layoutGlobalBypassButton = {',$globalHandlerStart,[StringComparison]::Ordinal)
if ($cardButtonStart -lt 0 -or $globalButtonStart -le $cardButtonStart -or
    $globalHandlerStart -le $globalButtonStart -or $globalHandlerEnd -le $globalHandlerStart) {
    throw 'Could not isolate the card button and shared global BYPASS handler.'
}
$cardButtonBlock = $uiText.Substring($cardButtonStart,$globalButtonStart - $cardButtonStart)
$globalHandlerBlock = $uiText.Substring($globalHandlerStart,$globalHandlerEnd - $globalHandlerStart)
if (-not $cardButtonBlock.Contains('$btn.Add_Click({') -or
    -not $cardButtonBlock.Contains('Set-EndpointProcessingEnabled') -or
    $cardButtonBlock.Contains('Get-Enabled') -or
    $cardButtonBlock.Contains('Set-Enabled')) {
    throw 'The in-card processing button must write only the selected endpoint preference and must not read or change global control.ini state.'
}
if (-not $uiText.Contains('$form.Controls.Add($globalBypassButton)') -or
    -not $globalHandlerBlock.Contains('if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }') -or
    -not $globalHandlerBlock.Contains("GlobalBypass.Toggle")) {
    throw 'Only the shared form-level BYPASS button may toggle global control.ini [Control] Enabled.'
}

# Verify the legacy Apply-button decision tree was retained while the
# execution backend remains the temporarily approved MicBridgeClean.exe attach path.
foreach ($marker in @(
    'function Test-AppliedEndpointBinding',
    'if ($binding.Success)',
    "Status='Applied'",
    'if ($binding.Success)',
    'if ($binding.Status -eq ''NotApplied'')',
    'startInfo.Arguments = ''verify --endpoint-id "'' + $EndpointId + ''"''',
    '$process.ExitCode -eq 0 -and $status -eq ''Verified''',
    'READY_TO_DETACH',
    'READY_TO_APPLY',
    'BLOCKED_UNCERTAIN',
    'ApplyButton.State'
)) {
    if (-not $uiText.Contains($marker)) { throw "Legacy Apply-button state behavior was lost: $marker" }
}
if (-not $uiText.Contains('MicBridgeClean.exe')) { throw 'The temporarily retained clean Apply backend is missing.' }
$applyStart = $uiText.IndexOf('$apply.Add_Click({',[StringComparison]::Ordinal)
$applyEnd = $uiText.IndexOf('$form.Add_Shown',$applyStart,[StringComparison]::Ordinal)
if ($applyStart -lt 0 -or $applyEnd -le $applyStart) { throw 'Could not isolate the Apply action handler.' }
$applyBody = $uiText.Substring($applyStart,$applyEnd-$applyStart)
foreach ($marker in @(
    '$cleanBackend = Join-Path $PSScriptRoot ''MicBridgeClean.exe''',
    '$argumentList = ''{0} --endpoint-id "{1}"'' -f $operation,$requestedId',
    'Start-Process -FilePath $cleanBackend -Verb RunAs -ArgumentList $argumentList',
    'if ($existingBinding.Success)',
    '$operation = ''detach''',
    '$operation = ''attach'''
)) {
    if (-not $applyBody.Contains($marker)) { throw "The Apply handler no longer dispatches the selected attach/detach backend operation: $marker" }
}
if ($uiText.Contains('Get-AuthenticodeSignature') -or $uiText.Contains('expectedThumbprint')) {
    throw 'Legacy publisher/signature ceremony must not be reintroduced into the clean UI.'
}

# Only active capture endpoints receive visible cards. A selected inactive or
# disconnected endpoint remains remembered internally and is not silently cleared.
if ($uiText -notmatch 'foreach\s*\(\$device in @\(\$devices \| Where-Object \{ \[uint32\]\$_.State -eq 1 \}\)\)') {
    throw 'Device list no longer restricts visible cards to active capture endpoints.'
}
foreach ($marker in @('DISCONNECTED_PRESERVED','DeviceDiscovery.EndpointUnavailable')) {
    if (-not $uiText.Contains($marker)) { throw "Refresh no longer preserves inactive selection: $marker" }
}

# Switching the selected microphone must remain a selection-only operation.
$autoStart = $uiText.IndexOf("Write-UiLog -Stage 'DeviceSelection.AutoDeselect'",[StringComparison]::Ordinal)
$autoEnd = $uiText.IndexOf('[void]$script:selectedIds.Add',[Math]::Max(0,$autoStart),[StringComparison]::Ordinal)
if ($autoStart -lt 0 -or $autoEnd -le $autoStart) { throw 'Could not isolate single-selection transition.' }
$autoBody = $uiText.Substring($autoStart,$autoEnd-$autoStart)
if ($autoBody -notmatch "Outcome 'SELECTION_ONLY'" -or
    $autoBody -notmatch '(?s)CheckBox\.Checked\s*=\s*\$false.*?\$script:suppressSelectionEvents\s*=\s*\$false') {
    throw 'Changing microphone selection no longer suppresses the previous checkbox event / detach path.'
}

# Check the actual Apply handler targets only the currently selected endpoint
# and performs a fresh endpoint enumeration immediately before dispatch.
$applyStart = $uiText.IndexOf('$apply.Add_Click({',[StringComparison]::Ordinal)
$applyEnd = $uiText.IndexOf('$form.Add_Shown',$applyStart,[StringComparison]::Ordinal)
if ($applyStart -lt 0 -or $applyEnd -le $applyStart) { throw 'Could not isolate the Apply action handler.' }
$applyBody = $uiText.Substring($applyStart,$applyEnd-$applyStart)
foreach ($marker in @('$script:selectedIds.Count -eq 1','GetCaptureEndpoints(0xF)','$requestedId','Apply.Preflight')) {
    if (-not $applyBody.Contains($marker)) { throw "Apply no longer enforces selected-device preflight: $marker" }
}

# Strict encoding-aware parsing, adapted from the legacy all-PowerShell syntax test.
$sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$extensions = @('.ps1','.psm1','.psd1')
$files = @(Get-ChildItem -LiteralPath $sourceRoot -File -Recurse -Force |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() } |
    Sort-Object FullName)
if ($files.Count -lt 1) { throw 'No clean PowerShell source files were discovered.' }
$utf8 = New-Object System.Text.UTF8Encoding($false,$true)
$utf16le = New-Object System.Text.UnicodeEncoding($false,$true,$true)
$utf16be = New-Object System.Text.UnicodeEncoding($true,$true,$true)
$failures = New-Object 'System.Collections.Generic.List[string]'
foreach ($file in $files) {
    try {
        $fileBytes = [IO.File]::ReadAllBytes($file.FullName)
        if ($fileBytes.Length -ge 2 -and $fileBytes[0] -eq 0xFF -and $fileBytes[1] -eq 0xFE) {
            if ((($fileBytes.Length - 2) % 2) -ne 0) { throw 'Malformed UTF-16LE byte count.' }
            $sourceText = $utf16le.GetString($fileBytes,2,$fileBytes.Length-2)
        } elseif ($fileBytes.Length -ge 2 -and $fileBytes[0] -eq 0xFE -and $fileBytes[1] -eq 0xFF) {
            if ((($fileBytes.Length - 2) % 2) -ne 0) { throw 'Malformed UTF-16BE byte count.' }
            $sourceText = $utf16be.GetString($fileBytes,2,$fileBytes.Length-2)
        } else {
            $offset = 0
            if ($fileBytes.Length -ge 3 -and $fileBytes[0] -eq 0xEF -and $fileBytes[1] -eq 0xBB -and $fileBytes[2] -eq 0xBF) { $offset = 3 }
            $sourceText = $utf8.GetString($fileBytes,$offset,$fileBytes.Length-$offset)
        }
        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($sourceText,$file.FullName,[ref]$tokens,[ref]$parseErrors)
        foreach ($parseError in @($parseErrors)) {
            $failures.Add(('{0}:{1}:{2}: {3}' -f $file.FullName,$parseError.Extent.StartLineNumber,$parseError.Extent.StartColumnNumber,$parseError.Message))
        }
    } catch {
        $failures.Add(('{0}: {1}' -f $file.FullName,$_.Exception.Message))
    }
}
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure -ForegroundColor Red }
    throw ("Clean PowerShell syntax validation failed: {0} error(s) across {1} file(s)." -f $failures.Count,$files.Count)
}

Write-Host 'PASS: ported legacy EndpointId resolver regression cases.'
Write-Host 'PASS: legacy UI refresh, single-selection, verification, hot-plug, status/control, and selected-device Apply contracts.'
Write-Host ("PASS: strict encoding-aware PowerShell syntax validation for all {0} clean script files." -f $files.Count)
