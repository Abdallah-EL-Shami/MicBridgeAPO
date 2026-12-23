$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$uiPath = Join-Path $PSScriptRoot '..\ui\MicBridgeDeviceManager.ps1'
$uiPath = (Resolve-Path -LiteralPath $uiPath).Path
$strictUtf8 = [Text.UTF8Encoding]::new($false,$true)
$uiBytes = [IO.File]::ReadAllBytes($uiPath)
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
    '$titleBar.Size = New-Object Drawing.Size(728,48)',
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
    '$tabs.Size = New-Object Drawing.Size(712,($form.ClientSize.Height - 70))',
    '$tabs = New-Object Windows.Forms.TabControl',
    '$tabs.Add_DrawItem',
    '$gearRadii = [single[]]@(10.2,10.2,13.5,13.5)',
    '$gearPath.AddEllipse([single]($iconX-3.6),[single]($iconY-3.6),[single]7.2,[single]7.2)',
    '$logoFill = New-Object Drawing.Drawing2D.LinearGradientBrush',
    '$logoRim = New-Object Drawing.Pen',
    '$logoGlow = New-Object Drawing.Pen',
    '[Drawing.Point]::new(19,8)',
    '[Drawing.Point]::new(($iconX+2),($iconY-12))',
    '[void]$tabs.TabPages.Add($deviceTab)',
    '[void]$tabs.TabPages.Add($statusTab)',
    'MicBridge.NativeTheme',
    '$refresh = New-Object Windows.Forms.Panel',
    '$deviceIcon.Tag = if ([string]$device.Name -match ''(?i)headset|bluetooth|hands[- ]free|earphone'')',
    'if ([string]$sender.Tag -eq ''headset'')',
    'microphone',
    '$script:refreshHover = $false',
    'New-RoundedRegion $refresh 10',
    '$refresh.Add_Paint({',
    '$refresh.Add_Click({ Refresh-Devices })',
    '$verificationTimer.Interval = 100',
    '$script:verificationTimeoutSeconds = 30',
    '[MicBridge.EndpointVerification]::Begin',
    '[MicBridge.EndpointVerification]::TryTakeResult',
    '$timer.Interval = 1000',
    '$deviceWatchTimer.Interval = 2500',
    '$form.Add_Shown({ Refresh-Devices })',
    '$form.Add_FormClosed',
    '$apply.Visible = $false',
    'function Update-ApplyButtonState',
    'verify --endpoint-id',
    "Status='Inconsistent'",
    '$env:ProgramData',
    'READY_TO_DETACH',
    "DeviceSelection.Uncheck' -Outcome 'SELECTION_ONLY",
    "'{0} --endpoint-id",
    'Get-MBEndpointMicBridgePresence -EndpointId $requestedId',
    'shared COM registration remains registered',
    '$btn.Add_Click',
    '$btn.Add_Click({',
    'try { if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }; Refresh-Ui }',
    'if ($controlEnabled) { $btn.Text =',
    '$btn.Invalidate()',
    'function Get-Enabled',
    'function Set-Enabled([int]$v)',
    '[IO.File]::WriteAllText($ctrlFile,$content,[Text.Encoding]::ASCII)',
    '$btn.Font = $script:headingFont',
    '$processingEnabled = [bool](Get-Enabled)',
    '$glowOuterColor = [Drawing.Color]::FromArgb(28,35,165,245)',
    '$glowOuterColor = [Drawing.Color]::FromArgb(22,75,130,175)',
    '$colorA = [Drawing.Color]::FromArgb(15,104,190)',
    '$colorA = [Drawing.Color]::FromArgb(35,56,88)',
    "'RECOVERING' {",
    # Match Arabic UI text through ASCII-only Unicode escapes so Windows PowerShell 5.1 reads this UTF-8 script consistently.
    # The full label is checked below without embedding non-ASCII source bytes.

    # ASCII-only source keeps this contract compatible with Windows PowerShell 5.1.

    'function Refresh-Ui',
    'function Get-EndpointStatusFile([string]$EndpointId)',
    '[Security.Cryptography.SHA256]::Create()',
    'function Read-Status([string]$EndpointId)',
    'Read-Status -EndpointId $selectedEndpointId',
    'function Update-AudioDgCpu',
    'function Refresh-Devices',
    'function Update-VerificationCard',
    'runtimeApoFresh',
    '$statusAge -lt 1.5',
    'runtimeApoLocked',
    'runtimeApoProcessObserved',
    'runtimeApoNotDisabled',
    "'state'",
    "'apoReady'",
    "'inputReady'",
    "'processCalls'",
    'function Get-MBDeviceSnapshotSignature',
    'DeviceDisconnected',
    'DeviceReconnected',
    'MicBridge-UI.log',
    '$stateCard.BackColor = [Drawing.Color]::FromArgb(20,39,49)',






    '$script:layoutStatusPage = {',
    '$controlCard = New-Object Windows.Forms.Panel',
    '$lblWarn = New-CardLabel $telemetryPanel 18 310 638 24 ''muted''',
    '$endpointCard.Size = New-Object Drawing.Size(638,100)',
    '$ioCard = New-Card 1 116 310 122',
    '$latCard = New-Card 1 246 310 99',
    '$cpuCard = New-Card 1 246 310 99',
    '$telemetryPanel.Height = 345',
    '$qualityCard = New-Card 1 116 310 122',



    '$controlCard.Location = [Drawing.Point]::new(18,680)',
    '$controlCard.Size = New-Object Drawing.Size(638,158)',
    '$controlCard.Anchor = ''Bottom,Left,Right''',
    '$telemetryPanel.Location = [Drawing.Point]::new(18,329)',
    '$telemetryPanel.Size = New-Object Drawing.Size(638,334)',
    '$telemetryPanel.AutoScroll = $false',
    '$footerCard.Visible = $false',
    '$list.AutoScroll = $true',


    '$telemetryPanel.Controls.Add($endpointCard)',


    '$statusTab.AutoScroll = $false',
    
    
    '$contentWidth = [Math]::Max(1,$pageWidth - 36)',
    '$ioCard.Width = [Math]::Max(1,[int](($contentWidth - 17) / 2))',
    '$qualityCard.Left = 1 + $ioCard.Width + 15',
    '$stateCard.Width = $contentWidth',
    '$footerCard.Width = $contentWidth',
    '$verificationCard.Width = $contentWidth',
    '$apply.Width = $contentWidth',
    '$verificationCardTitle.Width = [Math]::Max(1,$contentWidth - 102)',
    '$deviceTab.Add_Resize({ if ($null -ne $script:layoutDevicePage) { & $script:layoutDevicePage } })',
    
    
    
    
    
    
    
    '[IO.FileAttributes]::ReparsePoint',
    'function Add-StatusIcon(',
    '$g.TranslateTransform($offsetX,$offsetY)',
    '$g.ScaleTransform($scale,$scale)',
    'New-Object Drawing.Drawing2D.GraphicsPath',
    'FromArgb(38,$c)',
    "'wave' {",
    "'wave' {",
    '$path.AddLine(5,15,5,21)',
    '$path.AddLine(10,8,10,21)',
    '$path.AddLine(16,12,16,21)',
    '$path.AddLine(21,4,21,21)',
    "'signal' {",
    '$path.AddLine(22,4,22,21)',
    "'headset' {",
    '$path.AddArc(3,13,3,3,180,90)',
    '$path.AddArc(17,19,3,3,0,90)',
    "'check' {",
    "'info' {",
    '$g.FillEllipse($infoDot,12.0,7.0,2.0,2.0)',
    '# The reference uses a solid dot above a rounded lowercase-i stem.',
    'LinearGradientBrush',
    'FromArgb(255,150,255,211)',
    '$g.FillPath($fill,$path)'
)
if ($source -notmatch '\u0627\u0644\u062d\u0627\u0644\u0629\u003a\u0020\u0627\u0644\u0645\u0639\u0627\u0644\u062c\u0629\u0020\u0642\u064a\u062f\u0020\u0627\u0644\u0627\u0633\u062a\u0642\u0631\u0627\u0631') { throw 'RECOVERING status label is missing from the UI.' }

