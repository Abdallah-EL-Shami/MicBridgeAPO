$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$installerPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/install.ps1'
$lifecycleModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.InstallerFileLifecycle.psm1'
$receiptModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.InstallTransactionReceipt.psm1'
$receiptSignatureModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.InstallReceiptSignature.psm1'
$localSigningModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.LocalTransactionSigning.psm1'
$applicationReceiptModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.ApplicationInstallReceipt.psm1'
$applicationReceiptTestPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/Test-MBApplicationInstallReceipt.ps1'
$applicationFileTransactionPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.ApplicationFileTransaction.psm1'
$applicationFileTransactionTestPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/Test-MBApplicationFileTransaction.ps1'
$buildWorkflowPath = Join-Path $repoRoot '.github/workflows/build.yml'
$releaseWorkflowPath = Join-Path $repoRoot '.github/workflows/signed-release.yml'
foreach ($path in @($installerPath,$buildWorkflowPath,$releaseWorkflowPath,$lifecycleModulePath,$receiptModulePath,$applicationReceiptModulePath,$applicationReceiptTestPath,$applicationFileTransactionPath,$applicationFileTransactionTestPath,$receiptSignatureModulePath,$localSigningModulePath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required provenance integration file is missing: $path" }
}
$installer = Get-Content -LiteralPath $installerPath -Raw
$build = Get-Content -LiteralPath $buildWorkflowPath -Raw
$releaseWorkflow = Get-Content -LiteralPath $releaseWorkflowPath -Raw

# The signed application component must cover the complete staged application
# payload, while keeping the APO binary in its independently signed component.
if ($releaseWorkflow -notmatch '(?s)\$applicationComponentFiles\s*=\s*@\(\s*Get-ChildItem\s+-LiteralPath\s+\$package\s+-File\s+-Recurse') {
    throw 'FAIL: application component must enumerate the complete staged file payload.'
}
if ($releaseWorkflow -notmatch '(?s)Where-Object\s*\{\s*-not\s*\[string\]::Equals\(\$_,\s*''MicBridgeAPO[.]dll''') {
    throw 'FAIL: APO DLL must remain excluded from the application component manifest.'
}
foreach ($requiredApplicationFile in @('install.ps1','tools/MicBridge.ApplicationFileTransaction.psm1','tools/MicBridge.ApplicationInstallReceipt.psm1')) {
    if (-not $releaseWorkflow.Contains("'$requiredApplicationFile'")) {
        throw "FAIL: signed application component does not require $requiredApplicationFile."
    }
}
$launcherPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/install.bat'
if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) { throw 'Installer launcher is missing.' }
$launcher = Get-Content -LiteralPath $launcherPath -Raw
if ($launcher -notmatch '(?i)-ExecutionPolicy AllSigned' -or
    $launcher -notmatch '(?i)install[.]ps1' -or
    $launcher -notmatch '(?i)%~dp0install[.]ps1' -or
    $launcher -match '(?i)-ExecutionPolicy Bypass') {
    throw "FAIL: the optional batch launcher must use AllSigned, a package-rooted installer path, and must never bypass PowerShell policy."
}
$release = Get-Content -LiteralPath $releaseWorkflowPath -Raw

