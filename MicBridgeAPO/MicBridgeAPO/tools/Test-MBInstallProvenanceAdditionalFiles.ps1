$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
try { Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop }
catch {
    if ($PSVersionTable.PSEdition -eq 'Desktop') { Add-Type -AssemblyName System.Security -ErrorAction Stop }
    else { throw }
}
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallProvenanceManifest.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeAdditionalFiles-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$rsa=[Security.Cryptography.RSA]::Create(2048)
$cert=$null
$verification=$null
try {
    $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new(
        [Security.Cryptography.X509Certificates.X500DistinguishedName]::new('CN=MicBridge Additional Files CI Signer'),
        $rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature,$true))
    $oids=[Security.Cryptography.OidCollection]::new()
    [void]$oids.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids,$true))
    $cert=$request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-2),[DateTimeOffset]::UtcNow.AddHours(1))
    $payload=Join-Path $root 'component.bin'
    [IO.File]::WriteAllBytes($payload,[byte[]](2,4,6,8))
    $expectedHash=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash
    $manifest=[ordered]@{SchemaVersion=1;ProductId='MicBridgeAPO';ProductVersion='0.0.0-ci';InstallTransactionId=[guid]::NewGuid().ToString();Files=@(@{RelativePath='component.bin';Sha256=$expectedHash});ComRegistrations=@()}
    $manifestPath=Join-Path $root 'install-manifest.json'
    $signaturePath=Join-Path $root 'install-manifest.p7s'
    $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$manifest) -Compress -Depth 8))
    [IO.File]::WriteAllBytes($manifestPath,$bytes)
    $cms=[Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($bytes),$false)
    $signer=[Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$cert)
    $cms.ComputeSignature($signer)
    [IO.File]::WriteAllBytes($signaturePath,$cms.Encode())
    $additional=Join-Path $root 'other-component.bin'
    [IO.File]::WriteAllBytes($additional,[byte[]](1,1,2,3))
    $strictRejected=$false
    try { Test-MBInstallProvenanceManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null }
    catch { $strictRejected=$_.Exception.Message -match 'file set differs|unlisted file' }
    if(-not $strictRejected) { throw 'FAIL: strict legacy mode accepted an unlisted file.' }
    $verification=Test-MBInstallProvenanceManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -AllowAdditionalFiles -PinFiles
    if(-not $verification.ManifestVerified -or -not $verification.FileProvenanceVerified -or -not $verification.AdditionalFilesAllowed -or -not $verification.PackageFilesPinnedForUse -or $verification.VerifiedFiles.Count -ne 1 -or $verification.VerifiedFiles[0].RelativePath -ne 'component.bin' -or -not $verification.VerifiedFiles[0].LeaseResult.FinalHandleValidationPassed -or -not $verification.VerifiedFiles[0].LeaseResult.Lease.IsOpen) {
        throw 'FAIL: opt-in mode did not preserve signed-file verification and pinning boundaries.'
    }
    Close-MBInstallProvenanceLeases -Verification $verification
    $verification=$null
    [IO.File]::WriteAllBytes($payload,[byte[]](9,9,9,9))
    $tamperRejected=$false
    try { Test-MBInstallProvenanceManifest -ManifestPath $manifestPath -SignaturePath $signaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -AllowAdditionalFiles | Out-Null }
    catch { $tamperRejected=$_.Exception.Message -match 'file hash mismatch' }
    if(-not $tamperRejected) { throw 'FAIL: opt-in mode accepted a modified signed component file.' }
    Write-Output 'PASS: strict mode rejects additional files; opt-in mode accepts them while verifying and pinning every signed file; tampered signed files remain rejected.'
}
finally {
    if($null -ne $verification) { try { Close-MBInstallProvenanceLeases -Verification $verification } catch {} }
    if($null -ne $cert) { $cert.Dispose() }
    $rsa.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
