$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$uninstaller = Join-Path $repoRoot 'uninstall.ps1'
if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) { throw "Uninstaller source missing: $uninstaller" }

$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($uninstaller,[ref]$tokens,[ref]$parseErrors)
if (@($parseErrors).Count -gt 0) {
    throw ("FAIL: uninstall.ps1 has PowerShell parse errors: " + (@($parseErrors | ForEach-Object { $_.Message }) -join '; '))
}

$source = [IO.File]::ReadAllText($uninstaller)
$auditCall = $source.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
$gate = $source.IndexOf('if ($legacyAudit.Outcome -eq ''ReviewRequired'' -or',$auditCall,[StringComparison]::Ordinal)
$journal = $source.IndexOf('New-MBRecoveryJournal -Path $uninstallJournal',$gate,[StringComparison]::Ordinal)
$firstRegistryMutation = $source.IndexOf('Invoke-MBRecoveryStep -Path $uninstallJournal -StepId ''RestoreEndpointValues''',$gate,[StringComparison]::Ordinal)
if ($auditCall -lt 0 -or $gate -le $auditCall -or $journal -le $gate -or $firstRegistryMutation -le $gate) {
    throw 'FAIL: uninstaller ownership gate is missing or is not before recovery journal/mutation work.'
}
$gateText = $source.Substring($gate,[Math]::Max(0,$journal-$gate))
foreach ($required in @('$legacyAudit.OwnershipProven -ne $true','$legacyAudit.OwnershipEvidenceStatus -ne ''Proven''')) {
    if (-not $gateText.Contains($required)) { throw "FAIL: uninstaller does not require independent ownership proof: $required" }
}
if (-not $gateText.Contains('No Registry, COM, ACL, or file changes were made.')) {
    throw 'FAIL: ownership refusal does not guarantee a pre-mutation stop message.'
}
if (-not $source.Contains('Remove-MBComProductRegistrationIfUnchanged -Target AudioEngineAPO') -or
    -not $source.Contains('Remove-MBComProductRegistrationIfUnchanged -Target CLSID')) {
    throw 'FAIL: expected handle-bound COM cleanup actions are missing from the uninstaller.'
}

$receiptModuleLoad = $source.IndexOf('Import-Module -Name $receiptModule -Force -ErrorAction Stop',[StringComparison]::Ordinal)
$receiptVerify = $source.IndexOf('Test-MBInstallTransactionReceipt -ReceiptPath $activeReceiptItem.FullName -VerifyInstalledFiles',[StringComparison]::Ordinal)
$receiptFailClosed = $source.IndexOf('Active install transaction receipt was not verified; uninstall stopped before changes.',[StringComparison]::Ordinal)
$receiptBeforeAudit = $source.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
$receiptBeforeJournal = $source.IndexOf('New-MBRecoveryJournal -Path $uninstallJournal',[StringComparison]::Ordinal)
$comPreflight = $source.IndexOf('Test-MBComProductRegistrationState -Target AudioEngineAPO',[StringComparison]::Ordinal)
$comPreflightSecond = $source.IndexOf('Test-MBComProductRegistrationState -Target CLSID',[StringComparison]::Ordinal)
$uninstallJournalCreate = $source.IndexOf('New-MBRecoveryJournal -Path $uninstallJournal',[StringComparison]::Ordinal)
if ($comPreflight -lt 0 -or $comPreflightSecond -le $comPreflight -or $uninstallJournalCreate -le $comPreflightSecond) {
    throw 'FAIL: uninstall does not validate both complete COM registration trees before creating the mutation journal.'
}
if ($receiptModuleLoad -lt 0 -or $receiptVerify -le $receiptModuleLoad -or $receiptFailClosed -le $receiptVerify -or
    $receiptBeforeAudit -le $receiptFailClosed -or $receiptBeforeJournal -le $receiptFailClosed) {
    throw 'FAIL: uninstaller must verify the install receipt and fail closed before legacy audit/journal/mutations.'
}
$receiptGateText = $source.Substring($receiptModuleLoad,[Math]::Max(0,$receiptBeforeAudit-$receiptModuleLoad))
foreach ($required in @('$activeReceiptCheck.InstalledFilesVerified','$activeReceiptCheck.OwnershipProven -or $activeReceiptCheck.ComOwnershipProven','$activeReceiptCheck.IsExecutionAuthorized','$activeReceiptCheck.InstallRoot','$activeReceiptCheck.ReceiptSchemaVersion -ge 6','$activeReceiptCheck.MutationJournalSha256','Get-MBInstallMutationJournalReport','Install mutation journal digest does not match the machine-bound receipt.')) {
    if (-not $receiptGateText.Contains($required)) { throw "FAIL: receipt gate is missing required verification/safety invariant: $required" }
}

