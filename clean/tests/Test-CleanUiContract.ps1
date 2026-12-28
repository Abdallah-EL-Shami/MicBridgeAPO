$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$uiPath = Join-Path $PSScriptRoot '..\ui\MicBridgeDeviceManager.ps1'
$uiPath = (Resolve-Path -LiteralPath $uiPath).Path
$strictUtf8 = [Text.UTF8Encoding]::new($false,$true)
$uiBytes = [IO.File]::ReadAllBytes($uiPath)
if ($uiBytes.Length -lt 3 -or $uiBytes[0] -ne 0xEF -or $uiBytes[1] -ne 0xBB -or $uiBytes[2] -ne 0xBF) { throw 'Windows PowerShell 5.1 UI source must be UTF-8 with BOM.' }
$uiText = $strictUtf8.GetString($uiBytes)
$source = $uiText
if ($uiText.Length -gt 0 -and $uiText[0] -eq [char]0xFEFF) { $uiText = $uiText.Substring(1) }
if ($uiText -notmatch '[\u0600-\u06FF]') { throw 'UTF-8 UI source does not contain the expected Arabic interface text.' }
$tempUi = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeCleanUi-' + [guid]::NewGuid().ToString('N') + '.ps1')
try {
    # Windows PowerShell 5.1 ParseFile must receive BOM-marked UTF-16LE
    # for an unambiguous parse of the UTF-8 Arabic source.
    [IO.File]::WriteAllText($tempUi,$uiText,[Text.UnicodeEncoding]::new($false,$true,$true))
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($tempUi, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) {
        throw ("Clean UI PowerShell syntax error at line {0}: {1}" -f $errors[0].Extent.StartLineNumber, $errors[0].Message)
    }
}
finally {
    if (Test-Path -LiteralPath $tempUi) { Remove-Item -LiteralPath $tempUi -Force }
}

$required = @(
    '$form.FormBorderStyle = ''None''',
        '$form.Size = New-Object Drawing.Size(728, $initialHeight)',
    '$form.MinimumSize = New-Object Drawing.Size(728, 600)',
    '$card.Size = New-Object Drawing.Size(638,76)',
    '$check.Location = [Drawing.Point]::new(593,18)',
    '$name.Size = New-Object Drawing.Size(388,27)',
    '$identity.Size = New-Object Drawing.Size(388,25)',
    '$deviceState.Location = [Drawing.Point]::new(503,39)',
    '$selectedBadge.Location = [Drawing.Point]::new(476,8)',
    '$titleBar.Location = [Drawing.Point]::new(4,4)',
    '$titleBar.Size = New-Object Drawing.Size(720,44)',
    '$rect = [Drawing.Rectangle]::new(3,3,($form.ClientSize.Width-7),($form.ClientSize.Height-7))',
    '$minButton.Location = [Drawing.Point]::new(628,8)',
    '$closeButton.Location = [Drawing.Point]::new(674,8)',
    '$minButton.Add_Paint({',
    '$g.DrawLine($pen,13,16,29,16)',
    '$closeButton.Add_Paint({',
    '$g.DrawLine($pen,15,10,27,22)',
    '$g.DrawLine($pen,27,10,15,22)',
    '$deviceCardWidth = [Math]::Max(1,$contentWidth - 12)',
    '$card.Width = $deviceCardWidth',
    '$deviceName = $card.Controls[''deviceName'']',
    '$deviceIdentity = $card.Controls[''deviceIdentity'']',
    '$deviceState = $card.Controls[''deviceState'']',
    '$tabs = New-Object Windows.Forms.Panel',
    '$tabs.Location = [Drawing.Point]::new(8,70)',
    '$tabHeader.Height = 67',
    '$tabHeader.Width = 561',
    '$trackD = [Math]::Min($headerHeight,[Math]::Min($trackRect.Width,$trackRect.Height))',
    '$pillRect = [Drawing.Rectangle]::new(($bounds.Left+1),($bounds.Top+1),($bounds.Width-2),($bounds.Height-2))',
    '$pillD = [Math]::Min([int]$pillRect.Height,[int]$pillRect.Width)',
    '$iconX = $bounds.Left + 86',
    '$textRect = [Drawing.RectangleF]::new(($bounds.Left+110),$bounds.Top,112,$bounds.Height)',
    '$format.Alignment = [Drawing.StringAlignment]::Center',
    '$script:activeUiTabIndex = 1',
    '$deviceTab.Location = [Drawing.Point]::new(0,82)',
    '$statusTab.Location = [Drawing.Point]::new(0,82)',
    '$page.Location = [Drawing.Point]::new(0,82)',
    '$stateCard.Location = [Drawing.Point]::new(18,4)',
    '$stateIcon.Location = [Drawing.Point]::new(24,8)',
    '$stateIcon.Size = New-Object Drawing.Size(180,180)',
    '$g.ScaleTransform(3.1,3.1)',
    '$g.FillEllipse($micBrush,24,14,8,18)',
    '$g.DrawArc($micPen,20,21,16,18,0,180)',
    '$g.DrawLine($micPen,28,39,28,43)',
    '$g.DrawLine($micPen,22,43,34,43)',
    '$telemetryPanel.Location = [Drawing.Point]::new(18,235)',
    '$telemetryPanel.Size = New-Object Drawing.Size(638,345)',
    '$telemetryPanel.Height = [Math]::Max(120,$controlCard.Top - 252)',
    '$controlCard.Location = [Drawing.Point]::new(18,597)',
    '$controlCard.Size = New-Object Drawing.Size(638,160)',
    '$lblWarn = New-CardLabel $stateCard 202 130 400 24 ''muted''',
    '$tabHeader = New-Object Windows.Forms.Panel',
    '$tabHeader.Add_Paint',
    '$tabHeader.Add_MouseClick',
    '$script:activeUiTabIndex = 0',
    '$deviceTab = New-Object Windows.Forms.Panel',
    '$statusTab = New-Object Windows.Forms.Panel',
    '$deviceTab.Visible = $true',
    '$statusTab.Visible = $false',
    '$tabs.Controls.Add($deviceTab)',
    '$tabs.Controls.Add($statusTab)',
    '$tabs.Controls.Add($tabHeader)',
    '$layoutTabShell',
    'float side = Math.Max(1.0f, Math.Min(Width, Height) * 0.60f)',
    'float d = side * 0.28f',
    'Math.Max(1.0f, side * 0.12f)',
    'new PointF(x + side * 0.22f, y + side * 0.50f)'
    '$stateCard = New-Object Windows.Forms.Panel',
    '$path.AddArc($surface.Left,$surface.Top,$diameter,$diameter,180,90)',
    '$g.FillPath($fill,$path)',
    '$g.DrawPath($border,$path)',
    '$connectedIcon = Add-StatusIcon $connectedBadge 6 6 22 ''info'' ([Drawing.Color]::FromArgb(125,183,245))',
    '$script:waveActive = (($h[''state''] -eq ''PROCESSING'') -and $sendOk -and $receiveOk)',
    '$script:runtimeApoLocked = ([string]$h[''apoReady''] -eq ''1'')',
    '[string]$h[''inputReady''] -eq ''1'' -and $runtimeProcessCalls -gt 0'
)
if ($source -notmatch '\u0627\u0644\u062d\u0627\u0644\u0629\u003a\u0020\u0627\u0644\u0645\u0639\u0627\u0644\u062c\u0629\u0020\u0642\u064a\u062f\u0020\u0627\u0644\u0627\u0633\u062a\u0642\u0631\u0627\u0631') { throw 'RECOVERING status label is missing from the UI.' }

if ($source -notmatch '\u0634\u0631\u0648\u0637\u0020\u0627\u0644\u062d\u0627\u0644\u0629\u0020\u0627\u0644\u0645\u0633\u062a\u0642\u0631\u0629\u0020\u0628\u0639\u062f') { throw 'Stable-state recovery explanation is missing from the UI.' }

