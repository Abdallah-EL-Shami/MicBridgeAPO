$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
try { Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop }
catch { if($PSVersionTable.PSEdition -eq 'Desktop') { Add-Type -AssemblyName System.Security -ErrorAction Stop } else { throw } }
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationComponentReceiptBinding.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdateCoordinator.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -Global -ErrorAction Stop
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeAppComponentBinding-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root)
$rsa=[Security.Cryptography.RSA]::Create(2048)
$cert=$null; $verified=$null
try {
    $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new([Security.Cryptography.X509Certificates.X500DistinguishedName]::new('CN=MicBridge App Component Binding CI'),$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature,$true))
    $oids=[Security.Cryptography.OidCollection]::new(); [void]$oids.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids,$true))
    $cert=$request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-2),[DateTimeOffset]::UtcNow.AddHours(1))
    $payload=Join-Path $root 'app.bin'; [IO.File]::WriteAllBytes($payload,[byte[]](1,2,3,4))
    $uiPayload=Join-Path $root 'ui.bin'; [IO.File]::WriteAllBytes($uiPayload,[byte[]](5,6,7,8))
    $manifestPath=Join-Path $root 'application.component.json'; $signaturePath=Join-Path $root 'application.component.p7s'
    $manifest=[ordered]@{SchemaVersion=1;ProductId='MicBridgeAPO';ComponentId='MicBridgeAPO.Application';ProductVersion='0.0.0-ci';ComponentVersion='0.0.0-ci';ReleaseId=[guid]::NewGuid().ToString('D');ComponentTransactionId=[guid]::NewGuid().ToString('D');InstallTransactionId=[guid]::NewGuid().ToString('D');Files=@(@{RelativePath='app.bin';Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash},@{RelativePath='ui.bin';Sha256=(Get-FileHash -LiteralPath $uiPayload -Algorithm SHA256).Hash});ComRegistrations=@()}
    $manifestBytes=[Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$manifest) -Depth 8 -Compress))
    [IO.File]::WriteAllBytes($manifestPath,$manifestBytes)
    $cms=[Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($manifestBytes),$false)
    $cmsSigner=[Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$cert)
    $cmsSigner.IncludeOption=[Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly; $cms.ComputeSignature($cmsSigner)
    [IO.File]::WriteAllBytes($signaturePath,$cms.Encode())
    $files=@(@{RelativePath='app.bin';Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash},@{RelativePath='application.component.json';Sha256=(Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash},@{RelativePath='application.component.p7s';Sha256=(Get-FileHash -LiteralPath $signaturePath -Algorithm SHA256).Hash},@{RelativePath='ui.bin';Sha256=(Get-FileHash -LiteralPath $uiPayload -Algorithm SHA256).Hash})
    $binding=[pscustomobject]@{ManifestRelativePath='application.component.json';SignatureRelativePath='application.component.p7s';ComponentId='MicBridgeAPO.Application';ReleaseId=$manifest.ReleaseId;ComponentTransactionId=$manifest.ComponentTransactionId;ComponentVersion=$manifest.ComponentVersion;ProductVersion=$manifest.ProductVersion;ManifestSha256=$files[1].Sha256;SignatureSha256=$files[2].Sha256;SignerThumbprint=$cert.Thumbprint}
    $verified=Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $binding -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) -PinFiles

    # Duplicate receipt records for a signed component path must not be accepted,
    # even when both records carry the same digest.
    $duplicateReceiptFiles=@($files) + @([pscustomobject]@{
        RelativePath='app.bin'
        Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash
    })
    $duplicateRejected=$false
    try {
        Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $binding -InstalledFiles $duplicateReceiptFiles -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null
    } catch {
        $duplicateRejected=$_.Exception.Message -match 'exactly one record for signed component file'
    }
    if(-not $duplicateRejected) {
        throw 'FAIL: duplicate application receipt records for a signed component file were accepted.'
    }

    # Windows paths are case-insensitive: a case-variant duplicate must also fail.
    $caseVariantReceiptFiles=@($files) + @([pscustomobject]@{
        RelativePath='APP.BIN'
        Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash
    })
    $caseVariantRejected=$false
    try {
        Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $binding -InstalledFiles $caseVariantReceiptFiles -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null
    } catch {
        $caseVariantRejected=$_.Exception.Message -match 'exactly one record for signed component file'
    }
    if(-not $caseVariantRejected) {
        throw 'FAIL: case-variant duplicate application receipt record was accepted on a Windows path.'
    }
    if(-not $verified.ComponentManifestVerified -or -not $verified.ComponentFilesVerified -or -not $verified.ComponentFilesPinned -or $verified.ComponentId -cne 'MicBridgeAPO.Application' -or $verified.OwnershipProven -or $verified.IsExecutionAuthorized) { throw 'FAIL: valid application component receipt binding was not verified with restricted capabilities.' }
    $apoReceiptFiles=@([pscustomobject]@{RelativePath='app.bin'},[pscustomobject]@{RelativePath='apo-only.bin'})
    $classified=Compare-MBApplicationUpdateFileSets -ApoReceiptFiles $apoReceiptFiles -ApplicationComponentFiles @($verified.VerifiedFiles)
    $classifiedByPath=@{}
    foreach($entry in $classified.ComponentFiles) { $classifiedByPath[[string]$entry.RelativePath]=$entry }
    if($classified.ComponentFiles.Count -ne 2 -or
       -not $classifiedByPath['app.bin'].ApoReceiptProtected -or
       $classifiedByPath['ui.bin'].ApoReceiptProtected -or
       $classifiedByPath['app.bin'].NotProtectedByApoReceipt -or
       -not $classifiedByPath['ui.bin'].NotProtectedByApoReceipt -or
       $classified.UnprotectedComponentCandidates.Count -ne 1 -or
       $classified.UnprotectedComponentCandidates[0] -cne 'ui.bin' -or
       @($classified.ComponentFiles | Where-Object { $_.UpdateEligible }).Count -ne 0 -or
       -not $classified.IsReadOnly -or
       $classified.OwnershipProven -or $classified.IsExecutionAuthorized) {
        throw 'FAIL: signed application component file set was not reconciled against APO receipt paths with fail-closed update eligibility.'
    }



    $receiptStore=Join-Path $root 'apo-receipt-store'
    [void](New-Item -ItemType Directory -Path $receiptStore)
    $receiptPath=Join-Path $receiptStore 'install-transaction-ci.receipt'
    $appHash=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash
    $createdReceipt=New-MBInstallTransactionReceipt -ReceiptPath $receiptPath -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint ('B'*40) -InstalledFiles @([pscustomobject]@{RelativePath='app.bin';Sha256=$appHash}) -ReleaseManifestTransactionId ([guid]::NewGuid())
    if(-not $createdReceipt.Created) { throw 'FAIL: could not create temporary machine-bound APO receipt fixture.' }

    $beforeHashes=@{}
    foreach($name in @('app.bin','ui.bin','application.component.json','application.component.p7s')) {
        $beforeHashes[$name]=(Get-FileHash -LiteralPath (Join-Path $root $name) -Algorithm SHA256).Hash
    }
    $beforeHashes['apo-receipt']=(Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
    $plan=New-MBApplicationUpdateReadOnlyPlan -ExpectedInstallRoot $root -ComponentVerification $verified -ApoReceiptPaths @($receiptPath)
    if($plan.Status -cne 'ProtectedFileConflict' -or
       $plan.CandidateFiles.Count -ne 1 -or $plan.CandidateFiles[0] -cne 'ui.bin' -or
       $plan.ProtectedComponentFiles.Count -ne 1 -or $plan.ProtectedComponentFiles[0] -cne 'app.bin' -or
       $plan.UpdateEligible -or -not $plan.IsReadOnly -or
       $plan.OwnershipProven -or $plan.ComOwnershipProven -or $plan.IsExecutionAuthorized) {
        throw 'FAIL: read-only update plan did not preserve an authenticated APO receipt path and fail-closed capabilities.'
    }
    foreach($name in @('app.bin','ui.bin','application.component.json','application.component.p7s')) {
        if((Get-FileHash -LiteralPath (Join-Path $root $name) -Algorithm SHA256).Hash -cne $beforeHashes[$name]) {
            throw "FAIL: read-only update plan modified fixture file $name."
        }
    }
    if((Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash -cne $beforeHashes['apo-receipt']) {
        throw 'FAIL: read-only update plan modified the authenticated APO receipt.'
    }

    # New-MBApplicationUpdateReadOnlyPlan imports the receipt module in its own scope.
    # Re-import globally after the plan so subsequent fixture creation commands remain visible.
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -Global -ErrorAction Stop

    # Multiple independently authenticated APO receipts contribute to one protected-path union.
    $secondReceiptPath=Join-Path $receiptStore 'install-transaction-ci-second.receipt'
    $uiHash=(Get-FileHash -LiteralPath $uiPayload -Algorithm SHA256).Hash
    $secondReceipt=New-MBInstallTransactionReceipt -ReceiptPath $secondReceiptPath -InstallRoot $root -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('E'*64) -SignerThumbprint ('F'*40) -InstalledFiles @([pscustomobject]@{RelativePath='ui.bin';Sha256=$uiHash}) -ReleaseManifestTransactionId ([guid]::NewGuid())
    if(-not $secondReceipt.Created) { throw 'FAIL: could not create the second temporary machine-bound APO receipt fixture.' }
    $firstReceiptHash=(Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
    $secondReceiptHash=(Get-FileHash -LiteralPath $secondReceiptPath -Algorithm SHA256).Hash
    $combinedPlan=New-MBApplicationUpdateReadOnlyPlan -ExpectedInstallRoot $root -ComponentVerification $verified -ApoReceiptPaths @($receiptPath,$secondReceiptPath)
    if($combinedPlan.Status -cne 'ProtectedFileConflict' -or
       $combinedPlan.ProtectedComponentFiles.Count -ne 2 -or
       $combinedPlan.ProtectedComponentFiles -notcontains 'app.bin' -or
       $combinedPlan.ProtectedComponentFiles -notcontains 'ui.bin' -or
       $combinedPlan.CandidateFiles.Count -ne 0 -or
       $combinedPlan.UpdateEligible -or -not $combinedPlan.IsReadOnly -or
       $combinedPlan.OwnershipProven -or $combinedPlan.ComOwnershipProven -or $combinedPlan.IsExecutionAuthorized) {
        throw 'FAIL: multiple authenticated APO receipts were not unioned into a protected file set with zero update candidates.'
    }
    if((Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash -cne $firstReceiptHash -or
       (Get-FileHash -LiteralPath $secondReceiptPath -Algorithm SHA256).Hash -cne $secondReceiptHash) {
        throw 'FAIL: multi-receipt read-only planning modified an authenticated APO receipt.'
    }

    # The coordinator must discover the complete current APO receipt set itself,
    # reconcile it with the verified application component, and remain read-only.
    $coordinated=New-MBApplicationUpdateCoordinationPlan -ExpectedInstallRoot $root -ProgramDataRoot $receiptStore -ComponentVerification $verified
    if($coordinated.Status -cne 'ProtectedFileConflict' -or
       $coordinated.PreflightStatus -cne 'Ambiguous' -or
       $coordinated.VerifiedApoReceiptCount -ne 2 -or
       $coordinated.ProtectedComponentFiles.Count -ne 2 -or
       $coordinated.CandidateFiles.Count -ne 0 -or
       $coordinated.UpdateEligible -or -not $coordinated.IsReadOnly -or
       $coordinated.OwnershipProven -or $coordinated.ComOwnershipProven -or
       $coordinated.IsExecutionAuthorized) {
        throw 'FAIL: read-only coordinator did not join verified preflight and the complete APO protected-file set.'
    }
    if((Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash -cne $firstReceiptHash -or
       (Get-FileHash -LiteralPath $secondReceiptPath -Algorithm SHA256).Hash -cne $secondReceiptHash) {
        throw 'FAIL: application update coordinator modified an APO receipt.'
    }
    foreach($name in @('app.bin','ui.bin','application.component.json','application.component.p7s')) {
        if((Get-FileHash -LiteralPath (Join-Path $root $name) -Algorithm SHA256).Hash -cne $beforeHashes[$name]) {
            throw "FAIL: application update coordinator modified component file $name."
        }
    }

    # The coordinator imports receipt dependencies in module scope. Restore the
    # fixture factory in this test's global scope before creating later fixtures.
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -Global -ErrorAction Stop

    $otherRoot=Join-Path $root 'other-install-root'
    [void](New-Item -ItemType Directory -Path $otherRoot)
    $otherPayload=Join-Path $otherRoot 'app.bin'
    [IO.File]::WriteAllBytes($otherPayload,[byte[]](9,8,7,6))
    $wrongRootReceipt=Join-Path $receiptStore 'wrong-root.receipt'
    [void](New-MBInstallTransactionReceipt -ReceiptPath $wrongRootReceipt -InstallRoot $otherRoot -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('C'*64) -SignerThumbprint ('D'*40) -InstalledFiles @([pscustomobject]@{RelativePath='app.bin';Sha256=(Get-FileHash -LiteralPath $otherPayload -Algorithm SHA256).Hash}) -ReleaseManifestTransactionId ([guid]::NewGuid()))
    $rejected=$false
    try { New-MBApplicationUpdateReadOnlyPlan -ExpectedInstallRoot $root -ComponentVerification $verified -ApoReceiptPaths @($wrongRootReceipt) | Out-Null } catch { $rejected=$true }
    if(-not $rejected) { throw 'FAIL: an authenticated APO receipt scoped to another install root was accepted.' }

    $invalidReceipt=Join-Path $receiptStore 'invalid.receipt'
    [IO.File]::WriteAllBytes($invalidReceipt,[byte[]](1,2,3,4,5))
    $rejected=$false
    try { New-MBApplicationUpdateReadOnlyPlan -ExpectedInstallRoot $root -ComponentVerification $verified -ApoReceiptPaths @($invalidReceipt) | Out-Null } catch { $rejected=$true }
    if(-not $rejected) { throw 'FAIL: an unauthenticated APO receipt file was accepted.' }

    # A single invalid member must invalidate the entire multi-receipt plan.
    $validReceiptHash=(Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
    $invalidReceiptHash=(Get-FileHash -LiteralPath $invalidReceipt -Algorithm SHA256).Hash
    $rejected=$false
    try {
        New-MBApplicationUpdateReadOnlyPlan -ExpectedInstallRoot $root -ComponentVerification $verified -ApoReceiptPaths @($receiptPath,$invalidReceipt) | Out-Null
    } catch {
        $rejected=$true
    }
    if(-not $rejected) { throw 'FAIL: a valid receipt caused an invalid receipt in the same set to be ignored.' }
    if((Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash -cne $validReceiptHash -or
       (Get-FileHash -LiteralPath $invalidReceipt -Algorithm SHA256).Hash -cne $invalidReceiptHash) {
        throw 'FAIL: fail-closed multi-receipt validation modified a receipt.'
    }

    # Exercise the actual update entry point: the signed source contains one APO-protected
    # file and one unprotected file. Only the latter may publish, and rollback must restore it.
    $invokeInstall=Join-Path $root 'coordinated-update-install'
    $invokeProgramData=Join-Path $root 'coordinated-update-programdata'
    [void](New-Item -ItemType Directory -Path $invokeInstall,$invokeProgramData)
    [IO.File]::WriteAllBytes((Join-Path $invokeInstall 'app.bin'),[byte[]](1,2,3,4))
    [IO.File]::WriteAllText((Join-Path $invokeInstall 'ui.bin'),'previous-ui-state')
    $invokeReceipt=Join-Path $invokeProgramData 'install-transaction-update-fixture.receipt'
    $invokeReceiptResult=New-MBInstallTransactionReceipt -ReceiptPath $invokeReceipt -InstallRoot $invokeInstall -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint ('B'*40) -InstalledFiles @([pscustomobject]@{RelativePath='app.bin';Sha256=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash}) -ReleaseManifestTransactionId ([guid]::NewGuid())
    if(-not $invokeReceiptResult.Created) { throw 'FAIL: could not create receipt for coordinated update transaction test.' }
    $protectedBefore=(Get-FileHash -LiteralPath (Join-Path $invokeInstall 'app.bin') -Algorithm SHA256).Hash
    $receiptBefore=(Get-FileHash -LiteralPath $invokeReceipt -Algorithm SHA256).Hash
    $transactionPath=Join-Path $root ('application-files-'+[guid]::NewGuid().ToString())
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationFileTransaction.psm1') -Force -Global -ErrorAction Stop
    $updateFiles=@($manifest.Files | Where-Object { $_.RelativePath -eq 'ui.bin' })
    $published=Invoke-MBApplicationUpdateTransaction -SourceDirectory $root -SourceManifestPath $manifestPath -SourceSignaturePath $signaturePath -TrustedSignerThumbprints @($cert.Thumbprint) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -ExpectedInstallRoot $invokeInstall -ProgramDataRoot $invokeProgramData -TransactionDirectory $transactionPath -Files $updateFiles
    $uiExpected=@($manifest.Files | Where-Object { $_.RelativePath -eq 'ui.bin' })[0]
    if(-not $published.Success -or (Get-FileHash -LiteralPath (Join-Path $invokeInstall 'ui.bin') -Algorithm SHA256).Hash -cne [string]$uiExpected.Sha256 -or
       (Get-FileHash -LiteralPath (Join-Path $invokeInstall 'app.bin') -Algorithm SHA256).Hash -cne $protectedBefore -or
       (Get-FileHash -LiteralPath $invokeReceipt -Algorithm SHA256).Hash -cne $receiptBefore) {
        throw 'FAIL: coordinated update did not publish only the unprotected signed file or altered protected state.'
    }
    # The coordinator imports the transaction module in its own module scope; re-import globally after invocation so rollback is available to this test script.
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationFileTransaction.psm1') -Force -Global -ErrorAction Stop
    $rollback=Restore-MBApplicationFileTransaction -TransactionDirectory $transactionPath -InstallDirectory $invokeInstall
    if(-not $rollback.Success -or [IO.File]::ReadAllText((Join-Path $invokeInstall 'ui.bin')) -ne 'previous-ui-state' -or
       (Get-FileHash -LiteralPath (Join-Path $invokeInstall 'app.bin') -Algorithm SHA256).Hash -cne $protectedBefore -or
       (Get-FileHash -LiteralPath $invokeReceipt -Algorithm SHA256).Hash -cne $receiptBefore) {
        throw 'FAIL: coordinated update rollback did not restore the unprotected file while preserving APO-protected state.'
    }

    Close-MBApplicationComponentReceiptBinding -Verification $verified; $verified=$null
    $missing=[pscustomobject]@{}; foreach($p in $binding.PSObject.Properties) { if($p.Name -ne 'SignatureSha256') { $missing | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value } }
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $missing -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'missing SignatureSha256' }; if(-not $rejected) { throw 'FAIL: missing binding field was accepted.' }
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $binding -InstalledFiles $files -TrustedSignerThumbprints @('0000000000000000000000000000000000000000') | Out-Null } catch { $rejected=$_.Exception.Message -match 'not trusted|signer|thumbprint' }; if(-not $rejected) { throw 'FAIL: untrusted signer was accepted.' }
    $bad=[pscustomobject]@{}; foreach($p in $binding.PSObject.Properties) { $bad | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }; $bad.ComponentId='MicBridgeAPO.APO'
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $bad -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'only to MicBridgeAPO.Application' }; if(-not $rejected) { throw 'FAIL: APO component binding was accepted.' }
    $bad=[pscustomobject]@{}; foreach($p in $binding.PSObject.Properties) { $bad | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }; $bad.ManifestSha256=('0'*64)
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $bad -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'digests do not match' }; if(-not $rejected) { throw 'FAIL: altered manifest digest was accepted.' }
    $bad=[pscustomobject]@{}; foreach($p in $binding.PSObject.Properties) { $bad | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }; $bad.ManifestRelativePath='../application.component.json'
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $bad -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'unsafe relative path' }; if(-not $rejected) { throw 'FAIL: path traversal was accepted.' }
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::NewGuid()) -ExpectedReleaseId ([guid]::Parse([string]$manifest.ReleaseId)) -Binding $binding -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'does not match the signed release transaction' }; if(-not $rejected) { throw 'FAIL: component manifest from another install transaction was accepted.' }
    $rejected=$false; try { Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId ([guid]::Parse([string]$manifest.InstallTransactionId)) -ExpectedReleaseId ([guid]::NewGuid()) -Binding $binding -InstalledFiles $files -TrustedSignerThumbprints @($cert.Thumbprint) | Out-Null } catch { $rejected=$_.Exception.Message -match 'ReleaseId does not match the signed release envelope' }; if(-not $rejected) { throw 'FAIL: component manifest from another release ID was accepted.' }
    foreach($unsafePath in @('CON','folder/NUL.txt','folder//app.bin','folder\\app.bin/','folder/name.','folder/name ','folder/file?.bin')) {
        $rejected=$false
        try {
            Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @() -ApplicationComponentFiles @(
                [pscustomobject]@{RelativePath=$unsafePath}
            ) | Out-Null
        } catch { $rejected=$true }
        if(-not $rejected) { throw "FAIL: unsafe Windows component path was accepted: $unsafePath" }
    }
    Write-Output 'PASS: valid signed application component binding verifies and pins files without granting ownership or execution authorization.'
    Write-Output 'PASS: APO identity substitution, digest tampering, and path traversal are rejected.'
} finally {
    if($null -ne $verified) { Close-MBApplicationComponentReceiptBinding -Verification $verified }
    if($null -ne $cert) { $cert.Dispose() }; $rsa.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}