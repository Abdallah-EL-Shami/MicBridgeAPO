Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'endpoint_detach_plan.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'endpoint_detach_journal.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'endpoint_registry_rollback.psm1') -Force -ErrorAction Stop

function Invoke-MBEndpointDetach {
 [CmdletBinding()]
 param(
  [Parameter(Mandatory)][object]$Baseline,
  [Parameter(Mandatory)][object]$CompositeBaseline,
  [Parameter(Mandatory)][object]$CurrentFxSnapshot,
  [Parameter(Mandatory)][string]$JournalPath,
  [Parameter(Mandatory)][string]$StepId='RestoreEndpointValues'
 )
 $plan=New-MBEndpointDetachPlan -Baseline $Baseline -CompositeBaseline $CompositeBaseline -CurrentFxSnapshot $CurrentFxSnapshot
 $snapshot=[pscustomobject]@{
  RegistryPath=$plan.RegistryPath
  KeyExists=(-not [bool]$plan.CreatedFx)
  Values=@(
   [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7';Exists=[bool]$plan.EndpointEffectRestore.Exists;Kind='String';Value=$plan.EndpointEffectRestore.Value},
   [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0';Exists=[bool]$plan.AssociationRestore.Exists;Kind='String';Value=$plan.AssociationRestore.Value},
   [pscustomobject]@{Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15';Exists=[bool]$plan.CompositeRestore.Exists;Kind='MultiString';Value=[string[]]$plan.CompositeRestore.Value}
  )
 }
 $device=[guid]$plan.DeviceId
 if(-not(Test-Path -LiteralPath $JournalPath -PathType Leaf)){
  New-MBEndpointDetachJournal -Path $JournalPath -DeviceId $device -StepIds @($StepId)|Out-Null
 }
 $action={Restore-MBEndpointRegistrySnapshot -Snapshot $snapshot|Out-Null}.GetNewClosure()
 $verify={Test-MBEndpointRegistrySnapshot -Snapshot $snapshot}.GetNewClosure()
 Invoke-MBEndpointDetachStep -Path $JournalPath -StepId $StepId -ExpectedDeviceId $device -ExpectedStepIds @($StepId) -Action $action -Verify $verify
 [pscustomobject]@{Operation='EndpointDetach';DeviceId=$device.ToString('D');JournalPath=$JournalPath;Plan=$plan;Journal=(Read-MBEndpointDetachJournal -Path $JournalPath -ExpectedDeviceId $device -ExpectedStepIds @($StepId))}
}
Export-ModuleMember -Function Invoke-MBEndpointDetach