$manualTrustIndex = $installer.IndexOf('if (-not $PublisherSignatureVerified)',[StringComparison]::Ordinal)
$scriptSignatureIndex = $installer.IndexOf('Get-AuthenticodeSignature -FilePath $scriptFile.FullName',[StringComparison]::Ordinal)
$verifierImportIndex = $installer.IndexOf('Import-Module -Name $provenanceVerifier',[StringComparison]::Ordinal)
$manifestVerifyIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$elevatedWaitIndex = $installer.IndexOf('-Verb RunAs -ArgumentList $a -Wait -PassThru',[StringComparison]::Ordinal)
$diagnosticsIndex = $installer.IndexOf('# ApplicationSetupOnly has its own synchronous diagnostic stream',[StringComparison]::Ordinal)
if ($manualTrustIndex -lt 0 -or $scriptSignatureIndex -le $manualTrustIndex -or
    $verifierImportIndex -le $scriptSignatureIndex -or $manifestVerifyIndex -le $verifierImportIndex -or
    $elevationIndex -le $manifestVerifyIndex -or $elevatedWaitIndex -le $elevationIndex -or $diagnosticsIndex -le $manifestVerifyIndex) {
    throw 'FAIL: manual pinned-publisher confirmation, all script signatures, manifest verification, and post-verification application-setup diagnostics are not enforced.'
}
foreach ($pattern in @(
    'PublisherSignatureVerified',
    'manualBootstrapTrustEstablished',
    'Get-AuthenticodeSignature',
    '29BAC42BFC53F2586559A9B95D1FEEB658E8891A',
    'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369',
    'SignerCertificate\.Thumbprint',
    'GetCertHashString',
    'trustedReleaseCertificateSha256',
    'SignatureStatus\]::NotTrusted',
    'install-manifest[.]json',
    'install-manifest[.]p7s',
    'SignatureVerified',
    'ManifestVerified',
    'FileProvenanceVerified',
    'PackageFilesPinnedForUse',
    'Close-MBInstallProvenanceLeases'
)) {
    if ($installer -notmatch $pattern) { throw "FAIL: installer bootstrap/provenance invariant is missing: $pattern" }
}
if ($installer -notmatch '(?s)-not\s+\$manualBootstrapTrustEstablished' -or
    $installer -notmatch 'A signed MicBridge release package is required' -or
    $installer -notmatch 'no elevation or installation was attempted') {
    throw 'FAIL: installer must fail closed without manual trust and signed package evidence.'
}

$lifecycleImport = $installer.IndexOf('Import-Module -Name $fileLifecycleModule',[StringComparison]::Ordinal)
$publishHashCheck = $installer.IndexOf('$publishedDllHash = (Get-FileHash -LiteralPath $installedDll',[StringComparison]::Ordinal)
$publishCleanupCall = $installer.IndexOf('Register-MBInstallerPendingFileCleanup',[StringComparison]::Ordinal)
if ($lifecycleImport -lt 0 -or $publishHashCheck -lt 0 -or $publishCleanupCall -le $publishHashCheck) {
    throw 'FAIL: isolated file lifecycle manager must be loaded and transient publish cleanup must occur only after published DLL hash verification.'
}
$publishCleanupStart = $installer.IndexOf('if ($publishBackup -and (Test-Path -LiteralPath $publishBackup',[StringComparison]::Ordinal)
$publishCleanupEnd = $installer.IndexOf('Write-InstallLog ''INFO'' "New DLL atomically published.',[StringComparison]::Ordinal)
if ($publishCleanupStart -lt 0 -or $publishCleanupEnd -le $publishCleanupStart) { throw 'FAIL: transient publish-backup cleanup block is missing.' }
$publishCleanupBlock = $installer.Substring($publishCleanupStart,$publishCleanupEnd-$publishCleanupStart)
if ($publishCleanupBlock -notmatch '(?s)try\s*\{.*Register-MBInstallerPendingFileCleanup.*\}\s*catch\s*\{.*Write-InstallLog ''WARN''' -or
    $publishCleanupBlock -match 'Remove-Item.*ErrorAction Stop') {
    throw 'FAIL: transient publish-backup cleanup must be warning-only and must not abort/rollback a verified DLL publish.'
}
$moduleText = Get-Content -LiteralPath $lifecycleModulePath -Raw
$receiptModuleText = Get-Content -LiteralPath $receiptModulePath -Raw
$receiptSignatureModuleText = Get-Content -LiteralPath $receiptSignatureModulePath -Raw
$localSigningModuleText = Get-Content -LiteralPath $localSigningModulePath -Raw
$applicationReceiptModuleText = Get-Content -LiteralPath $applicationReceiptModulePath -Raw
$applicationReceiptTestText = Get-Content -LiteralPath $applicationReceiptTestPath -Raw
foreach ($required in @('New-MBApplicationInstallReceipt','Test-MBApplicationInstallReceipt','application-install.receipt','OwnershipProven=$false','ComOwnershipProven=$false','IsExecutionAuthorized=$false')) {
    if (-not $applicationReceiptModuleText.Contains($required)) { throw "FAIL: application receipt module is missing its root-bound integrity/no-ownership invariant: $required" }
}
foreach ($required in @('wrongSignerRejected','wrongManifestHashRejected','fileTamperRejected','traversalRejected','outsideRejected','OwnershipProven','ComOwnershipProven','IsExecutionAuthorized')) {
    if (-not $applicationReceiptTestText.Contains($required)) { throw "FAIL: application receipt test omits required negative/security assertion: $required" }
}
if (-not $installer.Contains('pending-file-cleanup.json')) { throw 'FAIL: installer must persist deferred cleanup records outside the transaction snapshot.' }
foreach ($required in @('Get-MBInstallerCleanupCandidate','ReparsePoint','OrdinalIgnoreCase','ExpectedSha256','Invoke-MBInstallerPendingFileCleanup')) {
    if (-not $moduleText.Contains($required)) { throw "FAIL: installer file lifecycle safety invariant is missing: $required" }
}


