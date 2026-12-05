Set-StrictMode -Version Latest

function Get-MBPostInstallValueSnapshot {
    param([Parameter(Mandatory)][string]$SubKeyPath,[Parameter(Mandatory)][string]$Name)
    $key=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($SubKeyPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $key) { throw "Post-install Registry key is missing: HKLM\$SubKeyPath" }
    try {
        if ($key.GetValueNames() -notcontains $Name) { return [pscustomobject]@{Exists=$false;Kind=$null;Value=$null} }
        $kind=$key.GetValueKind($Name).ToString()
        $value=$key.GetValue($Name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($value -is [array]) { $value=@($value | ForEach-Object {[string]$_}) }
        elseif ($null -ne $value) { $value=[string]$value }
        return [pscustomobject]@{Exists=$true;Kind=$kind;Value=$value}
    } finally {$key.Close()}
}

function New-MBEndpointPostInstallEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId,[Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][string]$ReleaseManifestSha256)
    if ($DeviceId -eq [guid]::Empty -or $TransactionId -eq [guid]::Empty) {throw 'Post-install evidence endpoint or transaction identity is empty.'}
    if ($ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    $fx=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fx) {throw 'Post-install evidence cannot find endpoint FxProperties.'}
    $fx.Close()
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $payload=[ordered]@{
        SchemaVersion=1
        EvidenceType='MicBridgeEndpointPostInstallState'
        DeviceId=$DeviceId.ToString('D')
        TransactionId=$TransactionId.ToString('D')
        ReleaseManifestSha256=$ReleaseManifestSha256.ToUpperInvariant()
        CapturedUtc=[DateTime]::UtcNow.ToString('o')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$payload.Acl.DeviceKeySddl) -or [string]::IsNullOrWhiteSpace([string]$payload.Acl.FxKeySddl)) {throw 'Post-install evidence could not capture both endpoint Registry ACLs.'}
    $parent=Split-Path -Parent $EvidencePath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {throw 'Post-install evidence directory does not exist.'}
    if (Test-Path -LiteralPath $EvidencePath) {throw 'Post-install evidence already exists; refusing to overwrite.'}
    $temp=Join-Path $parent ('.endpoint-post-state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 12),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($temp,$EvidencePath)
    } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
    [pscustomobject]@{Created=$true;EvidencePath=[IO.Path]::GetFullPath($EvidencePath);EvidenceSha256=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash;DeviceId=$DeviceId.ToString('D');RegistryValuesCaptured=3;AclDescriptorsCaptured=2;OwnershipProven=$false;IsExecutionAuthorized=$false}
}

function Test-MBEndpointPostInstallEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId,[Parameter(Mandatory)][guid]$ExpectedTransactionId,[Parameter(Mandatory)][string]$ExpectedReleaseManifestSha256)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    $transactionId=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId -or -not [guid]::TryParse([string]$data.TransactionId,[ref]$transactionId) -or $transactionId -ne $ExpectedTransactionId -or -not [string]::Equals([string]$data.ReleaseManifestSha256,$ExpectedReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence schema, endpoint, transaction, or release manifest identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');TransactionId=$transactionId.ToString('D');ReleaseManifestSha256=[string]$data.ReleaseManifestSha256;Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId,[Parameter(Mandatory)][guid]$ExpectedTransactionId,[Parameter(Mandatory)][string]$ExpectedReleaseManifestSha256)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId -ExpectedTransactionId $ExpectedTransactionId -ExpectedReleaseManifestSha256 $ExpectedReleaseManifestSha256
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
) {throw 'Post-install evidence release manifest SHA-256 is invalid.'}
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    $fx=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fx) {throw 'Post-install evidence cannot find endpoint FxProperties.'}
    $fx.Close()
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $payload=[ordered]@{
        SchemaVersion=1
        EvidenceType='MicBridgeEndpointPostInstallState'
        DeviceId=$DeviceId.ToString('D')
        CapturedUtc=[DateTime]::UtcNow.ToString('o')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$payload.Acl.DeviceKeySddl) -or [string]::IsNullOrWhiteSpace([string]$payload.Acl.FxKeySddl)) {throw 'Post-install evidence could not capture both endpoint Registry ACLs.'}
    $parent=Split-Path -Parent $EvidencePath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {throw 'Post-install evidence directory does not exist.'}
    if (Test-Path -LiteralPath $EvidencePath) {throw 'Post-install evidence already exists; refusing to overwrite.'}
    $temp=Join-Path $parent ('.endpoint-post-state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 12),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($temp,$EvidencePath)
    } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
    [pscustomobject]@{Created=$true;EvidencePath=[IO.Path]::GetFullPath($EvidencePath);EvidenceSha256=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash;DeviceId=$DeviceId.ToString('D');RegistryValuesCaptured=3;AclDescriptorsCaptured=2;OwnershipProven=$false;IsExecutionAuthorized=$false}
}

