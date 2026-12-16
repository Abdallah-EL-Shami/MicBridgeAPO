$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$device=[guid]::NewGuid()
$leaf='Software\MicBridgeDetachCrash-'+[guid]::NewGuid().ToString('N')
$registryPath="HKCU\$leaf"
$providerPath="Registry::HKEY_CURRENT_USER\$leaf"
$root=Join-Path ([IO.Path]::GetTempPath()) ('CleanDetachCrash-'+[guid]::NewGuid().ToString('N'))
$journal=Join-Path $root 'detach.json'
$snapshotPath=Join-Path $root 'snapshot.json'
$registryModule=Join-Path $PSScriptRoot '..\src\device\endpoint_registry_rollback.psm1'
$journalModule=Join-Path $PSScriptRoot '..\src\device\endpoint_detach_journal.psm1'
$names=@('Effect','Association','Composite')
New-Item -ItemType Directory -Path $root -Force|Out-Null
try {
 New-Item -Path $providerPath -Force|Out-Null
 Set-ItemProperty -LiteralPath $providerPath -Name $names[0] -Value 'before' -Type String
 Set-ItemProperty -LiteralPath $providerPath -Name $names[1] -Value 'before-association' -Type String
 Set-ItemProperty -LiteralPath $providerPath -Name $names[2] -Value ([string[]]@('before-composite')) -Type MultiString
 Import-Module $registryModule -Force
 Import-Module $journalModule -Force
 $snapshot=Get-MBEndpointRegistrySnapshot -RegistryPath $registryPath -ValueNames $names
 Set-ItemProperty -LiteralPath $providerPath -Name $names[0] -Value 'after' -Type String
 Set-ItemProperty -LiteralPath $providerPath -Name $names[1] -Value 'after-association' -Type String
 Set-ItemProperty -LiteralPath $providerPath -Name $names[2] -Value ([string[]]@('after-composite')) -Type MultiString
 ConvertTo-Json -InputObject $snapshot -Depth 12|Set-Content -LiteralPath $snapshotPath -Encoding UTF8
 $steps=@('RestoreEndpointValues')
 New-MBEndpointDetachJournal -Path $journal -DeviceId $device -StepIds $steps -Context ([pscustomobject]@{Snapshot=$snapshot})|Out-Null

 # Terminate a child process after the registry side effect but before the
 # journal can transition Running -> Completed, matching the legacy crash test.
 $child=Join-Path $root 'crash-child.ps1'
 $childText=@'
param([string]$RegistryModule,[string]$JournalModule,[string]$Journal,[string]$SnapshotPath,[string]$Device)
$ErrorActionPreference='Stop'
Import-Module $RegistryModule -Force
Import-Module $JournalModule -Force
$snapshot=Get-Content -LiteralPath $SnapshotPath -Raw|ConvertFrom-Json
$action={Restore-MBEndpointRegistrySnapshot -Snapshot $snapshot|Out-Null;[Environment]::FailFast('Injected endpoint detach interruption')}.GetNewClosure()
$verify={Test-MBEndpointRegistrySnapshot -Snapshot $snapshot}.GetNewClosure()
Invoke-MBEndpointDetachStep -Path $Journal -StepId 'RestoreEndpointValues' -ExpectedDeviceId ([guid]$Device) -ExpectedStepIds @('RestoreEndpointValues') -Action $action -Verify $verify
'@
 [IO.File]::WriteAllText($child,$childText,(New-Object Text.UTF8Encoding($false)))
 $powershell=(Get-Process -Id $PID).Path
 $process=Start-Process -FilePath $powershell -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$child,$registryModule,$journalModule,$journal,$snapshotPath,$device.ToString('D')) -Wait -PassThru
 if($process.ExitCode -eq 0){throw 'Crash-injection child exited successfully.'}
 $interrupted=Read-MBEndpointDetachJournal -Path $journal -ExpectedDeviceId $device -ExpectedStepIds $steps
 if($interrupted.Steps[0].State -ne 'Running' -or -not(Test-MBEndpointRegistrySnapshot -Snapshot $snapshot)){throw 'Crash did not leave a Running journal with the registry side effect applied.'}
 $action={throw 'Recovered detach repeated an already-applied registry action.'}
 $verify={Test-MBEndpointRegistrySnapshot -Snapshot $snapshot}.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $journal -StepId $steps[0] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $action -Verify $verify
 $resumed=Read-MBEndpointDetachJournal -Path $journal -ExpectedDeviceId $device -ExpectedStepIds $steps
 if($resumed.Steps[0].State -ne 'Completed' -or $resumed.Steps[0].Attempts -ne 1){throw 'Fresh-process resume repeated the action or failed to complete the step.'}
 Write-Host 'PASS: real child-process interruption after registry restore, durable Running state, and idempotent fresh-process resume.'
} finally {
 Remove-Item -LiteralPath $providerPath -Recurse -Force -ErrorAction SilentlyContinue
 Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
