$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.LocalTransactionSigning.psm1') -Force

if (-not $env:ProgramData) { throw 'ProgramData is unavailable.' }
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Local transaction signing test requires an elevated Windows test runner.'
}
$keyName='MicBridgeAPO.InstallTransaction.' + [guid]::NewGuid().ToString('N')
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeLocalSigning-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$payload=Join-Path $root 'transaction-evidence.json'
try {
    [IO.File]::WriteAllText($payload,'{"SchemaVersion":1,"TransactionId":"fixture","State":"Committed"}',[Text.UTF8Encoding]::new($false))
    $created=New-MBLocalTransactionSigningKey -KeyName $keyName
    if (-not $created.Created -or -not $created.KeyFileAclVerified -or $created.ExportPolicy -ne 'None' -or $created.ExternalTrustRequired) { throw 'FAIL: key creation did not enforce local-only non-exportable policy.' }
    $status=Get-MBLocalTransactionSigningKeyStatus -KeyName $keyName
    if (-not $status.Exists -or $status.KeySize -lt 3072 -or -not $status.KeyFileAclVerified -or $status.ExportPolicy -ne 'None') { throw 'FAIL: key status did not verify the required machine key policy.' }

    $key=[Security.Cryptography.CngKey]::Open($keyName,[Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
    try {
        $exportRejected=$false
        try { [void]$key.Export([Security.Cryptography.CngKeyBlobFormat]::Pkcs8PrivateBlob) } catch { $exportRejected=$true }
        if (-not $exportRejected) { throw 'FAIL: CNG allowed export of the private key.' }
    } finally { $key.Dispose() }

    $signed=Sign-MBLocalTransactionEvidence -PayloadPath $payload -KeyName $keyName
    $verified=Test-MBLocalTransactionEvidenceSignature -PayloadPath $payload -SignatureEvidence $signed
    if (-not $verified.Valid -or $verified.AdministratorResistant -or $verified.ExternalTrustRequired) { throw 'FAIL: valid local transaction signature was not verified with accurate trust-boundary flags.' }

    [IO.File]::AppendAllText($payload,' ')
    $payloadTamperRejected=$false
    try { Test-MBLocalTransactionEvidenceSignature -PayloadPath $payload -SignatureEvidence $signed | Out-Null } catch { $payloadTamperRejected=$_.Exception.Message -match 'digest does not match' }
    if (-not $payloadTamperRejected) { throw 'FAIL: modified transaction payload passed signature verification.' }

    [IO.File]::WriteAllText($payload,'{"SchemaVersion":1,"TransactionId":"fixture","State":"Committed"}',[Text.UTF8Encoding]::new($false))
    $badSignature=[pscustomobject]@{SchemaVersion=1;Algorithm='RSA-SHA256-PKCS1';KeyName=$keyName;PayloadSha256=$signed.PayloadSha256;SignatureBase64=[Convert]::ToBase64String([byte[]](1,2,3,4))}
    $signatureTamperRejected=$false
    try { Test-MBLocalTransactionEvidenceSignature -PayloadPath $payload -SignatureEvidence $badSignature | Out-Null } catch { $signatureTamperRejected=$true }
    if (-not $signatureTamperRejected) { throw 'FAIL: malformed signature passed verification.' }

    $duplicateRejected=$false
    try { New-MBLocalTransactionSigningKey -KeyName $keyName | Out-Null } catch { $duplicateRejected=$_.Exception.Message -match 'already exists' }
    if (-not $duplicateRejected) { throw 'FAIL: key creation silently replaced an existing transaction key.' }

    Write-Host 'PASS: machine-scoped CNG key creation, RSA-3072, non-exportable private key, restricted key-file ACL, signing, verification, payload tamper detection, malformed signature rejection, and no-overwrite behavior.'
    Write-Host 'PASS: local-only trust boundary is explicit; no remote service or external proof is used.'
} finally {
    try {
        $key=[Security.Cryptography.CngKey]::Open($keyName,[Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
        try { $key.Delete() } finally { $key.Dispose() }
    } catch {}
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
