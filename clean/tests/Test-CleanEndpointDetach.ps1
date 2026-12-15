$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_detach_plan.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_detach_journal.psm1') -Force
$device=[guid]::NewGuid()
$clsid='{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$assoc='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'
$composite='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
$vendorA='{11111111-1111-1111-1111-111111111111}'
$vendorB='{22222222-2222-2222-2222-222222222222}'
$path='HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{'+$device.ToString('D')+'}\FxProperties'
$baseline=[pscustomobject]@{DeviceId=$device.ToString('D');PrevEndpointEffect=$null;PrevFxAssociation=$null;CreatedFx=$false}
$compositeBaseline=[pscustomobject]@{DeviceId=$device.ToString('D');Exists=$false;Kind='MultiString';Value=@()}
$snapshot=[pscustomobject]@{RegistryPath=$path;Values=@(
 [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7';Exists=$false;Kind='String';Value=$null},
 [pscustomobject]@{Name=$assoc;Exists=$true;Kind='String';Value='{00000000-0000-0000-0000-000000000000}'},
 [pscustomobject]@{Name=$composite;Exists=$true;Kind='MultiString';Value=@($vendorA,$clsid,$vendorB)}
)}
$p=New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $snapshot
if($p.PreservedCompositeEntries.Count -ne 2 -or $p.PreservedCompositeEntries[0] -ne $vendorA -or $p.PreservedCompositeEntries[1] -ne $vendorB){throw 'Third-party chain/order not preserved.'}
if($p.AssociationRestore.Exists -or $p.CompositeRestore.Value.Count -ne 2){throw 'Detach plan restore data incorrect.'}
$blocked=$false
try{$bad=$snapshot|Select-Object *;$bad.RegistryPath='HKLM\wrong';New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $bad|Out-Null}catch{$blocked=$true}
if(-not $blocked){throw 'Mismatched endpoint path accepted.'}
$blocked=$false
try{$bad=$snapshot|Select-Object *;$bad.Values[1].Value=@($vendorA,$vendorB);New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $bad|Out-Null}catch{$blocked=$true}
if(-not $blocked){throw 'Missing MicBridge CLSID accepted.'}
$root=Join-Path ([IO.Path]::GetTempPath()) ('CleanDetach-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force|Out-Null
try{
 $jp=Join-Path $root 'detach.json';$steps=@('RestoreEndpointValues','RefreshEndpointState')
 $j=New-MBEndpointDetachJournal -Path $jp -DeviceId $device -StepIds $steps
 if($j.Operation -ne 'EndpointDetach' -or @($j.Steps).Count -ne 2){throw 'Journal initial state invalid.'}
 $marker=Join-Path $root 'restored.txt'
 $action={ [IO.File]::WriteAllText($marker,'restored') }.GetNewClosure()
 $verify={ (Test-Path -LiteralPath $marker) -and ([IO.File]::ReadAllText($marker) -ceq 'restored') }.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $jp -StepId $steps[0] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $action -Verify $verify
 Invoke-MBEndpointDetachStep -Path $jp -StepId $steps[0] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action {throw 'Completed step replayed'} -Verify $verify
 $failed=$false
 try{Invoke-MBEndpointDetachStep -Path $jp -StepId $steps[1] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action {throw 'simulated failure'} -Verify {$false}}catch{$failed=$true}
 if(-not $failed){throw 'Failed step did not report failure.'}
 $retryFile=Join-Path $root 'retry.txt'
 $retryAction={ [IO.File]::WriteAllText($retryFile,'ok') }.GetNewClosure()
 $retryVerify={Test-Path -LiteralPath $retryFile}.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $jp -StepId $steps[1] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $retryAction -Verify $retryVerify
 $read=Read-MBEndpointDetachJournal -Path $jp -ExpectedDeviceId $device -ExpectedStepIds $steps
 $one=$read.Steps|Where-Object Id -eq $steps[0];$two=$read.Steps|Where-Object Id -eq $steps[1]
 if($one.State -ne 'Completed' -or $one.Attempts -ne 1 -or $two.State -ne 'Completed' -or $two.Attempts -ne 2){throw 'Journal step state/attempt count invalid.'}
 $blocked=$false
 try{Read-MBEndpointDetachJournal -Path $jp -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedStepIds $steps|Out-Null}catch{$blocked=$true}
 if(-not $blocked){throw 'Journal accepted another endpoint.'}
}finally{Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}
Write-Host 'PASS: functional endpoint detach plan, third-party EFX preservation, journal state, retry and resume.'
