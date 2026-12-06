Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.LocalTransactionSigning.psm1') -Force
function Get-MBReceiptSignatureSidecarPath {
 [CmdletBinding()] param([Parameter(Mandatory)][string]$ReceiptPath)
 [IO.Path]::GetFullPath($ReceiptPath) + '.localsig.json'
}
function Set-MBReceiptSignatureSidecarAcl {
 [CmdletBinding()] param([Parameter(Mandatory)][string]$Path)
 $acl=New-Object Security.AccessControl.FileSecurity
 $acl.SetAccessRuleProtection($true,$false)
 $system=New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
 $admins=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
 $user=[Security.Principal.WindowsIdentity]::GetCurrent().User
 if($null -eq $user){throw 'Current Windows user SID is unavailable.'}
 foreach($sid in @($system,$admins,$user)){
  $rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,[Security.AccessControl.FileSystemRights]::FullControl,[Security.AccessControl.AccessControlType]::Allow)
  [void]$acl.AddAccessRule($rule)
 }
 Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
 $actual=Get-Acl -LiteralPath $Path -ErrorAction Stop
 if(-not $actual.AreAccessRulesProtected){throw 'Sidecar ACL inheritance remains enabled.'}
 $allowed=@('S-1-5-18','S-1-5-32-544',$user.Value)|Select-Object -Unique
 $rules=@($actual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
 foreach($entry in $rules){
  if($entry.IsInherited -or ($entry.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $entry.IdentityReference.Value -notin $allowed)){throw 'Sidecar ACL contains an unexpected principal or inherited rule.'}
 }
 foreach($sid in $allowed){
  $match=@($rules|Where-Object{$_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $_.IdentityReference.Value -eq $sid})
  if($match.Count -ne 1 -or (($match[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -ne [Security.AccessControl.FileSystemRights]::FullControl)){throw ('Sidecar ACL is missing a required FullControl rule: '+$sid)}
 }
 $true
}
function New-MBInstallReceiptDetachedSignature {
 [CmdletBinding()] param([Parameter(Mandatory)][string]$ReceiptPath,[string]$KeyName='MicBridgeAPO.InstallTransaction.00000000000000000000000000000000')
 $receipt=Get-Item -LiteralPath $ReceiptPath -Force -ErrorAction Stop
 if($receipt.PSIsContainer -or (($receipt.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0) -or $receipt.Length -lt 1 -or $receipt.Length -gt 16777216){throw 'Receipt must be a regular non-reparse-point file between 1 byte and 16 MiB.'}
 $parent=Get-Item -LiteralPath $receipt.DirectoryName -Force -ErrorAction Stop
 if(-not $parent.PSIsContainer -or (($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0)){throw 'Receipt parent must be a real directory.'}
 $sidecar=Get-MBReceiptSignatureSidecarPath -ReceiptPath $receipt.FullName
 if(Test-Path -LiteralPath $sidecar){throw 'Receipt signature sidecar already exists; refusing to overwrite it.'}
 $signature=Sign-MBLocalTransactionEvidence -PayloadPath $receipt.FullName -KeyName $KeyName
 $document=[ordered]@{SchemaVersion=1;Purpose='MicBridgeAPO.InstallTransactionReceipt.DetachedSignature';ReceiptFileName=[IO.Path]::GetFileName($receipt.FullName);SignatureEvidence=$signature;AdministratorResistant=$false;ExternalTrustRequired=$false}
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$document) -Depth 6 -Compress))
 $temp=Join-Path $receipt.DirectoryName ('.'+[IO.Path]::GetFileName($sidecar)+'.'+[guid]::NewGuid().ToString('N')+'.tmp')
 try{
  $stream=New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
  Set-MBReceiptSignatureSidecarAcl -Path $temp|Out-Null
  [IO.File]::Move($temp,$sidecar)
  Set-MBReceiptSignatureSidecarAcl -Path $sidecar|Out-Null
  [pscustomobject]@{Created=$true;ReceiptPath=$receipt.FullName;SignaturePath=$sidecar;KeyName=$KeyName;Algorithm='RSA-SHA256-PKCS1';AdministratorResistant=$false;ExternalTrustRequired=$false;OwnershipProven=$false;IsExecutionAuthorized=$false}
 }finally{
  [Array]::Clear($bytes,0,$bytes.Length)
  if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}
 }
}
function Test-MBInstallReceiptDetachedSignature {
 [CmdletBinding()] param([Parameter(Mandatory)][string]$ReceiptPath)
 $receipt=Get-Item -LiteralPath $ReceiptPath -Force -ErrorAction Stop
 if($receipt.PSIsContainer -or (($receipt.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0) -or $receipt.Length -lt 1 -or $receipt.Length -gt 16777216){throw 'Receipt must be a regular non-reparse-point file between 1 byte and 16 MiB.'}
 $sidecar=Get-MBReceiptSignatureSidecarPath -ReceiptPath $receipt.FullName
 if(-not(Test-Path -LiteralPath $sidecar -PathType Leaf)){throw 'Required receipt signature sidecar is missing.'}
 $item=Get-Item -LiteralPath $sidecar -Force -ErrorAction Stop
 if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0 -or $item.Length -lt 1 -or $item.Length -gt 65536){throw 'Receipt signature sidecar is not a bounded regular file.'}
 $parent=Get-Item -LiteralPath $item.DirectoryName -Force -ErrorAction Stop
 if(($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0){throw 'Receipt signature parent cannot be a reparse point.'}
 $acl=Get-Acl -LiteralPath $sidecar -ErrorAction Stop
 if(-not $acl.AreAccessRulesProtected){throw 'Receipt signature sidecar ACL is not protected.'}
 $userSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
 $allowed=@('S-1-5-18','S-1-5-32-544',$userSid)|Select-Object -Unique
 $rules=@($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
 foreach($entry in $rules){if($entry.IsInherited -or ($entry.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $entry.IdentityReference.Value -notin $allowed)){throw 'Receipt signature sidecar ACL contains an unexpected rule.'}}
 foreach($sid in $allowed){
  $match=@($rules|Where-Object{$_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $_.IdentityReference.Value -eq $sid})
  if($match.Count -ne 1 -or (($match[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -ne [Security.AccessControl.FileSystemRights]::FullControl)){throw ('Receipt signature sidecar ACL is missing a required rule: '+$sid)}
 }
 $document=[IO.File]::ReadAllText($sidecar,[Text.Encoding]::UTF8)|ConvertFrom-Json -ErrorAction Stop
 if([int]$document.SchemaVersion -ne 1 -or $document.Purpose -cne 'MicBridgeAPO.InstallTransactionReceipt.DetachedSignature' -or $document.ReceiptFileName -cne [IO.Path]::GetFileName($receipt.FullName) -or $document.AdministratorResistant -ne $false -or $document.ExternalTrustRequired -ne $false -or $null -eq $document.SignatureEvidence){throw 'Receipt signature sidecar schema or receipt binding is invalid.'}
 $verified=Test-MBLocalTransactionEvidenceSignature -PayloadPath $receipt.FullName -SignatureEvidence $document.SignatureEvidence
 if(-not $verified.Valid){throw 'Receipt detached signature verification failed.'}
 [pscustomobject]@{Valid=$true;ReceiptPath=$receipt.FullName;SignaturePath=$sidecar;PayloadSha256=$verified.PayloadSha256;KeyName=$verified.KeyName;Algorithm=$verified.Algorithm;AdministratorResistant=$false;ExternalTrustRequired=$false;OwnershipProven=$false;IsExecutionAuthorized=$false;IsReadOnly=$true}
}
Export-ModuleMember -Function New-MBInstallReceiptDetachedSignature,Test-MBInstallReceiptDetachedSignature