if ($source -notmatch '\u0634\u0631\u0648\u0637\u0020\u0627\u0644\u062d\u0627\u0644\u0629\u0020\u0627\u0644\u0645\u0633\u062a\u0642\u0631\u0629\u0020\u0628\u0639\u062f') { throw 'Stable-state recovery explanation is missing from the UI.' }

foreach ($marker in $required) {
    if (-not $source.Contains($marker)) { throw "Legacy UI behavior/visual marker is missing: $marker" }
}
$layoutDefinitionIndex = $source.IndexOf('$script:layoutStatusPage = {',[StringComparison]::Ordinal)
$controlCardCreationIndex = $source.IndexOf('$controlCard = New-Object Windows.Forms.Panel',[StringComparison]::Ordinal)
$layoutInvocationIndex = $source.IndexOf('if ($null -ne $script:layoutStatusPage) { & $script:layoutStatusPage }',[StringComparison]::Ordinal)
if ($controlCardCreationIndex -lt 0 -or $controlCardCreationIndex -gt $layoutDefinitionIndex -or $controlCardCreationIndex -gt $layoutInvocationIndex) {
    throw 'Global bypass control card must exist before the status layout closure is created or invoked.'
}
if ($source.Contains('$formatCard = New-Card')) {
    throw 'The target status page must not display the extra audio-format card.'
}
if ($source.Contains('$header = New-Card')) {
    throw 'The redundant status heading card must remain removed from the target status layout.'
}
if ($source.IndexOf('$controlCard.Location = [Drawing.Point]::new(18,680)',[StringComparison]::Ordinal) -lt 0 -or
    $source.IndexOf('$telemetryPanel.Location = [Drawing.Point]::new(18,329)',[StringComparison]::Ordinal) -lt 0 -or
    $source.IndexOf('$telemetryPanel.AutoScroll = $false',[StringComparison]::Ordinal) -lt 0 -or
    -not $source.Contains('$controlHeading.Text =') -or
    -not $source.Contains('$controlHelper.Text =')) {
    throw 'Status page must show all telemetry without scrolling and place the titled global control beneath it.'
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
    $source -notmatch 'Join-Path\s+\$dir\s+''status''') {
    throw 'Per-endpoint APO status paths and the existing global control.ini path must remain compatible.'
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
if ($statusMethod -notmatch 'if\s*\(!m_hasEndpointId\s*\|\|\s*!m_endpointId\[0\]\)\s*return;') {
    throw 'APO must not publish status when its endpoint identity is unavailable.'
}
if ($statusMethod.Contains('UNAVAILABLE') -or $statusMethod.Contains('status.txt')) {
    throw 'APO status must not use an unidentified/shared status file.'
}
if ($source.Contains('Initialize-StatusFile') -or $source.Contains('Status.Bootstrap')) {
    throw 'UI must not create or bootstrap the APO-owned status IPC file.'
}

if ($source -notmatch '\$script:runtimeApoNotDisabled\s*=\s*-not\s+\[string\]::Equals\(' -or
    $source -notmatch '\[string\]\$h\[''state''\].*''DISABLED''') {
    throw 'Green endpoint mark must explicitly reject a DISABLED APO status snapshot.'
}
if ($source -notmatch '\[bool\]\$script:runtimeApoNotDisabled') {
    throw 'Green endpoint mark is not gated by the non-DISABLED runtime state.'
}

Write-Host 'PASS: legacy WinForms visual shell, controls, refresh/verification timers, status functions, hot-plug, and security-free UI contract.'
