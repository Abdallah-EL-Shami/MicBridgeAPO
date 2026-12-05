Set-StrictMode -Version Latest

function Test-MBEndpointDetachEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$ReceiptVerification,
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$CompositeBaselinePath,
        [Parameter(Mandatory)][string]$PostInstallStatePath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId
    )

    if ($ExpectedDeviceId -eq [guid]::Empty) {
        throw 'Detach evidence: expected endpoint identity is empty.'
    }

    foreach ($flag in @('ReceiptIntegrityVerified','MachineBound')) {
        if ($ReceiptVerification.PSObject.Properties.Name -notcontains $flag -or -not [bool]$ReceiptVerification.$flag) {
            throw "Detach evidence: receipt verification is missing or false for '$flag'."
        }
    }

    $baselineDigest = [string]$ReceiptVerification.BaselineEvidenceSha256
    $compositeDigest = [string]$ReceiptVerification.CompositeBaselineEvidenceSha256
    $postInstallDigest = [string]$ReceiptVerification.PostInstallStateEvidenceSha256
    if ($baselineDigest -notmatch '^[A-Fa-f0-9]{64}$' -or
        $compositeDigest -notmatch '^[A-Fa-f0-9]{64}$' -or
        $postInstallDigest -notmatch '^[A-Fa-f0-9]{64}$') {
        throw 'Detach evidence: authenticated receipt does not contain all required baseline and post-install SHA-256 digests.'
    }

    foreach ($file in @(
        [pscustomobject]@{Path=$BaselinePath;Expected=$baselineDigest;Label='endpoint baseline'},
        [pscustomobject]@{Path=$CompositeBaselinePath;Expected=$compositeDigest;Label='composite baseline'},
        [pscustomobject]@{Path=$PostInstallStatePath;Expected=$postInstallDigest;Label='post-install endpoint state'}
    )) {
        $item = Get-Item -LiteralPath $file.Path -Force -ErrorAction Stop
        if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw "Detach evidence: $($file.Label) must be a regular non-reparse-point file."
        }
        $actual = (Get-FileHash -LiteralPath $file.Path -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not $actual.Equals($file.Expected,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Detach evidence: $($file.Label) digest does not match the authenticated receipt."
        }
    }

    $baseline = Get-Content -LiteralPath $BaselinePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $composite = Get-Content -LiteralPath $CompositeBaselinePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointPostInstallEvidence.psm1') -Force -ErrorAction Stop
    $postInstall = Test-MBEndpointPostInstallEvidence -EvidencePath $PostInstallStatePath -ExpectedSha256 $postInstallDigest -ExpectedDeviceId $ExpectedDeviceId

    $receiptTransactionId = [guid]::Empty
    $receiptManifestSha256 = [string]$ReceiptVerification.ReleaseManifestSha256
    if ($ReceiptVerification.PSObject.Properties.Name -notcontains 'TransactionId' -or
        -not [guid]::TryParse([string]$ReceiptVerification.TransactionId,[ref]$receiptTransactionId) -or
        $receiptTransactionId -eq [guid]::Empty -or
        $receiptManifestSha256 -notmatch '^[A-Fa-f0-9]{64}    $baselineDevice = [guid]::Empty
    $compositeDevice = [guid]::Empty
    if (-not [guid]::TryParse([string]$baseline.DeviceId,[ref]$baselineDevice) -or $baselineDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: endpoint baseline identity does not match the requested endpoint.'
    }
    if (-not [guid]::TryParse([string]$composite.DeviceId,[ref]$compositeDevice) -or $compositeDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: composite baseline identity does not match the requested endpoint.'
    }

    foreach ($field in @('PrevEndpointEffect','PrevFxAssociation','DevKeySddl','FxKeySddl','CreatedFx')) {
        if ($baseline.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: endpoint baseline is missing '$field'."
        }
    }
    foreach ($field in @('Exists','Kind','Value')) {
        if ($composite.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: composite baseline is missing '$field'."
        }
    }
    if ($composite.Exists -isnot [bool] -or $composite.Value -isnot [array] -or
        ($composite.Exists -and [string]$composite.Kind -ne 'MultiString')) {
        throw 'Detach evidence: composite baseline schema is invalid.'
    }

    [pscustomobject]@{
        IsReadOnly = $true
        EvidenceIntegrityVerified = $true
        OwnershipProven = $false
        IsExecutionAuthorized = $false
        EndpointIdentityVerified = $true
        Baseline = $baseline
        CompositeBaseline = $composite
        PostInstallEvidence = $postInstall.Evidence
        PostInstallEvidenceIntegrityVerified = $postInstall.EvidenceIntegrityVerified
        Note = 'Authenticated baseline and post-install snapshots establish evidence integrity only; current-state equality is a separate read-only preflight and neither proves historical ownership nor authorizes Registry restoration.'
    }
}

