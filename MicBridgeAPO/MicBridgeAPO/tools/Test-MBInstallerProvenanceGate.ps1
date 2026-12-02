$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$installerPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/install.ps1'
$lifecycleModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.InstallerFileLifecycle.psm1'
$receiptModulePath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/tools/MicBridge.InstallTransactionReceipt.psm1'
$buildWorkflowPath = Join-Path $repoRoot '.github/workflows/build.yml'
$releaseWorkflowPath = Join-Path $repoRoot '.github/workflows/signed-release.yml'
foreach ($path in @($installerPath,$buildWorkflowPath,$releaseWorkflowPath,$lifecycleModulePath,$receiptModulePath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required provenance integration file is missing: $path" }
}
$installer = Get-Content -LiteralPath $installerPath -Raw
$build = Get-Content -LiteralPath $buildWorkflowPath -Raw
$launcherPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/install.bat'
$setupPath = Join-Path $repoRoot 'MicBridgeAPO/MicBridgeAPO/setup.ps1'
if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $setupPath -PathType Leaf)) { throw 'Application setup launcher or setup script is missing.' }
$launcher = Get-Content -LiteralPath $launcherPath -Raw
$setup = Get-Content -LiteralPath $setupPath -Raw
if ($launcher -notmatch '(?i)-ExecutionPolicy AllSigned' -or
    $launcher -notmatch '(?i)%~dp0install[.]ps1' -or
    $launcher -notmatch '(?i)-PublisherSignatureVerified' -or
    $launcher -notmatch '(?i)-ApplicationSetupOnly' -or
    $launcher -notmatch '(?is)independently verified the publisher' -or
    $launcher -match '(?i)-ExecutionPolicy Bypass') {
    throw "FAIL: the application setup launcher must require manual publisher confirmation and enter through the package-rooted AllSigned install.ps1 trust gate."
}
$uiSetupIndex = $installer.IndexOf('if ($ApplicationSetupOnly)',[StringComparison]::Ordinal)
$uiSetupScriptIndex = $installer.IndexOf("$setupScript = Join-Path $PSScriptRoot 'setup.ps1'",[StringComparison]::Ordinal)
$uiSetupLaunchIndex = $installer.IndexOf('$setupProcess = Start-Process -FilePath',[StringComparison]::Ordinal)
$uiSetupLeaseCloseIndex = $installer.IndexOf('Close-MBInstallProvenanceLeases -Verification $verifiedPackage',$uiSetupLaunchIndex)
if ($uiSetupIndex -le $manifestVerifyIndex -or $uiSetupScriptIndex -le $uiSetupIndex -or
    $uiSetupLaunchIndex -le $uiSetupScriptIndex -or $uiSetupLeaseCloseIndex -le $uiSetupLaunchIndex) {
    throw 'FAIL: UI-only setup must branch only after manifest verification, launch the verified setup script, and release pinned package leases afterward.'
}
foreach ($required in @(
    'Get-AuthenticodeSignature',
    '29BAC42BFC53F2586559A9B95D1FEEB658E8891A',
    'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369',
    'Test-MBInstallProvenanceManifest',
    'PackageFilesPinnedForUse',
    'MicBridge - الحالة.lnk',
    'MicBridge - اختيار الأجهزة.lnk',
    'MicBridgeUI.ps1',
    'MicBridgeDeviceManager.ps1',
    'MicrophoneRequired=''false''',
    'APOBinding=''not attempted'''
)) {
    if (-not $setup.Contains($required)) { throw "FAIL: standalone UI setup trust/shortcut invariant is missing: $required" }
}
if ($setup -notmatch '(?s)param\(\[switch\]\$PublisherSignatureVerified\).*?if \(-not \$PublisherSignatureVerified\)' -or
    $setup -match '(?i)ExecutionPolicy Bypass|Set-ItemProperty|New-ItemProperty|Restart-Service') {
    throw 'FAIL: standalone UI setup must require explicit publisher confirmation and must not mutate endpoint/Audio service configuration.'
}
$release = Get-Content -LiteralPath $releaseWorkflowPath -Raw

$manualTrustIndex = $installer.IndexOf('if (-not $PublisherSignatureVerified)',[StringComparison]::Ordinal)
$scriptSignatureIndex = $installer.IndexOf('Get-AuthenticodeSignature -FilePath $scriptFile.FullName',[StringComparison]::Ordinal)
$verifierImportIndex = $installer.IndexOf('Import-Module -Name $provenanceVerifier',[StringComparison]::Ordinal)
$manifestVerifyIndex = $installer.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevationIndex = $installer.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$elevatedWaitIndex = $installer.IndexOf('-Verb RunAs -ArgumentList $a -Wait -PassThru',[StringComparison]::Ordinal)
$diagnosticsIndex = $installer.IndexOf('# Establish operation-specific diagnostics',[StringComparison]::Ordinal)
if ($manualTrustIndex -lt 0 -or $scriptSignatureIndex -le $manualTrustIndex -or
    $verifierImportIndex -le $scriptSignatureIndex -or $manifestVerifyIndex -le $verifierImportIndex -or
    $elevationIndex -le $manifestVerifyIndex -or $elevatedWaitIndex -le $elevationIndex -or $diagnosticsIndex -le $manifestVerifyIndex) {
    throw 'FAIL: manual pinned-publisher confirmation, all script signatures, manifest verification, and pre-elevation ordering are not enforced.'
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
if (-not $installer.Contains('pending-file-cleanup.json')) { throw 'FAIL: installer must persist deferred cleanup records outside the transaction snapshot.' }
foreach ($required in @('Get-MBInstallerCleanupCandidate','ReparsePoint','OrdinalIgnoreCase','ExpectedSha256','Invoke-MBInstallerPendingFileCleanup')) {
    if (-not $moduleText.Contains($required)) { throw "FAIL: installer file lifecycle safety invariant is missing: $required" }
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
$receiptVerify = $installer.IndexOf('Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath -VerifyInstalledFiles',[StringComparison]::Ordinal)
$success = $installer.IndexOf("Write-InstallLog 'INFO' 'Installation completed successfully.'",[StringComparison]::Ordinal)
if ($receiptCreate -lt 0 -or $receiptVerify -le $receiptCreate -or $success -le $receiptVerify) {
    throw 'FAIL: transaction receipt must be created and independently verified before installation success.'
}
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
