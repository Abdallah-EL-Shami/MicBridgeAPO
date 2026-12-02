$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachEvidence.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('MBDetachEvidence-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
    $device=[guid]::NewGuid()
    $baselinePath=Join-Path $root 'baseline.json'
    $compositePath=Join-Path $root 'composite.json'
    $baseline=[ordered]@{DeviceId=$device.ToString('D');PrevEndpointEffect=$null;PrevFxAssociation=$null;DevKeySddl='D:P';FxKeySddl='D:P';CreatedFx=$false}
    $composite=[ordered]@{DeviceId=$device.ToString('D');Exists=$false;Kind='MultiString';Value=@()}
    [IO.File]::WriteAllText($baselinePath,(ConvertTo-Json $baseline -Compress))
    [IO.File]::WriteAllText($compositePath,(ConvertTo-Json $composite -Compress))
    $receipt=[pscustomobject]@{ReceiptIntegrityVerified=$true;MachineBound=$true;BaselineEvidenceSha256=(Get-FileHash $baselinePath -Algorithm SHA256).Hash;CompositeBaselineEvidenceSha256=(Get-FileHash $compositePath -Algorithm SHA256).Hash}
    $result=Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -ExpectedDeviceId $device
    if (-not $result.IsReadOnly -or -not $result.EvidenceIntegrityVerified -or $result.OwnershipProven -or $result.IsExecutionAuthorized -or $result.Baseline.DeviceId -ne $device.ToString('D')) { throw 'FAIL: valid evidence was not accepted read-only.' }
    $tamper=[IO.File]::ReadAllText($compositePath)+' '
    [IO.File]::WriteAllText($compositePath,$tamper)
    $rejected=$false
    try { Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -ExpectedDeviceId $device | Out-Null } catch { $rejected=$_.Exception.Message -match 'digest does not match' }
    if (-not $rejected) { throw 'FAIL: modified composite baseline was not rejected.' }
    $wrong=[guid]::NewGuid()
    $rejected=$false
    try { Test-MBEndpointDetachEvidence -ReceiptVerification $receipt -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -ExpectedDeviceId $wrong | Out-Null } catch { $rejected=$true }
    if (-not $rejected) { throw 'FAIL: mismatched endpoint identity was not rejected.' }
    $missingDigest=[pscustomobject]@{ReceiptIntegrityVerified=$true;MachineBound=$true;BaselineEvidenceSha256=$receipt.BaselineEvidenceSha256;CompositeBaselineEvidenceSha256=$null}
    $rejected=$false
    try { Test-MBEndpointDetachEvidence -ReceiptVerification $missingDigest -BaselinePath $baselinePath -CompositeBaselinePath $compositePath -ExpectedDeviceId $device | Out-Null } catch { $rejected=$_.Exception.Message -match 'does not contain both' }
    if (-not $rejected) { throw 'FAIL: missing composite digest was not rejected.' }
    Write-Host 'PASS: detach evidence digest binding, endpoint identity, and read-only rejection of missing or altered evidence.'
} finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
