Set-StrictMode -Version Latest
function Write-MBDetachJournal {
 param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][object]$Journal)
 $dir=Split-Path -Parent $Path
 if(-not(Test-Path -LiteralPath $dir)){New-Item -ItemType Directory -Force -Path $dir|Out-Null}
 $tmp="$Path.$([guid]::NewGuid().ToString('N')).tmp"
 $bytes=(New-Object Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $Journal -Depth 12))
 $stream=$null
 try{$stream=New-Object IO.FileStream($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None);$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true);$stream.Dispose();$stream=$null;if(Test-Path -LiteralPath $Path){[IO.File]::Replace($tmp,$Path,"$Path.previous",$true)}else{[IO.File]::Move($tmp,$Path)}}
 finally{if($stream){$stream.Dispose()};if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}}
}
function New-MBEndpointDetachJournal {
 [CmdletBinding()]
 param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$DeviceId,[Parameter(Mandatory)][string[]]$StepIds)
 if($DeviceId -eq [guid]::Empty){throw 'Detach journal requires a valid endpoint ID.'}
 if(Test-Path -LiteralPath $Path){throw "Detach journal already exists: $Path"}
 if(-not $StepIds -or @($StepIds|Select-Object -Unique).Count -ne $StepIds.Count){throw 'Detach journal step IDs must be non-empty and unique.'}
 $steps=foreach($id in $StepIds){if($id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$'){throw "Invalid detach step ID: $id"};[pscustomobject]@{Id=$id;State='Pending';Attempts=0;LastError=$null}}
 $now=[DateTimeOffset]::Now.ToString('o');$j=[pscustomobject]@{SchemaVersion=1;Operation='EndpointDetach';DeviceId=$DeviceId.ToString('D');CreatedUtc=$now;UpdatedUtc=$now;Steps=@($steps)}
 Write-MBDetachJournal -Path $Path -Journal $j;return $j
}
function Read-MBEndpointDetachJournal {
 [CmdletBinding()]
 param([Parameter(Mandatory)][string]$Path,[guid]$ExpectedDeviceId,[string[]]$ExpectedStepIds)
 if(-not(Test-Path -LiteralPath $Path -PathType Leaf)){throw "Detach journal is missing: $Path"}
 $j=Get-Content -LiteralPath $Path -Raw -ErrorAction Stop|ConvertFrom-Json -ErrorAction Stop
 $device=[guid]::Empty;$created=[DateTime]::MinValue;$updated=[DateTime]::MinValue
 if($j.SchemaVersion -ne 1 -or $j.Operation -ne 'EndpointDetach' -or -not [guid]::TryParse([string]$j.DeviceId,[ref]$device) -or -not [DateTime]::TryParse([string]$j.CreatedUtc,[ref]$created) -or -not [DateTime]::TryParse([string]$j.UpdatedUtc,[ref]$updated) -or $null -eq $j.Steps -or @($j.Steps).Count -eq 0){throw 'Detach journal schema or identity is invalid.'}
 $ids=@($j.Steps|ForEach-Object{[string]$_.Id});if(@($ids|Select-Object -Unique).Count -ne $ids.Count){throw 'Detach journal contains duplicate step IDs.'}
 foreach($s in @($j.Steps)){if($s.Id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$' -or $s.State -notin @('Pending','Running','Completed') -or [int]$s.Attempts -lt 0){throw 'Detach journal contains invalid step data.'}}
 if($PSBoundParameters.ContainsKey('ExpectedDeviceId') -and $device -ne $ExpectedDeviceId){throw 'Detach journal endpoint does not match requested device.'}
 if($PSBoundParameters.ContainsKey('ExpectedStepIds')){if($ExpectedStepIds.Count -ne $ids.Count){throw 'Detach journal step plan does not match.'};for($i=0;$i -lt $ids.Count;$i++){if($ids[$i] -cne $ExpectedStepIds[$i]){throw 'Detach journal step order does not match.'}}}
 return $j
}
function Invoke-MBEndpointDetachStep {
 [CmdletBinding()]
 param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$StepId,[Parameter(Mandatory)][scriptblock]$Action,[Parameter(Mandatory)][scriptblock]$Verify,[guid]$ExpectedDeviceId,[string[]]$ExpectedStepIds)
 $lock=$null
 try{$lock=New-Object IO.FileStream("$Path.lock",[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)}catch [IO.IOException]{throw 'Another detach operation is updating this journal.'}
 try{
  $j=Read-MBEndpointDetachJournal -Path $Path -ExpectedDeviceId $ExpectedDeviceId -ExpectedStepIds $ExpectedStepIds;$matches=@($j.Steps|Where-Object{$_.Id -ceq $StepId})
  if($matches.Count -ne 1){throw "Detach step '$StepId' is not uniquely defined."};$step=$matches[0]
  if($step.State -eq 'Completed'){if(-not (& $Verify)){throw "Completed detach step '$StepId' no longer satisfies its postcondition."};return}
  if(& $Verify){$step.State='Completed';$step.LastError=$null;$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o');Write-MBDetachJournal -Path $Path -Journal $j;return}
  $step.State='Running';$step.Attempts=[int]$step.Attempts+1;$step.LastError=$null;$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o');Write-MBDetachJournal -Path $Path -Journal $j
  try{& $Action;if(-not (& $Verify)){throw "Postcondition failed for detach step '$StepId'."};$step.State='Completed';$step.LastError=$null;$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o');Write-MBDetachJournal -Path $Path -Journal $j}
  catch{$step.LastError=$_.Exception.Message;$j.UpdatedUtc=[DateTimeOffset]::Now.ToString('o');try{Write-MBDetachJournal -Path $Path -Journal $j}catch{};throw}
 }finally{if($lock){$lock.Dispose()}}
}
function Invoke-MBEndpointDetachPlan {
 [CmdletBinding()]
 param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$ExpectedDeviceId,[Parameter(Mandatory)][string[]]$StepIds,[Parameter(Mandatory)][hashtable]$Actions,[Parameter(Mandatory)][hashtable]$Verifiers,[hashtable]$Dependencies=@{})
 if(-not $StepIds -or @($StepIds|Select-Object -Unique).Count -ne $StepIds.Count){throw 'Detach plan requires unique ordered steps.'}
 foreach($id in $StepIds){if(-not $Actions.ContainsKey($id) -or $Actions[$id] -isnot [scriptblock] -or -not $Verifiers.ContainsKey($id) -or $Verifiers[$id] -isnot [scriptblock]){throw "Detach plan missing action or verifier for '$id'."};foreach($dep in @($Dependencies[$id])){if($dep -notin $StepIds -or [array]::IndexOf([string[]]$StepIds,[string]$dep) -ge [array]::IndexOf([string[]]$StepIds,[string]$id)){throw "Invalid or out-of-order prerequisite '$dep' for '$id'."}}}
 $failures=@()
 foreach($id in $StepIds){$j=Read-MBEndpointDetachJournal -Path $Path -ExpectedDeviceId $ExpectedDeviceId -ExpectedStepIds $StepIds;$blocked=@();foreach($dep in @($Dependencies[$id])){$d=$j.Steps|Where-Object{$_.Id -ceq $dep}|Select-Object -First 1;if(-not $d -or $d.State -ne 'Completed'){$blocked+=$dep}};if($blocked.Count){$failures+="$id skipped; prerequisites incomplete: $($blocked -join ', ')";continue};try{Invoke-MBEndpointDetachStep -Path $Path -StepId $id -ExpectedDeviceId $ExpectedDeviceId -ExpectedStepIds $StepIds -Action $Actions[$id] -Verify $Verifiers[$id]}catch{$failures+="$id : $($_.Exception.Message)"}}
 if($failures.Count){throw "Detach plan incomplete; completed independent steps retained and failed steps remain retryable. $($failures -join ' | ')"} 
 return Read-MBEndpointDetachJournal -Path $Path -ExpectedDeviceId $ExpectedDeviceId -ExpectedStepIds $StepIds
}
Export-ModuleMember -Function New-MBEndpointDetachJournal,Read-MBEndpointDetachJournal,Invoke-MBEndpointDetachStep,Invoke-MBEndpointDetachPlan
