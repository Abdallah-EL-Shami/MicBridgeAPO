$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_detach_journal.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('CleanDetachJournalFallback-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $root|Out-Null
try{
 $path=Join-Path $root 'journal.json';$device=[guid]::NewGuid();$steps=@('RestoreEndpointValues','RefreshEndpointState')
 New-MBEndpointDetachJournal -Path $path -DeviceId $device -StepIds $steps -Context ([pscustomobject]@{Snapshot='baseline'})|Out-Null
 $marker=Join-Path $root 'side-effect.marker'
 $action={ [IO.File]::WriteAllText($marker,'restored') }.GetNewClosure()
 $verify={ Test-Path -LiteralPath $marker }.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $path -StepId $steps[0] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $action -Verify $verify
 if(-not(Test-Path "$path.previous")){throw 'Previous journal was not created atomically.'}
 Set-Content -LiteralPath $path -Value '{ damaged json' -NoNewline
 $recovered=Read-MBEndpointDetachJournal -Path $path -ExpectedDeviceId $device -ExpectedStepIds $steps
 if($recovered.Steps[0].State -ne 'Running' -or $recovered.Steps[0].Attempts -ne 1){throw 'Fallback did not restore the last known-good in-progress journal.'}
 if((Get-Content -LiteralPath $path -Raw|ConvertFrom-Json).Steps[0].State -ne 'Running'){throw 'Recovered primary file was not repaired.'}
 $wrong=$false
 try{Read-MBEndpointDetachJournal -Path $path -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedStepIds $steps|Out-Null}catch{$wrong=$true}
 if(-not $wrong){throw 'Fallback recovery accepted another endpoint.'}
 # A recovered Running step must verify its already-applied side effect and not repeat it.
 $count=0
 $repeat={ $count++; throw 'Recovered step repeated an already-applied side effect.' }.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $path -StepId $steps[0] -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $repeat -Verify $verify
 if($count -ne 0){throw 'Recovered side effect was executed again.'}
 Write-Host 'PASS: atomic previous journal, corrupt-primary fallback restoration, durable repair, endpoint identity validation and idempotent resume.'
}finally{Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}
