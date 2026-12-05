$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachTransaction.psm1') -Force
$recoveryModule = Import-Module (Join-Path $PSScriptRoot 'MicBridge.RecoveryJournal.psm1') -Force -PassThru
$readRecoveryJournal = $recoveryModule.ExportedFunctions['Read-MBRecoveryJournal']
if ($null -eq $readRecoveryJournal) { throw 'FAIL: recovery journal reader was not exported by its module.' }

$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeEndpointDetachTransaction-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
try {
    Protect-MBRecoveryDirectory -Path $root | Out-Null
    $device = [guid]::NewGuid()
    $transaction = [guid]::NewGuid()
    $plan = [pscustomobject]@{
        IsReadOnly=$true
        PostInstallStateVerified=$true
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        DeviceId=$device.ToString('D')
        RegistryPath=("HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{" + $device.ToString('D') + "}\FxProperties")
    }
    $journalPath = Join-Path $root 'endpoint-detach.json'
    $prepared = New-MBEndpointDetachTransaction -Plan $plan -JournalPath $journalPath -TransactionId $transaction
    if (-not $prepared.IsReadOnly -or -not $prepared.Prepared -or $prepared.ExecutionAuthorized -or $prepared.OwnershipProven) {
        throw 'FAIL: transaction preparation did not remain read-only and unauthorized.'
    }
    $journal = & $readRecoveryJournal -Path $journalPath -ExpectedOperation EndpointDetach -ExpectedDeviceId $device -ExpectedStepIds @('RestoreEndpointValues','RestoreEndpointAcl')
    if ($journal.TransactionId -ne $transaction.ToString('D')) { throw 'FAIL: transaction identifier was not bound into the journal.' }
    if (@($journal.Steps).Count -ne 2 -or @($journal.Steps | Where-Object { $_.State -ne 'Pending' }).Count -ne 0) { throw 'FAIL: prepared journal must contain exactly two Pending steps.' }

    $blocked = $false
    try {
        Invoke-MBEndpointDetachTransaction -Plan $plan -JournalPath $journalPath -ExpectedDeviceId $device -ExpectedTransactionId $transaction
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: executor accepted a plan without proven ownership and authorization.' }

    $badPlan = $plan | Select-Object *
    $badPlan.RegistryPath = 'HKLM\SOFTWARE\OtherEndpoint\FxProperties'
    $blocked = $false
    try {
        New-MBEndpointDetachTransaction -Plan $badPlan -JournalPath (Join-Path $root 'bad-path.json') -TransactionId ([guid]::NewGuid()) | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: transaction accepted a Registry path not bound to the endpoint identity.' }

    Write-Host 'PASS: endpoint detach transaction preparation, protected journal, transaction/device binding, and fail-closed executor gate.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