Export-ModuleMember -Function Test-MBEndpointDetachEvidence
) {
        throw 'Detach evidence: authenticated receipt is missing its install transaction or release manifest identity.'
    }
    $postInstallTransactionId = [guid]::Empty
    if (-not [guid]::TryParse([string]$postInstall.Evidence.TransactionId,[ref]$postInstallTransactionId) -or
        $postInstallTransactionId -ne $receiptTransactionId -or
        -not [string]::Equals([string]$postInstall.Evidence.ReleaseManifestSha256,$receiptManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Detach evidence: post-install state is not bound to the authenticated install transaction and release manifest.'
    }

    $baselineDevice = [guid]::Empty
    $compositeDevice = [guid]::Empty
    if (-not [guid]::TryParse([string]$baseline.DeviceId,[ref]$baselineDevice) -or $baselineDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: endpoint baseline identity does not match the requested endpoint.'
    }
    if (-not [guid]::TryParse([string]$composite.DeviceId,[ref]$compositeDevice) -or $compositeDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: composite baseline identity does not match the requested endpoint.'
    }

    foreach ($field in @('PrevEndpointEffect','PrevFxAssociation','DevKeySddl','FxKeySddl','CreatedFx')) {
        if ($baseline.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: endpoint baseline is missing '$field'."
        }
    }
    foreach ($field in @('Exists','Kind','Value')) {
        if ($composite.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: composite baseline is missing '$field'."
        }
    }
    if ($composite.Exists -isnot [bool] -or $composite.Value -isnot [array] -or
        ($composite.Exists -and [string]$composite.Kind -ne 'MultiString')) {
        throw 'Detach evidence: composite baseline schema is invalid.'
    }

    [pscustomobject]@{
        IsReadOnly = $true
        EvidenceIntegrityVerified = $true
        OwnershipProven = $false
        IsExecutionAuthorized = $false
        EndpointIdentityVerified = $true
        Baseline = $baseline
        CompositeBaseline = $composite
        PostInstallEvidence = $postInstall.Evidence
        PostInstallEvidenceIntegrityVerified = $postInstall.EvidenceIntegrityVerified
        Note = 'Authenticated baseline and post-install snapshots establish evidence integrity only; current-state equality is a separate read-only preflight and neither proves historical ownership nor authorizes Registry restoration.'
    }
}

