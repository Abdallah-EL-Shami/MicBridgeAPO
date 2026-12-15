$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_detach_executor.psm1') -Force

# This is an isolated CI-only endpoint under HKLM. It never targets a real audio endpoint.
$device=[guid]::NewGuid()
$endpoint='HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{'+$device.ToString('D')+'}'
$fxPath=$endpoint+'\FxProperties'
$provider='Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{'+$device.ToString('D')+'}\FxProperties'
$journalRoot=Join-Path ([IO.Path]::GetTempPath()) ('CleanDetachExecutor-'+[guid]::NewGuid().ToString('N'))
$journal=Join-Path $journalRoot 'detach.json'
$clsid='{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$effect='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'
$association='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'
$composite='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
$vendorA='{11111111-1111-1111-1111-111111111111}'
$vendorB='{22222222-2222-2222-2222-222222222222}'
$created=$false
try {
 New-Item -ItemType Directory -Path $journalRoot -Force|Out-Null
 New-Item -Path $provider -Force|Out-Null
 $created=$true
 Set-ItemProperty -LiteralPath $provider -Name $association -Value '{00000000-0000-0000-0000-000000000000}' -Type String
 Set-ItemProperty -LiteralPath $provider -Name $composite -Value ([string[]]@($vendorA,$clsid,$vendorB)) -Type MultiString
 Set-ItemProperty -LiteralPath $provider -Name 'UnrelatedValue' -Value 'preserve-me' -Type String

 $baseline=[pscustomobject]@{DeviceId=$device.ToString('D');PrevEndpointEffect=$null;PrevFxAssociation=$null;CreatedFx=$false}
 $compositeBaseline=[pscustomobject]@{DeviceId=$device.ToString('D');Exists=$true;Kind='MultiString';Value=@($vendorA,$vendorB)}
 $result=Invoke-MBEndpointDetach -DeviceId $device -Baseline $baseline -CompositeBaseline $compositeBaseline -JournalPath $journal -RegistryPath $fxPath

 $key=Get-Item -LiteralPath $provider
 try {
  if($key.GetValueNames() -contains $effect){throw 'Endpoint effect value was not restored to its absent baseline.'}
  if($key.GetValueNames() -contains $association){throw 'Association value was not restored to its absent baseline.'}
  $chain=[string[]]$key.GetValue($composite,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
  if($chain.Count -ne 2 -or $chain[0] -cne $vendorA -or $chain[1] -cne $vendorB){throw 'Third-party composite entries/order were not preserved.'}
  if($key.GetValue('UnrelatedValue') -cne 'preserve-me'){throw 'Unrelated FxProperties value was modified.'}
 } finally {$key.Close()}

 # A second invocation must verify the completed snapshot and must not replay a registry mutation.
 $again=Invoke-MBEndpointDetach -DeviceId $device -Baseline $baseline -CompositeBaseline $compositeBaseline -JournalPath $journal -RegistryPath $fxPath
 if($again.Journal.Steps[0].State -ne 'Completed' -or $again.Journal.Steps[0].Attempts -ne 1){throw 'Completed detach was replayed instead of verified.'}
 Write-Host 'PASS: integrated detach executor, endpoint identity binding, registry rollback, third-party FX preservation, unrelated value preservation and completed-step idempotency.'
} finally {
 if($created){Remove-Item -LiteralPath $provider -Recurse -Force -ErrorAction SilentlyContinue}
 Remove-Item -LiteralPath $journalRoot -Recurse -Force -ErrorAction SilentlyContinue
}