$applicationFileTransactionText = Get-Content -LiteralPath $applicationFileTransactionPath -Raw
$applicationFileTransactionTestText = Get-Content -LiteralPath $applicationFileTransactionTestPath -Raw
foreach ($required in @('New-MBApplicationFileTransaction','Restore-MBApplicationFileTransaction','Get-FileHash','Flush($true)','File]::Replace','Foreign destination change','SchemaVersion=1')) {
    if (-not $applicationFileTransactionText.Contains($required)) { throw "FAIL: application file transaction safety invariant is missing: $required" }
}
foreach ($required in @('AfterPublish','foreign-edit','tampered.txt','durable backups','recovery after interrupted publication')) {
    if (-not $applicationFileTransactionTestText.Contains($required)) { throw "FAIL: application file transaction test omits required fault/security case: $required" }
}

# Application-only publication remains blocked when APO receipts exist.
# The signed package manifest covers both application files and the APO DLL; until
# those provenance domains are separated, no partial publication is permitted.
$applicationSetupStart = $installer.IndexOf('if ($InstallApplication) {', $diagnosticsIndex, [StringComparison]::Ordinal)
$applicationSetupEnd = $installer.IndexOf('# Initialize operation-specific diagnostics', $applicationSetupStart, [StringComparison]::Ordinal)
if ($applicationSetupStart -lt 0 -or $applicationSetupEnd -le $applicationSetupStart) {
    throw 'FAIL: application-only publication block could not be isolated for safety assertions.'
}
$applicationSetupBlock = $installer.Substring($applicationSetupStart,$applicationSetupEnd-$applicationSetupStart)
if ($applicationSetupBlock -notmatch '(?s)install-transaction-.*?ApplicationSetup[.]APOReceiptConflict.*?BLOCKED.*?no application files or APO state were changed') {
    throw 'FAIL: application-only publication must fail closed when APO transaction receipts exist.'
}
if ($applicationSetupBlock -notmatch '(?s)if \(\$existingApoReceipts[.]Count -gt 0\).*?throw .*?coordinated application/APO upgrade is required') {
    throw 'FAIL: receipt conflict must stop application publication before any application files are changed.'
}
if ($applicationSetupBlock -notmatch '(?s)foreach \(\$record in @\(\$verifiedPackage[.]VerifiedFiles\)\).*?MicBridgeAPO[.]dll') {
    throw 'FAIL: signed release provenance must continue to cover the APO DLL in the full package.'
}

