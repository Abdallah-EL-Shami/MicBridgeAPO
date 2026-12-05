$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachJournalBinding.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.RecoveryJournal.psm1') -Force
$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeDetachBinding-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'install'
$data = Join-Path $root 'data'
New-Item -ItemType Directory -Path $install,$data | Out-Null
try {
    $dll = Join-Path $install 'MicBridgeAPO.dll'
    [IO.File]::WriteAllBytes($dll,[byte[]](1,3,3,7))
    $dllHash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
    $baseline = Join-Path $data 'baseline.json'
    $composite = Join-Path $data 'composite.json'
    $postInstall = Join-Path $data 'post-install.json'
    [IO.File]::WriteAllText($baseline,'{"DeviceId":"11111111-1111-1111-1111-111111111111","Values":[]}')
    [IO.File]::WriteAllText($composite,'{"DeviceId":"11111111-1111-1111-1111-111111111111","Composite":[]}')
    [IO.File]::WriteAllText($postInstall,'{"DeviceId":"11111111-1111-1111-1111-111111111111","PostInstall":true}')
    $baselineHash = (Get-FileHash -LiteralPath $baseline -Algorithm SHA256).Hash
    $compositeHash = (Get-FileHash -LiteralPath $composite -Algorithm SHA256).Hash
    $postHash = (Get-FileHash -LiteralPath $postInstall -Algorithm SHA256).Hash
    $receiptPath = Join-Path $data 'install.receipt'
    $installTransaction = [guid]::NewGuid()
    $manifestTransaction = [guid]::NewGuid()
    New-MBInstallTransactionReceipt -ReceiptPath $receiptPath -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A' * 64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $installTransaction -ReleaseManifestTransactionId $manifestTransaction -BaselineEvidenceSha256 $baselineHash -CompositeBaselineEvidenceSha256 $compositeHash -PostInstallStateEvidenceSha256 $postHash -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$dllHash}) | Out-Null
    $receiptCheck = Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath
    if (-not $receiptCheck.ReceiptIntegrityVerified -or -not $receiptCheck.MachineBound) { throw 'FAIL: test fixture install receipt did not authenticate.' }
    $device = [guid]::NewGuid()
    $detachTransaction = [guid]::NewGuid()
    $journal = Join-Path $data 'detach.json'
    $stepIds = @('RestoreEndpointValues','RestoreEndpointAcl')
    New-MBRecoveryJournal -Path $journal -Operation EndpointDetach -DeviceId $device -StepIds $stepIds -TransactionId $detachTransaction | Out-Null
    $created = New-MBEndpointDetachJournalBinding -JournalPath $journal -DetachTransactionId $detachTransaction -DeviceId $device -ReceiptPath $receiptPath -BaselinePath $baseline -CompositeBaselinePath $composite -PostInstallStatePath $postInstall
    if (-not $created.Created -or $created.OwnershipProven -or $created.IsExecutionAuthorized -or $created.Protection -ne 'DPAPI-LocalMachine') { throw 'FAIL: binding creation returned invalid or unsafe capability flags.' }
    $verified = Test-MBEndpointDetachJournalBinding -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath
    if (-not $verified.IsReadOnly -or -not $verified.BindingIntegrityVerified -or -not $verified.JournalIdentityVerified -or -not $verified.InstallTransactionBound -or -not $verified.DeviceIdentityVerified -or $verified.OwnershipProven -or $verified.IsExecutionAuthorized) { throw 'FAIL: valid journal binding did not verify with fail-closed capability flags.' }
    $resumed = Read-MBEndpointDetachJournalForResume -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath
    if (-not $resumed.BindingVerified -or $resumed.OwnershipProven -or $resumed.IsExecutionAuthorized -or @($resumed.Steps).Count -ne 2) {
        throw 'FAIL: resume reader did not validate the binding before returning the journal in a fail-closed state.'
    }
    if (-not (Get-Command -Name New-MBRecoveryJournal -CommandType Function -ErrorAction SilentlyContinue)) { throw 'FAIL: bound resume reader unexpectedly unloaded the caller recovery-journal module.' }
    $resumeWrongDeviceRejected = $false
    try { Read-MBEndpointDetachJournalForResume -JournalPath $journal -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath | Out-Null } catch { $resumeWrongDeviceRejected = $true }
    if (-not $resumeWrongDeviceRejected) { throw 'FAIL: resume reader accepted a mismatched endpoint.' }
    $resumeWrongTransactionRejected = $false
    try { Read-MBEndpointDetachJournalForResume -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId ([guid]::NewGuid()) -ReceiptPath $receiptPath | Out-Null } catch { $resumeWrongTransactionRejected = $true }
    if (-not $resumeWrongTransactionRejected) { throw 'FAIL: resume reader accepted a mismatched detach transaction.' }
    $wrongDeviceRejected = $false
    try { Test-MBEndpointDetachJournalBinding -JournalPath $journal -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath | Out-Null } catch { $wrongDeviceRejected = $true }
    if (-not $wrongDeviceRejected) { throw 'FAIL: binding accepted a different endpoint identity.' }
    $wrongTransactionRejected = $false
    try { Test-MBEndpointDetachJournalBinding -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId ([guid]::NewGuid()) -ReceiptPath $receiptPath | Out-Null } catch { $wrongTransactionRejected = $true }
    if (-not $wrongTransactionRejected) { throw 'FAIL: binding accepted a different detach transaction identity.' }
    [IO.File]::AppendAllText($baseline,' ')
    $evidenceTamperRejected = $false
    try { Test-MBEndpointDetachJournalBinding -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath | Out-Null } catch { $evidenceTamperRejected = $true }
    if (-not $evidenceTamperRejected) { throw 'FAIL: binding accepted modified baseline evidence.' }
    $resumeTamperRejected = $false
    try { Read-MBEndpointDetachJournalForResume -JournalPath $journal -ExpectedDeviceId $device -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath | Out-Null } catch { $resumeTamperRejected = $true }
    if (-not $resumeTamperRejected) { throw 'FAIL: resume reader accepted modified evidence.' }

    $missingBinding = Join-Path $data 'missing.json'
    New-MBRecoveryJournal -Path $missingBinding -Operation EndpointDetach -DeviceId $device -StepIds $stepIds -TransactionId $detachTransaction | Out-Null
    $missingRejected = $false
    try { Test-MBEndpointDetachJournalBinding -JournalPath $missingBinding -ExpectedDeviceId $device -ExpectedDetachTransactionId $detachTransaction -ReceiptPath $receiptPath | Out-Null } catch { $missingRejected = $true }
    if (-not $missingRejected) { throw 'FAIL: binding verifier accepted a journal without its sidecar.' }
    Write-Host 'PASS: machine-bound receipt, DPAPI journal sidecar, journal/device/transaction identity, evidence digest revalidation, tamper and missing-binding rejection.'
    Write-Host 'PASS: binding never asserts historical ownership or execution authorization.'
} finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }