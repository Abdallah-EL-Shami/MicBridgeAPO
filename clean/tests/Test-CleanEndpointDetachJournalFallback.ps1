$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\device\endpoint_detach_journal.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('CleanDetachJournalFallback-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $root|Out-Null
try{
 $path=Join-Path $root 'journal.json';$device=[guid]::NewGuid();$steps=@('RestoreEndpointValues','RefreshEndpointState')
 New-MBEndpointDetachJournal -Path $path -DeviceId $device -StepIds $steps -Context ([pscustomobject]@{Snapshot='baseline'})|Out-Null
 $j=Read-MBEndpointDetachJournal -Path $path -ExpectedDeviceId $device -ExpectedStepIds $steps
 $j.Steps[0].State='Running';$j.Steps[0].Attempts=1;$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o')
 Write-MBDetachJournal -Path $path -Journal $j
 if(-not(Test-Path "$path.previous")){throw 'Previous journal was not created atomically.'}
 $j.Steps[0].State='Completed';$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o')
 Write-MBDetachJournal -Path $path -Journal $j
 Set-Content -LiteralPath $path -Value '{ damaged json' -NoNewline
 $recovered=Read-MBEndpointDetachJournal -Path $path -ExpectedDeviceId $device -ExpectedStepIds $steps
 if($recovered.Steps[0].State -ne 'Running' -or $recovered.Steps[0].Attempts -ne 1){throw 'Fallback did not restore the last known-good journal.'}
 if((Get-Content -LiteralPath $path -Raw|ConvertFrom-Json).Steps[0].State -ne 'Running'){throw 'Recovered primary file was not repaired.'}
 $wrong=$false
 try{Read-MBEndpointDetachJournal -Path $path -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedStepIds $steps|Out-Null}catch{$wrong=$true}
 if(-not $wrong){throw 'Fallback recovery accepted another endpoint.'}
 Write-Host 'PASS: atomic previous journal, corrupt-primary fallback restoration, durable repair and endpoint identity validation.'
}finally{Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}
