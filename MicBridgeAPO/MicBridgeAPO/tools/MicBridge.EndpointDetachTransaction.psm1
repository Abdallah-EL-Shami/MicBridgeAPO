Set-StrictMode -Version Latest

$script:MBEndpointDetachStepIds = @('RestoreEndpointValues','RestoreEndpointAcl')

function New-MBEndpointDetachTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$CompositeBaselinePath,
        [Parameter(Mandatory)][string]$PostInstallStatePath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId
    )

    if ($ExpectedDeviceId -eq [guid]::Empty -or $TransactionId -eq [guid]::Empty) {
        throw 'Endpoint detach transaction: install endpoint or detach transaction identity is empty.'
    }

    # Authenticate the install receipt and every evidence file inside this boundary.
    # Callers cannot supply a hand-crafted "verified" object or a fabricated plan.
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachEvidence.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointPostInstallEvidence.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachPlan.psm1') -Force -ErrorAction Stop

    $receipt = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if (-not $receipt.ReceiptIntegrityVerified -or -not $receipt.MachineBound) {
        throw 'Endpoint detach transaction: install receipt authentication failed.'
    }
    $evidence = Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $BaselinePath -CompositeBaselinePath $CompositeBaselinePath -PostInstallStatePath $PostInstallStatePath -ExpectedDeviceId $ExpectedDeviceId
    if (-not $evidence.EvidenceIntegrityVerified -or -not $evidence.PostInstallEvidenceIntegrityVerified -or -not $evidence.EndpointIdentityVerified -or [bool]$evidence.OwnershipProven -or [bool]$evidence.IsExecutionAuthorized) {
        throw 'Endpoint detach transaction: authenticated evidence is incomplete or has an invalid authorization state.'
    }

    # Re-read live Registry values and ACLs now; a previously-created comparison
    # object is never accepted as proof that the endpoint still matches.
    $comparison = Compare-MBEndpointPostInstallCurrentState -EvidencePath $PostInstallStatePath -ExpectedSha256 $receipt.PostInstallStateEvidenceSha256 -ExpectedDeviceId $ExpectedDeviceId
    if (-not $comparison.EvidenceIntegrityVerified -or -not $comparison.EndpointIdentityVerified -or -not $comparison.PostInstallStateMatches -or [bool]$comparison.OwnershipProven -or [bool]$comparison.IsExecutionAuthorized) {
        throw 'Endpoint detach transaction: live endpoint Registry or ACL state has drifted; refusing to prepare a journal.'
    }

    $live = Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $fxValues = @(
        [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7';Exists=$live.Values.EndpointEffect.Exists;Kind=$live.Values.EndpointEffect.Kind;Value=$live.Values.EndpointEffect.Value},
        [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0';Exists=$live.Values.FxAssociation.Exists;Kind=$live.Values.FxAssociation.Kind;Value=$live.Values.FxAssociation.Value},
        [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15';Exists=$live.Values.CompositeFx.Exists;Kind=$live.Values.CompositeFx.Kind;Value=$live.Values.CompositeFx.Value}
    )
    $planSnapshot = [pscustomobject]@{RegistryPath=('HKLM\' + $live.FxRegistryPath);Values=$fxValues}
    $plan = New-MBEndpointDetachPlan -Baseline $evidence.Baseline -CompositeBaseline $evidence.CompositeBaseline -CurrentFxSnapshot $planSnapshot -PostInstallComparison $comparison
    if (-not $plan.IsReadOnly -or -not $plan.PostInstallStateVerified -or [bool]$plan.OwnershipProven -or [bool]$plan.IsExecutionAuthorized) {
        throw 'Endpoint detach transaction: generated plan did not remain read-only and unauthorized.'
    }

    $directory = Split-Path -Parent $JournalPath
    if ([string]::IsNullOrWhiteSpace($directory) -or -not (Test-Path -LiteralPath $directory -PathType Container)) {
        throw 'Endpoint detach transaction: journal directory must already exist and be protected.'
    }
    $acl = Get-Acl -LiteralPath $directory -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected -or $acl.Owner -notmatch 'S-1-5-32-544|Administrators') {
        throw 'Endpoint detach transaction: journal directory is not protected for Administrators and SYSTEM.'
    }

    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RecoveryJournal.psm1') -Force -ErrorAction Stop
    $journal = New-MBRecoveryJournal -Path $JournalPath -Operation EndpointDetach -DeviceId $ExpectedDeviceId -TransactionId $TransactionId -StepIds $script:MBEndpointDetachStepIds
    [pscustomobject]@{
        IsReadOnly = $true
        Prepared = $true
        TransactionId = $journal.TransactionId
        InstallTransactionId = $receipt.TransactionId
        ReleaseManifestSha256 = $receipt.ReleaseManifestSha256
        DeviceId = $journal.DeviceId
        JournalPath = $JournalPath
        StepIds = [string[]]$script:MBEndpointDetachStepIds
        ExecutionAuthorized = $false
        OwnershipProven = $false
        Note = 'Receipt, baseline, post-install evidence, and live Registry/ACL state were revalidated internally. A durable recovery journal was prepared only; no Registry value or ACL was changed.'
    }
}

function Invoke-MBEndpointDetachTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Plan,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId,
        [Parameter(Mandatory)][guid]$ExpectedTransactionId
    )
    if (-not [bool]$Plan.IsExecutionAuthorized -or -not [bool]$Plan.OwnershipProven) {
        throw 'Endpoint detach transaction is not authorized: historical ownership and a complete reviewed executor are required.'
    }
    throw 'Endpoint detach execution is intentionally unavailable until transactional Registry and ACL actions, conflict revalidation, and crash-recovery verification are integrated.'
}

Export-ModuleMember -Function New-MBEndpointDetachTransaction,Invoke-MBEndpointDetachTransaction
