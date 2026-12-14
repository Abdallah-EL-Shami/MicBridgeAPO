$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
try { Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop } catch { if($PSVersionTable.PSEdition -eq 'Desktop') { Add-Type -AssemblyName System.Security -ErrorAction Stop } else { throw } }
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ComponentManifestPublisher.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ComponentManifest.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeComponentPublisher-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$rsa=[Security.Cryptography.RSA]::Create(2048); $cert=$null
try {
    $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new([Security.Cryptography.X509Certificates.X500DistinguishedName]::new('CN=MicBridge Component Publisher CI'),$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature,$true))
    $oids=[Security.Cryptography.OidCollection]::new(); [void]$oids.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids,$true))
    $cert=$request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-2),[DateTimeOffset]::UtcNow.AddHours(1))
    [IO.File]::WriteAllBytes((Join-Path $root 'app.bin'),[byte[]](1,2,3)); [IO.File]::WriteAllBytes((Join-Path $root 'apo.bin'),[byte[]](4,5,6))
    [void](New-Item -ItemType Directory -Path (Join-Path $root 'nested'))
    [IO.File]::WriteAllBytes((Join-Path $root 'nested/app-nested.bin'),[byte[]](8,7,6))
    $release=[guid]::NewGuid(); $install=[guid]::NewGuid()
    $app=New-MBComponentManifest -PackageRoot $root -ComponentId 'MicBridgeAPO.Application' -RelativePaths @('app.bin','nested\app-nested.bin') -ProductVersion 'test' -ComponentVersion 'app-test' -ReleaseId $release -InstallTransactionId $install -SigningCertificate $cert
    $apo=New-MBComponentManifest -PackageRoot $root -ComponentId 'MicBridgeAPO.APO' -RelativePaths @('apo.bin') -ProductVersion 'test' -ComponentVersion 'apo-test' -ReleaseId $release -InstallTransactionId $install -SigningCertificate $cert
    # Application-only payload changes must not rewrite or invalidate APO provenance.
    $apoManifestBefore=(Get-FileHash -LiteralPath $apo.ManifestPath -Algorithm SHA256).Hash
    $apoSignatureBefore=(Get-FileHash -LiteralPath $apo.SignaturePath -Algorithm SHA256).Hash
    $appOriginal=[IO.File]::ReadAllBytes((Join-Path $root 'app.bin'))
    try {
        [IO.File]::WriteAllBytes((Join-Path $root 'app.bin'),[byte[]](6,6,6,6))
        $apoManifestAfter=(Get-FileHash -LiteralPath $apo.ManifestPath -Algorithm SHA256).Hash
        $apoSignatureAfter=(Get-FileHash -LiteralPath $apo.SignaturePath -Algorithm SHA256).Hash
        if($apoManifestBefore -ne $apoManifestAfter -or $apoSignatureBefore -ne $apoSignatureAfter) {
            throw 'Application-only payload change modified the APO component manifest or signature.'
        }
        $apoAfterApplicationChange=Test-MBComponentManifest -ManifestPath $apo.ManifestPath -SignaturePath $apo.SignaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.APO'
        if(-not $apoAfterApplicationChange.ComponentManifestVerified -or -not $apoAfterApplicationChange.ComponentFilesVerified -or $apoAfterApplicationChange.ComponentId -ne 'MicBridgeAPO.APO') {
            throw 'APO component provenance did not remain independently verifiable after an application-only payload change.'
        }
    } finally {
        [IO.File]::WriteAllBytes((Join-Path $root 'app.bin'),$appOriginal)
        [Array]::Clear($appOriginal,0,$appOriginal.Length)
    }
    # Prove component-scoped verification tolerates sibling changes and unrelated files.
    [IO.File]::WriteAllBytes((Join-Path $root 'unowned-extra.bin'),[byte[]](9,9,9))
    [IO.File]::WriteAllBytes((Join-Path $root 'apo.bin'),[byte[]](7,7,7))
    $appScope=Test-MBComponentManifest -ManifestPath $app.ManifestPath -SignaturePath $app.SignaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId 'MicBridgeAPO.Application'
    if(-not $appScope.ComponentManifestVerified -or -not $appScope.ComponentFilesVerified -or $appScope.VerifiedFiles.Count -ne 2 -or @($appScope.VerifiedFiles | Where-Object { $_.RelativePath -ceq 'nested/app-nested.bin' }).Count -ne 1) { throw 'Application component scope was affected by an APO sibling change or unrelated extra file.' }
    [IO.File]::WriteAllBytes((Join-Path $root 'apo.bin'),[byte[]](4,5,6))
    foreach($entry in @(@{Result=$app;Id='MicBridgeAPO.Application'},@{Result=$apo;Id='MicBridgeAPO.APO'})) {
        $verified=Test-MBComponentManifest -ManifestPath $entry.Result.ManifestPath -SignaturePath $entry.Result.SignaturePath -InstallDirectory $root -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedComponentId $entry.Id
        if(-not $verified.ComponentManifestVerified -or -not $verified.ComponentFilesVerified -or $verified.ReleaseId -ne $release.ToString('D') -or $verified.InstallTransactionId -ne $install.ToString('D') -or $verified.OwnershipProven -or $verified.IsExecutionAuthorized) { throw ('Generated component manifest failed verification: '+$entry.Id) }
    }
    if($app.ComponentTransactionId -eq $apo.ComponentTransactionId -or $app.ReleaseId -ne $apo.ReleaseId -or $app.InstallTransactionId -ne $apo.InstallTransactionId) { throw 'Component transaction identities or shared release lineage are invalid.' }
    $traversalRejected=$false; try { New-MBComponentManifest -PackageRoot $root -ComponentId 'MicBridgeAPO.Application' -RelativePaths @('../apo.bin') -ProductVersion 'test' -ComponentVersion 'bad' -ReleaseId $release -InstallTransactionId $install -SigningCertificate $cert | Out-Null } catch { $traversalRejected=$true }
    if(-not $traversalRejected) { throw 'Publisher accepted a path traversal.' }
    Write-Output 'PASS: application and APO component manifests are independently signed, share release/install lineage, and verify against their own component file scopes.'
} finally { if($null -ne $cert) { $cert.Dispose() }; $rsa.Dispose(); Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
