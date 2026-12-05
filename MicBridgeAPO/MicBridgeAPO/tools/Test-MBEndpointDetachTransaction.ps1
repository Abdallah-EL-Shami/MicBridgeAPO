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

    Write-Host 'PASS: transaction boundary requires authenticated receipt/evidence paths, rejects forged plans, and keeps execution fail-closed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