function Test-MBEndpointPostInstallEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {throw 'Post-install evidence digest is invalid.'}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId) {throw 'Post-install evidence schema or endpoint identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
) {throw 'Post-install evidence digest is invalid.'}
    if ($ExpectedTransactionId -eq [guid]::Empty -or $ExpectedReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId) {throw 'Post-install evidence schema or endpoint identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
) {throw 'Post-install evidence release manifest SHA-256 is invalid.'}
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    $fx=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fx) {throw 'Post-install evidence cannot find endpoint FxProperties.'}
    $fx.Close()
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $payload=[ordered]@{
        SchemaVersion=1
        EvidenceType='MicBridgeEndpointPostInstallState'
        DeviceId=$DeviceId.ToString('D')
        CapturedUtc=[DateTime]::UtcNow.ToString('o')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$payload.Acl.DeviceKeySddl) -or [string]::IsNullOrWhiteSpace([string]$payload.Acl.FxKeySddl)) {throw 'Post-install evidence could not capture both endpoint Registry ACLs.'}
    $parent=Split-Path -Parent $EvidencePath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {throw 'Post-install evidence directory does not exist.'}
    if (Test-Path -LiteralPath $EvidencePath) {throw 'Post-install evidence already exists; refusing to overwrite.'}
    $temp=Join-Path $parent ('.endpoint-post-state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 12),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($temp,$EvidencePath)
    } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
    [pscustomobject]@{Created=$true;EvidencePath=[IO.Path]::GetFullPath($EvidencePath);EvidenceSha256=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash;DeviceId=$DeviceId.ToString('D');RegistryValuesCaptured=3;AclDescriptorsCaptured=2;OwnershipProven=$false;IsExecutionAuthorized=$false}
}

function Test-MBEndpointPostInstallEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {throw 'Post-install evidence digest is invalid.'}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId) {throw 'Post-install evidence schema or endpoint identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
) {throw 'Post-install evidence transaction or release manifest binding is invalid.'}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId) {throw 'Post-install evidence schema or endpoint identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
) {throw 'Post-install evidence release manifest SHA-256 is invalid.'}
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    $fx=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fx) {throw 'Post-install evidence cannot find endpoint FxProperties.'}
    $fx.Close()
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $payload=[ordered]@{
        SchemaVersion=1
        EvidenceType='MicBridgeEndpointPostInstallState'
        DeviceId=$DeviceId.ToString('D')
        CapturedUtc=[DateTime]::UtcNow.ToString('o')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$payload.Acl.DeviceKeySddl) -or [string]::IsNullOrWhiteSpace([string]$payload.Acl.FxKeySddl)) {throw 'Post-install evidence could not capture both endpoint Registry ACLs.'}
    $parent=Split-Path -Parent $EvidencePath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {throw 'Post-install evidence directory does not exist.'}
    if (Test-Path -LiteralPath $EvidencePath) {throw 'Post-install evidence already exists; refusing to overwrite.'}
    $temp=Join-Path $parent ('.endpoint-post-state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 12),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($temp,$EvidencePath)
    } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
    [pscustomobject]@{Created=$true;EvidencePath=[IO.Path]::GetFullPath($EvidencePath);EvidenceSha256=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash;DeviceId=$DeviceId.ToString('D');RegistryValuesCaptured=3;AclDescriptorsCaptured=2;OwnershipProven=$false;IsExecutionAuthorized=$false}
}

