$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$bridgePath = Join-Path $root 'MicBridgeWebViewBridge.cs'
$appPath = Join-Path $root 'Web/app.js'
$htmlPath = Join-Path $root 'Web/index.html'

$bridge = [IO.File]::ReadAllText($bridgePath)
$app = [IO.File]::ReadAllText($appPath)
$html = [IO.File]::ReadAllText($htmlPath)

function Assert-True([bool]$condition, [string]$message) {
    if (-not $condition) { throw "CONTRACT TEST FAILED: $message" }
}

function Get-InterfaceBody([string]$source, [string]$name) {
    $match = [regex]::Match($source, "(?s)internal interface $name\s*\{(?<body>.*?)\}")
    Assert-True $match.Success "Could not locate COM interface $name."
    return $match.Groups['body'].Value
}

function Assert-MethodOrder([string]$source, [string]$name, [string[]]$expected) {
    $body = Get-InterfaceBody $source $name
    $actual = @([regex]::Matches($body, '\[PreserveSig\]\s*int\s+([A-Za-z0-9_]+)\s*\(') | ForEach-Object { $_.Groups[1].Value })
    $expectedText = $expected -join ','
    $actualText = $actual -join ','
    Assert-True ($actualText -ceq $expectedText) "$name vtable order mismatch. Expected [$expectedText], got [$actualText]."
}

# Match the previously working Core Audio interop declarations.
Assert-True ($bridge.Contains('0BD7A1BE-7A1A-44DB-8397-CC5392387B5E')) 'IMMDeviceCollection IID must be 0BD7A1BE-7A1A-44DB-8397-CC5392387B5E.'
Assert-True (-not $bridge.Contains('0BD7A1BE-7A1A-44DB-8397-C0A7B9A5A3B3')) 'The known invalid IMMDeviceCollection IID must not return.'
Assert-True ($bridge.Contains('A95664D2-9614-4F35-A746-DE8DB63617E6')) 'IMMDeviceEnumerator IID changed.'
Assert-True ($bridge.Contains('D666063F-1587-4E43-81F1-B948E807363F')) 'IMMDevice IID changed.'
Assert-True ($bridge.Contains('886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99')) 'IPropertyStore IID changed.'

Assert-MethodOrder $bridge 'IMMDeviceEnumerator' @('EnumAudioEndpoints','GetDefaultAudioEndpoint','GetDevice','RegisterEndpointNotificationCallback','UnregisterEndpointNotificationCallback')
Assert-MethodOrder $bridge 'IMMDeviceCollection' @('GetCount','Item')
Assert-MethodOrder $bridge 'IMMDevice' @('Activate','OpenPropertyStore','GetId','GetState')
Assert-MethodOrder $bridge 'IPropertyStore' @('GetCount','GetAt','GetValue','SetValue','Commit')
Assert-True ($bridge.Contains('[StructLayout(LayoutKind.Explicit, Size = 24)]') -and $bridge.Contains('[FieldOffset(8)] private IntPtr PointerValue;')) 'x64 PROPVARIANT layout guard changed.'

# Real mode must start with no mock rows and clear the list on enumeration failure.
$realInit = $app.IndexOf('const microphoneSymbolMarkup = deviceList.querySelector')
Assert-True ($realInit -ge 0) 'Could not locate real-mode device initialization.'
$realInitTail = $app.Substring($realInit, [Math]::Min(900, $app.Length - $realInit))
Assert-True ($realInitTail.Contains('deviceList.replaceChildren();') -and $realInitTail.Contains('deviceInputs = [];') -and $realInitTail.Contains('deviceTotal.textContent =')) 'Real mode must clear preview rows before querying Windows.'

