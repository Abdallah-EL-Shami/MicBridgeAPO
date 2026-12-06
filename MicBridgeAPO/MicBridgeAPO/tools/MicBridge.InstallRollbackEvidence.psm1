Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointRegistryRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallMutationJournal.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ComRegistrationRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallRollbackActions.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallFileRollback.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallMetadataRollback.psm1') -Force -ErrorAction Stop

function Get-MBInstallRollbackMutationVerificationResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$State,
        [Parameter(Mandatory)][ValidateSet('HKLM','HKCU')][string]$RegistryHive,
        [string]$TransactionDirectory,
        [string]$DataDirectory,
        [string]$InstallDirectory,
        [string]$DesktopDirectory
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

    # Additional components are assessed only when the complete set of paths
    # needed to verify their durable snapshots is supplied. Any verifier error
    # remains Unknown; it must never be interpreted as proof of restoration.
    if (-not [string]::IsNullOrWhiteSpace($TransactionDirectory) -and -not [string]::IsNullOrWhiteSpace($InstallDirectory)) {
        foreach ($target in @('CLSID','AudioEngineAPO')) {
            $operation = "COM.$target.Restore"
            try {
                $results[$operation] = if (Test-MBComRegistrySnapshotRestored -Target $target -State $State -TransactionDirectory $TransactionDirectory -RegistryHive $RegistryHive) { 'Restored' } else { 'NotRestored' }
            } catch { $results[$operation] = 'Unknown' }
        }
        try {
            $backupPath = if ($State.PSObject.Properties.Name -contains 'DllBackupPath') { [string]$State.DllBackupPath } else { $null }
            $backupHash = if ($State.PSObject.Properties.Name -contains 'DllBackupSha256') { [string]$State.DllBackupSha256 } else { $null }
            $dllArgs = @{
                InstalledDllPath=(Join-Path $InstallDirectory 'MicBridgeAPO.dll')
                DllExisted=[bool]$State.DllExisted
                ReplacementStarted=[bool]$State.DllReplacementStarted
                OriginalSha256=[string]$State.DllOriginalSha256
                BackupPath=$backupPath
                BackupSha256=$backupHash
                BackupRoot=(Join-Path $DataDirectory 'dll-backups')
                NewDllSha256=[string]$State.DllNewSha256
                InstallRoot=$InstallDirectory
            }
            $results['Files.DLL.Restore'] = if (Test-MBDllSnapshotRestored @dllArgs) { 'Restored' } else { 'NotRestored' }
        } catch { $results['Files.DLL.Restore'] = 'Unknown' }
        try {
            $results['Files.Support.Restore'] = if (Test-MBInstallSupportFilesRestored -State $State -InstallDirectory $InstallDirectory) { 'Restored' } else { 'NotRestored' }
        } catch { $results['Files.Support.Restore'] = 'Unknown' }
    }
    if (-not [string]::IsNullOrWhiteSpace($DataDirectory) -and -not [string]::IsNullOrWhiteSpace($DesktopDirectory)) {
        try {
            $results['Files.Metadata.Restore'] = if (Test-MBInstallMetadataRestored -State $State -DataDirectory $DataDirectory -DesktopDirectory $DesktopDirectory) { 'Restored' } else { 'NotRestored' }
        } catch { $results['Files.Metadata.Restore'] = 'Unknown' }
    }
    if (-not [string]::IsNullOrWhiteSpace($InstallDirectory)) {
        try {
            $installExists = Test-Path -LiteralPath $InstallDirectory -PathType Container
            $results['Directory.InstallRoot.Remove'] = if (-not [bool]$State.InstallDirExisted -and -not $installExists) { 'Restored' } elseif ([bool]$State.InstallDirExisted -and $installExists) { 'Restored' } else { 'NotRestored' }
        } catch { $results['Directory.InstallRoot.Remove'] = 'Unknown' }
    }
    return $results
}

function Get-MBInstallRollbackEvidenceAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Report,
        [Parameter(Mandatory)][psobject]$State,
        [Parameter(Mandatory)][ValidateSet('HKLM','HKCU')][string]$RegistryHive,
        [string]$TransactionDirectory,
        [string]$DataDirectory,
        [string]$InstallDirectory,
        [string]$DesktopDirectory
    )
    if ([guid]::Parse([string]$Report.DeviceId) -ne [guid]::Parse([string]$State.DeviceId)) {
        throw 'Mutation journal and rollback state identify different endpoints.'
    }
    $verification = Get-MBInstallRollbackMutationVerificationResults -State $State -RegistryHive $RegistryHive -TransactionDirectory $TransactionDirectory -DataDirectory $DataDirectory -InstallDirectory $InstallDirectory -DesktopDirectory $DesktopDirectory
    return Get-MBInstallMutationRecoveryAssessment -Report $Report -VerificationResults $verification
}

Export-ModuleMember -Function Get-MBInstallRollbackMutationVerificationResults,Get-MBInstallRollbackEvidenceAssessment