function Test-MBEndpointPostInstallEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {throw 'Post-install evidence digest is invalid.'}
    $item=Get-Item -LiteralPath $EvidencePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {throw 'Post-install evidence must be a regular non-reparse-point file.'}
    $actual=(Get-FileHash -LiteralPath $EvidencePath -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {throw 'Post-install evidence digest does not match the authenticated receipt.'}
    $data=Get-Content -LiteralPath $EvidencePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $id=[guid]::Empty
    if ([int]$data.SchemaVersion -ne 1 -or $data.EvidenceType -ne 'MicBridgeEndpointPostInstallState' -or -not [guid]::TryParse([string]$data.DeviceId,[ref]$id) -or $id -ne $ExpectedDeviceId) {throw 'Post-install evidence schema or endpoint identity is invalid.'}
    foreach($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($data.Values.PSObject.Properties.Name -notcontains $name -or $data.Values.$name.Exists -isnot [bool]) {throw "Post-install evidence is missing or invalid for Registry value '$name'."}
    }
    foreach($name in @('DeviceKeySddl','FxKeySddl')) {if ([string]::IsNullOrWhiteSpace([string]$data.Acl.$name)) {throw "Post-install evidence is missing ACL '$name'."}}
    [pscustomobject]@{IsReadOnly=$true;EvidenceIntegrityVerified=$true;EndpointIdentityVerified=$true;DeviceId=$id.ToString('D');Evidence=$data;OwnershipProven=$false;IsExecutionAuthorized=$false;Note='This authenticates observed post-install Registry and ACL state only; it does not prove historical ownership or authorize restoration.'}
}

function Test-MBPostInstallValueEqual {
    param([Parameter(Mandatory)][object]$Expected,[Parameter(Mandatory)][object]$Actual)
    if ([bool]$Expected.Exists -ne [bool]$Actual.Exists) { return $false }
    if (-not [bool]$Expected.Exists) { return $true }
    if (-not [string]::Equals([string]$Expected.Kind,[string]$Actual.Kind,[StringComparison]::Ordinal)) { return $false }
    if ($Expected.Value -is [array] -or $Actual.Value -is [array]) {
        if ($Expected.Value -isnot [array] -or $Actual.Value -isnot [array]) { return $false }
        if ($Expected.Value.Count -ne $Actual.Value.Count) { return $false }
        for ($i=0; $i -lt $Expected.Value.Count; $i++) {
            if (-not [string]::Equals([string]$Expected.Value[$i],[string]$Actual.Value[$i],[StringComparison]::Ordinal)) { return $false }
        }
        return $true
    }
    return [string]::Equals([string]$Expected.Value,[string]$Actual.Value,[StringComparison]::Ordinal)
}