# The application receipt must be bound to signed component metadata that is part of
# the verified and published package, and that binding must be independently rechecked.
foreach ($required in @('application.component.json','application.component.p7s')) {
    if (-not $applicationSetupBlock.Contains($required)) { throw "FAIL: application component metadata is not required before publication: $required" }
}
if ($applicationSetupBlock -notmatch '(?s)New-MBApplicationInstallReceipt.*?-ComponentManifestBinding \$componentManifestBinding') {
    throw 'FAIL: installer must create the application receipt with the signed component manifest binding.'
}
if ($applicationSetupBlock -notmatch '(?s)SchemaVersion -ne 2.*?ComponentManifestBindingVerified') {
    throw 'FAIL: installer must require schema 2 and verified component binding before reporting receipt success.'
}

# The APO receipt conflict gate must execute before the application file transaction
# module is imported or any managed application file is published.
$apoReceiptCheckIndex = $applicationSetupBlock.IndexOf('$existingApoReceipts = @(',[StringComparison]::Ordinal)
$apoReceiptBlockIndex = $applicationSetupBlock.IndexOf('if ($existingApoReceipts.Count -gt 0)',[StringComparison]::Ordinal)
$apoReceiptStopIndex = $applicationSetupBlock.IndexOf('coordinated application/APO upgrade is required',[StringComparison]::Ordinal)
$fileTransactionImportIndex = $applicationSetupBlock.IndexOf('Import-Module -Name $fileTransactionModule',[StringComparison]::Ordinal)
$filePublicationIndex = $applicationSetupBlock.IndexOf('New-MBApplicationFileTransaction',[StringComparison]::Ordinal)
if ($apoReceiptCheckIndex -lt 0 -or $apoReceiptBlockIndex -le $apoReceiptCheckIndex -or
    $apoReceiptStopIndex -le $apoReceiptBlockIndex -or
    $fileTransactionImportIndex -le $apoReceiptStopIndex -or
    $filePublicationIndex -le $fileTransactionImportIndex) {
    throw 'FAIL: APO receipt verification and fail-closed stop must precede application transaction import and file publication.'
}

$dataRootCheckIndex = $applicationSetupBlock.IndexOf('$apoReceiptDirectory = Get-Item -LiteralPath $dataDir',[StringComparison]::Ordinal)
$dataRootReparseCheckIndex = $applicationSetupBlock.IndexOf('[IO.FileAttributes]::ReparsePoint',[StringComparison]::Ordinal)
$receiptEnumerationIndex = $applicationSetupBlock.IndexOf('Get-ChildItem -LiteralPath $dataDir -File -Filter',[StringComparison]::Ordinal)
$installRootCreationIndex = $applicationSetupBlock.IndexOf('New-Item -ItemType Directory -Path $installDir',[StringComparison]::Ordinal)
$transactionRootCreationIndex = $applicationSetupBlock.IndexOf('New-Item -ItemType Directory -Path $transactionRoot',[StringComparison]::Ordinal)
$receiptConflictLogIndex = $applicationSetupBlock.IndexOf('ApplicationSetup.APOReceiptConflict',[StringComparison]::Ordinal)
if ($dataRootCheckIndex -lt 0 -or $dataRootReparseCheckIndex -le $dataRootCheckIndex -or
    $receiptEnumerationIndex -le $dataRootReparseCheckIndex -or
    $receiptConflictLogIndex -le $receiptEnumerationIndex -or
    $installRootCreationIndex -le $apoReceiptStopIndex -or
    $transactionRootCreationIndex -le $apoReceiptStopIndex) {
    throw 'FAIL: ProgramData receipt root must be checked for reparse points, receipts enumerated, and conflict logged before any install/transaction directory creation.'
}
if ($applicationSetupBlock -match '(?im)^[ \t]*(Remove-Item|Move-Item|Rename-Item|Set-Content|Add-Content|Clear-Content)[ \t]') {
    throw 'FAIL: ApplicationSetup receipt conflict path must not delete, move, rename, or rewrite existing receipt/state files.'
}
$applicationInventoryIndex = $applicationSetupBlock.IndexOf('$applicationFiles = New-Object',[StringComparison]::Ordinal)
$verifiedPackageInventoryIndex = $applicationSetupBlock.IndexOf('foreach ($record in @($verifiedPackage.VerifiedFiles))',[StringComparison]::Ordinal)
$transactionCallIndex = $applicationSetupBlock.IndexOf('New-MBApplicationFileTransaction',[StringComparison]::Ordinal)
if ($applicationInventoryIndex -le $fileTransactionImportIndex -or
    $verifiedPackageInventoryIndex -le $applicationInventoryIndex -or
    $transactionCallIndex -le $verifiedPackageInventoryIndex) {
    throw 'FAIL: application publication inventory must be assembled from the already verified signed package only after the APO receipt gate.'
}

