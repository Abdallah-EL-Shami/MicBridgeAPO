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
    param([Parameter(Mandatory)][guid]$DeviceId,[Parameter(Mandatory)][string]$EvidencePath)
    if ($DeviceId -eq [guid]::Empty) {throw 'Post-install evidence endpoint identity is empty.'}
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
Export-ModuleMember -Function New-MBEndpointPostInstallEvidence,Test-MBEndpointPostInstallEvidence
