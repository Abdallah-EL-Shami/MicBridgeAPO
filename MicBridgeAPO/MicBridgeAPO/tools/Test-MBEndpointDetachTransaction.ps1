$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachTransaction.psm1') -Force

$command = Get-Command New-MBEndpointDetachTransaction
$required = @('ReceiptPath','BaselinePath','CompositeBaselinePath','PostInstallStatePath','ExpectedDeviceId','JournalPath','TransactionId')
foreach ($name in $required) {
    if ($command.Parameters.Keys -notcontains $name) {
        throw "FAIL: transaction boundary is missing required authenticated input '$name'."
    }
}
if ($command.Parameters.Keys -contains 'Plan' -or $command.Parameters.Keys -contains 'PostInstallComparison') {
    throw 'FAIL: transaction boundary must not accept caller-supplied plan or comparison objects.'
}

$bindingSource = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachTransaction.psm1') -Raw
foreach ($requiredBindingText in @(
    "Import-Module (Join-Path \$PSScriptRoot 'MicBridge.EndpointDetachJournalBinding.psm1')",
    'New-MBEndpointDetachJournalBinding -JournalPath \$JournalPath',
    'Test-MBEndpointDetachJournalBinding -JournalPath \$JournalPath',
    'durable journal binding did not verify',
    "Remove-Item -LiteralPath (\$JournalPath + '.binding')"
)) {
    if (-not $bindingSource.Contains($requiredBindingText)) {
        throw "FAIL: transaction does not enforce journal binding contract '$requiredBindingText'."
    }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeEndpointDetachTransaction-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
try {
    $device = [guid]::NewGuid()
    $transaction = [guid]::NewGuid()
    $fakePlan = [pscustomobject]@{
        IsReadOnly=$true
        PostInstallStateVerified=$true
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        DeviceId=$device.ToString('D')
        RegistryPath=('HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{' + $device.ToString('D') + '}\FxProperties')
    }

    $blocked = $false
    try {
        New-MBEndpointDetachTransaction -Plan $fakePlan -JournalPath (Join-Path $root 'forged.json') -TransactionId $transaction | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: fabricated caller-supplied plan was accepted.' }
    if (Test-Path -LiteralPath (Join-Path $root 'forged.json')) { throw 'FAIL: rejected fabricated plan created a journal.' }

    $plan = [pscustomobject]@{IsExecutionAuthorized=$false;OwnershipProven=$false}
    $blocked = $false
    try {
        Invoke-MBEndpointDetachTransaction -Plan $plan -JournalPath (Join-Path $root 'forged.json') -ExpectedDeviceId $device -ExpectedTransactionId $transaction
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: executor accepted a plan without proven ownership and authorization.' }
# Static security contract: all journal-path and ACL checks must precede creation.
$transactionSource = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachTransaction.psm1') -Raw
foreach ($requiredText in @(
    'journal already exists; refusing to overwrite',
    'journal directory cannot be a reparse point',
    'must have protected inheritance and the Administrators owner',
    'grants access to an unapproved principal',
    'requires explicit Administrators and SYSTEM FullControl rules'
)) {
    if (-not $transactionSource.Contains($requiredText)) {
        throw "FAIL: detach journal security contract is missing '$requiredText'."
    }
}
$journalGuard = $transactionSource.IndexOf('journal already exists; refusing to overwrite',[StringComparison]::Ordinal)
$journalCreate = $transactionSource.IndexOf('New-MBRecoveryJournal -Path $JournalPath',[StringComparison]::Ordinal)
if ($journalGuard -lt 0 -or $journalCreate -lt 0 -or $journalGuard -ge $journalCreate) {
    throw 'FAIL: journal overwrite protection must run before journal creation.'
}
$aclGuard = $transactionSource.IndexOf('requires explicit Administrators and SYSTEM FullControl rules',[StringComparison]::Ordinal)
if ($aclGuard -lt 0 -or $aclGuard -ge $journalCreate) {
    throw 'FAIL: journal ACL validation must run before journal creation.'
}

Write-Host 'PASS: authenticated transaction boundary, forged-plan rejection, protected journal path, and fail-closed execution.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
