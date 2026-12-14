$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.LocalTransactionSigning.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallReceiptSignature.psm1') -Force -ErrorAction Stop
if (-not (Get-Command -Name 'Initialize-MBLocalTransactionSigningKey' -ErrorAction SilentlyContinue)) { throw 'Local transaction signing key initializer was not exported into the test scope.' }
if (-not (Get-Command -Name 'New-MBInstallReceiptDetachedSignature' -ErrorAction SilentlyContinue)) { throw 'Receipt detached-signature command was not exported into the test scope.' }

function Set-TestReceiptRestrictedAcl {
    param([Parameter(Mandatory)][string]$Path)
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sidValue in @('S-1-5-18','S-1-5-32-544')) {
        $sid = New-Object Security.Principal.SecurityIdentifier($sidValue)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid,
            [Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}

function Test-ReceiptRestrictedAcl {
    param([Parameter(Mandatory)][string]$Path)
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected) { throw "FAIL: receipt-related ACL inherits permissions: $Path" }
    $allowed = @('S-1-5-18','S-1-5-32-544')
    $rules = @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    foreach ($entry in $rules) {
        if ($entry.IsInherited -or $entry.IdentityReference.Value -notin $allowed -or
            $entry.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) {
            throw "FAIL: receipt-related ACL contains an unexpected rule: $Path"
        }
    }
    foreach ($sid in $allowed) {
        $match = @($rules | Where-Object {
            $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $_.IdentityReference.Value -eq $sid
        })
        if ($match.Count -ne 1 -or
            (($match[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -ne [Security.AccessControl.FileSystemRights]::FullControl)) {
            throw "FAIL: receipt-related ACL is missing a required principal: $Path"
        }
    }
}

function New-LegacyReceiptFixture {
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][int]$SchemaVersion,
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$FileSha256,
        [switch]$DuplicateRecord
    )
    if ($SchemaVersion -notin @(2,3)) { throw 'Only legacy schema 2 and 3 fixtures are supported.' }
    $canonicalRoot=[IO.Path]::GetFullPath($InstallRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
    $canonicalReceipt=[IO.Path]::GetFullPath($ReceiptPath)
    $entropyBytes=[Text.Encoding]::UTF8.GetBytes("MicBridgeAPO.InstallReceipt.v1|$canonicalReceipt")
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $entropy=$sha.ComputeHash($entropyBytes) } finally { $sha.Dispose();[Array]::Clear($entropyBytes,0,$entropyBytes.Length) }
    $payload=[ordered]@{
        SchemaVersion=$SchemaVersion
        ProductId='MicBridgeAPO'
        TransactionId=([guid]::NewGuid().ToString('D'))
        ReleaseManifestTransactionId=([guid]::NewGuid().ToString('D'))
        ProductVersion="legacy-schema-$SchemaVersion"
        ReleaseManifestSha256=('A'*64)
        SignerThumbprint='29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
        InstallRoot=$canonicalRoot
        CreatedUtc=[DateTime]::UtcNow.AddDays(-100).ToString('o')
        BaselineEvidenceSha256=('B'*64)
        InstalledFiles=$(if($DuplicateRecord){@(@{RelativePath=$RelativePath;Sha256=$FileSha256},@{RelativePath=$RelativePath.ToUpperInvariant();Sha256=$FileSha256})}else{@(@{RelativePath=$RelativePath;Sha256=$FileSha256})})
    }
    if ($SchemaVersion -ge 3) { $payload.CompositeBaselineEvidenceSha256=('C'*64) }
    $json=ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress
    $plain=[Text.UTF8Encoding]::new($false).GetBytes($json)
    $protected=$null
    try {
        $protected=[Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        [IO.File]::WriteAllBytes($canonicalReceipt,$protected)
        Set-TestReceiptRestrictedAcl -Path $canonicalReceipt
        Test-ReceiptRestrictedAcl -Path $canonicalReceipt
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
    }
    [pscustomobject]@{Path=$canonicalReceipt;TransactionId=$payload.TransactionId;SchemaVersion=$SchemaVersion}
}

$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeReceipt-' + [guid]::NewGuid().ToString('N'))
$install=Join-Path $root 'install'
$data=Join-Path $root 'data'
$keyName='MicBridgeAPO.InstallTransaction.' + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $install,$data | Out-Null
try {
    $keyCreated=Initialize-MBLocalTransactionSigningKey -KeyName $keyName
    $keyReused=Initialize-MBLocalTransactionSigningKey -KeyName $keyName
    if (-not $keyCreated.Created -or -not $keyReused.Exists -or $keyReused.Created -or -not $keyReused.KeyFileAclVerified) { throw 'FAIL: local machine signing key was not safely created and reused.' }
    $dll=Join-Path $install 'MicBridgeAPO.dll'
    [IO.File]::WriteAllBytes($dll,[byte[]](2,7,1,8,2,8))
    $hash=(Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
    $receipt=Join-Path $data 'install-transaction.receipt'
    $manifestTransactionId=[guid]::NewGuid()
    $installTransactionId=[guid]::NewGuid()
    $compositeBaseline=Join-Path $data 'install-composite-baseline-v2.json'
    $compositeJson='{"DeviceId":"' + ([guid]::NewGuid().ToString('D')) + '","Exists":true,"Kind":"MultiString","Value":[]}'
    [IO.File]::WriteAllText($compositeBaseline,$compositeJson)
    $compositeHash=(Get-FileHash -LiteralPath $compositeBaseline -Algorithm SHA256).Hash
    $endpointStateHash=('C'*64)
    $postInstallStateHash=('D'*64)
    $endpointDeviceId=[guid]::NewGuid()
    $mutationJournal=Join-Path $data 'install-mutations.jsonl'
    [IO.File]::WriteAllText($mutationJournal,"{`"RecordType`":`"Header`"}`n")
    $mutationJournalHash=(Get-FileHash -LiteralPath $mutationJournal -Algorithm SHA256).Hash
    $created=New-MBInstallTransactionReceipt -ReceiptPath $receipt -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $installTransactionId -ReleaseManifestTransactionId $manifestTransactionId -CompositeBaselineEvidenceSha256 $compositeHash -EndpointStateEvidenceSha256 $endpointStateHash -PostInstallStateEvidenceSha256 $postInstallStateHash -EndpointDeviceId $endpointDeviceId -MutationJournalSha256 $mutationJournalHash -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash})
    Test-ReceiptRestrictedAcl -Path $receipt
    if (-not $created.Created -or $created.TransactionId -ne $installTransactionId.ToString() -or $created.ReleaseManifestTransactionId -ne $manifestTransactionId.ToString() -or $created.InstalledFileCount -ne 1 -or $created.OwnershipProven -or $created.ComOwnershipProven -or $created.IsExecutionAuthorized) { throw 'FAIL: receipt creation returned invalid or unsafe capability flags.' }
    $verified=Test-MBInstallTransactionReceipt -ReceiptPath $receipt -VerifyInstalledFiles
    if ($verified.ReceiptSchemaVersion -ne 6 -or $verified.CompositeBaselineEvidenceSha256 -ne $compositeHash -or $verified.EndpointStateEvidenceSha256 -ne $endpointStateHash -or $verified.PostInstallStateEvidenceSha256 -ne $postInstallStateHash -or $verified.EndpointDeviceId -ne $endpointDeviceId.ToString('D') -or $verified.MutationJournalSha256 -ne $mutationJournalHash) { throw 'FAIL: receipt did not authenticate the endpoint identity and mutation journal binding.' }
    if (-not $verified.ReceiptIntegrityVerified -or -not $verified.MachineBound -or -not $verified.InstalledFilesVerified -or $verified.TransactionId -ne $installTransactionId.ToString() -or $verified.ReleaseManifestTransactionId -ne $manifestTransactionId.ToString() -or $verified.OwnershipProven -or $verified.ComOwnershipProven -or $verified.IsExecutionAuthorized) { throw 'FAIL: valid receipt did not verify with safe capability flags.' }
    if ($verified.DetachedSignatureRequired -or $verified.DetachedSignatureVerified) { throw 'FAIL: legacy schema 6 receipt was incorrectly made dependent on a detached signature.' }
    if ($verified.OwnershipProven -or $verified.IsExecutionAuthorized) { throw 'FAIL: endpoint-state digest alone must not authorize detach or claim ownership.' }
    $unpairedBindingRejected=$false
    try { New-MBInstallTransactionReceipt -ReceiptPath (Join-Path $data 'unpaired.receipt') -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId ([guid]::NewGuid()) -ReleaseManifestTransactionId $manifestTransactionId -EndpointDeviceId $endpointDeviceId -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash}) | Out-Null } catch { $unpairedBindingRejected=$_.Exception.Message -match 'must be supplied together' }
    if (-not $unpairedBindingRejected) { throw 'FAIL: receipt accepted an endpoint identity without its mutation journal digest.' }
    # Backward-compatibility fixtures use the exact legacy DPAPI entropy contract.
    # They are generated locally on the CI machine and never copied from a real device.
    $legacySchema2Path=Join-Path $data 'legacy-schema2.receipt'
    $legacySchema3Path=Join-Path $data 'legacy-schema3.receipt'
    $legacySchema2=New-LegacyReceiptFixture -ReceiptPath $legacySchema2Path -SchemaVersion 2 -InstallRoot $install -RelativePath 'MicBridgeAPO.dll' -FileSha256 $hash
    $legacySchema3=New-LegacyReceiptFixture -ReceiptPath $legacySchema3Path -SchemaVersion 3 -InstallRoot $install -RelativePath 'MicBridgeAPO.dll' -FileSha256 $hash

    $duplicateLegacyPath=Join-Path $data 'legacy-duplicate-path.receipt'
    $duplicateLegacy=New-LegacyReceiptFixture -ReceiptPath $duplicateLegacyPath -SchemaVersion 2 -InstallRoot $install -RelativePath 'MicBridgeAPO.dll' -FileSha256 $hash -DuplicateRecord
    $duplicateLegacyRejected=$false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $duplicateLegacy.Path -VerifyInstalledFiles | Out-Null } catch {
        $duplicateLegacyRejected=$_.Exception.Message -match 'duplicate installed-file path'
    }
    if (-not $duplicateLegacyRejected) { throw 'FAIL: verifier accepted duplicate APO receipt paths with case-variant spelling.' }
    $legacy2Verified=Test-MBInstallTransactionReceipt -ReceiptPath $legacySchema2.Path -VerifyInstalledFiles
    $legacy3Verified=Test-MBInstallTransactionReceipt -ReceiptPath $legacySchema3.Path -VerifyInstalledFiles
    if (-not $legacy2Verified.ReceiptIntegrityVerified -or -not $legacy2Verified.MachineBound -or -not $legacy2Verified.InstalledFilesVerified -or $legacy2Verified.ReceiptSchemaVersion -ne 2 -or -not [string]::IsNullOrWhiteSpace([string]$legacy2Verified.CompositeBaselineEvidenceSha256) -or -not [string]::IsNullOrWhiteSpace([string]$legacy2Verified.EndpointDeviceId) -or $legacy2Verified.DetachedSignatureRequired -or $legacy2Verified.OwnershipProven -or $legacy2Verified.ComOwnershipProven -or $legacy2Verified.IsExecutionAuthorized) {
        throw 'FAIL: legacy schema 2 receipt did not verify with the correct historical field availability and safe capability flags.'
    }
    if (-not $legacy3Verified.ReceiptIntegrityVerified -or -not $legacy3Verified.MachineBound -or -not $legacy3Verified.InstalledFilesVerified -or $legacy3Verified.ReceiptSchemaVersion -ne 3 -or $legacy3Verified.CompositeBaselineEvidenceSha256 -ne ('C'*64) -or -not [string]::IsNullOrWhiteSpace([string]$legacy3Verified.EndpointDeviceId) -or $legacy3Verified.DetachedSignatureRequired -or $legacy3Verified.OwnershipProven -or $legacy3Verified.ComOwnershipProven -or $legacy3Verified.IsExecutionAuthorized) {
        throw 'FAIL: legacy schema 3 receipt did not verify with the correct historical field availability and safe capability flags.'
    }
    $legacy2Selection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($legacySchema2.Path)
    $legacy3Selection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($legacySchema3.Path)
    if ($legacy2Selection.ActiveTransactionId -ne $legacySchema2.TransactionId -or $legacy3Selection.ActiveTransactionId -ne $legacySchema3.TransactionId) {
        throw 'FAIL: a valid legacy schema 2 or schema 3 receipt could not be uniquely selected.'
    }
    Write-Host 'PASS: legacy schema 2 and 3 DPAPI fixtures verify on-machine, preserve schema-specific field availability, verify installed-file hashes, and remain non-authorizing.'

    $signedReceipt=Join-Path $data 'install-transaction-signed.receipt'
    $signedTransactionId=[guid]::NewGuid()
    $signedCreated=New-MBInstallTransactionReceipt -ReceiptPath $signedReceipt -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('E'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $signedTransactionId -ReleaseManifestTransactionId ([guid]::NewGuid()) -EndpointDeviceId $endpointDeviceId -MutationJournalSha256 $mutationJournalHash -RequireDetachedSignature -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash})
    New-MBInstallReceiptDetachedSignature -ReceiptPath $signedReceipt -KeyName $keyName | Out-Null
    Test-ReceiptRestrictedAcl -Path $signedReceipt
    Test-ReceiptRestrictedAcl -Path ($signedReceipt + '.localsig.json')
    $signedVerified=Test-MBInstallTransactionReceipt -ReceiptPath $signedReceipt -VerifyInstalledFiles
    if (-not $signedCreated.Created -or $signedVerified.ReceiptSchemaVersion -ne 7 -or -not $signedVerified.DetachedSignatureRequired -or -not $signedVerified.DetachedSignatureVerified -or -not $signedVerified.InstalledFilesVerified -or $signedVerified.OwnershipProven -or $signedVerified.IsExecutionAuthorized) { throw 'FAIL: schema 7 receipt did not require and verify its detached local signature.' }
    $signedSelection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($signedReceipt)
    if ($signedSelection.ActiveReceiptPath -ne $signedReceipt -or $signedSelection.ActiveTransactionId -ne $signedTransactionId.ToString()) { throw 'FAIL: active receipt selection did not accept the valid signed schema 7 receipt.' }
    $signedSidecar=$signedReceipt + '.localsig.json'
    Remove-Item -LiteralPath $signedSidecar -Force
    $missingSignatureRejected=$false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $signedReceipt | Out-Null } catch { $missingSignatureRejected=$_.Exception.Message -match 'sidecar is missing' }
    if (-not $missingSignatureRejected) { throw 'FAIL: schema 7 receipt was accepted without its required signature sidecar.' }
    $missingSignatureSelectionRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($signedReceipt) -CompletedRollbackTransactionIds @($signedTransactionId.ToString('D')) | Out-Null } catch { $missingSignatureSelectionRejected=$true }
    if (-not $missingSignatureSelectionRejected) { throw 'FAIL: active receipt selection skipped a schema 7 receipt with a missing signature sidecar.' }
    New-MBInstallReceiptDetachedSignature -ReceiptPath $signedReceipt -KeyName $keyName | Out-Null
    # Explicit deny ACEs must fail closed even when the two expected allow ACEs remain.
    $denyAcl = Get-Acl -LiteralPath $signedSidecar -ErrorAction Stop
    $denyAcl.SetAccessRuleProtection($true,$false)
    $everyone = New-Object Security.Principal.SecurityIdentifier('S-1-1-0')
    $denyRule = New-Object Security.AccessControl.FileSystemAccessRule($everyone,[Security.AccessControl.FileSystemRights]::Read,[Security.AccessControl.AccessControlType]::Deny)
    [void]$denyAcl.AddAccessRule($denyRule)
    Set-Acl -LiteralPath $signedSidecar -AclObject $denyAcl -ErrorAction Stop
    $denyAceRejected = $false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $signedReceipt | Out-Null } catch { $denyAceRejected = $_.Exception.Message -match 'deny rule|unexpected principal' }
    if (-not $denyAceRejected) { throw 'FAIL: receipt verification accepted an explicit deny ACE in the signature sidecar ACL.' }
    # Recreate the sidecar through the public signing API to restore its canonical ACL.
    Remove-Item -LiteralPath $signedSidecar -Force -ErrorAction Stop
    New-MBInstallReceiptDetachedSignature -ReceiptPath $signedReceipt -KeyName $keyName | Out-Null
    Test-ReceiptRestrictedAcl -Path $signedSidecar
    $sidecarDocument=[IO.File]::ReadAllText($signedSidecar,[Text.Encoding]::UTF8) | ConvertFrom-Json
    $signatureText=[string]$sidecarDocument.SignatureEvidence.SignatureBase64
    $sidecarDocument.SignatureEvidence.SignatureBase64=$signatureText.Substring(0,$signatureText.Length-4)+'AAAA'
    [IO.File]::WriteAllText($signedSidecar,(ConvertTo-Json -InputObject $sidecarDocument -Depth 6 -Compress),(New-Object Text.UTF8Encoding($false)))
    $signatureTamperRejected=$false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $signedReceipt | Out-Null } catch { $signatureTamperRejected=$true }
    if (-not $signatureTamperRejected) { throw 'FAIL: schema 7 receipt accepted a tampered detached signature sidecar.' }
    $tamperedSignatureSelectionRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($signedReceipt) -CompletedRollbackTransactionIds @($signedTransactionId.ToString('D')) | Out-Null } catch { $tamperedSignatureSelectionRejected=$true }
    if (-not $tamperedSignatureSelectionRejected) { throw 'FAIL: active receipt selection skipped a schema 7 receipt with a tampered signature sidecar.' }
    $duplicateRejected=$false
    try { New-MBInstallTransactionReceipt -ReceiptPath $receipt -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $installTransactionId -ReleaseManifestTransactionId $manifestTransactionId -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash}) | Out-Null }
    catch { $duplicateRejected=$_.Exception.Message -match 'refusing to overwrite history' }
    if (-not $duplicateRejected) { throw 'FAIL: existing receipt could be overwritten.' }

    # Simulate a newer successful receipt whose own transaction was later rolled
    # back. The restored older receipt must become active, based on TransactionId,
    # not by silently accepting an arbitrary stale/tampered receipt.
    $rolledBackTransactionId=[guid]::NewGuid()
    $rolledBackReceipt=Join-Path $data 'install-transaction-rolledback.receipt'
    $rolledBackDllBytes=[byte[]](9,2,6,5,3,5)
    [IO.File]::WriteAllBytes($dll,$rolledBackDllBytes)
    $rolledBackHash=(Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
    $rolledBackCreated=New-MBInstallTransactionReceipt -ReceiptPath $rolledBackReceipt -InstallRoot $install -ProductVersion '0.0.0-rolled-back' -ReleaseManifestSha256 ('B'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $rolledBackTransactionId -ReleaseManifestTransactionId ([guid]::NewGuid()) -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$rolledBackHash})
    [IO.File]::SetLastWriteTimeUtc($receipt,[DateTime]::UtcNow.AddMinutes(-2))
    [IO.File]::SetLastWriteTimeUtc($rolledBackReceipt,[DateTime]::UtcNow)
    [IO.File]::WriteAllBytes($dll,[byte[]](2,7,1,8,2,8))
    $selection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$rolledBackReceipt) -CompletedRollbackTransactionIds @($rolledBackTransactionId.ToString('D'))
    if ($selection.ActiveReceiptPath -ne $receipt -or $selection.ActiveTransactionId -ne $installTransactionId.ToString() -or @($selection.SkippedRolledBackReceipts).Count -ne 1 -or $selection.SkippedRolledBackReceipts[0].TransactionId -ne $rolledBackTransactionId.ToString()) {
        throw 'FAIL: receipt selection did not skip only the receipt bound to the completed rollback TransactionId.'
    }
    $selectedOlderReceipt=Test-MBInstallTransactionReceipt -ReceiptPath $selection.ActiveReceiptPath -VerifyInstalledFiles
    if (-not $selectedOlderReceipt.InstalledFilesVerified) { throw 'FAIL: restored older receipt was not verified against the installed files.' }

    # The decision must be independent of file timestamps. Reverse the timestamps
    # and require the same unique receipt after the verified rollback exclusion.
    [IO.File]::SetLastWriteTimeUtc($receipt,[DateTime]::UtcNow.AddMinutes(5))
    [IO.File]::SetLastWriteTimeUtc($rolledBackReceipt,[DateTime]::UtcNow.AddMinutes(-5))
    $timestampIndependentSelection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($rolledBackReceipt,$receipt) -CompletedRollbackTransactionIds @($rolledBackTransactionId.ToString('D'))
    if ($timestampIndependentSelection.ActiveReceiptPath -ne $receipt -or $timestampIndependentSelection.SelectionBasis -ne 'UniqueReceiptAfterVerifiedCompletedRollbacks') {
        throw 'FAIL: receipt selection changed when file timestamps were reversed.'
    }

    # Historical supersession requires an authenticated prior receipt, a separately
    # authenticated replacement receipt, matching root/signer, exact logged receipt path,
    # and a successful install completion after the prior receipt was verified.
    $replacementReceipt=Join-Path $data 'install-transaction-replacement.receipt'
    $replacementTransactionId=[guid]::NewGuid()
    $replacementCreated=New-MBInstallTransactionReceipt -ReceiptPath $replacementReceipt -InstallRoot $install -ProductVersion '0.0.1-ci' -ReleaseManifestSha256 ('F'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $replacementTransactionId -ReleaseManifestTransactionId ([guid]::NewGuid()) -EndpointDeviceId $endpointDeviceId -MutationJournalSha256 $mutationJournalHash -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash})
    $upgradeLogPath=Join-Path $data 'Upgrade.log'
    $installLogPath=Join-Path $data 'Install.log'
    $upgradeAt=[DateTime]::Now.AddMinutes(-2)
    $receiptAt=[DateTime]::Now.AddMinutes(-1)
    $successAt=[DateTime]::Now
    $upgradeStamp=$upgradeAt.ToString('yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)
    $receiptStamp=$receiptAt.ToString('yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)
    $successStamp=$successAt.ToString('yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)
    [IO.File]::WriteAllLines($upgradeLogPath,@("$upgradeStamp [INFO] Current installer receipt verified. TransactionId='$installTransactionId'; Version='0.0.0-ci'."))
    [IO.File]::WriteAllLines($installLogPath,@(
        "$receiptStamp [INFO] Installation provenance receipt created and verified. TransactionId='$replacementTransactionId'; Receipt='$replacementReceipt'.",
        "$successStamp [INFO] Installation completed successfully."
    ))
    $supersessionSelection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$replacementReceipt,$rolledBackReceipt) -CompletedRollbackTransactionIds @($rolledBackTransactionId.ToString('D')) -InstallLogPath $installLogPath -UpgradeLogPath $upgradeLogPath
    if ($supersessionSelection.ActiveReceiptPath -ne $replacementReceipt -or
        @($supersessionSelection.SupersededReceipts).Count -ne 1 -or
        $supersessionSelection.SupersededReceipts[0].TransactionId -ne $installTransactionId.ToString() -or
        $supersessionSelection.SupersededReceipts[0].ReplacementTransactionId -ne $replacementTransactionId.ToString() -or
        @($supersessionSelection.SkippedRolledBackReceipts).Count -ne 1) {
        throw 'FAIL: successful receipt-backed upgrade did not supersede exactly its verified predecessor while preserving rollback classification.'
    }
    # A merge is not a valid linear upgrade chain: two predecessor receipts
    # claiming the same replacement must remain unresolved.
    $mergePredecessorReceipt=Join-Path $data 'install-transaction-merge-predecessor.receipt'
    $mergePredecessorId=[guid]::NewGuid()
    New-MBInstallTransactionReceipt -ReceiptPath $mergePredecessorReceipt -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('D'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $mergePredecessorId -ReleaseManifestTransactionId ([guid]::NewGuid()) -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash}) | Out-Null
    [IO.File]::WriteAllLines($upgradeLogPath,@(
        "$upgradeStamp [INFO] Current installer receipt verified. TransactionId='$installTransactionId'; Version='0.0.0-ci'.",
        "$upgradeStamp [INFO] Current installer receipt verified. TransactionId='$mergePredecessorId'; Version='0.0.0-ci'."
    ))
    $mergeRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$mergePredecessorReceipt,$replacementReceipt) -InstallLogPath $installLogPath -UpgradeLogPath $upgradeLogPath | Out-Null }
    catch { $mergeRejected=$_.Exception.Message -match 'Multiple predecessor receipts point to the same replacement' }
    if (-not $mergeRejected) { throw 'FAIL: selector accepted a many-predecessors-to-one-replacement receipt merge.' }
    # Restore the single-predecessor fixture for the remaining assertions.
    [IO.File]::WriteAllLines($upgradeLogPath,@("$upgradeStamp [INFO] Current installer receipt verified. TransactionId='$installTransactionId'; Version='0.0.0-ci'."))
    $ambiguousWithoutLineageRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$replacementReceipt) | Out-Null }
    catch { $ambiguousWithoutLineageRejected=$_.Exception.Message -match 'Multiple non-rolled-back install receipts' }
    if (-not $ambiguousWithoutLineageRejected) { throw 'FAIL: selector treated timestamps or receipt versions as supersession evidence without a verified transition record.' }
    Write-Host 'PASS: correlated successful upgrade supersedes only its authenticated predecessor; rollback remains distinct; absent lineage stays ambiguous.'

    # Two authenticated receipts that are not proven rolled back are ambiguous,
    # even if one has a newer timestamp. The selector must refuse to guess.
    $ambiguousReceipt=Join-Path $data 'install-transaction-ambiguous.receipt'
    $ambiguousTransactionId=[guid]::NewGuid()
    $ambiguousCreated=New-MBInstallTransactionReceipt -ReceiptPath $ambiguousReceipt -InstallRoot $install -ProductVersion '0.0.0-ambiguous' -ReleaseManifestSha256 ('C'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId $ambiguousTransactionId -ReleaseManifestTransactionId ([guid]::NewGuid()) -InstalledFiles @(@{RelativePath='MicBridgeAPO.dll';Sha256=$hash})
    [IO.File]::SetLastWriteTimeUtc($receipt,[DateTime]::UtcNow.AddMinutes(-10))
    [IO.File]::SetLastWriteTimeUtc($ambiguousReceipt,[DateTime]::UtcNow.AddMinutes(10))
    $multipleActiveRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$ambiguousReceipt) | Out-Null }
    catch { $multipleActiveRejected=$_.Exception.Message -match 'Multiple non-rolled-back install receipts' }
    if (-not $multipleActiveRejected) { throw 'FAIL: selector guessed between multiple non-rolled-back receipts.' }

    # Even a receipt associated with a completed rollback must pass DPAPI integrity
    # before its TransactionId can be used to exclude it from active selection.
    $rolledBackTamperBytes=[IO.File]::ReadAllBytes($rolledBackReceipt)
    $rolledBackTamperBytes[0]=[byte]($rolledBackTamperBytes[0] -bxor 0xFF)
    [IO.File]::WriteAllBytes($rolledBackReceipt,$rolledBackTamperBytes)
    $tamperedRolledBackRejected=$false
    try { Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receipt,$rolledBackReceipt) -CompletedRollbackTransactionIds @($rolledBackTransactionId.ToString('D')) | Out-Null }
    catch { $tamperedRolledBackRejected=$true }
    if (-not $tamperedRolledBackRejected) { throw 'FAIL: tampered receipt was skipped without first verifying its machine-bound integrity.' }

    [IO.File]::WriteAllBytes($dll,[byte[]](3,1,4,1,5,9))
    $tamperRejected=$false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $receipt -VerifyInstalledFiles | Out-Null }
    catch { $tamperRejected=$_.Exception.Message -match 'no longer matches' }
    if (-not $tamperRejected) { throw 'FAIL: modified installed file passed receipt verification.' }
    $tamperBytes=[IO.File]::ReadAllBytes($receipt)
    $tamperBytes[0]=[byte]($tamperBytes[0] -bxor 0xFF)
    [IO.File]::WriteAllBytes($receipt,$tamperBytes)
    $receiptTamperRejected=$false
    try { Test-MBInstallTransactionReceipt -ReceiptPath $receipt | Out-Null } catch { $receiptTamperRejected=$true }
    if (-not $receiptTamperRejected) { throw 'FAIL: modified receipt bytes passed DPAPI integrity verification.' }
    $traversalRejected=$false
    try { New-MBInstallTransactionReceipt -ReceiptPath (Join-Path $data 'bad.receipt') -InstallRoot $install -ProductVersion '0.0.0-ci' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -TransactionId ([guid]::NewGuid()) -ReleaseManifestTransactionId $manifestTransactionId -InstalledFiles @(@{RelativePath='../outside.dll';Sha256=$hash}) | Out-Null }
    catch { $traversalRejected=$_.Exception.Message -match 'unsafe path' }
    if (-not $traversalRejected) { throw 'FAIL: receipt accepted path traversal.' }
    Write-Host 'PASS: machine-bound transaction receipt, atomic create/no-overwrite, rollback-aware TransactionId selection, file/receipt tamper detection, and path traversal rejection.'
    Write-Host 'PASS: receipt never asserts historical ownership, COM ownership, or execution authorization.'
} finally {
    try { $testKey=[Security.Cryptography.CngKey]::Open($keyName,[Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey); try { $testKey.Delete() } finally { $testKey.Dispose() } } catch {}
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
