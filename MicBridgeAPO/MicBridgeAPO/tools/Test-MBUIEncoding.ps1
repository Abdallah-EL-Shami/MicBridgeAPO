$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$sourcePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/MicBridgeUI.ps1'
if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw "UI source is missing: $sourcePath" }

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("MicBridgeUI-Encoding-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null
try {
    $tempUi = Join-Path $tempRoot 'MicBridgeUI.ps1'
    $validator = Join-Path $tempRoot 'Validate-Parse.ps1'

    # Match the signed-release staging transformation exactly.
    $sourceBytes = [IO.File]::ReadAllBytes($sourcePath)
    $strictUtf8 = [Text.UTF8Encoding]::new($false,$true)
    $uiScript = $strictUtf8.GetString($sourceBytes)
    if ($uiScript.Length -gt 0 -and $uiScript[0] -eq [char]0xFEFF) { $uiScript = $uiScript.Substring(1) }

    $versionPattern = '(?m)^\$appVersion\s*=\s*''[^'']*''\s*$'
    $versionAssignment = [regex]::Matches($uiScript, $versionPattern)
    if ($versionAssignment.Count -ne 1) { throw 'Expected exactly one UI version assignment.' }
    $uiScript = [regex]::Replace($uiScript, $versionPattern, ('$appVersion = ' + "'" + '0.1.2-encoding-test' + "'"))

    $utf16LeBom = [Text.UnicodeEncoding]::new($false,$true,$true)
    [IO.File]::WriteAllText($tempUi,$uiScript,$utf16LeBom)
    $normalizedBytes = [IO.File]::ReadAllBytes($tempUi)
    if ($normalizedBytes.Length -lt 2 -or $normalizedBytes[0] -ne 0xFF -or $normalizedBytes[1] -ne 0xFE) {
        throw 'UTF-16LE BOM was not written.'
    }
    $normalizedText = [IO.File]::ReadAllText($tempUi,[Text.Encoding]::Unicode)
    if ($normalizedText -cne $uiScript) { throw 'UTF-16LE round-trip changed the UI script text.' }

    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($tempUi,[ref]$tokens,[ref]$parseErrors) | Out-Null
    if ($parseErrors.Count -gt 0) { throw "Current PowerShell parser rejected normalized UI script: $($parseErrors[0].Message)" }

    @'
param([Parameter(Mandatory=$true)][string]$Path)
$ErrorActionPreference = 'Stop'
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$parseErrors) | Out-Null
if ($parseErrors.Count -gt 0) { throw "Windows PowerShell 5.1 parser rejected normalized UI script: $($parseErrors[0].Message)" }
'@ | Set-Content -LiteralPath $validator -Encoding UTF8

    $legacyPowerShell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    if (-not (Test-Path -LiteralPath $legacyPowerShell -PathType Leaf)) { throw 'Windows PowerShell 5.1 executable is unavailable on this runner.' }
    & $legacyPowerShell -NoProfile -ExecutionPolicy Bypass -File $validator -Path $tempUi
    if ($LASTEXITCODE -ne 0) { throw "Windows PowerShell 5.1 parser exited with code $LASTEXITCODE." }

    $managerPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/MicBridgeDeviceManager.ps1'
    if (-not (Test-Path -LiteralPath $managerPath -PathType Leaf)) { throw 'Device manager UI source is missing.' }
    $managerBytes = [IO.File]::ReadAllBytes($managerPath)
    $managerText = $strictUtf8.GetString($managerBytes)
    if ($managerText.Length -gt 0 -and $managerText[0] -eq [char]0xFEFF) { $managerText = $managerText.Substring(1) }
    foreach ($forbiddenMutation in @('Set-ItemProperty','New-ItemProperty','Remove-ItemProperty','reg.exe')) {
        if ($managerText -match [regex]::Escape($forbiddenMutation)) { throw "Read-only device manager contains a registry mutation command: $forbiddenMutation" }
    }
    if ($managerText -notmatch 'EnumAudioEndpoints' -or $managerText -notmatch 'GetCaptureEndpoints') {
        throw 'Device manager does not use the Windows MMDevice capture endpoint enumeration contract.'
    }
    if ($managerText -notmatch 'EnumAudioEndpoints\(1,\s*0xF' -or $managerText -notmatch '\$script:activeIds') {
        throw 'Device manager does not enumerate all capture endpoint states or validate active selection.'
    }
    $sourceMarker = '$source = @' + [char]39
    $sourceStart = $managerText.IndexOf($sourceMarker,[StringComparison]::Ordinal)
    if ($sourceStart -lt 0) { throw 'Embedded MMDevice C# source declaration was not found.' }
    $sourceContentStart = $sourceStart + $sourceMarker.Length
    $sourceEnd = $managerText.IndexOf(([char]39 + '@'),$sourceContentStart,[StringComparison]::Ordinal)
    if ($sourceEnd -lt 0) { throw 'Embedded MMDevice C# here-string terminator was not found.' }
    if ($managerText.IndexOf($sourceMarker,$sourceContentStart,[StringComparison]::Ordinal) -ge 0) {
        throw 'More than one embedded MMDevice C# source declaration was found.'
    }
    $embeddedSource = $managerText.Substring($sourceContentStart,$sourceEnd-$sourceContentStart).Trim()
    if ([string]::IsNullOrWhiteSpace($embeddedSource)) { throw 'Embedded MMDevice C# source is empty.' }
    Add-Type -TypeDefinition $embeddedSource -Language CSharp -ErrorAction Stop
    if ($managerText -notmatch '\$script:selectedIds\.Contains' -or $managerText -notmatch 'CheckBox') {
        throw 'Device manager does not retain explicit per-endpoint checkbox selection.'
    }
    # Dark rounded Windows 10 visual contract: use literal checks so
    # PowerShell does not expand UI variable names while parsing regex strings.
    if ($uiScript -notmatch '\$appVersion\s*=\s*''[^'']+''' -or
        $uiScript -notmatch 'MicBridgeDeviceManager[.]ps1' -or
        $uiScript -notmatch '&\s*\$manager') {
        throw 'Legacy UI entry point must retain one version marker and launch the unified Device Manager.'
    }
    $deviceVisualMarkers = @(
        '$form.FormBorderStyle = ''None''',
        'MicBridgeDeviceWindowDrag',
        '$form.Add_Resize',
        'AddArc(0,0',
        'FromArgb(8,14,27)',
        'FromArgb(235,242,255)',
        '$title.ForeColor = [Drawing.Color]::FromArgb(235,242,255)'
    )
    foreach ($marker in $deviceVisualMarkers) {
        if (-not $managerText.Contains($marker)) {
            throw "Device manager is missing required dark rounded window marker: $marker"
        }
    }
    if ($managerText -notmatch '\$tabs\s*=\s*New-Object Windows[.]Forms[.]TabControl' -or
        $managerText -notmatch '\$statusTab[.]Text\s*=\s*''الحالة''' -or
        $managerText -notmatch '\$deviceTab[.]Text\s*=\s*''اختيار الأجهزة''') {
        throw 'Unified device manager must expose the live status and device selection as two tabs in one form.'
    }
    if ($managerText -notmatch '\$form[.]Add_Shown\(\{ Refresh-Devices \}\)') {
        throw 'Unified UI must preserve the device discovery startup flow.'
    }
    if ($managerText -notmatch 'Show-TransientNotice' -or
        $managerText -notmatch 'تم التحقق بنجاح') {
        throw 'Verification feedback must be transient and non-modal.'
    }
    if ($managerText -notmatch '(?s)\$script:selectedIds\.Count\s*-eq\s*1.*?Start-EndpointVerification') {
        throw 'Selecting exactly one endpoint must automatically start identity/state verification.'
    }
    if ($managerText -notmatch '(?s)\[MicBridge\.DeviceDiscovery\]::GetCaptureEndpoints\(\).*?\$applyMatches\[0\]\.State\s*-ne\s*1') {
        throw 'Apply must freshly enumerate the endpoint and require MMDevice ACTIVE state.'
    }
    if ($managerText -notmatch 'function Update-StatusWindow' -or
        $managerText -notmatch '\$script:lastVerificationResult = \$result' -or
        $managerText -notmatch 'حالة APO: غير مؤكد حالياً؛ لا يوجد تأكيد حديث لهذا الميكروفون' -or
        $managerText -notmatch 'حالة APO: جارٍ إعادة قراءة ربط الجهاز؛ لم يصدر تأكيد جديد بعد' -or
        $managerText -notmatch 'حالة APO: آخر تأكيد كان قبل انقطاع الميكروفون؛ يلزم فحص جديد عند عودته' -or
        $managerText -notmatch 'حالة APO: تم تطبيقه وتأكيد ربطه بالجهاز المحدد' -or
        $managerText -notmatch '\$statusTab[.]Controls[.]Add') {
        throw 'Unified status tab must retain current, verifying, disconnected, and confirmed APO binding states.'
    }
    if ($managerText -notmatch 'Update-StatusWindow' -or
        $managerText -notmatch '\$statusTab[.]Controls[.]Add\(\$p\)') {
        throw 'Unified status tab does not refresh its view or render its dashboard cards.'
    }
    if ($managerText -notmatch '\$script:selectedIds\.Count\s+-eq\s+0' -or $managerText -notmatch 'عدم اختيار أي جهاز') {
        throw 'Device manager does not provide an explicit empty-selection path for detaching all endpoints.'
    }
    $enginePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/src/MicBridgeAPO.cpp'
    $engineText = [IO.File]::ReadAllText($enginePath)
    if ($engineText -notmatch 'endpointId=%s' -or
        $engineText -notmatch 'm_hasEndpointId\s*&&\s*m_endpointId\[0\]' -or
        $engineText -notmatch 'WideCharToMultiByte\(CP_UTF8') {
        throw 'APO runtime status must publish the actual endpoint identity obtained from its system-effects context.'
    }
    if (-not $engineText.Contains('"ts=%llu\nstate=%s\nendpointId=%s') -or
        $engineText.Contains('"ts=%llu\\nstate=%s\\nendpointId=%s') -or
        -not $engineText.Contains("endpointIdUtf8[0] = '\0';")) {
        throw 'APO status serialization must use real C++ newline escapes and a valid NUL terminator; literal backslash sequences corrupt status parsing.'
    }
    if ($managerText -notmatch '\$h\[''endpointId''\]' -or
        $managerText -notmatch 'الجهاز المرتبط فعلياً') {
        throw 'Status UI must display the engine-reported endpoint identity, never infer it from the selected device.'
    }
    $managerTemp = Join-Path $tempRoot 'MicBridgeDeviceManager.ps1'
    [IO.File]::WriteAllText($managerTemp,$managerText,$utf16LeBom)
    $managerNormalized = [IO.File]::ReadAllText($managerTemp,[Text.Encoding]::Unicode)
    if ($managerNormalized -cne $managerText) { throw 'Device manager UTF-16LE round-trip changed its text.' }
    $managerTokens = $null
    $managerErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($managerTemp,[ref]$managerTokens,[ref]$managerErrors)
    if ($null -eq $managerErrors) { throw 'Current PowerShell parser did not return an error collection.' }
    if ($managerErrors.Count -gt 0) { throw "Current PowerShell parser rejected device manager: $($managerErrors[0].Message)" }
    & $legacyPowerShell -NoProfile -ExecutionPolicy Bypass -File $validator -Path $managerTemp
    if ($LASTEXITCODE -ne 0) { throw "Windows PowerShell 5.1 parser rejected device manager; exit code $LASTEXITCODE." }

    Write-Host 'PASS: MicBridgeUI and Device Manager strict UTF-8 decode, UTF-16LE round-trip, PowerShell 5.1 parsing, and read-only discovery checks.'
}
finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}