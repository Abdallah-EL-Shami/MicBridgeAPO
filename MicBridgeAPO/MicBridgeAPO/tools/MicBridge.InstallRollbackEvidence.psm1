Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointRegistryRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallMutationJournal.psm1') -Force -ErrorAction Stop

function Get-MBInstallRollbackMutationVerificationResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$State,
        [Parameter(Mandatory)][ValidateSet('HKLM','HKCU')][string]$RegistryHive
    )
    $device = [guid]::Parse([string]$State.DeviceId)
    if ($device -eq [guid]::Empty) { throw 'Rollback evidence requires a non-empty endpoint identity.' }
    $capture = "SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{$($device.ToString('D'))}"
    $fx = "$capture\FxProperties"
    $snapshot = [pscustomobject]@{
        RegistryPath = "$RegistryHive\$fx"
        KeyExists = [bool]$State.FxKeyExisted
        Values = @(
            [pscustomobject]@{ Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'; Exists=[bool]$State.FxEffect.Exists; Kind=[string]$State.FxEffect.Kind; Value=$State.FxEffect.Value }
            [pscustomobject]@{ Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'; Exists=[bool]$State.FxAssociation.Exists; Kind=[string]$State.FxAssociation.Kind; Value=$State.FxAssociation.Value }
            [pscustomobject]@{ Name='{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'; Exists=[bool]$State.FxComposite.Exists; Kind=[string]$State.FxComposite.Kind; Value=$State.FxComposite.Value }
        )
    }
    $results = @{}
    $results['Registry.EndpointFx.Restore'] = if (Test-MBEndpointRegistrySnapshot -Snapshot $snapshot) { 'Restored' } else { 'NotRestored' }
    $results['RegistryAcl.CaptureEndpoint.Restore'] = if (Test-MBRegistryAclSddl -Hive $RegistryHive -SubKeyPath $capture -ExpectedSddl ([string]$State.DevSddl)) { 'Restored' } else { 'NotRestored' }
    if ([string]::IsNullOrWhiteSpace([string]$State.FxSddl)) {
        $fxAcl = $null -eq (Get-MBRegistryAclSddl -Hive $RegistryHive -SubKeyPath $fx)
        $results['RegistryAcl.FxProperties.Restore'] = if ($fxAcl) { 'Restored' } else { 'NotRestored' }
    } else {
        $results['RegistryAcl.FxProperties.Restore'] = if (Test-MBRegistryAclSddl -Hive $RegistryHive -SubKeyPath $fx -ExpectedSddl ([string]$State.FxSddl)) { 'Restored' } else { 'NotRestored' }
    }
    return $results
}

function Get-MBInstallRollbackEvidenceAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Report,
        [Parameter(Mandatory)][psobject]$State,
        [Parameter(Mandatory)][ValidateSet('HKLM','HKCU')][string]$RegistryHive
    )
    if ([guid]::Parse([string]$Report.DeviceId) -ne [guid]::Parse([string]$State.DeviceId)) {
        throw 'Mutation journal and rollback state identify different endpoints.'
    }
    $verification = Get-MBInstallRollbackMutationVerificationResults -State $State -RegistryHive $RegistryHive
    return Get-MBInstallMutationRecoveryAssessment -Report $Report -VerificationResults $verification
}

Export-ModuleMember -Function Get-MBInstallRollbackMutationVerificationResults,Get-MBInstallRollbackEvidenceAssessment
