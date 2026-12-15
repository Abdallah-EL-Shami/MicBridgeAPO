Set-StrictMode -Version Latest
$script:DetachClsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$script:EffectName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'
$script:AssociationName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'
$script:CompositeName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
$script:DefaultAssociation = '{00000000-0000-0000-0000-000000000000}'

function New-MBEndpointDetachPlan {
 [CmdletBinding()]
 param([Parameter(Mandatory)][object]$Baseline,[Parameter(Mandatory)][object]$CompositeBaseline,[Parameter(Mandatory)][object]$CurrentFxSnapshot)
 $deviceId=[guid]::Empty; $compositeDeviceId=[guid]::Empty
 if(-not [guid]::TryParse([string]$Baseline.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty){throw 'Detach: baseline endpoint identity is invalid.'}
 if(-not [guid]::TryParse([string]$CompositeBaseline.DeviceId,[ref]$compositeDeviceId) -or $compositeDeviceId -ne $deviceId){throw 'Detach: composite baseline belongs to another endpoint.'}
 foreach($n in @('PrevEndpointEffect','PrevFxAssociation','CreatedFx')){if($Baseline.PSObject.Properties.Name -notcontains $n){throw "Detach: baseline missing $n."}}
 foreach($n in @('Exists','Kind','Value')){if($CompositeBaseline.PSObject.Properties.Name -notcontains $n){throw "Detach: composite baseline missing $n."}}
 if($CompositeBaseline.Exists -and [string]$CompositeBaseline.Kind -ne 'MultiString'){throw 'Detach: original composite baseline has an unexpected type.'}
 $expectedPath='HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{'+$deviceId.ToString('D')+'}\FxProperties'
 $testExpectedPath='HKCU\SOFTWARE\MicBridgeAPO.Tests\MMDevices\Audio\Capture\{'+$deviceId.ToString('D')+'}\FxProperties'
 $snapshotPath=[string]$CurrentFxSnapshot.RegistryPath
 if(-not ([string]::Equals($snapshotPath,$expectedPath,[StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($snapshotPath,$testExpectedPath,[StringComparison]::OrdinalIgnoreCase))){throw 'Detach: FX snapshot path does not match endpoint.'}
 $e=@($CurrentFxSnapshot.Values|Where-Object{$_.Name -ceq $script:EffectName})
 $a=@($CurrentFxSnapshot.Values|Where-Object{$_.Name -ceq $script:AssociationName})
 $c=@($CurrentFxSnapshot.Values|Where-Object{$_.Name -ceq $script:CompositeName})
 if($e.Count -ne 1 -or $a.Count -ne 1 -or $c.Count -ne 1){throw 'Detach: required FX values missing or duplicated.'}
 if([bool]$e[0].Exists -ne ($null -ne $Baseline.PrevEndpointEffect)){throw 'Detach: legacy endpoint effect presence changed since attach.'}
 if($e[0].Exists -and ([string]$e[0].Kind -ne 'String' -or -not [string]::Equals([string]$e[0].Value,[string]$Baseline.PrevEndpointEffect,[StringComparison]::OrdinalIgnoreCase))){throw 'Detach: legacy endpoint effect changed since attach.'}
 $installed=if($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne ''){[string]$Baseline.PrevFxAssociation}else{$script:DefaultAssociation}
 if(-not $a[0].Exists -or [string]$a[0].Kind -ne 'String' -or -not [string]::Equals([string]$a[0].Value,$installed,[StringComparison]::OrdinalIgnoreCase)){throw 'Detach: association changed since attach.'}
 if(-not $c[0].Exists -or [string]$c[0].Kind -ne 'MultiString'){throw 'Detach: composite FX value missing or wrong type.'}
 $live=@($c[0].Value|ForEach-Object{[string]$_})
 if(@($live|Where-Object{[string]::IsNullOrWhiteSpace($_)}).Count -gt 0){throw 'Detach: composite chain contains an empty entry.'}
 if(@($live|Where-Object{$_ -ieq $script:DetachClsid}).Count -ne 1){throw 'Detach: MicBridge CLSID is absent or duplicated.'}
 $remaining=@($live|Where-Object{$_ -ine $script:DetachClsid})
 if($CompositeBaseline.Exists){foreach($entry in @($CompositeBaseline.Value)){if(@($remaining|Where-Object{$_ -ieq [string]$entry}).Count -eq 0){throw 'Detach: original third-party composite entry is missing.'}}}
 [pscustomobject]@{
  Operation='EndpointDetach'; DeviceId=$deviceId.ToString('D'); RegistryPath=$snapshotPath
  EndpointEffectRestore=[pscustomobject]@{Exists=($null -ne $Baseline.PrevEndpointEffect);Kind='String';Value=if($null -ne $Baseline.PrevEndpointEffect){[string]$Baseline.PrevEndpointEffect}else{$null}}
  AssociationRestore=[pscustomobject]@{Exists=($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne '');Kind='String';Value=if($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne ''){[string]$Baseline.PrevFxAssociation}else{$null}}
  CompositeRestore=[pscustomobject]@{Exists=($remaining.Count -gt 0);Kind='MultiString';Value=[string[]]$remaining}
  PreservedCompositeEntries=[string[]]$remaining; CreatedFx=[bool]$Baseline.CreatedFx
 }
}
Export-ModuleMember -Function New-MBEndpointDetachPlan