# Historical package files are classified only after independent verification
# with the pinned release signer. Failed/ambiguous packages remain blocking.
foreach ($required in @(
    '$verifiedHistoricalPaths',
    '$nestedVerificationLeases',
    '$nestedVerificationLeases.Add($nestedVerification)',
    '$nestedVerification = $null',
    'Test-MBInstallProvenanceManifest',
    '-TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles',
    '$verifiedAuditPaths += @($verifiedHistoricalPaths)',
    '$legacyAudit = Test-MBLegacyInstallationState',
    'Close-MBInstallProvenanceLeases',
    'Historical package was not classified as verified',
    'its files remain unclassified and blocking'
)) {
    if (-not $installer.Contains($required)) {
        throw "FAIL: historical package audit is missing signed provenance boundary: $required"
    }
}
if ($installer -notmatch '(?s)nestedVerification[.]SignatureVerified.*?nestedVerification[.]ManifestVerified.*?nestedVerification[.]FileProvenanceVerified.*?nestedVerification[.]PackageFilesPinnedForUse') {
    throw 'FAIL: nested historical package classification must require signature, manifest, file provenance and pinned-file verification.'
}
$nestedLeaseTransferIndex = $installer.IndexOf('$nestedVerificationLeases.Add($nestedVerification)',[StringComparison]::Ordinal)
$legacyAuditIndex = $installer.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
$nestedLeaseReleaseIndex = $installer.IndexOf('Close-MBInstallProvenanceLeases -Verification $nestedLeaseVerification',[StringComparison]::Ordinal)
if ($nestedLeaseTransferIndex -lt 0 -or $legacyAuditIndex -le $nestedLeaseTransferIndex -or $nestedLeaseReleaseIndex -le $legacyAuditIndex) {
    throw 'FAIL: verified historical package file leases must remain open until after the legacy audit consumes their inventory.'
}

$rollbackInventoryIndex = $installer.IndexOf('$completedRollbackTransactionIds = [Collections.Generic.HashSet[string]]::new',[StringComparison]::Ordinal)
$rollbackIdentityIndex = $installer.IndexOf('$candidateValidation.Journal.TransactionId',[StringComparison]::Ordinal)
$receiptSelectionIndex = $installer.IndexOf('Select-MBActiveInstallTransactionReceipt',[StringComparison]::Ordinal)
$receiptInventoryIndex = $installer.IndexOf('$receiptFiles = @()',[StringComparison]::Ordinal)
if ($rollbackInventoryIndex -lt 0 -or $rollbackIdentityIndex -le $rollbackInventoryIndex -or
    $receiptInventoryIndex -lt $rollbackIdentityIndex -or $receiptSelectionIndex -le $receiptInventoryIndex -or
    $receiptModuleText -notmatch 'Reason=''CompletedInstallRollback''' -or
    $receiptModuleText -notmatch 'Select-MBActiveInstallTransactionReceipt' -or
    $installer -notmatch 'Preserving rolled-back receipt as history') {
    throw 'FAIL: active receipt selection must be bound to a validated, completed rollback TransactionId and preserve historical receipt files.'
}

