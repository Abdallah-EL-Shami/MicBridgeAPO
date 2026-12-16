Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'endpoint_detach_plan.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'endpoint_detach_journal.psm1') -Force -ErrorAction Stop
$script:RegistryRollbackModule = Import-Module (Join-Path $PSScriptRoot 'endpoint_registry_rollback.psm1') -Force -PassThru -ErrorAction Stop

function Invoke-MBEndpointDetach {
 [CmdletBinding()]
 param(
  [Parameter(Mandatory)][guid]$DeviceId,
  [Parameter(Mandatory)][object]$Baseline,
  [Parameter(Mandatory)][object]$CompositeBaseline,
  [Parameter(Mandatory)][string]$JournalPath,
  [Parameter(Mandatory)][string]$RegistryPath,
  [string]$StepId='RestoreEndpointValues'
 )
 if($DeviceId -eq [guid]::Empty -or [guid]$Baseline.DeviceId -ne $DeviceId -or [guid]$CompositeBaseline.DeviceId -ne $DeviceId){throw 'Detach executor endpoint identity does not match its baseline.'}
 $expectedPath='HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{'+$DeviceId.ToString('D')+'}\FxProperties'
 $testExpectedPath='HKCU\SOFTWARE\MicBridgeAPO.Tests\MMDevices\Audio\Capture\{'+$DeviceId.ToString('D')+'}\FxProperties'
 if(-not ([string]::Equals($RegistryPath,$expectedPath,[StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($RegistryPath,$testExpectedPath,[StringComparison]::OrdinalIgnoreCase))){throw 'Detach executor registry path does not match endpoint identity.'}
 $activeRegistryPath=$RegistryPath
 $stepIds=@($StepId)
 if(Test-Path -LiteralPath $JournalPath -PathType Leaf){
  $journal=Read-MBEndpointDetachJournal -Path $JournalPath -ExpectedDeviceId $DeviceId -ExpectedStepIds $stepIds
  if($null -eq $journal.Context -or $null -eq $journal.Context.Snapshot){throw 'Existing detach journal has no persisted restore snapshot; refusing to reconstruct a changed transaction.'}
  $snapshot=$journal.Context.Snapshot
  if(-not [string]::Equals([string]$snapshot.RegistryPath,$activeRegistryPath,[StringComparison]::OrdinalIgnoreCase)){throw 'Persisted detach snapshot belongs to another endpoint registry path.'}
 }else{
  $names=@('{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7','{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0','{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
  $live=Get-MBEndpointRegistrySnapshot -RegistryPath $activeRegistryPath -ValueNames $names
  $plan=New-MBEndpointDetachPlan -Baseline $Baseline -CompositeBaseline $CompositeBaseline -CurrentFxSnapshot $live
  $snapshot=[pscustomobject]@{
   RegistryPath=$plan.RegistryPath
   KeyExists=(-not [bool]$plan.CreatedFx)
   Values=@(
    [pscustomobject]@{Name=$names[0];Exists=[bool]$plan.EndpointEffectRestore.Exists;Kind='String';Value=$plan.EndpointEffectRestore.Value},
    [pscustomobject]@{Name=$names[1];Exists=[bool]$plan.AssociationRestore.Exists;Kind='String';Value=$plan.AssociationRestore.Value},
    [pscustomobject]@{Name=$names[2];Exists=[bool]$plan.CompositeRestore.Exists;Kind='MultiString';Value=[string[]]$plan.CompositeRestore.Value}
   )
  }
  $context=[pscustomobject]@{Snapshot=$snapshot;Plan=$plan}
  New-MBEndpointDetachJournal -Path $JournalPath -DeviceId $DeviceId -StepIds $stepIds -Context $context|Out-Null
 }
 $registryModule=$script:RegistryRollbackModule
 $action={
  $null=$registryModule.Invoke({param($saved) Restore-MBEndpointRegistrySnapshot -Snapshot $saved},@($snapshot))
 }.GetNewClosure()
 $verify={
  $result=$registryModule.Invoke({param($saved) Test-MBEndpointRegistrySnapshot -Snapshot $saved},@($snapshot))
  return [bool]$result[-1]
 }.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $JournalPath -StepId $StepId -ExpectedDeviceId $DeviceId -ExpectedStepIds $stepIds -Action $action -Verify $verify
 $final=Read-MBEndpointDetachJournal -Path $JournalPath -ExpectedDeviceId $DeviceId -ExpectedStepIds $stepIds
 [pscustomobject]@{Operation='EndpointDetach';DeviceId=$DeviceId.ToString('D');JournalPath=$JournalPath;Plan=$final.Context.Plan;Journal=$final}
}
Export-ModuleMember -Function Invoke-MBEndpointDetach