$errorStart = $app.IndexOf('function showDeviceReadError(message)')
$errorEnd = $app.IndexOf('function renderCaptureDevices(devices)', $errorStart)
Assert-True ($errorStart -ge 0 -and $errorEnd -gt $errorStart) 'Could not locate device enumeration error handler.'
$errorBlock = $app.Substring($errorStart, $errorEnd - $errorStart)
Assert-True ($errorBlock.Contains('deviceList.replaceChildren();') -and $errorBlock.Contains('deviceInputs = [];') -and $errorBlock.Contains('deviceTotal.textContent =')) 'Enumeration errors must clear stale and mock devices.'

Assert-True ($html.Contains('value="at2040"') -and $html.Contains('AT2040USB')) 'Preview fixture rows were unexpectedly removed.'
Assert-True ($app.Contains("get('preview') === '1'") -and $app.Contains("const detectedDevices = document.querySelectorAll('#device-list .device-row').length;")) 'Preview mode must continue to use the static fixture rows.'


# The title-bar badge must display the exact version stamped into the packaged WebView2 HTML.
$repoRoot = (Resolve-Path (Join-Path $root '..\..')).Path
$workflowPath = Join-Path $repoRoot '.github/workflows/clean-architecture-build.yml'
$workflow = [IO.File]::ReadAllText($workflowPath)
Assert-True ($html.Contains('<meta name="micbridge-version" content="__MICBRIDGE_PACKAGE_VERSION__">')) 'The WebView2 HTML must expose the package-version stamp marker.'
Assert-True ($html.Contains('<span class="version" id="app-version">DEV</span>')) 'The development UI must use a neutral DEV label instead of a fabricated release number.'
Assert-True ($app.Contains('meta[name="micbridge-version"]') -and $app.Contains("versionBadge.textContent = packageVersion;")) 'The title-bar badge must read and display the stamped package version.'
Assert-True ($workflow.Contains("git describe --tags --always")) 'The package version must continue to come from Git tag/commit metadata.'
Assert-True ($workflow.Contains("`$versionMetaMarker = '<meta name=`"micbridge-version`" content=`"__MICBRIDGE_PACKAGE_VERSION__`">'")) 'The package workflow must require the WebView2 version marker before stamping.'
Assert-True ($workflow.Contains('Web/index.html')) 'The package workflow must stamp the packaged WebView2 HTML.'
Assert-True ($workflow.Contains('$htmlPackagePath = Join-Path $package')) 'The package workflow must stamp the WebView2 HTML.'
Assert-True ($workflow.Contains('$versionMetaMarker') -and $workflow.Contains('$htmlText.Replace($versionMetaMarker,$versionMeta)')) 'The package workflow must inject the derived version into the WebView2 HTML.'
Assert-True ($workflow.Contains('$htmlText.Contains(''__MICBRIDGE_PACKAGE_VERSION__'')')) 'The package workflow must reject an unstamped version marker.'
Assert-True ($workflow.Contains('$versionSpanMarker') -and $workflow.Contains('$htmlText.Replace($versionSpanMarker,$versionSpan)')) 'The package workflow must stamp the visible title-bar version text.'
$stylesPath = Join-Path $root 'Web/styles.css'
$styles = [IO.File]::ReadAllText($stylesPath)
Assert-True ($styles.Contains('user-select:none') -and $styles.Contains('-webkit-user-select:none')) 'Title-bar content must not be selectable.'
Assert-True ($styles.Contains('.titlebar .window-control{cursor:pointer;}')) 'Minimize and close controls must remain clickable.'

Write-Host 'PASS: Core Audio COM IID and vtable contracts.'
Write-Host 'PASS: Real-mode device list starts empty and clears on enumeration failure.'

# Compare the live refresh effect with the prototype stored in the repository root.
$repoRoot = (Resolve-Path (Join-Path $root '..\..')).Path
$prototypeApp = [IO.File]::ReadAllText((Join-Path $repoRoot 'design-prototype/app.js'))

$prototypeHtml = [IO.File]::ReadAllText((Join-Path $repoRoot 'design-prototype/index.html'))
foreach ($stateSource in @(@{ Name='WebView2 app.js'; Text=$app }, @{ Name='WebView2 index.html'; Text=$html }, @{ Name='prototype app.js'; Text=$prototypeApp }, @{ Name='prototype index.html'; Text=$prototypeHtml })) {
    Assert-True (-not $stateSource.Text.Contains('WAITING_APO')) "$($stateSource.Name) must not use the legacy WAITING_APO state name."
    Assert-True ($stateSource.Text.Contains('WAITING_FOR_APO')) "$($stateSource.Name) must use the canonical WAITING_FOR_APO state name."
}
Write-Host 'PASS: WAITING_FOR_APO is the only waiting-state name across runtime and prototype UI.'

$prototypeRefreshStart = $prototypeApp.IndexOf("const refresh = document.getElementById('refresh-button');")
$prototypeRefreshEnd = $prototypeApp.IndexOf('applyButton.addEventListener', $prototypeRefreshStart)
Assert-True ($prototypeRefreshStart -ge 0 -and $prototypeRefreshEnd -gt $prototypeRefreshStart) 'The reference refresh effect must exist in design-prototype/app.js.'
$prototypeRefreshBlock = $prototypeApp.Substring($prototypeRefreshStart, $prototypeRefreshEnd - $prototypeRefreshStart)
Assert-True ($prototypeRefreshBlock.Contains("classList.remove('is-refreshing')") -and $prototypeRefreshBlock.Contains('offsetWidth') -and $prototypeRefreshBlock.Contains("classList.add('is-refreshing')")) 'The prototype refresh animation sequence must remain intact.'
$successLabel = -join ([char[]](0x062A,0x0645,0x0020,0x0627,0x0644,0x062A,0x062D,0x062F,0x064A,0x062B))
Assert-True ($prototypeRefreshBlock.Contains("label.textContent = '$successLabel'") -and $prototypeRefreshBlock.Contains('window.setTimeout') -and $prototypeRefreshBlock.Contains('1000')) 'The prototype temporary success label and duration must remain intact.'

$realRefreshStart = $app.IndexOf('function playRefreshFeedback()')
$realClickStart = $app.IndexOf("refreshButton.addEventListener('click', () => {", $realRefreshStart)
Assert-True ($realRefreshStart -ge 0 -and $realClickStart -gt $realRefreshStart) 'Real-mode refresh feedback handler or click listener is missing.'
$realRefreshBlock = $app.Substring($realRefreshStart, $realClickStart - $realRefreshStart)
Assert-True ($realRefreshBlock.Contains("classList.remove('is-refreshing')") -and $realRefreshBlock.Contains('offsetWidth') -and $realRefreshBlock.Contains("classList.add('is-refreshing')")) 'Real-mode refresh must use the prototype animation sequence.'
Assert-True ($realRefreshBlock.Contains("label.textContent = '$successLabel'") -and $realRefreshBlock.Contains('window.setTimeout') -and $realRefreshBlock.Contains('1000')) 'Real-mode refresh must show the prototype temporary success feedback.'
$feedbackCall = $app.IndexOf('playRefreshFeedback();', $realClickStart)
$refreshCall = $app.IndexOf('refreshCaptureDevices();', $feedbackCall)
Assert-True ($feedbackCall -gt $realClickStart -and $refreshCall -gt $feedbackCall) 'Manual refresh must run visual feedback and then invoke the real device refresh.'
$enumerationStart = $app.IndexOf('async function refreshCaptureDevices()')
$enumerationEnd = $app.IndexOf('deviceList.addEventListener', $enumerationStart)
Assert-True ($enumerationStart -ge 0 -and $enumerationEnd -gt $enumerationStart) 'The real Windows refresh function must remain present.'
$enumerationBlock = $app.Substring($enumerationStart, $enumerationEnd - $enumerationStart)
Assert-True ($enumerationBlock.Contains('bridge.GetCaptureDevicesJson()') -and $enumerationBlock.Contains('renderCaptureDevices(response)')) 'Real refresh must continue enumerating Windows devices and rendering the returned list.'
$previewRefreshStart = $app.IndexOf("if (previewMode) {
    const refresh = document.getElementById('refresh-button');")
$previewRefreshEnd = $app.IndexOf('applyButton.addEventListener', $previewRefreshStart)
Assert-True ($previewRefreshStart -ge 0 -and $previewRefreshEnd -gt $previewRefreshStart) 'Preview-only refresh simulation must remain present and separate.'
$previewRefreshBlock = $app.Substring($previewRefreshStart, $previewRefreshEnd - $previewRefreshStart)
Assert-True ($previewRefreshBlock.Contains("refresh.addEventListener('click', () => {") -and $previewRefreshBlock.Contains("classList.add('is-refreshing')") -and $previewRefreshBlock.Contains('window.setTimeout')) 'Preview-only refresh simulation must retain its own click animation and timeout.'

Write-Host 'PASS: Preview fixture rows and preview-mode path remain intact.'


# The UI's device-identity check must be implemented by the Windows Core Audio bridge,
# independently of the APO CLI verification result.
Assert-True ($bridge.Contains('VerifyCaptureEndpointJson(string endpointId)')) 'The bridge must expose a dedicated capture-endpoint identity verification method.'
Assert-True ($bridge.Contains('_devices.VerifyCaptureEndpoint(endpointId)')) 'Capture identity verification must use the Core Audio device service.'
Assert-True ($bridge.Contains('IList<CaptureDeviceDto> devices = GetCaptureDevices();') -and $bridge.Contains('StringComparison.Ordinal')) 'Identity verification must re-enumerate Core Audio devices and compare the exact endpoint ID.'
Assert-True ($bridge.Contains('matchCount == 0') -and $bridge.Contains('matchCount != 1')) 'Capture identity verification must reject missing and duplicate endpoint IDs.'
Assert-True ($bridge.Contains('match.StateCode != 0x00000001')) 'Capture identity verification must require the exact Active state.'
Assert-True ($app.Contains('bridge.VerifyCaptureEndpointJson(selectedEndpointId)')) 'The verification card must use the dedicated Core Audio identity check.'
Assert-True ($app.Contains('lastApoStatus = apoResult.Status ||')) 'APO status must be stored independently from device verification.'
Assert-True ($app.Contains("const operation = lastApoStatus === 'Verified' ? 'detach' : lastApoStatus === 'NotApplied' ? 'attach' : null;")) 'Attach/Detach selection must use the independent APO result, not the verification-card state.'
Assert-True (-not $app.Contains("setVerification('FAILURE', '" + 'APO' + "'")) 'APO status must not be used as the device identity failure label.'

Write-Host 'PASS: Device identity verification is implemented in Core Audio and kept independent from APO state.'

# Non-finite status ages must never escape the bridge as invalid JSON numbers.
$statusReadStart = $bridge.IndexOf('public Dictionary<string, object> ReadEndpointStatus(string endpointId)')
$statusReadEnd = $bridge.IndexOf('public Dictionary<string, object> ReadControlState(string endpointId)', $statusReadStart)
Assert-True ($statusReadStart -ge 0 -and $statusReadEnd -gt $statusReadStart) 'Could not locate endpoint status reader.'
$statusReadBlock = $bridge.Substring($statusReadStart, $statusReadEnd - $statusReadStart)
Assert-True ($statusReadBlock.Contains('double.IsInfinity(ageMs)') -and $statusReadBlock.Contains('double.IsNaN(ageMs)') -and $statusReadBlock.Contains('? null : (object)ageMs')) 'Endpoint AgeMs must serialize as null whenever its computed value is non-finite.'
$emptyStatusStart = $bridge.IndexOf('private static Dictionary<string, object> EmptyStatusData()')
$emptyStatusEnd = $bridge.IndexOf('private static bool ReadIniEnabled', $emptyStatusStart)
Assert-True ($emptyStatusStart -ge 0 -and $emptyStatusEnd -gt $emptyStatusStart) 'Could not locate empty status data factory.'
$emptyStatusBlock = $bridge.Substring($emptyStatusStart, $emptyStatusEnd - $emptyStatusStart)
Assert-True ($emptyStatusBlock.Contains('{ "AgeMs", null }') -and -not $emptyStatusBlock.Contains('PositiveInfinity')) 'Empty status data must not contain a non-JSON Infinity value.'
Write-Host 'PASS: Missing and non-finite APO status ages remain JSON-safe.'

# The real Apply/Remove control must expose the prototype's explicit blocked-uncertain visual state
# only after the selected capture endpoint identity itself has been verified.
$applyStart = $app.IndexOf('function setApplyButton(status, identityVerified = false)')
$applyEnd = $app.IndexOf('async function verifySelectedEndpoint()', $applyStart)
Assert-True ($applyStart -ge 0 -and $applyEnd -gt $applyStart) 'Could not locate the real Apply/Remove state mapper.'
$applyBlock = $app.Substring($applyStart, $applyEnd - $applyStart)
Assert-True ($applyBlock.Contains("status === 'Verified'") -and $applyBlock.Contains("dataset.previewState = 'READY_REMOVE'")) 'Verified APO must map to the prototype READY_REMOVE button state.'
Assert-True ($applyBlock.Contains("status === 'NotApplied'") -and $applyBlock.Contains("dataset.previewState = 'READY_APPLY'")) 'NotApplied APO must map to the prototype READY_APPLY button state.'
Assert-True ($applyBlock.Contains('else if (identityVerified)') -and $applyBlock.Contains("dataset.previewState = 'BLOCKED_UNCERTAIN'") -and $applyBlock.Contains('applyButton.hidden = false') -and $applyBlock.Contains('applyButton.disabled = true')) 'An uncertain APO result after successful device identity verification must show the visible, disabled BLOCKED_UNCERTAIN state.'
Assert-True ($app.Contains('setApplyButton(lastApoStatus, true);')) 'The successful device identity path must mark the subsequent APO result as eligible for BLOCKED_UNCERTAIN display.'
Write-Host 'PASS: Real Apply/Remove control maps uncertain APO verification to visible BLOCKED_UNCERTAIN state.'

# APO attach progress/failure are preview-only verification-card states.
foreach ($stateSource in @(@{ Name='WebView2 app.js'; Text=$app }, @{ Name='prototype app.js'; Text=$prototypeApp })) {
    Assert-True ($stateSource.Text.Contains('APO_ATTACHING: [')) "$($stateSource.Name) must define the APO attaching preview state."
    Assert-True ($stateSource.Text.Contains('APO_ATTACH_FAILED: [')) "$($stateSource.Name) must define the APO attach failure preview state."
    Assert-True ($stateSource.Text.Contains("state === 'APO_ATTACHING' ? 'VERIFYING'")) "$($stateSource.Name) must reuse the existing VERIFYING animation for APO attaching."
    Assert-True ($stateSource.Text.Contains("state === 'APO_ATTACH_FAILED' ? 'FAILURE'")) "$($stateSource.Name) must reuse the existing failure visual for APO attach failure."
}
foreach ($stateHtml in @(@{ Name='WebView2 index.html'; Text=$html }, @{ Name='prototype index.html'; Text=$prototypeHtml })) {
    Assert-True ($stateHtml.Text.Contains('value="APO_ATTACHING"')) "$($stateHtml.Name) must expose the APO attaching state in preview controls."
    Assert-True ($stateHtml.Text.Contains('value="APO_ATTACH_FAILED"')) "$($stateHtml.Name) must expose the APO attach failure state in preview controls."
}
Write-Host 'PASS: APO attach progress and failure are available as prototype verification-card preview states.'

# Real attach flow must display APPLYING and drive the verification card through APO_ATTACHING/APO_ATTACH_FAILED.
$setVerificationStart = $app.IndexOf('function setVerification(state, title, detail)')
$setVerificationEnd = $app.IndexOf('function setApplyButton(', $setVerificationStart)
Assert-True ($setVerificationStart -ge 0 -and $setVerificationEnd -gt $setVerificationStart) 'Could not locate real verification-state mapper.'
$setVerificationBlock = $app.Substring($setVerificationStart, $setVerificationEnd - $setVerificationStart)
Assert-True ($setVerificationBlock.Contains("state === 'APO_ATTACH_FAILED'") -and $setVerificationBlock.Contains("? 'FAILURE'") -and $setVerificationBlock.Contains("state === 'APO_ATTACHING' ? 'VERIFYING'")) 'Real verification mapper must render APO_ATTACHING with VERIFYING visuals and APO_ATTACH_FAILED with FAILURE visuals.'
$attachHandlerStart = $app.IndexOf("applyButton.addEventListener('click', async () => {")
$attachHandlerEnd = $app.IndexOf("document.getElementById('stop-processing-button')", $attachHandlerStart)
Assert-True ($attachHandlerStart -ge 0 -and $attachHandlerEnd -gt $attachHandlerStart) 'Could not locate real Apply/Remove operation handler.'
$attachHandler = $app.Substring($attachHandlerStart, $attachHandlerEnd - $attachHandlerStart)
Assert-True ($attachHandler.Contains("applyButton.dataset.previewState = 'APPLYING'") -and $attachHandler.Contains('applyButton.textContent =') -and $attachHandler.Contains('applyButton.disabled = true')) 'Real attach must display the disabled APPLYING button state.'
Assert-True ($attachHandler.Contains("setVerification('APO_ATTACHING'") -and $attachHandler.Contains("setVerification('APO_ATTACH_FAILED'")) 'Real attach must show APO_ATTACHING while running and APO_ATTACH_FAILED when unsuccessful.'
Assert-True ($attachHandler.Contains("verificationState === 'VERIFIED' || verificationState === 'APO_ATTACH_FAILED'")) 'After attach completion, the Apply button must be restored according to the verified endpoint and actual APO result, including retry after attach failure.'
Write-Host 'PASS: Real APPLYING operation drives APO_ATTACHING and APO_ATTACH_FAILED verification states.'

# The privileged operation must run outside the WebView2 UI call so APPLYING/animation can paint.
Assert-True ($bridge.Contains('public string BeginEndpointOperationJson(string operation, string endpointId)')) 'Bridge must expose asynchronous endpoint-operation start.'
Assert-True ($bridge.Contains('public string GetEndpointOperationJson(string operationId)')) 'Bridge must expose endpoint-operation polling.'
Assert-True ($bridge.Contains('ConcurrentDictionary<string, EndpointOperationProgressDto>')) 'Async operation results must be stored in a thread-safe registry.'
Assert-True ($bridge.Contains('Task.Run(() =>')) 'Elevated attach/detach must execute away from the WebView2 UI thread.'
Assert-True ($bridge.Contains('RunElevated(operation, endpointId)')) 'Async operation must retain the existing validated elevated command path.'
Assert-True ($bridge.Contains('ElevationCancelled') -and $bridge.Contains('EndpointOperationDto Result')) 'Async operation result must preserve elevation cancellation and the original operation result.'
Assert-True (-not $attachHandler.Contains('RunEndpointOperationJson(')) 'WebView2 Apply/Remove handler must not synchronously wait for the elevated operation.'
Assert-True ($attachHandler.Contains('BeginEndpointOperationJson(operation, selectedEndpointId)') -and $attachHandler.Contains('GetEndpointOperationJson(started)') -and $attachHandler.Contains('while (!operationProgress.Completed)')) 'WebView2 must poll the async operation until it completes.'
Assert-True ($attachHandler.Contains('window.setTimeout(resolve, 150)')) 'WebView2 must yield between operation polls so the APPLYING button and verification animation can render.'
Write-Host 'PASS: Elevated APO operation runs asynchronously while APPLYING and APO_ATTACHING remain renderable.'