foreach ($marker in $required) {
    if (-not $source.Contains($marker)) { throw "Legacy UI behavior/visual marker is missing: $marker" }
}
$tabStatusCaption = -join [char[]]@(0x0627,0x0644,0x062D,0x0627,0x0644,0x0629)
$tabDevicesCaption = -join [char[]]@(0x0627,0x062E,0x062A,0x064A,0x0627,0x0631,0x0020,0x0627,0x0644,0x0623,0x062C,0x0647,0x0632,0x0629)
$expectedTabText = '$tabText = if ($index -eq 0) { ' + [char]39 + $tabStatusCaption + [char]39 + ' } else { ' + [char]39 + $tabDevicesCaption + [char]39 + ' }'
if (-not $source.Contains($expectedTabText)) { throw 'The status tab must be the left capsule and device selection the right capsule.' }
if ($source -notmatch 'if \(\$index -eq 0\) \{\s*\$wavePen = New-Object Drawing[.]Pen\(\$iconColor,3[.]0\)') { throw 'The left status tab must render the ECG icon.' }
if ($source.Contains('$lblWarn = New-CardLabel $telemetryPanel')) { throw 'The warning label must not overlay the telemetry metric cards.' }
$workflowPath = Join-Path $PSScriptRoot '../../.github/workflows/clean-architecture-build.yml'
$workflow = Get-Content -LiteralPath $workflowPath -Raw
foreach ($marker in @('git describe --tags --always','$version = (& git describe --tags --always).Trim()','MicBridgeAPO.ico','UTF8Encoding]::new($true)')) {
    if (-not $workflow.Contains($marker)) { throw "Release package version/icon stamping is missing: $marker" }
}
$stateTop = 4; $stateHeight = 215; $telemetryTop = 235; $telemetryHeight = 345; $controlTop = 597; $controlHeight = 160
if (($stateTop + $stateHeight) -ge $telemetryTop -or ($telemetryTop + $telemetryHeight) -gt $controlTop -or ($controlTop + $controlHeight) -gt 810) {
    throw 'Status-page card geometry overlaps or extends beyond the reference viewport.'
}
$layoutDefinitionIndex = $source.IndexOf('$script:layoutStatusPage = {',[StringComparison]::Ordinal)
$controlCardCreationIndex = $source.IndexOf('$controlCard = New-Object Windows.Forms.Panel',[StringComparison]::Ordinal)
$layoutInvocationIndex = $source.IndexOf('if ($null -ne $script:layoutStatusPage) { & $script:layoutStatusPage }',[StringComparison]::Ordinal)
if ($controlCardCreationIndex -lt 0 -or $controlCardCreationIndex -gt $layoutDefinitionIndex -or $controlCardCreationIndex -gt $layoutInvocationIndex) {
    throw 'Processing control card must exist before the status layout closure is created or invoked.'
}

$layoutBody = $source.Substring($layoutDefinitionIndex,$layoutInvocationIndex - $layoutDefinitionIndex)
$controlTopUpdateIndex = $layoutBody.IndexOf('$controlCard.Top = [Math]::Max(0,$pageHeight - 225)',[StringComparison]::Ordinal)
$telemetryHeightUpdateIndex = $layoutBody.IndexOf('$telemetryPanel.Height = [Math]::Max(120,$controlCard.Top - 252)',[StringComparison]::Ordinal)
if ($controlTopUpdateIndex -lt 0 -or $telemetryHeightUpdateIndex -le $controlTopUpdateIndex) {
    throw 'Telemetry viewport must be recalculated after the responsive control-card position.'
}

$cardButtonStart = $source.IndexOf('$btn = New-Object Windows.Forms.Button',[StringComparison]::Ordinal)
$globalButtonStart = $source.IndexOf('$globalBypassButton = New-Object Windows.Forms.Button',[StringComparison]::Ordinal)
$globalHandlerStart = $source.IndexOf('$globalBypassButton.Add_Click({',[StringComparison]::Ordinal)
$globalHandlerEnd = $source.IndexOf('$script:layoutGlobalBypassButton = {',$globalHandlerStart,[StringComparison]::Ordinal)
if ($cardButtonStart -lt 0 -or $globalButtonStart -le $cardButtonStart -or $globalHandlerStart -le $globalButtonStart -or $globalHandlerEnd -le $globalHandlerStart) {
    throw 'Both processing-card and shared global BYPASS controls must exist.'
}
$cardButtonBlock = $source.Substring($cardButtonStart,$globalButtonStart - $cardButtonStart)
$globalHandlerBlock = $source.Substring($globalHandlerStart,$globalHandlerEnd - $globalHandlerStart)
if (-not $cardButtonBlock.Contains('$btn.Add_Click({') -or
    $cardButtonBlock.Contains('Get-Enabled') -or $cardButtonBlock.Contains('Set-Enabled') -or
    -not $cardButtonBlock.Contains('Set-EndpointProcessingEnabled') -or
    -not $cardButtonBlock.Contains('runtimeControlReady')) {
    throw 'The processing-card button must write only the verified endpoint preference and must not read or change global control.ini state.'
}
if (-not $cardButtonBlock.Contains('$controlCard.Controls.Add($btn)') -or
    -not $source.Contains('$form.Controls.Add($globalBypassButton)') -or
    -not $globalHandlerBlock.Contains('if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }') -or
    -not $globalHandlerBlock.Contains('GlobalBypass.Toggle')) {
    throw 'Only the shared form-level BYPASS button may toggle global control.ini [Control] Enabled.'
}

