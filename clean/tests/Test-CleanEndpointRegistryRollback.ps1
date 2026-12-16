$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_registry_rollback.psm1') -Force
$sub='Software\MicBridgeCleanRollback-'+[guid]::NewGuid().ToString('N')
$root=[Microsoft.Win32.Registry]::CurrentUser
$key=$null
try {
 $key=$root.CreateSubKey($sub)
 $key.SetValue('Effect','{00000000-0000-0000-0000-000000000001}',[Microsoft.Win32.RegistryValueKind]::String)
 $key.SetValue('Association','{00000000-0000-0000-0000-000000000002}',[Microsoft.Win32.RegistryValueKind]::String)
 $key.SetValue('Composite',[string[]]@('{00000000-0000-0000-0000-000000000003}'),[Microsoft.Win32.RegistryValueKind]::MultiString)
 $key.Close();$key=$null
 $path="HKCU\$sub"
 $names=@('Effect','Association','Composite','PreviouslyMissing')
 $snapshot=Get-MBEndpointRegistrySnapshot -RegistryPath $path -ValueNames $names
 $snapshot=ConvertFrom-Json (ConvertTo-Json -InputObject $snapshot -Depth 10)
 if(-not(Test-MBEndpointRegistrySnapshot -Snapshot $snapshot)){throw 'Snapshot JSON round-trip failed.'}
 $key=$root.OpenSubKey($sub,$true)
 $key.SetValue('Effect','changed',[Microsoft.Win32.RegistryValueKind]::String)
 $key.DeleteValue('Association',$false)
 $key.SetValue('PreviouslyMissing','temporary',[Microsoft.Win32.RegistryValueKind]::String)
 $key.Close();$key=$null
 Restore-MBEndpointRegistrySnapshot -Snapshot $snapshot|Out-Null
 if(-not(Test-MBEndpointRegistrySnapshot -Snapshot $snapshot)){throw 'Snapshot values/types were not restored.'}
 $key=$root.OpenSubKey($sub,$false)
 if($key.GetValue('UnrelatedValue',$null) -ne $null){throw 'Unexpected unrelated value appeared.'}
 if($key.GetValueKind('Composite') -ne [Microsoft.Win32.RegistryValueKind]::MultiString){throw 'REG_MULTI_SZ type was not preserved.'}
 $key.Close();$key=$null
 $absent='Software\MicBridgeCleanAbsent-'+[guid]::NewGuid().ToString('N')
 $emptySnapshot=Get-MBEndpointRegistrySnapshot -RegistryPath "HKCU\$absent" -ValueNames @('Effect','Association')
 $temp=$root.CreateSubKey($absent);$temp.SetValue('Effect','temporary',[Microsoft.Win32.RegistryValueKind]::String);$temp.Close()
 Restore-MBEndpointRegistrySnapshot -Snapshot $emptySnapshot|Out-Null
 $temp=$root.OpenSubKey($absent,$false)
 if($temp){$temp.Close();throw 'A transaction-created empty key was not removed.'}

 # A failed Association restore must be surfaced and must not overwrite the live value.
 $associationFailure=[pscustomobject]@{
  RegistryPath=$path;KeyExists=$true
  Values=@([pscustomobject]@{Name='Association';Exists=$true;Kind='String';Value=[byte[]]@(0x41,0x42)})
 }
 $associationFailed=$false
 try { Restore-MBEndpointRegistrySnapshot -Snapshot $associationFailure|Out-Null }
 catch { $associationFailed=$true }
 if(-not $associationFailed){throw 'An invalid Association restore payload was accepted.'}
 $key=$root.OpenSubKey($sub,$false)
 try {
  if($key.GetValue('Association') -cne '{00000000-0000-0000-0000-000000000002}'){throw 'Failed Association restoration changed the live value.'}
 } finally {$key.Close();$key=$null}

 # A failed CompositeFX restore must be surfaced and must leave the existing REG_MULTI_SZ intact.
 $compositeFailure=[pscustomobject]@{
  RegistryPath=$path;KeyExists=$true
  Values=@([pscustomobject]@{Name='Composite';Exists=$true;Kind='MultiString';Value=[string[]]@('Vendor.Entry',$null)})
 }
 $compositeFailed=$false
 try { Restore-MBEndpointRegistrySnapshot -Snapshot $compositeFailure|Out-Null }
 catch { $compositeFailed=$true }
 if(-not $compositeFailed){throw 'An invalid CompositeFX restore payload was accepted.'}
 $key=$root.OpenSubKey($sub,$false)
 try {
  $actualComposite=[string[]]$key.GetValue('Composite',$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
  if($actualComposite.Count -ne 1 -or $actualComposite[0] -cne '{00000000-0000-0000-0000-000000000003}'){throw 'Failed CompositeFX restoration changed the live value.'}
 } finally {$key.Close();$key=$null}
 Write-Host 'PASS: registry snapshot round-trip, exact restoration, missing-value cleanup, empty-key removal, and surfaced Association/CompositeFX restore failures.'

} finally {
 if($key){$key.Close()}
 $root.DeleteSubKeyTree($sub,$false)
}