function Compare-MBEndpointPostInstallSnapshots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ExpectedEvidence,[Parameter(Mandatory)][object]$CurrentSnapshot)
    $differences=New-Object 'System.Collections.Generic.List[string]'
    $deviceId=[guid]::Empty
    if (-not [guid]::TryParse([string]$ExpectedEvidence.DeviceId,[ref]$deviceId) -or $deviceId -eq [guid]::Empty) { throw 'Post-install comparison: expected endpoint identity is invalid.' }
    $expectedDevicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($deviceId.ToString('B'))"
    $expectedFxPath="$expectedDevicePath\FxProperties"
    if (-not [string]::Equals([string]$ExpectedEvidence.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$ExpectedEvidence.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: evidence Registry paths do not match the authenticated endpoint identity.'
    }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceId,$deviceId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Post-install comparison: current snapshot endpoint identity mismatch.' }
    if (-not [string]::Equals([string]$CurrentSnapshot.DeviceRegistryPath,$expectedDevicePath,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$CurrentSnapshot.FxRegistryPath,$expectedFxPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Post-install comparison: current snapshot Registry paths do not match the authenticated endpoint identity.'
    }
    foreach ($name in @('EndpointEffect','FxAssociation','CompositeFx')) {
        if ($ExpectedEvidence.Values.PSObject.Properties.Name -notcontains $name -or $CurrentSnapshot.Values.PSObject.Properties.Name -notcontains $name) {
            $differences.Add("RegistryValueMissing:$name")
            continue
        }
        if (-not (Test-MBPostInstallValueEqual -Expected $ExpectedEvidence.Values.$name -Actual $CurrentSnapshot.Values.$name)) {
            $differences.Add("RegistryValueChanged:$name")
        }
    }
    foreach ($name in @('DeviceKeySddl','FxKeySddl')) {
        if ([string]::IsNullOrWhiteSpace([string]$ExpectedEvidence.Acl.$name) -or [string]::IsNullOrWhiteSpace([string]$CurrentSnapshot.Acl.$name)) {
            $differences.Add("AclUnavailable:$name")
            continue
        }
        $expectedAcl=([string]$ExpectedEvidence.Acl.$name).Replace('D:AI(','D:(')
        $currentAcl=([string]$CurrentSnapshot.Acl.$name).Replace('D:AI(','D:(')
        if (-not [string]::Equals($expectedAcl,$currentAcl,[StringComparison]::Ordinal)) { $differences.Add("AclChanged:$name") }
    }
    [pscustomobject]@{
        IsReadOnly=$true
        EndpointIdentityVerified=$true
        DeviceId=$deviceId.ToString('D')
        PostInstallStateMatches=($differences.Count -eq 0)
        Differences=[string[]]$differences.ToArray()
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Get-MBEndpointPostInstallCurrentSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][guid]$DeviceId)
    if ($DeviceId -eq [guid]::Empty) { throw 'Current endpoint snapshot identity is empty.' }
    $devicePath="SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$($DeviceId.ToString('B'))"
    $fxPath="$devicePath\FxProperties"
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1') -Force -ErrorAction Stop
    $deviceKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($devicePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $deviceKey) { throw 'Current endpoint device Registry key is missing; refusing detach preflight.' }
    $deviceKey.Close()
    $fxKey=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[Microsoft.Win32.RegistryRights]::ReadKey)
    if (-not $fxKey) { throw 'Current endpoint FxProperties key is missing; refusing detach preflight.' }
    $fxKey.Close()
    [pscustomobject]@{
        DeviceId=$DeviceId.ToString('D')
        DeviceRegistryPath=$devicePath
        FxRegistryPath=$fxPath
        Values=[ordered]@{
            EndpointEffect=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7')
            FxAssociation=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0')
            CompositeFx=(Get-MBPostInstallValueSnapshot -SubKeyPath $fxPath -Name '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15')
        }
        Acl=[ordered]@{
            DeviceKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $devicePath)
            FxKeySddl=(Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $fxPath)
        }
    }
}

function Compare-MBEndpointPostInstallCurrentState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EvidencePath,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][guid]$ExpectedDeviceId)
    $verified=Test-MBEndpointPostInstallEvidence -EvidencePath $EvidencePath -ExpectedSha256 $ExpectedSha256 -ExpectedDeviceId $ExpectedDeviceId
    $current=Get-MBEndpointPostInstallCurrentSnapshot -DeviceId $ExpectedDeviceId
    $comparison=Compare-MBEndpointPostInstallSnapshots -ExpectedEvidence $verified.Evidence -CurrentSnapshot $current
    [pscustomobject]@{
        IsReadOnly=$true
        EvidenceIntegrityVerified=$verified.EvidenceIntegrityVerified
        EndpointIdentityVerified=$verified.EndpointIdentityVerified
        DeviceId=$ExpectedDeviceId.ToString('D')
        PostInstallStateMatches=$comparison.PostInstallStateMatches
        Differences=$comparison.Differences
        OwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Any changed or unavailable Registry value or ACL blocks detach; matching state alone does not prove historical ownership or authorize restoration.'
    }
}

Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence,Compare-MBEndpointPostInstallSnapshots,Get-MBEndpointPostInstallCurrentSnapshot,Compare-MBEndpointPostInstallCurrentState
