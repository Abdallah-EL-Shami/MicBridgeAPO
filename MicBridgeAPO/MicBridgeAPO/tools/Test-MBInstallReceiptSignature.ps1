$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallReceiptSignature.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'MicBridge.LocalTransactionSigning.psm1') -Force
if(-not $env:ProgramData){throw 'ProgramData is unavailable.'}
if(-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Detached receipt signature test requires an elevated Windows runner.'}
$keyName='MicBridgeAPO.InstallTransaction.'+[guid]::NewGuid().ToString('N')
$root=Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeReceiptSignature-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root|Out-Null
$receipt=Join-Path $root 'install.receipt'
$sidecar=$receipt+'.localsig.json'
try{
 [IO.File]::WriteAllText($receipt,'{"SchemaVersion":6,"TransactionId":"fixture","OwnershipProven":false}',[Text.UTF8Encoding]::new($false))
 $created=New-MBLocalTransactionSigningKey -KeyName $keyName
 if(-not $created.Created -or -not $created.KeyFileAclVerified){throw 'FAIL: local CNG key creation/ACL verification failed.'}
 $keyStatus=Get-MBLocalTransactionSigningKeyStatus -KeyName $keyName
 if(-not $keyStatus.Exists -or -not $keyStatus.KeyFileAclVerified){throw 'FAIL: created machine key could not be reopened and verified.'}
 $keyHandle=[Security.Cryptography.CngKey]::Open($keyName,[Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
 try{$keyUniqueName=[string]$keyHandle.UniqueName}finally{$keyHandle.Dispose()}
 $keyPath=Join-Path (Join-Path $env:ProgramData 'Microsoft\Crypto\Keys') $keyUniqueName
 $keyAcl=Get-Acl -LiteralPath $keyPath
 $keySids=@($keyAcl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) |
  Where-Object{$_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow} |
  ForEach-Object{$_.IdentityReference.Value} | Sort-Object -Unique)
 if(($keySids -join ',') -ne 'S-1-5-18,S-1-5-32-544'){throw 'FAIL: machine key ACL is not limited to SYSTEM and Administrators.'}
 $duplicateKeyRejected=$false
 try{New-MBLocalTransactionSigningKey -KeyName $keyName|Out-Null}catch{$duplicateKeyRejected=$_.Exception.Message -match 'already exists'}
 if(-not $duplicateKeyRejected){throw 'FAIL: existing machine key was replaced or accepted as a new key.'}
 $signed=New-MBInstallReceiptDetachedSignature -ReceiptPath $receipt -KeyName $keyName
 if(-not $signed.Created -or $signed.OwnershipProven -or $signed.IsExecutionAuthorized -or $signed.AdministratorResistant){throw 'FAIL: detached signature reported an unsafe trust state.'}
 $valid=Test-MBInstallReceiptDetachedSignature -ReceiptPath $receipt
 if(-not $valid.Valid -or $valid.OwnershipProven -or $valid.IsExecutionAuthorized){throw 'FAIL: detached receipt signature did not verify safely.'}
 $sidecarAcl=Get-Acl -LiteralPath $sidecar
 $sidecarSids=@($sidecarAcl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) |
  Where-Object{$_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow} |
  ForEach-Object{$_.IdentityReference.Value} | Sort-Object -Unique)
 if(($sidecarSids -join ',') -ne 'S-1-5-18,S-1-5-32-544'){throw 'FAIL: signature sidecar ACL is not limited to SYSTEM and Administrators.'}
 $duplicateRejected=$false
 try{New-MBInstallReceiptDetachedSignature -ReceiptPath $receipt -KeyName $keyName|Out-Null}catch{$duplicateRejected=$_.Exception.Message -match 'already exists'}
 if(-not $duplicateRejected){throw 'FAIL: sidecar creation overwrote existing signature history.'}
 [IO.File]::AppendAllText($receipt,' ')
 $receiptTamperRejected=$false
 try{Test-MBInstallReceiptDetachedSignature -ReceiptPath $receipt|Out-Null}catch{$receiptTamperRejected=$true}
 if(-not $receiptTamperRejected){throw 'FAIL: modified receipt passed detached signature verification.'}
 [IO.File]::WriteAllText($receipt,'{"SchemaVersion":6,"TransactionId":"fixture","OwnershipProven":false}',[Text.UTF8Encoding]::new($false))
 [IO.File]::WriteAllText($sidecar,'{"SchemaVersion":1,"Purpose":"tampered"}',[Text.UTF8Encoding]::new($false))
 $sidecarTamperRejected=$false
 try{Test-MBInstallReceiptDetachedSignature -ReceiptPath $receipt|Out-Null}catch{$sidecarTamperRejected=$true}
 if(-not $sidecarTamperRejected){throw 'FAIL: modified sidecar passed verification.'}
 Remove-Item -LiteralPath $sidecar -Force
 $missingRejected=$false
 try{Test-MBInstallReceiptDetachedSignature -ReceiptPath $receipt|Out-Null}catch{$missingRejected=$_.Exception.Message -match 'missing'}
 if(-not $missingRejected){throw 'FAIL: missing sidecar was not rejected.'}
 Write-Host 'PASS: detached receipt signature, atomic sidecar creation, restricted ACL, duplicate refusal, receipt tamper detection, sidecar tamper detection, and missing-sidecar rejection.'
 Write-Host 'PASS: signature is local-only integrity evidence; it does not prove registry ownership or authorize cleanup.'
}finally{
 try{$key=[Security.Cryptography.CngKey]::Open($keyName,[Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey);try{$key.Delete()}finally{$key.Dispose()}}catch{}
 Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
