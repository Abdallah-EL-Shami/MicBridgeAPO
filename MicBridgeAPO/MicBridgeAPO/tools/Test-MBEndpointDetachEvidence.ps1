$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachEvidence.psm1') -Force
$postInstallModulePath = Join-Path $PSScriptRoot 'MicBridge.EndpointPostInstallEvidence.psm1'
if (-not (Test-Path -LiteralPath $postInstallModulePath -PathType Leaf)) { throw 'Required post-install evidence module is missing from the test directory.' }
Import-Module $postInstallModulePath -Force -Global -ErrorAction Stop
$compareCommand = Get-Command -Name Compare-MBEndpointPostInstallSnapshots -Module 'MicBridge.EndpointPostInstallEvidence' -ErrorAction Stop
if ($null -eq $compareCommand) { throw 'Post-install snapshot comparison function was not exported by its module.' }

$root = Join-Path ([IO.Path]::GetTempPath()) ('MBDetachEvidence-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root)
try {
    $device = [guid]::NewGuid()
    $baselinePath = Join-Path $root 'baseline.json'
    $compositePath = Join-Path $root 'composite.json'
    $postInstallPath = Join-Path $root 'post-install.json'

    $baseline = [ordered]@{
        DeviceId = $device.ToString('D')
        PrevEndpointEffect = $null
        PrevFxAssociation = $null
        DevKeySddl = 'D:P'
        FxKeySddl = 'D:P'
        CreatedFx = $false
    }
    $compositeBaseline = [ordered]@{
        DeviceId = $device.ToString('D')
        Exists = $false
        Kind = 'MultiString'
        Value = @()
    }
    [IO.File]::WriteAllText($baselinePath, (ConvertTo-Json -InputObject $baseline -Compress))
    [IO.File]::WriteAllText($compositePath, (ConvertTo-Json -InputObject $compositeBaseline -Compress))

    $deviceRegistryPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\' + $device.ToString('B')
    $fxRegistryPath = $deviceRegistryPath + '\FxProperties'
    $installTransactionId = [guid]::NewGuid()
    $releaseManifestSha256 = ('A' * 64)
    $postInstall = [ordered]@{
        SchemaVersion = 1
        EvidenceType = 'MicBridgeEndpointPostInstallState'
        DeviceId = $device.ToString('D')
        TransactionId = $installTransactionId.ToString('D')
        ReleaseManifestSha256 = $releaseManifestSha256
        CapturedUtc = [DateTime]::UtcNow.ToString('o')
        DeviceRegistryPath = $deviceRegistryPath
        FxRegistryPath = $fxRegistryPath
        Values = [ordered]@{
            EndpointEffect = [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
            FxAssociation = [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
            CompositeFx = [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
        }
        Acl = [ordered]@{
            DeviceKeySddl = 'O:SYG:SYD:AI(A;CI;KA;;;SY)'
            FxKeySddl = 'O:SYG:SYD:AI(A;CI;KA;;;SY)'
        }
    }
    [IO.File]::WriteAllText($postInstallPath, (ConvertTo-Json -InputObject $postInstall -Depth 8 -Compress))

    $receipt = [pscustomobject]@{
        ReceiptIntegrityVerified = $true
        MachineBound = $true
        TransactionId = $installTransactionId.ToString('D')
        ReleaseManifestSha256 = $releaseManifestSha256
        BaselineEvidenceSha256 = (Get-FileHash -LiteralPath $baselinePath -Algorithm SHA256).Hash
        CompositeBaselineEvidenceSha256 = (Get-FileHash -LiteralPath $compositePath -Algorithm SHA256).Hash
        PostInstallStateEvidenceSha256 = (Get-FileHash -LiteralPath $postInstallPath -Algorithm SHA256).Hash
    }

    $result = Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $device
    if (-not $result.IsReadOnly -or -not $result.EvidenceIntegrityVerified -or $result.OwnershipProven -or $result.IsExecutionAuthorized) {
        throw 'FAIL: valid evidence was not accepted as read-only evidence.'
    }

    $wrongTransaction = [pscustomobject]@{ ReceiptIntegrityVerified=$true; MachineBound=$true; TransactionId=([guid]::NewGuid()).ToString('D'); ReleaseManifestSha256=$releaseManifestSha256; BaselineEvidenceSha256=$receipt.BaselineEvidenceSha256; CompositeBaselineEvidenceSha256=$receipt.CompositeBaselineEvidenceSha256; PostInstallStateEvidenceSha256=$receipt.PostInstallStateEvidenceSha256 }
    $rejected = $false
    try { Test-MBEndpointDetachEvidence -ReceiptVerification $wrongTransaction -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $device | Out-Null } catch { $rejected = $_.Exception.Message -match 'not bound to the authenticated install transaction' }
    if (-not $rejected) { throw 'FAIL: post-install state bound to another install transaction was accepted.' }

    $wrongManifest = [pscustomobject]@{ ReceiptIntegrityVerified=$true; MachineBound=$true; TransactionId=$installTransactionId.ToString('D'); ReleaseManifestSha256=('B' * 64); BaselineEvidenceSha256=$receipt.BaselineEvidenceSha256; CompositeBaselineEvidenceSha256=$receipt.CompositeBaselineEvidenceSha256; PostInstallStateEvidenceSha256=$receipt.PostInstallStateEvidenceSha256 }
    $rejected = $false
    try { Test-MBEndpointDetachEvidence -ReceiptVerification $wrongManifest -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $device | Out-Null } catch { $rejected = $_.Exception.Message -match 'not bound to the authenticated install transaction' }
    if (-not $rejected) { throw 'FAIL: post-install state bound to another release manifest was accepted.' }

    $tamperedComposite = [IO.File]::ReadAllText($compositePath) + ' '
    [IO.File]::WriteAllText($compositePath, $tamperedComposite)
    $rejected = $false
    try {
        Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $device | Out-Null
    }
    catch {
        $rejected = $_.Exception.Message -match 'digest does not match'
    }
    if (-not $rejected) { throw 'FAIL: modified composite baseline was not rejected.' }

    $wrongDevice = [guid]::NewGuid()
    $rejected = $false
    try {
        Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $wrongDevice | Out-Null
    }
    catch {
        $rejected = $true
    }
    if (-not $rejected) { throw 'FAIL: mismatched endpoint identity was not rejected.' }

    $missingDigest = [pscustomobject]@{
        ReceiptIntegrityVerified = $true
        MachineBound = $true
        BaselineEvidenceSha256 = $receipt.BaselineEvidenceSha256
        CompositeBaselineEvidenceSha256 = $receipt.CompositeBaselineEvidenceSha256
        PostInstallStateEvidenceSha256 = $null
    }
    $rejected = $false
    try {
        Test-MBEndpointDetachEvidence -ReceiptVerification $missingDigest -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -PostInstallStatePath $postInstallPath -ExpectedDeviceId $device | Out-Null
    }
    catch {
        $rejected = $_.Exception.Message -match 'does not contain all required'
    }
    if (-not $rejected) { throw 'FAIL: missing post-install digest was not rejected.' }

    $valueSnapshot = [pscustomobject]@{
        Exists = $true
        Kind = 'String'
        Value = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
    }
    $expectedPost = [pscustomobject]@{
        DeviceId = $device.ToString('D')
        DeviceRegistryPath = $deviceRegistryPath
        FxRegistryPath = $fxRegistryPath
        Values = [pscustomobject]@{
            EndpointEffect = [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
            FxAssociation = $valueSnapshot
            CompositeFx = [pscustomobject]@{ Exists = $true; Kind = 'MultiString'; Value = @('{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}') }
        }
        Acl = [pscustomobject]@{
            DeviceKeySddl = 'O:SYG:SYD:AI(A;CI;KA;;;SY)'
            FxKeySddl = 'O:SYG:SYD:AI(A;CI;KA;;;SY)'
        }
    }
    $currentPost = $expectedPost | ConvertTo-Json -Depth 8 | ConvertFrom-Json

    $match = & $compareCommand -ExpectedEvidence $expectedPost -CurrentSnapshot $currentPost
    if (-not $match.PostInstallStateMatches -or $match.Differences.Count -ne 0 -or $match.OwnershipProven -or $match.IsExecutionAuthorized) {
        throw 'FAIL: unchanged post-install state was not accepted as read-only evidence.'
    }

    $changedValue = $currentPost | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    $changedValue.Values.FxAssociation.Value = '{11111111-1111-1111-1111-111111111111}'
    $valueDiff = & $compareCommand -ExpectedEvidence $expectedPost -CurrentSnapshot $changedValue
    if ($valueDiff.PostInstallStateMatches -or @($valueDiff.Differences | Where-Object { $_ -eq 'RegistryValueChanged:FxAssociation' }).Count -ne 1) {
        throw 'FAIL: externally changed endpoint association was not detected.'
    }

    $changedAcl = $currentPost | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    $changedAcl.Acl.FxKeySddl = 'O:SYG:SYD:AI(A;CI;KA;;;BA)'
    $aclDiff = & $compareCommand -ExpectedEvidence $expectedPost -CurrentSnapshot $changedAcl
    if ($aclDiff.PostInstallStateMatches -or @($aclDiff.Differences | Where-Object { $_ -eq 'AclChanged:FxKeySddl' }).Count -ne 1) {
        throw 'FAIL: externally changed FxProperties ACL was not detected.'
    }

    $missingAcl = $currentPost | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    $missingAcl.Acl.FxKeySddl = $null
    $missingAclDiff = & $compareCommand -ExpectedEvidence $expectedPost -CurrentSnapshot $missingAcl
    if ($missingAclDiff.PostInstallStateMatches -or @($missingAclDiff.Differences | Where-Object { $_ -eq 'AclUnavailable:FxKeySddl' }).Count -ne 1) {
        throw 'FAIL: unavailable ACL did not fail closed.'
    }

    $wrongPath = $currentPost | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    $wrongPath.FxRegistryPath = $wrongPath.FxRegistryPath + '\Unexpected'
    $rejected = $false
    try {
        & $compareCommand -ExpectedEvidence $expectedPost -CurrentSnapshot $wrongPath | Out-Null
    }
    catch {
        $rejected = $_.Exception.Message -match 'paths do not match'
    }
    if (-not $rejected) { throw 'FAIL: evidence bound to a different Registry path was not rejected.' }

    Write-Host 'PASS: detach evidence digest binding, endpoint identity, ACL/value comparison, and fail-closed read-only behavior.'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
