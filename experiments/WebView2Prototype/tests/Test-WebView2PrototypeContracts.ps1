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

Write-Host 'PASS: Core Audio COM IID and vtable contracts.'
Write-Host 'PASS: Real-mode device list starts empty and clears on enumeration failure.'

# The real refresh button must keep its Windows enumeration path and receive
# only the prototype's visual feedback; preview simulation remains separate.
$realRefreshStart = $app.IndexOf('function playRefreshFeedback()')
$realRefreshEnd = $app.IndexOf('refreshCaptureDevices();', $realRefreshStart)
Assert-True ($realRefreshStart -ge 0 -and $realRefreshEnd -gt $realRefreshStart) 'Real-mode refresh feedback handler is missing.'
$realRefreshBlock = $app.Substring($realRefreshStart, $realRefreshEnd - $realRefreshStart)
Assert-True ($realRefreshBlock.Contains("classList.remove('is-refreshing')") -and $realRefreshBlock.Contains("classList.add('is-refreshing')")) 'Real-mode refresh must use the prototype rotation class.'
$successLabel = -join ([char[]](0x062A,0x0645,0x0020,0x0627,0x0644,0x062A,0x062D,0x062F,0x064A,0x062B))
$originalLabel = -join ([char[]](0x062A,0x062D,0x062F,0x064A,0x062B,0x0020,0x0627,0x0644,0x0642,0x0627,0x0626,0x0645,0x0629))
Assert-True ($realRefreshBlock.Contains("label.textContent = '$successLabel'") -and $realRefreshBlock.Contains("label.textContent = '$originalLabel'")) 'Real-mode refresh label must show temporary feedback and restore its exact original text.'
Assert-True ($realRefreshBlock.Contains('window.setTimeout') -and $realRefreshBlock.Contains('1000')) 'Real-mode refresh feedback must clear after the prototype interval.'
$realClickStart = $app.IndexOf("refreshButton.addEventListener('click', () =>", $realRefreshEnd)
$realClickEnd = $app.IndexOf('});', $realClickStart)
Assert-True ($realClickStart -ge 0 -and $realClickEnd -gt $realClickStart) 'Real-mode refresh click handler is missing.'
$realClickBlock = $app.Substring($realClickStart, $realClickEnd - $realClickStart)
Assert-True ($realClickBlock.Contains('playRefreshFeedback();') -and $realClickBlock.Contains('refreshCaptureDevices();')) 'Manual refresh must run visual feedback and the real Windows refresh.'
$enumerationStart = $app.IndexOf('async function refreshCaptureDevices()')
$enumerationEnd = $app.IndexOf('deviceList.addEventListener', $enumerationStart)
$enumerationBlock = $app.Substring($enumerationStart, $enumerationEnd - $enumerationStart)
Assert-True ($enumerationBlock.Contains('bridge.GetCaptureDevicesJson()') -and $enumerationBlock.Contains('renderCaptureDevices(response)')) 'Real refresh must continue enumerating Windows devices and rendering the returned list.'
Assert-True ($app.Contains("refresh.addEventListener('click', () => {") -and $app.Contains("label.textContent = 'تحديث';")) 'Preview-only refresh simulation must remain unchanged and separate.'

Write-Host 'PASS: Preview fixture rows and preview-mode path remain intact.'
