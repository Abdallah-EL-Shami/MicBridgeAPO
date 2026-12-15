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
 Write-Host 'PASS: registry snapshot JSON round-trip, value/type restoration, missing-value cleanup and empty-key removal.'
} finally {
 if($key){$key.Close()}
 $root.DeleteSubKeyTree($sub,$false)
}