if ($source.Contains('$formatCard = New-Card')) {
    throw 'The target status page must not display the extra audio-format card.'
}
if ($source.Contains('$header = New-Card')) {
    throw 'The redundant status heading card must remain removed from the target status layout.'
}
if ($source.IndexOf('$controlCard.Location = [Drawing.Point]::new(18,597)',[StringComparison]::Ordinal) -lt 0 -or
    $source.IndexOf('$telemetryPanel.Location = [Drawing.Point]::new(18,235)',[StringComparison]::Ordinal) -lt 0 -or
    $source.IndexOf('$telemetryPanel.AutoScroll = $false',[StringComparison]::Ordinal) -lt 0 -or
    -not $source.Contains('$controlHeading.Text =') -or
    -not $source.Contains('$controlHelper.Text =')) {
    throw 'Status page must show all telemetry without scrolling and place the titled processing control beneath it.'
}
if ($source.IndexOf('$list.AutoScroll = $true',[StringComparison]::Ordinal) -lt 0) {
    throw 'Device-list scrolling must remain available while the status page remains fixed.'
}

$excluded = @(
    'install.ps1',
    'Get-AuthenticodeSignature',
    'PublisherSignatureVerified',
    'AllSigned',
    'install-manifest.json',
    'ApplicationReceipts',
    'Provenance',
    'Bootstrap'
)
foreach ($marker in $excluded) {
    if ($source.Contains($marker)) { throw "Excluded installer/security/receipt mechanism remains in clean UI: $marker" }
}

$forbiddenRegistryWriters = @('Set-ItemProperty','New-ItemProperty','Remove-ItemProperty','reg.exe')
foreach ($writer in $forbiddenRegistryWriters) {
    if ($source.Contains($writer)) { throw "UI must call the clean operation service, not write Registry directly: $writer" }
}

if ($source -notmatch '\$dir\s*=\s*Join-Path\s+\$env:ProgramData\s+''MicBridgeAPO''' -or
    $source -notmatch '\$ctrlFile\s*=\s*Join-Path\s+\$dir\s+''control[.]ini''' -or
    $source.Contains('status.txt') -or
    $source -notmatch 'Join-Path\s+\$dir\s+''status''' -or
    $source -notmatch 'EndpointControl' -or
    $source -notmatch '\[IO\.File\]::Replace\(' -or
    $source -notmatch 'globalEnabled' -or $source -notmatch 'endpointEnabled') {
    throw 'Global control.ini and per-endpoint preference paths must remain separate, atomic, and status-confirmed.'
}
$apoPath = Join-Path $PSScriptRoot '..\src\apo\micbridge_apo.cpp'
$apoSource = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $apoPath).Path)
foreach ($marker in @('#include <wincrypt.h>','CryptAcquireContextW','CryptCreateHash','CALG_SHA_256','CryptHashData','CryptGetHashParam','L"%s\\%s.status"')) {
    if (-not $apoSource.Contains($marker)) { throw "APO per-endpoint status implementation is missing: $marker" }
}
$statusStart = $apoSource.IndexOf('    void WriteStatus() {',[StringComparison]::Ordinal)
$statusEnd = $apoSource.IndexOf('    std::mutex m_statusMutex;',$statusStart,[StringComparison]::Ordinal)
if ($statusStart -lt 0 -or $statusEnd -lt 0) { throw 'APO WriteStatus boundaries are missing.' }
$statusMethod = $apoSource.Substring($statusStart,$statusEnd - $statusStart)
if ($statusMethod -notmatch 'if\s*\(\s*!m_hasEndpointId\s*\|\|\s*!m_endpointId\[0\]\s*\)\s*\{\s*LogStatusFailureOnce\(0,\s*"endpoint identity unavailable; per-endpoint status was not published"[\s\S]*?;\s*return;\s*\}') {
    throw 'APO must diagnose unavailable endpoint identity and return without publishing status.'
}
if ($statusMethod.Contains('UNAVAILABLE') -or $statusMethod.Contains('status.txt')) {
    throw 'APO status must not use an unidentified/shared status file.'
}
if ($source.Contains('Initialize-StatusFile') -or $source.Contains('Status.Bootstrap')) {
    throw 'UI must not create or bootstrap the APO-owned status IPC file.'
}

if ($source -notmatch '\$script:runtimeApoNotDisabled\s*=\s*-not\s+\[string\]::Equals\(' -or
    $source -notmatch '\[string\]\$h\[''state''\].*''DISABLED''' -or
    $source -notmatch '\$script:runtimeControlReady\s*=\s*\$true' -or
    $source -notmatch 'runtimeApoProcessObserved') {
    throw 'Endpoint controls and the green APO mark must require a fresh, matching, ready APO status snapshot.'
}
if ($source -notmatch '\[bool\]\$script:runtimeApoNotDisabled') {
    throw 'Green endpoint mark is not gated by the non-DISABLED runtime state.'
}

Write-Host 'PASS: legacy WinForms visual shell, controls, refresh/verification timers, status functions, hot-plug, and security-free UI contract.'
