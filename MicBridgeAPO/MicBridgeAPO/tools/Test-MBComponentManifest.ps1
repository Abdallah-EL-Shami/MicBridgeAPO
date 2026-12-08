$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
try { Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop }
catch {
    if($PSVersionTable.PSEdition -eq 'Desktop') { Add-Type -AssemblyName System.Security -ErrorAction Stop }
    else { throw }
}
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ComponentManifest.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeComponentManifest-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$rsa=[Security.Cryptography.RSA]::Create(2048)
$cert=$null
$verified=$null
try {
    $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new(
        [Security.Cryptography.X509Certificates.X500DistinguishedName]::new('CN=MicBridge Component Manifest CI'),
        $rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature,$true))
    $oids=[Security.Cryptography.OidCollection]::new()
    [void]$oids.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids,$true))
    $cert=$request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-2),[DateTimeOffset]::UtcNow.AddHours(1))
    $payload=Join-Path $root 'component.bin'
    [IO.File]::WriteAllBytes($payload,[byte[]](4,3,2,1))
    $manifest=[ordered]@{
        SchemaVersion=1;ProductId='MicBridgeAPO';ComponentId='MicBridgeAPO.Application'
        ProductVersion='0.0.0-ci';ComponentVersion='0.0.0-ci'
        ReleaseId=[guid]::NewGuid().ToString('D');ComponentTransactionId=[guid]::NewGuid().ToString('D')
        InstallTransactionId=[guid]::NewGuid().ToString('D')
        Files=@(@{RelativePath='component.bin';Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash})
        ComRegistrations=@()
    }
    $manifestPath=Join-Path $root 'application.component.json'
    $signaturePath=Join-Path $root 'application.component.p7s'
    $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$manifest) -Compress -Depth 8))
    [IO.File]::WriteAllBytes($manifestPath,$bytes)
    $cms=[Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($bytes),$false)
    $signer=[Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$cert)
    $cms.ComputeSignature($signer)
    [IO.File]::WriteAllBytes($signaturePath,$cms.Encode())
    [IO.File]::WriteAllBytes((Join-Path $root 'sibling-apo.bin'),[byte[]](8,8,8))
    $verified=Test-MBComponentManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.Application' -PinFiles
    $expectedManifestDigest=(Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
    $expectedSignatureDigest=(Get-FileHash -LiteralPath $signaturePath -Algorithm SHA256).Hash
    if(-not $verified.ComponentManifestVerified -or -not $verified.ComponentFilesVerified -or -not $verified.ComponentFilesPinned -or $verified.ComponentId -ne 'MicBridgeAPO.Application' -or $verified.InstallTransactionId -ne $manifest.InstallTransactionId -or $verified.VerifiedFiles.Count -ne 1 -or $verified.ManifestSha256 -ne $expectedManifestDigest -or $verified.SignatureSha256 -ne $expectedSignatureDigest -or $verified.OwnershipProven -or $verified.ComOwnershipProven -or $verified.IsExecutionAuthorized) {
        throw 'FAIL: valid application component manifest did not verify with the expected limited capability.'
    }
    Close-MBComponentManifestLeases -Verification $verified
    $verified=$null
    $wrongComponentRejected=$false
    try { Test-MBComponentManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.APO' | Out-Null }
    catch { $wrongComponentRejected=$_.Exception.Message -match 'component identity is invalid' }
    if(-not $wrongComponentRejected) { throw 'FAIL: application manifest was accepted as an APO component manifest.' }
    $original=[IO.File]::ReadAllText($manifestPath)
    $bad=$original -replace [regex]::Escape([string]$manifest.ReleaseId),'not-a-guid'
    [IO.File]::WriteAllText($manifestPath,$bad,[Text.UTF8Encoding]::new($false))
    $badReleaseRejected=$false
    try { Test-MBComponentManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.Application' | Out-Null }
    catch { $badReleaseRejected=$_.Exception.Message -match 'ReleaseId must be a non-empty GUID' }
    if(-not $badReleaseRejected) { throw 'FAIL: malformed ReleaseId was accepted.' }
    [IO.File]::WriteAllText($manifestPath,$original,[Text.UTF8Encoding]::new($false))
    $badInstallTransaction=$original -replace [regex]::Escape([string]$manifest.InstallTransactionId),'not-a-guid'
    [IO.File]::WriteAllText($manifestPath,$badInstallTransaction,[Text.UTF8Encoding]::new($false))
    $badInstallTransactionRejected=$false
    try { Test-MBComponentManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.Application' | Out-Null }
    catch { $badInstallTransactionRejected=$_.Exception.Message -match 'InstallTransactionId must be a non-empty GUID' }
    if(-not $badInstallTransactionRejected) { throw 'FAIL: malformed InstallTransactionId was accepted.' }
    Write-Output 'PASS: component identity and lineage fields are validated; signed component files are pinned; sibling files are not claimed; ownership and execution capabilities remain false.'
    Write-Output 'PASS: component manifest digest and signature digest are returned as stable receipt-binding values.'
}
finally {
    if($null -ne $verified) { try { Close-MBComponentManifestLeases -Verification $verified } catch { throw } }
    if($null -ne $cert) { $cert.Dispose() }
    $rsa.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
