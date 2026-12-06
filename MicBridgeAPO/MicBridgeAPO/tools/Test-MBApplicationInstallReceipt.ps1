$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot 'MicBridge.ApplicationInstallReceipt.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { throw 'Application installation receipt module is missing.' }
Import-Module -Name $modulePath -Force -ErrorAction Stop

$testCertificate = $null
$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridge-ApplicationReceipt-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root -Force)
try {
    $payloadFile = Join-Path $root 'MicBridgeUI.ps1'
    $manifestFile = Join-Path $root 'install-manifest.json'
    $signatureFile = Join-Path $root 'install-manifest.p7s'
    $receiptFile = Join-Path $root 'application-install.receipt'
    [IO.File]::WriteAllText($payloadFile,'Write-Output "MicBridge"',[Text.UTF8Encoding]::new($false))
    $manifestId = [guid]::NewGuid()
    $manifest = [ordered]@{
        SchemaVersion=1
        ProductId='MicBridgeAPO'
        ProductVersion='0.0.0-ci'
        InstallTransactionId=$manifestId.ToString('D')
        Files=@()
    }
    [IO.File]::WriteAllText($manifestFile,(ConvertTo-Json -InputObject ([pscustomobject]$manifest) -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $testCertificate = New-SelfSignedCertificate -Subject ('CN=MicBridge CI Receipt ' + [guid]::NewGuid().ToString('N')) -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 2048 -KeyUsage DigitalSignature -Type CodeSigningCert -NotAfter ([DateTime]::Now.AddDays(2))
    if ($null -eq $testCertificate -or -not $testCertificate.HasPrivateKey) { throw 'Could not create an ephemeral CI signing certificate.' }
    $signerThumbprint = $testCertificate.Thumbprint
    $manifestBytesForSignature = [IO.File]::ReadAllBytes($manifestFile)
    $cms = [Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($manifestBytesForSignature),$false)
    $cmsSigner = [Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$testCertificate)
    $cmsSigner.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
    $cmsSigner.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1')
    $cms.ComputeSignature($cmsSigner)
    [IO.File]::WriteAllBytes($signatureFile,$cms.Encode())
    [Array]::Clear($manifestBytesForSignature,0,$manifestBytesForSignature.Length)
    $files = @(
        @{RelativePath='MicBridgeUI.ps1';Sha256=(Get-FileHash -LiteralPath $payloadFile -Algorithm SHA256).Hash},
        @{RelativePath='install-manifest.json';Sha256=(Get-FileHash -LiteralPath $manifestFile -Algorithm SHA256).Hash},
        @{RelativePath='install-manifest.p7s';Sha256=(Get-FileHash -LiteralPath $signatureFile -Algorithm SHA256).Hash}
    )
    $manifestHash = [string]$files[1].Sha256
    $created = New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files
    if (-not $created.Created -or $created.OwnershipProven -or $created.ComOwnershipProven -or $created.IsExecutionAuthorized) {
        throw 'FAIL: application receipt creation returned unsafe ownership or execution claims.'
    }

    $wrongSignerRejected = $false
    try {
        New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint ('0' * 40) -ReleaseManifestTransactionId $manifestId -InstalledFiles $files | Out-Null
    } catch { $wrongSignerRejected = $_.Exception.Message -match 'signer does not match' }
    if (-not $wrongSignerRejected) { throw 'FAIL: application receipt accepted a signer thumbprint that differs from the signed manifest CMS signer.' }

    $wrongManifestHashRejected = $false
    try {
        New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A' * 64) -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files | Out-Null
    } catch { $wrongManifestHashRejected = $_.Exception.Message -match 'manifest digest differs' }
    if (-not $wrongManifestHashRejected) { throw 'FAIL: application receipt accepted a manifest digest that differs from the installed signed manifest.' }
    $verified = Test-MBApplicationInstallReceipt -ReceiptPath $receiptFile -ExpectedInstallRoot $root -ExpectedReleaseManifestSha256 $manifestHash -ExpectedSignerThumbprint $signerThumbprint -VerifyInstalledFiles
    if (-not $verified.ReceiptIntegrityVerified -or -not $verified.MachineBound -or -not $verified.InstalledFilesVerified -or $verified.InstalledFiles.Count -ne 3) {
        throw 'FAIL: application receipt did not verify all signed payload records.'
    }
    $overwriteRejected = $false
    try { New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files | Out-Null }
    catch { $overwriteRejected = $_.Exception.Message -match 'already exists' }
    if (-not $overwriteRejected) { throw 'FAIL: application receipt overwrote existing installation history.' }

    # A legacy or foreign receipt at the canonical path is a hard conflict, not permission to replace history.
    $legacyReceiptBackup = Join-Path $root 'legacy-application-install.receipt'
    $legacyReceiptMarker = [Text.Encoding]::UTF8.GetBytes('legacy-receipt-must-be-preserved')
    [IO.File]::Move($receiptFile,$legacyReceiptBackup)
    try {
        [IO.File]::WriteAllBytes($receiptFile,$legacyReceiptMarker)
        $legacyConflictRejected = $false
        try {
            New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files | Out-Null
        } catch { $legacyConflictRejected = $_.Exception.Message -match 'already exists' }
        $legacyReceiptPreserved = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptFile)) -ceq [Convert]::ToBase64String($legacyReceiptMarker)
        if (-not $legacyConflictRejected -or -not $legacyReceiptPreserved) { throw 'FAIL: pre-existing legacy application receipt was replaced or altered.' }
    } finally {
        if (Test-Path -LiteralPath $receiptFile) { Remove-Item -LiteralPath $receiptFile -Force -ErrorAction Stop }
        if (Test-Path -LiteralPath $legacyReceiptBackup) { [IO.File]::Move($legacyReceiptBackup,$receiptFile) }
    }

    [IO.File]::WriteAllText($payloadFile,'tampered',[Text.UTF8Encoding]::new($false))
    $fileTamperRejected = $false
    try { Test-MBApplicationInstallReceipt -ReceiptPath $receiptFile -ExpectedInstallRoot $root -VerifyInstalledFiles | Out-Null }
    catch { $fileTamperRejected = $_.Exception.Message -match 'hash mismatch' }
    if (-not $fileTamperRejected) { throw 'FAIL: modified application payload passed receipt verification.' }

    $traversalRejected = $false
    try {
        New-MBApplicationInstallReceipt -ReceiptPath (Join-Path $root 'application-install.receipt') -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles @(@{RelativePath='../outside';Sha256=('A'*64)},$files[1],$files[2]) | Out-Null
    } catch { $traversalRejected = $_.Exception.Message -match 'unsafe relative path' }
    if (-not $traversalRejected) { throw 'FAIL: application receipt accepted a path traversal entry.' }

    $outsideRejected = $false
    try {
        New-MBApplicationInstallReceipt -ReceiptPath (Join-Path ([IO.Path]::GetTempPath()) 'outside-application-install.receipt') -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files | Out-Null
    } catch { $outsideRejected = $_.Exception.Message -match 'inside the install root' }
    if (-not $outsideRejected) { throw 'FAIL: application receipt was allowed outside the single install root.' }

    Write-Host 'PASS: machine-bound application receipt, manifest/signature binding, atomic no-overwrite creation, tamper detection, path traversal rejection, and install-root confinement.'
    # Static cross-receipt boundary: application setup must fail closed before
    # publishing shared files whenever an APO transaction receipt is present.
    $installerPath = Join-Path $PSScriptRoot '..\\install.ps1'
    $installer = [IO.File]::ReadAllText((Resolve-Path $installerPath).Path)
    $appSetupStart = $installer.IndexOf('if ($InstallApplication) {',[StringComparison]::Ordinal)
    $receiptGuard = $installer.IndexOf('Get-ChildItem -LiteralPath $dataDir -File -Filter ''install-transaction-*.receipt''',[StringComparison]::Ordinal)
    $publishCall = $installer.IndexOf('New-MBApplicationFileTransaction -SourceDirectory $PSScriptRoot',[StringComparison]::Ordinal)
    if ($appSetupStart -lt 0 -or $receiptGuard -le $appSetupStart -or $publishCall -le $receiptGuard -or
        $installer.IndexOf('ApplicationSetup.APOReceiptConflict',$receiptGuard,[StringComparison]::Ordinal) -lt $receiptGuard) {
        throw 'FAIL: application setup must detect APO transaction receipts and block before publishing shared application/APO files.'
    }
    $apoDiagnosticsStart = $installer.IndexOf('# Initialize operation-specific diagnostics',[StringComparison]::Ordinal)
    if ($apoDiagnosticsStart -le $appSetupStart) {
        throw 'FAIL: could not isolate the application setup block from the APO installer diagnostics.'
    }
    $applicationSetupBlock = $installer.Substring($appSetupStart,$apoDiagnosticsStart - $appSetupStart)
    if ($applicationSetupBlock -notmatch [regex]::Escape("'ApplicationSetup.log'") -or
        $applicationSetupBlock -notmatch [regex]::Escape("'MicBridgeAPO-ApplicationSetup.log'") -or
        $applicationSetupBlock -match [regex]::Escape("'Install.log'") -or
        $applicationSetupBlock -match [regex]::Escape("'MicBridgeAPO-Install.log'")) {
        throw 'FAIL: application setup diagnostics must use separate ProgramData/TEMP logs and not append to APO installer logs.'
    }

    Write-Host 'PASS: application receipt never claims APO/COM ownership or execution authorization.'
} finally {
    Remove-Module MicBridge.ApplicationInstallReceipt -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    if ($testCertificate) {
        Remove-Item -LiteralPath ('Cert:\CurrentUser\My\' + $testCertificate.Thumbprint) -Force -ErrorAction SilentlyContinue
    }
}
