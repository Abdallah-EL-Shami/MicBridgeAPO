$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$installerPath = Join-Path $repoRoot 'install.ps1'
$workflowPath = Join-Path (Split-Path -Parent (Split-Path -Parent $repoRoot)) '.github\workflows\build.yml'
if (-not (Test-Path -LiteralPath $installerPath -PathType Leaf)) { throw "Installer source missing: $installerPath" }
if (-not (Test-Path -LiteralPath $workflowPath -PathType Leaf)) { throw "Build workflow missing: $workflowPath" }

$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($installerPath,[ref]$tokens,[ref]$parseErrors)
if (@($parseErrors).Count -gt 0) { throw ("FAIL: install.ps1 parser errors: " + (@($parseErrors | ForEach-Object Message) -join '; ')) }

$source = [IO.File]::ReadAllText($installerPath)
$workflow = [IO.File]::ReadAllText($workflowPath)

# The signed source is a staging input outside Program Files, while audit
# exemptions are destination-relative paths at the one canonical install root.
$guardStart = $source.IndexOf('if ($InstallApplication -and (',[StringComparison]::Ordinal)
$guardEnd = $source.IndexOf('if (-not $PublisherSignatureVerified)', $guardStart, [StringComparison]::Ordinal)
if ($guardStart -lt 0 -or $guardEnd -le $guardStart) {
    throw 'FAIL: external source staging guard must be scoped to the application-install switch.'
}
$sourceGuard = $source.Substring($guardStart,$guardEnd-$guardStart)
foreach ($required in @('$packageSourceRoot','$programFilesRoot','StartsWith(','must be staged outside Program Files for application installation')) {
    if (-not $sourceGuard.Contains($required)) {
        throw "FAIL: application-only source staging guard is missing required condition or diagnostic: $required"
    }
}
if ($sourceGuard -notmatch '\$InstallApplication\s+-and') {
    throw 'FAIL: APO-only operations must not be blocked by the application source staging guard.'
}
$auditPathsStart = $source.IndexOf('$verifiedAuditPaths = @($verifiedPackage.VerifiedFiles',[StringComparison]::Ordinal)
$auditPathsEnd = $source.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',$auditPathsStart,[StringComparison]::Ordinal)
if ($auditPathsStart -lt 0 -or $auditPathsEnd -le $auditPathsStart) {
    throw 'FAIL: verified source-relative audit path list is missing.'
}
$auditPathsBlock = $source.Substring($auditPathsStart,$auditPathsEnd-$auditPathsStart)
foreach ($required in @('$_.RelativePath','Replace(','install-manifest.json','install-manifest.p7s')) {
    if (-not $auditPathsBlock.Contains($required)) {
        throw "FAIL: signed payload audit paths must be derived from verified package-relative paths: $required"
    }
}
if ($source -match '(?i)verifiedPackageInstallRelativeRoot|packages/\[\^/\]\+|versioned packages directory') {
    throw 'FAIL: installer must not require or derive a packages/<version> installation subtree.'
}
$marker = '# Read-only legacy audit gate: never install over unidentified or legacy MicBridge state.'
$start = $source.IndexOf($marker,[StringComparison]::Ordinal)
$end = $source.IndexOf('$compositeBackupFile = Join-Path $dataDir',$start,[StringComparison]::Ordinal)
if ($start -lt 0 -or $end -le $start) { throw 'FAIL: clean-install legacy audit gate is missing or misplaced.' }
$gate = $source.Substring($start,$end-$start)

