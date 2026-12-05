Set-StrictMode -Version Latest

$script:MBDetachClsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$script:MBDetachAssociationValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'
$script:MBDetachEffectValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'
$script:MBDetachCompositeValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
$script:MBDetachDefaultAssociation = '{00000000-0000-0000-0000-000000000000}'

function New-MBEndpointDetachPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Baseline,
        [Parameter(Mandatory)][object]$CompositeBaseline,
        [Parameter(Mandatory)][object]$CurrentFxSnapshot,
        [Parameter(Mandatory)][object]$PostInstallComparison
    )
    $deviceId = [guid]::Empty
    $compositeDeviceId = [guid]::Empty
    if (-not [guid]::TryParse([string]$Baseline.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) {
        throw 'Detach preflight: baseline DeviceId is missing or invalid.'
    }
    if (-not [guid]::TryParse([string]$CompositeBaseline.DeviceId,[ref]$compositeDeviceId) -or $compositeDeviceId -ne $deviceId) {
        throw 'Detach preflight: composite baseline endpoint identity does not match the immutable baseline.'
    }
    $comparisonDeviceId = [guid]::Empty
    if (-not [bool]$PostInstallComparison.IsReadOnly -or
        -not [bool]$PostInstallComparison.EvidenceIntegrityVerified -or
        -not [bool]$PostInstallComparison.EndpointIdentityVerified -or
        -not [bool]$PostInstallComparison.PostInstallStateMatches -or
        [bool]$PostInstallComparison.OwnershipProven -or
        [bool]$PostInstallComparison.IsExecutionAuthorized -or
        -not [guid]::TryParse([string]$PostInstallComparison.DeviceId,[ref]$comparisonDeviceId) -or
        $comparisonDeviceId -ne $deviceId) {
        throw 'Detach preflight: authenticated post-install state is missing, changed, bound to another endpoint, or not verified; refusing to create a detach plan.'
    }
    foreach ($required in @('PrevEndpointEffect','PrevFxAssociation','DevKeySddl','FxKeySddl','CreatedFx')) {
        if ($Baseline.PSObject.Properties.Name -notcontains $required) { throw "Detach preflight: immutable baseline is missing '$required'." }
    }
    foreach ($required in @('Exists','Kind','Value')) {
        if ($CompositeBaseline.PSObject.Properties.Name -notcontains $required) { throw "Detach preflight: composite baseline is missing '$required'." }
    }
    if ($CompositeBaseline.Exists -isnot [bool]) { throw 'Detach preflight: composite baseline Exists flag is invalid.' }
    if ($CompositeBaseline.Exists) {
        if ([string]$CompositeBaseline.Kind -ne 'MultiString') { throw 'Detach preflight: original composite baseline is not REG_MULTI_SZ.' }
        foreach ($entry in @($CompositeBaseline.Value)) {
            if ([string]::IsNullOrWhiteSpace([string]$entry) -or [string]$entry -ieq $script:MBDetachClsid) {
                throw 'Detach preflight: original composite baseline contains an invalid or MicBridge-owned entry.'
            }
        }
    }
    $expectedRegistryPath = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{' + $deviceId.ToString('D') + '}\FxProperties'
    if (-not $CurrentFxSnapshot -or -not [string]::Equals([string]$CurrentFxSnapshot.RegistryPath,$expectedRegistryPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Detach preflight: current FX snapshot path is not bound to the authenticated endpoint identity.'
    }
    }
    $expectedNames = @($script:MBDetachEffectValue,$script:MBDetachAssociationValue,$script:MBDetachCompositeValue)
    $actualNames = @($CurrentFxSnapshot.Values | ForEach-Object { [string]$_.Name })
    foreach ($name in $expectedNames) {
        if (@($actualNames | Where-Object { $_ -ceq $name }).Count -ne 1) { throw "Detach preflight: current snapshot is missing or duplicates '$name'." }
    }
    $effect = @($CurrentFxSnapshot.Values | Where-Object { $_.Name -ceq $script:MBDetachEffectValue })[0]
    $association = @($CurrentFxSnapshot.Values | Where-Object { $_.Name -ceq $script:MBDetachAssociationValue })[0]
    $composite = @($CurrentFxSnapshot.Values | Where-Object { $_.Name -ceq $script:MBDetachCompositeValue })[0]
    if ([bool]$effect.Exists -ne ($null -ne $Baseline.PrevEndpointEffect)) {
        throw 'Detach preflight: legacy endpoint effect presence differs from the immutable baseline.'
    }
    if ($effect.Exists -and ([string]$effect.Kind -ne 'String' -or
        -not [string]::Equals([string]$effect.Value,[string]$Baseline.PrevEndpointEffect,[StringComparison]::OrdinalIgnoreCase))) {
        throw 'Detach preflight: legacy endpoint effect changed after installation; refusing to overwrite unknown state.'
    }
    $installedAssociation = if ($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne '') {
        [string]$Baseline.PrevFxAssociation
    } else { $script:MBDetachDefaultAssociation }
    if (-not $association.Exists -or [string]$association.Kind -ne 'String' -or
        -not [string]::Equals([string]$association.Value,$installedAssociation,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Detach preflight: current association is not the value installed by MicBridge; refusing to detach.'
    }
    if (-not $composite.Exists -or [string]$composite.Kind -ne 'MultiString') {
        throw 'Detach preflight: current composite EFX value is missing or is not REG_MULTI_SZ.'
    }
    $liveEntries = @($composite.Value | ForEach-Object { [string]$_ })
    if (@($liveEntries | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw 'Detach preflight: current composite EFX list contains an empty entry.'
    }
    $ownedEntries = @($liveEntries | Where-Object { $_ -ieq $script:MBDetachClsid })
    if ($ownedEntries.Count -ne 1) { throw 'Detach preflight: MicBridge CLSID is absent or duplicated in the live composite EFX list.' }
    $remaining = @($liveEntries | Where-Object { $_ -ine $script:MBDetachClsid })
    if ($CompositeBaseline.Exists) {
        foreach ($originalEntry in @($CompositeBaseline.Value)) {
            if (@($remaining | Where-Object { $_ -ieq [string]$originalEntry }).Count -eq 0) {
                throw 'Detach preflight: an original third-party composite entry is missing; refusing to overwrite a changed vendor chain.'
            }
        }
    }
    $associationRestore = [pscustomobject]@{
        Exists = ($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne '')
        Kind = 'String'
        Value = if ($null -ne $Baseline.PrevFxAssociation -and [string]$Baseline.PrevFxAssociation -ne '') { [string]$Baseline.PrevFxAssociation } else { $null }
    }
    $compositeRestore = [pscustomobject]@{
        Exists = ($remaining.Count -gt 0)
        Kind = 'MultiString'
        Value = [string[]]$remaining
    }
    return [pscustomobject]@{
        SchemaVersion = 1
        Operation = 'DetachPreflight'
        DeviceId = $deviceId.ToString('D')
        RegistryPath = [string]$CurrentFxSnapshot.RegistryPath
        AssociationRestore = $associationRestore
        CompositeRestore = $compositeRestore
        PreservedCompositeEntries = [string[]]$remaining
        DevKeySddl = [string]$Baseline.DevKeySddl
        FxKeySddl = [string]$Baseline.FxKeySddl
        CreatedFx = [bool]$Baseline.CreatedFx
        IsReadOnly = $true
        PostInstallStateVerified = $true
        OwnershipProven = $false
        IsExecutionAuthorized = $false
    }
}

Export-ModuleMember -Function New-MBEndpointDetachPlan