# Package trust must precede elevation, imports, logging, and recovery locks.
$publisherGate = $source.IndexOf('if (-not $PublisherSignatureVerified)',[StringComparison]::Ordinal)
$scriptSignature = $source.IndexOf('Get-AuthenticodeSignature -FilePath $scriptFile.FullName',[StringComparison]::Ordinal)
$manifestImport = $source.IndexOf('Import-Module -Name $provenanceVerifier',[StringComparison]::Ordinal)
$manifestVerify = $source.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevation = $source.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$logCreation = $source.IndexOf('function Resolve-MBLogPath',[StringComparison]::Ordinal)
$recoveryImport = $source.IndexOf('Import-Module -Name $recoveryModule',[StringComparison]::Ordinal)
$operationLock = $source.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
if ($publisherGate -lt 0 -or $scriptSignature -le $publisherGate -or $manifestImport -le $scriptSignature -or
    $manifestVerify -le $manifestImport -or $elevation -le $manifestVerify -or
    $logCreation -le $manifestVerify -or $recoveryImport -le $manifestVerify -or $operationLock -le $recoveryImport) {
    throw 'FAIL: signed package/publisher verification must precede elevation, log creation, recovery module import, and operation lock acquisition.'
}
$preTrust = $source.Substring(0,$manifestVerify)
if ($preTrust -match '(?im)\b(Start-Process|New-Item|Add-Content|Enter-MBRecoveryOperationLock)\b') {
    throw 'FAIL: uninstaller performs a process launch, file/log creation, or lock acquisition before signed package verification.'
}

# Exercise the journal verifier with isolated temporary files: a complete
# transaction must validate, while a post-receipt append must change its digest
# and make the journal structurally invalid. No machine Registry/ACL is touched.
$journalModule = Join-Path $PSScriptRoot 'MicBridge.InstallMutationJournal.psm1'
if (-not (Test-Path -LiteralPath $journalModule -PathType Leaf)) { throw 'FAIL: install mutation journal module is missing.' }
Import-Module -Name $journalModule -Force -ErrorAction Stop
$journalTestRoot = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeJournalGate-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $journalTestRoot -Force)
try {
    $testTransactionId = [guid]::NewGuid()
    $testDeviceId = [guid]::NewGuid()
    $testJournalPath = Join-Path $journalTestRoot 'install-apply-test.jsonl'
    [void](New-MBInstallMutationJournal -Path $testJournalPath -TransactionId $testTransactionId -DeviceId $testDeviceId)
    Write-MBInstallMutationEvent -JournalPath $testJournalPath -TransactionId $testTransactionId -DeviceId $testDeviceId -State Intent -Operation 'Test.RegistryMutation' | Out-Null
    Write-MBInstallMutationEvent -JournalPath $testJournalPath -TransactionId $testTransactionId -DeviceId $testDeviceId -State Succeeded -Operation 'Test.RegistryMutation' | Out-Null
    $completeReport = Get-MBInstallMutationJournalReport -Path $testJournalPath -TransactionId $testTransactionId -DeviceId $testDeviceId
    if (-not $completeReport.Valid -or $completeReport.PendingOperations.Count -ne 0 -or $completeReport.FailedOperations.Count -ne 0 -or $completeReport.CompletedOperations.Count -ne 1) { throw 'FAIL: completed install mutation journal was not accepted by the verifier.' }
    $receiptBoundDigest = (Get-FileHash -LiteralPath $testJournalPath -Algorithm SHA256 -ErrorAction Stop).Hash
    [IO.File]::AppendAllText($testJournalPath,[Environment]::NewLine,([Text.UTF8Encoding]::new($false)))
    $modifiedDigest = (Get-FileHash -LiteralPath $testJournalPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ([string]::Equals($receiptBoundDigest,$modifiedDigest,[StringComparison]::OrdinalIgnoreCase)) { throw 'FAIL: mutation journal digest did not change after modification.' }
    $modifiedJournalRejected = $false
    try { [void](Get-MBInstallMutationJournalReport -Path $testJournalPath -TransactionId $testTransactionId -DeviceId $testDeviceId) } catch { $modifiedJournalRejected = $true }
    if (-not $modifiedJournalRejected) { throw 'FAIL: structurally modified mutation journal was accepted.' }
} finally {
    Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'PASS: uninstaller parses and refuses to proceed before journal or system mutation unless independent ownership evidence is explicitly Proven.'