foreach ($required in @(
    'Import-Module -Name $legacyAuditModule',
    'Test-MBLegacyInstallationState',
    '$blockingLegacyClasses',
    "'ForeignOrSharedServer'",
    "'UnclassifiedFile'",
    "'ReparsePointPreserved'",
    'Old recovery files were not restored or changed.',
    'No installation was attempted.'
)) {
    if (-not $gate.Contains($required)) { throw "FAIL: clean-install gate is missing required invariant: $required" }
}
if ($gate.Contains("'MicBridgeCandidate'") -or $gate.Contains("'MicBridgeBinaryCandidate'") -or $gate.Contains("'MicBridgeSupportFileCandidate'")) {
    throw 'FAIL: the pre-device audit must defer product-looking state to the receipt-aware upgrade/partial-baseline classifier.'
}
foreach ($required in @("'MicBridgeCandidate'","'MicBridgeBinaryCandidate'","'MicBridgeSupportFileCandidate'")) {
    if (-not $source.Contains($required)) { throw "FAIL: receipt-free partial-baseline classification must block live product state: $required" }
}
if ($gate.Contains("'MicBridgeRecoveryEvidence'")) { throw 'FAIL: legacy recovery evidence must not be included in the clean-install blocking classifications.' }
if ($gate -match '(?i)-IgnoreLegacyRecoveryBackups') { throw 'FAIL: installer must not suppress legacy recovery evidence during audit.' }
if ($gate -match '(?i)\b(Remove-Item|Remove-ItemProperty|Set-ItemProperty|New-ItemProperty|reg\.exe\s+(delete|add))\b') {
    throw 'FAIL: clean-install audit gate must remain read-only.'
}
if (-not $gate.Contains('$legacyAudit.OwnershipProven -ne $false') -or
    -not $gate.Contains('$legacyAudit.OwnershipEvidenceStatus -ne ''NotEstablished''')) {
    throw 'FAIL: audit gate must not claim ownership or original Windows baseline proof.'
}

foreach ($required in @(
    '$backupFile = Join-Path $dataDir ''install-baseline-v2.json''',
    '$compositeBackupFile = Join-Path $dataDir ''install-composite-baseline-v2.json''',
    'install-com-registration-baseline-v2',
    'Test-MBInstallTransactionReceipt -ReceiptPath $activeReceipt.FullName -VerifyInstalledFiles',
    "`$receiptFiles = @()",
    "`$receiptFiles = @(Get-ChildItem -LiteralPath `$dataDir -File -Filter 'install-transaction-*.receipt'",
    "`$baselinePresent = Test-Path -LiteralPath `$backupFile",
    "`$isManagedUpgrade = `$false",
    'The receipt-bound baseline belongs to another capture endpoint',
    'A baseline without a valid install receipt is accompanied by transaction state.',
    'Endpoint FX properties still reference MicBridge',
    'Baseline exists without any install receipt, transaction directory, or live MicBridge state.',
    'install-baseline-v2.incomplete-',
    '$partialArchiveHash.Equals($partialBaselineHash',
    "`$rollbackJournal = New-MBRecoveryJournal -Path `$rollbackJournalPath -Operation InstallRollback -DeviceId `$rollbackDeviceId -StepIds `$rollbackStepIds -TransactionId `$installTransactionId",
    "TransactionId = `$installTransactionId.ToString('D')",
    'Durable rollback journal transaction identity does not match the pre-persisted transaction snapshot.',
    'BaselineEvidenceSha256',
    "-Filter 'transactions-v2-*'",
    'transactions-v2-'
)) {
    if (-not $source.Contains($required)) { throw "FAIL: installer is missing clean-install/managed-upgrade invariant: $required" }
}
if ($source -notmatch '(?s)Test-MBLegacyInstallationState[^\r\n]*-ExpectedDeviceId[^\r\n]*-IgnoreLegacyRecoveryBackups') {
    throw 'FAIL: managed upgrade audit must ignore legacy backup content while checking current live state.'
}

# Transaction identity must exist in the snapshot before its first durable write,
# and the recovery journal must receive exactly the same GUID.
$stateInit = $source.IndexOf('$installTransactionId = [guid]::NewGuid()',[StringComparison]::Ordinal)
$stateWrite = $source.IndexOf('Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10',[StringComparison]::Ordinal)
$journalCreate = $source.IndexOf('$rollbackJournal = New-MBRecoveryJournal',[StringComparison]::Ordinal)
if ($stateInit -lt 0 -or $stateWrite -lt $stateInit -or $journalCreate -lt $stateWrite -or
    -not $source.Substring($stateInit,$stateWrite-$stateInit).Contains("TransactionId = `$installTransactionId.ToString('D')") -or
    -not $source.Substring($journalCreate,[Math]::Min(900,$source.Length-$journalCreate)).Contains('-TransactionId $installTransactionId') -or
    $source.Contains('$transactionState.TransactionId = [string]$rollbackJournal.TransactionId')) {
    throw 'FAIL: transaction snapshot and rollback journal do not share a pre-persisted transaction GUID.'
}

