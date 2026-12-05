$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachTransaction.psm1') -Force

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
    $blocked = $false
    try {
        New-MBEndpointDetachTransaction -Plan $plan -JournalPath $journalPath -PostInstallEvidencePath (Join-Path $root 'missing-post-install.json') -ExpectedPostInstallEvidenceSha256 ('0' * 64) -TransactionId $transaction | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: transaction preparation accepted missing authenticated post-install evidence.' }
    if (Test-Path -LiteralPath $journalPath) { throw 'FAIL: failed preflight created a recovery journal.' }

    $blocked = $false
    try {
        Invoke-MBEndpointDetachTransaction -Plan $plan -JournalPath $journalPath -ExpectedDeviceId $device -ExpectedTransactionId $transaction
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: executor accepted a plan without proven ownership and authorization.' }

    $badPlan = $plan | Select-Object *
    $badPlan.RegistryPath = 'HKLM\SOFTWARE\OtherEndpoint\FxProperties'
    $blocked = $false
    try {
        New-MBEndpointDetachTransaction -Plan $badPlan -JournalPath (Join-Path $root 'bad-path.json') -PostInstallEvidencePath (Join-Path $root 'missing-post-install.json') -ExpectedPostInstallEvidenceSha256 ('0' * 64) -TransactionId ([guid]::NewGuid()) | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: transaction accepted missing post-install evidence for a mismatched Registry path.' }

    Write-Host 'PASS: endpoint detach transaction requires authenticated live post-install evidence, creates no journal on failed preflight, and keeps executor fail-closed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
