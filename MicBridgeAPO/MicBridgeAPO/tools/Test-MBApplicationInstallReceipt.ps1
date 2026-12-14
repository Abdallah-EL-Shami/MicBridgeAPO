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
        ReleaseId=([guid]::NewGuid().ToString('D'))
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
    $componentManifestFile = Join-Path $root 'application.component.json'
    $componentSignatureFile = Join-Path $root 'application.component.p7s'
    $componentManifest = [ordered]@{
        SchemaVersion=1; ProductId='MicBridgeAPO'; ComponentId='MicBridgeAPO.Application'
        ProductVersion='0.0.0-ci'; ComponentVersion='0.0.0-ci'
        ReleaseId=$manifest.ReleaseId; ComponentTransactionId=[guid]::NewGuid().ToString('D')
        InstallTransactionId=$manifestId.ToString('D')
        Files=@(@{RelativePath='MicBridgeUI.ps1';Sha256=(Get-FileHash -LiteralPath $payloadFile -Algorithm SHA256).Hash})
        ComRegistrations=@()
    }
    $componentBytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$componentManifest) -Depth 8 -Compress))
    [IO.File]::WriteAllBytes($componentManifestFile,$componentBytes)
    $componentCms = [Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($componentBytes),$false)
    $componentSigner = [Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$testCertificate)
    $componentSigner.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
    $componentCms.ComputeSignature($componentSigner)
    [IO.File]::WriteAllBytes($componentSignatureFile,$componentCms.Encode())
    [Array]::Clear($componentBytes,0,$componentBytes.Length)
    $files += @{RelativePath='application.component.json';Sha256=(Get-FileHash -LiteralPath $componentManifestFile -Algorithm SHA256).Hash}
    $files += @{RelativePath='application.component.p7s';Sha256=(Get-FileHash -LiteralPath $componentSignatureFile -Algorithm SHA256).Hash}
    $componentBinding = [pscustomobject]@{
        ManifestRelativePath='application.component.json'; SignatureRelativePath='application.component.p7s'
        ComponentId='MicBridgeAPO.Application'; ReleaseId=$componentManifest.ReleaseId
        ComponentTransactionId=$componentManifest.ComponentTransactionId; ComponentVersion=$componentManifest.ComponentVersion
        ProductVersion='0.0.0-ci'; ManifestSha256=$files[-2].Sha256; SignatureSha256=$files[-1].Sha256
        SignerThumbprint=$signerThumbprint
    }
    $manifestHash = [string]$files[1].Sha256
    $created = New-MBApplicationInstallReceipt -ReceiptPath $receiptFile -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files -ComponentManifestBinding $componentBinding
    if (-not $created.Created -or $created.SchemaVersion -ne 2 -or -not $created.ComponentManifestBindingVerified -or $created.OwnershipProven -or $created.ComOwnershipProven -or $created.IsExecutionAuthorized) {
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
    if (-not $verified.ReceiptIntegrityVerified -or -not $verified.MachineBound -or $verified.SchemaVersion -ne 2 -or -not $verified.ComponentManifestBindingVerified -or -not $verified.InstalledFilesVerified -or $verified.InstalledFiles.Count -ne 5) {
        throw 'FAIL: application receipt did not verify all signed payload records.'
    }
    $legacyRoot = Join-Path $root 'legacy-schema1'
    [void](New-Item -ItemType Directory -Path $legacyRoot -Force)
    Copy-Item -LiteralPath $payloadFile -Destination (Join-Path $legacyRoot 'MicBridgeUI.ps1')
    Copy-Item -LiteralPath $manifestFile -Destination (Join-Path $legacyRoot 'install-manifest.json')
    Copy-Item -LiteralPath $signatureFile -Destination (Join-Path $legacyRoot 'install-manifest.p7s')
    $legacyReceipt = Join-Path $legacyRoot 'application-install.receipt'
    $legacyFiles = @(
        @{RelativePath='MicBridgeUI.ps1';Sha256=(Get-FileHash -LiteralPath (Join-Path $legacyRoot 'MicBridgeUI.ps1') -Algorithm SHA256).Hash},
        @{RelativePath='install-manifest.json';Sha256=(Get-FileHash -LiteralPath (Join-Path $legacyRoot 'install-manifest.json') -Algorithm SHA256).Hash},
        @{RelativePath='install-manifest.p7s';Sha256=(Get-FileHash -LiteralPath (Join-Path $legacyRoot 'install-manifest.p7s') -Algorithm SHA256).Hash}
    )
    $legacyCreated = New-MBApplicationInstallReceipt -ReceiptPath $legacyReceipt -InstallRoot $legacyRoot -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $legacyFiles
    $legacyVerified = Test-MBApplicationInstallReceipt -ReceiptPath $legacyReceipt -ExpectedInstallRoot $legacyRoot -VerifyInstalledFiles
    if(-not $legacyCreated.Created -or $legacyCreated.SchemaVersion -ne 1 -or $legacyCreated.ComponentManifestBindingVerified -or -not $legacyVerified.ReceiptIntegrityVerified -or $legacyVerified.SchemaVersion -ne 1 -or $legacyVerified.ComponentManifestBindingVerified) {
        throw 'FAIL: legacy Schema 1 application receipt compatibility regressed.'
    }

    # Exercise the real receipt-index lifecycle with independently verified Schema 2 receipts.
    $indexModule = Join-Path $PSScriptRoot 'MicBridge.ApplicationReceiptIndex.psm1'
    if (-not (Test-Path -LiteralPath $indexModule -PathType Leaf)) { throw 'Application receipt index module is missing.' }
    Import-Module -Name $indexModule -Force -ErrorAction Stop
    $indexedProgramData = Join-Path (Join-Path $root 'ProgramData') 'MicBridgeAPO'
    $indexedStore = Join-Path $indexedProgramData 'ApplicationReceipts'
    [void](New-Item -ItemType Directory -Path $indexedProgramData -Force)
    $indexInitialized = Initialize-MBApplicationReceiptIndexStore -StoreRoot $indexedStore
    if (-not $indexInitialized.Initialized) { throw 'FAIL: application receipt index store did not initialize.' }

    $indexedTransactionId = [guid]::NewGuid()
    $indexedSlot = New-MBApplicationReceiptIndexSlot -StoreRoot $indexedStore -ApplicationTransactionId $indexedTransactionId
    $indexedReceipt = $indexedSlot.ReceiptPath
    $indexedCreated = New-MBApplicationInstallReceipt -ReceiptPath $indexedReceipt -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files -ComponentManifestBinding $componentBinding -ApplicationTransactionId $indexedTransactionId -IndexedReceipt
    $indexedVerified = Test-MBApplicationInstallReceipt -ReceiptPath $indexedReceipt -ExpectedInstallRoot $root -ExpectedReleaseManifestSha256 $manifestHash -ExpectedSignerThumbprint $signerThumbprint -VerifyInstalledFiles -IndexedReceipt
    if (-not $indexedCreated.Created -or $indexedCreated.ApplicationTransactionId -ne $indexedTransactionId.ToString('D') -or -not $indexedVerified.ReceiptIntegrityVerified -or -not $indexedVerified.MachineBound -or -not $indexedVerified.ComponentManifestBindingVerified -or -not $indexedVerified.InstalledFilesVerified -or [string]$indexedVerified.ComponentReleaseId -ne [string]$manifest.ReleaseId -or [string]::IsNullOrWhiteSpace([string]$indexedVerified.ComponentTransactionId)) {
        throw 'FAIL: indexed Schema 2 application receipt did not pass path-bound semantic verification.'
    }
    $indexedReceiptBytes = [IO.File]::ReadAllBytes($indexedReceipt)
    try {
        $indexedReceiptHash = (Get-FileHash -LiteralPath $indexedReceipt -Algorithm SHA256).Hash
        $releaseId = [guid]::Parse([string]$manifest.ReleaseId)
        $firstPointerPayload = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath $indexedSlot.ReceiptRelativePath -ReceiptSha256 $indexedReceiptHash -ApplicationTransactionId $indexedTransactionId -ReleaseId $releaseId -Generation 1
        $firstPointer = Write-MBApplicationReceiptIndexPointer -StoreRoot $indexedStore -Payload $firstPointerPayload
        if (-not $firstPointer.Published -or $firstPointer.Generation -ne 1) { throw 'FAIL: first semantically verified application receipt pointer was not published.' }
    } finally { [Array]::Clear($indexedReceiptBytes,0,$indexedReceiptBytes.Length) }
    $activeFirst = Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $indexedStore
    try {
        if (-not $activeFirst.Found -or $activeFirst.ReceiptPath -ne $indexedReceipt -or $activeFirst.Generation -ne 1 -or $activeFirst.ApplicationTransactionId -ne $indexedTransactionId.ToString('D')) {
            throw 'FAIL: active index did not resolve the first verified application receipt.'
        }
        $activeFirstVerified = Test-MBApplicationInstallReceipt -ReceiptPath $activeFirst.ReceiptPath -ExpectedInstallRoot $root -ExpectedReleaseManifestSha256 $manifestHash -ExpectedSignerThumbprint $signerThumbprint -VerifyInstalledFiles -IndexedReceipt
        if (-not $activeFirstVerified.ReceiptIntegrityVerified -or -not $activeFirstVerified.ComponentManifestBindingVerified) {
            throw 'FAIL: active indexed receipt did not pass independent semantic verification.'
        }
    } finally { [Array]::Clear($activeFirst.ReceiptBytes,0,$activeFirst.ReceiptBytes.Length) }

    # A later application transaction gets a new immutable slot and advances the pointer;
    # the previous receipt remains byte-for-byte preserved as history.
    $oldIndexedReceiptHash = (Get-FileHash -LiteralPath $indexedReceipt -Algorithm SHA256).Hash
    $nextIndexedTransactionId = [guid]::NewGuid()
    $nextIndexedSlot = New-MBApplicationReceiptIndexSlot -StoreRoot $indexedStore -ApplicationTransactionId $nextIndexedTransactionId
    $nextIndexedCreated = New-MBApplicationInstallReceipt -ReceiptPath $nextIndexedSlot.ReceiptPath -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 $manifestHash -SignerThumbprint $signerThumbprint -ReleaseManifestTransactionId $manifestId -InstalledFiles $files -ComponentManifestBinding $componentBinding -ApplicationTransactionId $nextIndexedTransactionId -IndexedReceipt
    $nextIndexedVerified = Test-MBApplicationInstallReceipt -ReceiptPath $nextIndexedSlot.ReceiptPath -ExpectedInstallRoot $root -ExpectedReleaseManifestSha256 $manifestHash -ExpectedSignerThumbprint $signerThumbprint -VerifyInstalledFiles -IndexedReceipt
    if (-not $nextIndexedCreated.Created -or -not $nextIndexedVerified.ReceiptIntegrityVerified -or -not $nextIndexedVerified.ComponentManifestBindingVerified) {
        throw 'FAIL: second application transaction did not create an independently verified immutable receipt.'
    }
    $nextIndexedHash = (Get-FileHash -LiteralPath $nextIndexedSlot.ReceiptPath -Algorithm SHA256).Hash
    $secondPointerPayload = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath $nextIndexedSlot.ReceiptRelativePath -ReceiptSha256 $nextIndexedHash -ApplicationTransactionId $nextIndexedTransactionId -ReleaseId $releaseId -Generation 2
    $secondPointer = Write-MBApplicationReceiptIndexPointer -StoreRoot $indexedStore -Payload $secondPointerPayload
    if (-not $secondPointer.Published -or $secondPointer.Generation -ne 2) { throw 'FAIL: application receipt index did not advance to generation two.' }
    $activeSecond = Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $indexedStore
    try {
        if (-not $activeSecond.Found -or $activeSecond.ReceiptPath -ne $nextIndexedSlot.ReceiptPath -or $activeSecond.Generation -ne 2 -or $activeSecond.ApplicationTransactionId -ne $nextIndexedTransactionId.ToString('D')) {
            throw 'FAIL: active index did not resolve the second application receipt after advancement.'
        }
        $activeSecondVerified = Test-MBApplicationInstallReceipt -ReceiptPath $activeSecond.ReceiptPath -ExpectedInstallRoot $root -ExpectedReleaseManifestSha256 $manifestHash -ExpectedSignerThumbprint $signerThumbprint -VerifyInstalledFiles -IndexedReceipt
        if (-not $activeSecondVerified.ReceiptIntegrityVerified -or -not $activeSecondVerified.ComponentManifestBindingVerified) {
            throw 'FAIL: generation-two active receipt did not pass independent semantic verification.'
        }
    } finally { [Array]::Clear($activeSecond.ReceiptBytes,0,$activeSecond.ReceiptBytes.Length) }
    if (-not (Test-Path -LiteralPath $indexedReceipt -PathType Leaf) -or (Get-FileHash -LiteralPath $indexedReceipt -Algorithm SHA256).Hash -ne $oldIndexedReceiptHash) {
        throw 'FAIL: advancing the active pointer modified or removed the previous immutable application receipt.'
    }
    $misplacedIndexedRejected = $false
    $misplacedDirectory = Join-Path $indexedStore ([guid]::NewGuid().ToString('D'))
    [void](New-Item -ItemType Directory -Path $misplacedDirectory -Force)
    $misplacedReceipt = Join-Path $misplacedDirectory 'receipt.bin'
    Copy-Item -LiteralPath $indexedReceipt -Destination $misplacedReceipt
    try { Test-MBApplicationInstallReceipt -ReceiptPath $misplacedReceipt -ExpectedInstallRoot $root -IndexedReceipt | Out-Null }
    catch { $misplacedIndexedRejected = $true }
    if (-not $misplacedIndexedRejected) { throw 'FAIL: indexed receipt accepted under a different transaction directory.' }

    # The indexed store must have the complete ProgramData\\MicBridgeAPO ancestry.
    # A matching leaf name deeper in an unrelated tree is not an acceptable substitute.
    $wrongAncestorStore = Join-Path (Join-Path (Join-Path $root 'NotProgramData') 'MicBridgeAPO') 'ApplicationReceipts'
    $wrongAncestorDirectory = Join-Path $wrongAncestorStore $indexedTransactionId.ToString('D')
    [void](New-Item -ItemType Directory -Path $wrongAncestorDirectory -Force)
    $wrongAncestorReceipt = Join-Path $wrongAncestorDirectory 'receipt.bin'
    Copy-Item -LiteralPath $indexedReceipt -Destination $wrongAncestorReceipt
    $wrongAncestorRejected = $false
    try { Test-MBApplicationInstallReceipt -ReceiptPath $wrongAncestorReceipt -ExpectedInstallRoot $root -IndexedReceipt | Out-Null }
    catch { $wrongAncestorRejected = $_.Exception.Message -match 'must be stored under ProgramData' }
    if (-not $wrongAncestorRejected) { throw 'FAIL: indexed receipt accepted beneath a non-ProgramData ancestor.' }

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