# Partial baselines are preserved byte-for-byte before the canonical path is
# replaced, and only after the copy hash is verified.
$archiveMove = $source.IndexOf('[IO.File]::Move($backupFile,$partialArchivePath)',[StringComparison]::Ordinal)
$archiveVerify = $source.IndexOf('$partialArchiveHash.Equals($partialBaselineHash',[StringComparison]::Ordinal)
if ($archiveMove -lt 0 -or $archiveVerify -le $archiveMove -or
    $source.Contains('Remove-Item -LiteralPath $backupFile -Force -ErrorAction Stop')) {
    throw 'FAIL: incomplete baseline must be atomically archived and hash-verified without deleting evidence.'
}
if ($source.IndexOf('$orphanTransactions = @(Get-ChildItem',[StringComparison]::Ordinal) -lt $source.IndexOf('if ($receiptFiles.Count -gt 0)',[StringComparison]::Ordinal)) {
    throw 'FAIL: receipt-free transaction inventory must be checked before accepting a partial baseline.'
}
$auditCalls = @([regex]::Matches($source,'\$legacyAudit\s*=\s*Test-MBLegacyInstallationState')).Count
$checkpoint = $source.IndexOf("Checkpoint-Computer -Description 'قبل MicBridge APO'",[StringComparison]::Ordinal)
$lastAudit = $source.LastIndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
if ($auditCalls -lt 2 -or $lastAudit -lt 0 -or $checkpoint -le $lastAudit) {
    throw 'FAIL: clean-install and managed-upgrade audit gates must both run before restore-point/snapshot mutations.'
}

$cleanupOnly = @('MicBridge.LegacyCleanupPlan.psm1','MicBridge.LegacyCleanupJournal.psm1','MicBridge.LegacyCleanupPreflight.psm1','MicBridge.LegacyApprovalSignature.psm1','MicBridge.LegacyFileHandleLease.psm1')
foreach ($name in $cleanupOnly) {
    if ($source.Contains($name) -or $workflow.Contains($name)) { throw "FAIL: unapproved legacy cleanup prototype is connected: $name" }
}
$modules = @('MicBridge.RecoveryJournal.psm1','MicBridge.InstallerFileLifecycle.psm1','MicBridge.InstallRollbackValidation.psm1','MicBridge.FullInstallRollbackExecutor.psm1','MicBridge.LegacyInstallAudit.psm1','MicBridge.RegistryAclRollback.psm1','MicBridge.InstallTransactionReceipt.psm1')
foreach ($name in $modules) {
    if (-not $source.Contains($name) -or -not $workflow.Contains($name)) { throw "FAIL: installer dependency is missing from source or package staging: $name" }
}
if (-not $workflow.Contains('MicBridge.InstallPackageFileLease.psm1')) { throw 'FAIL: package staging omits the package file lease module required by the provenance verifier.' }
if (-not $workflow.Contains('Test-MBInstallerLegacyGate.ps1') -or -not $workflow.Contains("Copy-Item 'build/Release/MicBridgeAPO.dll'")) {
    throw 'FAIL: CI must run this gate test and stage the built APO DLL.'
}

# A publish backup's exact path/hash must be durably recorded before File.Replace,
# and its transaction snapshot must survive successful install while that .bak remains.
$publishPathPersist = $source.IndexOf('$transactionState.DllPublishBackupPath = $publishBackup',[StringComparison]::Ordinal)
$publishPathWrite = $source.IndexOf('Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10',$publishPathPersist,[StringComparison]::Ordinal)
$publishReplace = $source.IndexOf('[IO.File]::Replace($stagedDll,$installedDll,$publishBackup,$false)',$publishPathWrite,[StringComparison]::Ordinal)
if ($publishPathPersist -lt 0 -or $publishPathWrite -le $publishPathPersist -or $publishReplace -le $publishPathWrite -or
    -not $source.Contains('$transactionState.DllPublishBackupSha256 = [string]$transactionState.DllOriginalSha256') -or
    -not $source.Contains('$preserveTransactionSnapshot = $true') -or
    -not $source.Contains('if (-not $preserveTransactionSnapshot)')) {
    throw 'FAIL: installer must persist exact publish-backup evidence before atomic replace and retain the transaction while the backup exists.'
}

Write-Host 'PASS: clean install preserves legacy recovery files; valid receipts alone authorize managed upgrades; receipt-free partial baselines require clean live state and are archived with hash verification; transaction snapshot and rollback journal share one pre-persisted GUID.'