$receiptCreate = $installer.IndexOf('New-MBInstallTransactionReceipt',[StringComparison]::Ordinal)
$receiptSign = $installer.IndexOf('New-MBInstallReceiptDetachedSignature -ReceiptPath $receiptPath',[StringComparison]::Ordinal)
$receiptVerify = $installer.IndexOf('Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath -VerifyInstalledFiles',[StringComparison]::Ordinal)
$success = $installer.IndexOf("Write-InstallLog 'INFO' 'Installation completed successfully.'",[StringComparison]::Ordinal)
if ($receiptCreate -lt 0 -or $receiptSign -le $receiptCreate -or $receiptVerify -le $receiptSign -or $success -le $receiptVerify -or $installer -notmatch '-RequireDetachedSignature' -or $installer -notmatch 'DetachedSignatureVerified') { throw 'FAIL: schema 7 receipt must be signed and independently verified before installation success.' }
foreach ($required in @('Initialize-MBLocalTransactionSigningKey','MicBridge.InstallReceiptSignature.psm1','MicBridge.LocalTransactionSigning.psm1')) { if (-not $installer.Contains($required)) { throw "FAIL: installer signing integration is missing: $required" } }
foreach ($required in @('DetachedSignatureRequired','Test-MBInstallReceiptDetachedSignature','SchemaVersion=$(if ($RequireDetachedSignature) { 7')) { if (-not $receiptModuleText.Contains($required)) { throw "FAIL: receipt schema 7 invariant is missing: $required" } }
if (-not $receiptSignatureModuleText.Contains('Test-MBLocalTransactionEvidenceSignature') -or -not $localSigningModuleText.Contains('Initialize-MBLocalTransactionSigningKey')) { throw 'FAIL: detached signature verifier or stable machine key initializer is missing.' }
foreach ($required in @(
    'BaselineEvidenceSha256',
    '$baselineSha256 = (Get-FileHash -LiteralPath $backupFile',
    '-BaselineEvidenceSha256 $baselineSha256',
    '$activeReceiptCheck.BaselineEvidenceSha256',
    'ReceiptIntegrityVerified',
    'InstalledFilesVerified',
    'OwnershipProven',
    'ComOwnershipProven',
    'IsExecutionAuthorized'
)) {
    if (-not $installer.Contains($required)) { throw "FAIL: receipt/baseline evidence invariant is missing: $required" }
}

foreach ($workflow in @(@{Name='build.yml';Text=$build},@{Name='signed-release.yml';Text=$release})) {
    $requiredWorkflowFiles = @('Test-MBInstallerFileLifecycle.ps1','Test-MBInstallerProvenanceGate.ps1','INSTALL-TRUST-AR.md')
    $requiredWorkflowFiles += @('MicBridge.ApplicationInstallReceipt.psm1','Test-MBApplicationInstallReceipt.ps1','MicBridge.InstallReceiptSignature.psm1','MicBridge.LocalTransactionSigning.psm1')
    if ($workflow.Text -notmatch '(?s)Test-MBApplicationInstallReceipt[.]ps1.*?Windows PowerShell 5[.]1 application receipt test failed') {
        throw "FAIL: $($workflow.Name) must run the application receipt contract on PowerShell 7 and Windows PowerShell 5.1."
    }
    if ($workflow.Name -eq 'signed-release.yml') {
        $requiredWorkflowFiles += @('MicBridge.InstallTransactionReceipt.psm1','MicBridge.InstallerFileLifecycle.psm1','MicBridge.InstallPackageFileLease.psm1','MicBridgeDeviceManager.ps1','MicBridgeDeviceManager.bat')
    }
    foreach ($required in $requiredWorkflowFiles) {
        if (-not $workflow.Text.Contains($required)) { throw "FAIL: $($workflow.Name) omits package/test dependency: $required" }
    }
}
if ($release -notmatch '(?s)\$scriptFiles\s*=.*?Set-AuthenticodeSignature.*?Get-AuthenticodeSignature.*?\$manifestBytes\s*=') {
    throw 'FAIL: signed release must sign and verify every PowerShell script before creating the signed manifest.'
}
Write-Host 'PASS: manual pinned publisher bootstrap precedes module import; all PowerShell scripts are pinned by SHA-1/SHA-256; signed manifest and files precede elevation.'
Write-Host 'PASS: machine-bound receipt authenticates the independent v2 baseline and is verified before success.'
