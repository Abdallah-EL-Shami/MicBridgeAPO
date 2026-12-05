Set-StrictMode -Version Latest

$script:MBEndpointDetachStepIds = @('RestoreEndpointValues','RestoreEndpointAcl')

function New-MBEndpointDetachTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Plan,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId
    )

    $deviceId = [guid]::Empty
    if (-not [bool]$Plan.IsReadOnly -or
        -not [bool]$Plan.PostInstallStateVerified -or
        [bool]$Plan.OwnershipProven -or
        [bool]$Plan.IsExecutionAuthorized -or
        -not [guid]::TryParse([string]$Plan.DeviceId,[ref]$deviceId) -or
        $deviceId -eq [guid]::Empty -or
        $TransactionId -eq [guid]::Empty) {
        throw 'Endpoint detach transaction: plan identity or read-only authorization state is invalid.'
    }

    $registryPath = [string]$Plan.RegistryPath
    $pathMatch = [regex]::Match($registryPath,'^HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Capture\\\{(?<id>[0-9A-Fa-f-]{36})\}\\FxProperties$')
    $pathDeviceId = [guid]::Empty
    if (-not $pathMatch.Success -or
        -not [guid]::TryParse($pathMatch.Groups['id'].Value,[ref]$pathDeviceId) -or
        $pathDeviceId -ne $deviceId) {
        throw 'Endpoint detach transaction: Registry path does not identify the planned capture endpoint.'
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
    $journal = New-MBRecoveryJournal -Path $JournalPath -Operation EndpointDetach -DeviceId $deviceId -TransactionId $TransactionId -StepIds $script:MBEndpointDetachStepIds
    [pscustomobject]@{
        IsReadOnly = $true
        Prepared = $true
        TransactionId = $journal.TransactionId
        DeviceId = $journal.DeviceId
        JournalPath = $JournalPath
        StepIds = [string[]]$script:MBEndpointDetachStepIds
        ExecutionAuthorized = $false
        OwnershipProven = $false
        Note = 'Durable recovery journal prepared only. No Registry value or ACL was changed.'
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