Export-ModuleMember -Function Test-MBEndpointDetachEvidence
) {
        throw 'Detach evidence: authenticated receipt is missing its install transaction or release manifest identity.'
    }
    $postInstallTransactionId = [guid]::Empty
    if (-not [guid]::TryParse([string]$postInstall.Evidence.TransactionId,[ref]$postInstallTransactionId) -or
        $postInstallTransactionId -ne $receiptTransactionId -or
        -not [string]::Equals([string]$postInstall.Evidence.ReleaseManifestSha256,$receiptManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Detach evidence: post-install state is not bound to the authenticated install transaction and release manifest.'
    }
    $baselineDevice = [guid]::Empty
    $compositeDevice = [guid]::Empty
    if (-not [guid]::TryParse([string]$baseline.DeviceId,[ref]$baselineDevice) -or $baselineDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: endpoint baseline identity does not match the requested endpoint.'
    }
    if (-not [guid]::TryParse([string]$composite.DeviceId,[ref]$compositeDevice) -or $compositeDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: composite baseline identity does not match the requested endpoint.'
    }

    foreach ($field in @('PrevEndpointEffect','PrevFxAssociation','DevKeySddl','FxKeySddl','CreatedFx')) {
        if ($baseline.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: endpoint baseline is missing '$field'."
        }
    }
    foreach ($field in @('Exists','Kind','Value')) {
        if ($composite.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: composite baseline is missing '$field'."
        }
    }
    if ($composite.Exists -isnot [bool] -or $composite.Value -isnot [array] -or
        ($composite.Exists -and [string]$composite.Kind -ne 'MultiString')) {
        throw 'Detach evidence: composite baseline schema is invalid.'
    }

    [pscustomobject]@{
        IsReadOnly = $true
        EvidenceIntegrityVerified = $true
        OwnershipProven = $false
        IsExecutionAuthorized = $false
        EndpointIdentityVerified = $true
        Baseline = $baseline
        CompositeBaseline = $composite
        PostInstallEvidence = $postInstall.Evidence
        PostInstallEvidenceIntegrityVerified = $postInstall.EvidenceIntegrityVerified
        Note = 'Authenticated baseline and post-install snapshots establish evidence integrity only; current-state equality is a separate read-only preflight and neither proves historical ownership nor authorizes Registry restoration.'
    }
}

Export-ModuleMember -Function Test-MBEndpointDetachEvidence
) {
        throw 'Detach evidence: authenticated receipt is missing its install transaction or release manifest identity.'
    }
    $postInstallTransactionId = [guid]::Empty
    if (-not [guid]::TryParse([string]$postInstall.Evidence.TransactionId,[ref]$postInstallTransactionId) -or
        $postInstallTransactionId -ne $receiptTransactionId -or
        -not [string]::Equals([string]$postInstall.Evidence.ReleaseManifestSha256,$receiptManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Detach evidence: post-install state is not bound to the authenticated install transaction and release manifest.'
    }

    $baselineDevice = [guid]::Empty
    $compositeDevice = [guid]::Empty
    if (-not [guid]::TryParse([string]$baseline.DeviceId,[ref]$baselineDevice) -or $baselineDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: endpoint baseline identity does not match the requested endpoint.'
    }
    if (-not [guid]::TryParse([string]$composite.DeviceId,[ref]$compositeDevice) -or $compositeDevice -ne $ExpectedDeviceId) {
        throw 'Detach evidence: composite baseline identity does not match the requested endpoint.'
    }

    foreach ($field in @('PrevEndpointEffect','PrevFxAssociation','DevKeySddl','FxKeySddl','CreatedFx')) {
        if ($baseline.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: endpoint baseline is missing '$field'."
        }
    }
    foreach ($field in @('Exists','Kind','Value')) {
        if ($composite.PSObject.Properties.Name -notcontains $field) {
            throw "Detach evidence: composite baseline is missing '$field'."
        }
    }
    if ($composite.Exists -isnot [bool] -or $composite.Value -isnot [array] -or
        ($composite.Exists -and [string]$composite.Kind -ne 'MultiString')) {
        throw 'Detach evidence: composite baseline schema is invalid.'
    }

    [pscustomobject]@{
        IsReadOnly = $true
        EvidenceIntegrityVerified = $true
        OwnershipProven = $false
        IsExecutionAuthorized = $false
        EndpointIdentityVerified = $true
        Baseline = $baseline
        CompositeBaseline = $composite
        PostInstallEvidence = $postInstall.Evidence
        PostInstallEvidenceIntegrityVerified = $postInstall.EvidenceIntegrityVerified
        Note = 'Authenticated baseline and post-install snapshots establish evidence integrity only; current-state equality is a separate read-only preflight and neither proves historical ownership nor authorizes Registry restoration.'
    }
}

Export-ModuleMember -Function Test-MBEndpointDetachEvidence
