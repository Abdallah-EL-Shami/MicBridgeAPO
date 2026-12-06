Set-StrictMode -Version Latest


$script:MBComClsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$script:MBComTargets = @{
    CLSID = [pscustomobject]@{ RelativeKey="SOFTWARE\Classes\CLSID\$($script:MBComClsid)"; SnapshotName='clsid.reg'; ExistsField='ClsidRegExisted'; BackupField='ClsidRegBackup'; HashField='ClsidRegSha256' }
    AudioEngineAPO = [pscustomobject]@{ RelativeKey="SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$($script:MBComClsid)"; SnapshotName='audioengine-apo.reg'; ExistsField='ApoRegExisted'; BackupField='ApoRegBackup'; HashField='ApoRegSha256' }
}

function Get-MBComRegistryKeyPath {
    param([ValidateSet('HKLM','HKCU')][string]$RegistryHive,[string]$RelativeKey)
    if ($RelativeKey -notin @($script:MBComTargets.CLSID.RelativeKey,$script:MBComTargets.AudioEngineAPO.RelativeKey)) { throw 'COM rollback target is not one of the fixed MicBridge keys.' }
    return "$RegistryHive\$RelativeKey"
}
function Get-MBComPowerShellPath {
    param([string]$RegistryKey)
    if ($RegistryKey -notmatch '^(HKLM|HKCU)\\(.+)$') { throw 'Invalid fixed COM registry key.' }
    $hive=$Matches[1]; $sub=$Matches[2]
    if ($hive -eq 'HKLM') { return "HKLM:\$sub" }
    return "HKCU:\$sub"
}
function Test-MBComRegExportBounds {
    param([string]$Path,[string]$ExpectedRegistryKey)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $lines=[IO.File]::ReadAllLines($Path)
        $first=@($lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
        if ($first.Count -ne 1 -or $first[0].TrimStart([char]0xFEFF) -notin @('Windows Registry Editor Version 5.00','REGEDIT4')) { return $false }
        $keys=@()
        foreach($line in $lines) {
            $v=$line.Trim()
            if($v.StartsWith('[HKEY_',[StringComparison]::OrdinalIgnoreCase) -and $v.EndsWith(']')) { $keys += $v.Substring(1,$v.Length-2) }
        }
        if($keys.Count -eq 0 -or -not ($keys | Where-Object { $_.Equals($ExpectedRegistryKey,[StringComparison]::OrdinalIgnoreCase) })) { return $false }
        foreach($key in $keys) {
            if(-not $key.Equals($ExpectedRegistryKey,[StringComparison]::OrdinalIgnoreCase) -and -not $key.StartsWith($ExpectedRegistryKey+'\',[StringComparison]::OrdinalIgnoreCase)) { return $false }
        }
        return $true
    } catch { return $false }
}
function Get-MBComSnapshotServerPath {
    param([string]$SnapshotPath,[string]$ExpectedRegistryKey)
    $lines=[IO.File]::ReadAllLines($SnapshotPath); $inside=$false
    foreach($line in $lines) {
        $v=$line.Trim()
        if($v.StartsWith('[HKEY_',[StringComparison]::OrdinalIgnoreCase) -and $v.EndsWith(']')) {
            $inside=$v.Substring(1,$v.Length-2).Equals($ExpectedRegistryKey+'\InprocServer32',[StringComparison]::OrdinalIgnoreCase)
            continue
        }
        if($inside -and $v -match '^@="((?:[^"\\]|\\.)*)"$') { return $Matches[1].Replace('\\','\').Replace('\\"','"') }
    }
    return $null
}
function Test-MBComProductServerPath {
    param([string]$ServerPath,[string]$InstallDirectory)
    if([string]::IsNullOrWhiteSpace($ServerPath)) { return $false }
    try {
        $server=[IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($ServerPath.Trim('"')))
        $root=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\')+'\'
        return $server.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($server) -ieq 'MicBridgeAPO.dll'
    } catch { return $false }
}
function Test-MBComNoReparsePath {
    param([string]$Path,[string]$Root)
    try {
        $rootFull=[IO.Path]::GetFullPath($Root).TrimEnd('\')
        $pathFull=[IO.Path]::GetFullPath($Path)
        if(-not $pathFull.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase) -and
            -not $pathFull.StartsWith($rootFull+'\',[StringComparison]::OrdinalIgnoreCase)) { return $false }
        $current=$pathFull
        $volume=[IO.Path]::GetPathRoot($pathFull)
        while($true) {
            if(Test-Path -LiteralPath $current) {
                $item=Get-Item -LiteralPath $current -Force -ErrorAction Stop
                if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
            if($current.TrimEnd('\').Equals($volume.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)) { break }
            $parent=[IO.Directory]::GetParent($current)
            if(-not $parent) { return $false }
            $current=$parent.FullName
        }
        return $true
    } catch { return $false }
}
function Get-MBComCanonicalRegFileHash {
    param([string]$Path)
    $lines=[IO.File]::ReadAllLines($Path)
    $canonical=[Collections.Generic.List[string]]::new()
    foreach($line in $lines) {
        $v=$line.Trim()
        if([string]::IsNullOrWhiteSpace($v) -or $v -in @('Windows Registry Editor Version 5.00','REGEDIT4')) { continue }
        if($v.StartsWith('[HKEY_',[StringComparison]::OrdinalIgnoreCase) -and $v.EndsWith(']')) {
            $canonical.Add('['+$v.Substring(1,$v.Length-2).ToUpperInvariant()+']')
        } else {
            $canonical.Add($v)
        }
    }
    $bytes=(New-Object Text.UTF8Encoding($false)).GetBytes([string]::Join([string][char]10,$canonical))
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','') } finally { $sha.Dispose() }
}
function Get-MBComRegistryExportHash {
    param([string]$RegistryKey,[string]$TemporaryDirectory)
    $temp=Join-Path $TemporaryDirectory ('com-verify-'+[guid]::NewGuid().ToString('N')+'.reg')
    try {
        & reg.exe export $RegistryKey $temp /y | Out-Null
        if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $temp -PathType Leaf)) { return $null }
        return Get-MBComCanonicalRegFileHash -Path $temp
    } finally { if(Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
}

function Test-MBComRegistrySnapshotRestored {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('CLSID','AudioEngineAPO')][string]$Target,[Parameter(Mandatory)][object]$State,[Parameter(Mandatory)][string]$TransactionDirectory,[ValidateSet('HKLM','HKCU')][string]$RegistryHive='HKLM')
    $spec=$script:MBComTargets[$Target]
    $registryKey=Get-MBComRegistryKeyPath $RegistryHive $spec.RelativeKey
    $psPath=Get-MBComPowerShellPath $registryKey
    $existed=[bool]$State.($spec.ExistsField)
    if(-not $existed) { return -not (Test-Path -LiteralPath $psPath) }
    $backup=[string]$State.($spec.BackupField); $hash=[string]$State.($spec.HashField)
    if($hash -notmatch '^[A-Fa-f0-9]{64}$' -or -not (Test-Path -LiteralPath $backup -PathType Leaf)) { return $false }
    $hiveName=if($RegistryHive -eq 'HKLM'){'HKEY_LOCAL_MACHINE'}else{'HKEY_CURRENT_USER'}
    if(-not (Test-MBComRegExportBounds $backup "$hiveName\$($spec.RelativeKey)")) { return $false }
    try {
        $backupHash=(Get-FileHash -LiteralPath $backup -Algorithm SHA256 -ErrorAction Stop).Hash
        if(-not $backupHash.Equals($hash,[StringComparison]::OrdinalIgnoreCase)) { return $false }
        $expectedCanonical=Get-MBComCanonicalRegFileHash -Path $backup
        $actual=Get-MBComRegistryExportHash $registryKey $TransactionDirectory
        return $null -ne $actual -and $actual.Equals($expectedCanonical,[StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}
function Restore-MBComRegistrySnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('CLSID','AudioEngineAPO')][string]$Target,[Parameter(Mandatory)][object]$State,[Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[ValidateSet('HKLM','HKCU')][string]$RegistryHive='HKLM')
    $spec=$script:MBComTargets[$Target]
    $registryKey=Get-MBComRegistryKeyPath $RegistryHive $spec.RelativeKey
    $psPath=Get-MBComPowerShellPath $registryKey
    $existed=[bool]$State.($spec.ExistsField)
    $backup=[string]$State.($spec.BackupField); $hash=[string]$State.($spec.HashField)
    $hiveName=if($RegistryHive -eq 'HKLM'){'HKEY_LOCAL_MACHINE'}else{'HKEY_CURRENT_USER'}
    $expectedRoot="$hiveName\$($spec.RelativeKey)"
    $backupFull=$null
    if($existed) {
        $transactionRoot=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\')
        $backupFull=[IO.Path]::GetFullPath($backup)
        if(-not (Test-MBComNoReparsePath -Path $backupFull -Root $transactionRoot) -or
            -not [IO.Path]::GetDirectoryName($backupFull).Equals($transactionRoot,[StringComparison]::OrdinalIgnoreCase) -or
            [IO.Path]::GetFileName($backupFull) -cne $spec.SnapshotName) { throw "$Target snapshot is not the fixed transaction-owned file or traverses a reparse point." }
        if($hash -notmatch '^[A-Fa-f0-9]{64}$' -or -not (Test-Path -LiteralPath $backupFull -PathType Leaf)) { throw "$Target snapshot is missing or has invalid hash." }
        $item=Get-Item -LiteralPath $backupFull -Force -ErrorAction Stop
        if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "$Target snapshot is a reparse point." }
        $actualHash=(Get-FileHash -LiteralPath $backupFull -Algorithm SHA256 -ErrorAction Stop).Hash
        if(-not $actualHash.Equals($hash,[StringComparison]::OrdinalIgnoreCase)) { throw "$Target snapshot hash mismatch." }
        if(-not (Test-MBComRegExportBounds $backupFull $expectedRoot)) { throw "$Target snapshot contains an unexpected registry root." }
        if($Target -eq 'CLSID') {
            $snapshotServer=Get-MBComSnapshotServerPath $backupFull $expectedRoot
            if(-not (Test-MBComProductServerPath $snapshotServer $InstallDirectory)) { throw 'Saved CLSID registration does not point to MicBridgeAPO.dll inside the fixed install directory; preserving ambiguous registration.' }
        }
    } elseif($null -ne $State.($spec.BackupField) -and -not [string]::IsNullOrWhiteSpace([string]$State.($spec.BackupField))) {
        throw "$Target snapshot unexpectedly has a backup path although the key was absent."
    }
    if(Test-MBComRegistrySnapshotRestored -Target $Target -State $State -TransactionDirectory $TransactionDirectory -RegistryHive $RegistryHive) { return $true }

    $liveClsidPath=Get-MBComPowerShellPath (Get-MBComRegistryKeyPath $RegistryHive $script:MBComTargets.CLSID.RelativeKey)
    if(Test-Path -LiteralPath $liveClsidPath) {
        $liveServer=$null
        try { $liveKey=Get-Item -LiteralPath (Join-Path $liveClsidPath 'InprocServer32') -ErrorAction Stop; try{$liveServer=[string]$liveKey.GetValue('')}finally{$liveKey.Close()} } catch {}
        if(-not (Test-MBComProductServerPath $liveServer $InstallDirectory)) { throw 'Live CLSID registration is not proven to belong to MicBridge; refusing COM mutation.' }
    } elseif($Target -eq 'AudioEngineAPO' -and (Test-Path -LiteralPath $psPath)) {
        throw 'AudioEngine APO key exists without a MicBridge-owned CLSID; refusing COM mutation.'
    }

    if($existed) {
        # reg.exe import merges values; remove only the exact fixed, ownership-verified
        # product key first so values introduced by the failed attempt cannot survive.
        if(Test-Path -LiteralPath $psPath) { Remove-Item -LiteralPath $psPath -Recurse -Force -ErrorAction Stop }
        & reg.exe import $backupFull | Out-Null
        if($LASTEXITCODE -ne 0) { throw "$Target COM snapshot import failed." }
    } elseif(Test-Path -LiteralPath $psPath) {
        Remove-Item -LiteralPath $psPath -Recurse -Force -ErrorAction Stop
    }
    if(-not (Test-MBComRegistrySnapshotRestored -Target $Target -State $State -TransactionDirectory $TransactionDirectory -RegistryHive $RegistryHive)) {
        $actualAfterImport=Get-MBComRegistryExportHash -RegistryKey $registryKey -TemporaryDirectory $TransactionDirectory
        $backupAfterImport=Get-MBComCanonicalRegFileHash -Path $backupFull
        throw "$Target COM snapshot postcondition failed (live export SHA256='$actualAfterImport'; snapshot SHA256='$backupAfterImport')."
    }
    return $true
}

function Test-MBComProductRegistrationState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('CLSID','AudioEngineAPO')][string]$Target,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [ValidateSet('HKLM','HKCU')][string]$RegistryHive='HKLM',
        [Parameter()][Microsoft.Win32.RegistryKey]$OpenedRoot
    )
    # Exact, read-only post-install shape check. Any extra/missing key, value,
    # changed type, or changed data is treated as an external/ambiguous mutation.
    $installRoot=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\')
    if ($Target -eq 'CLSID') {
        $dll=[IO.Path]::GetFullPath((Join-Path $installRoot 'MicBridgeAPO.dll'))
        $expectedKeys=@(
            [pscustomobject]@{RelativePath='';ChildNames=@('InprocServer32');Values=@(
                [pscustomobject]@{Name='';Kind='String';Value='MicBridge APO'}
            )},
            [pscustomobject]@{RelativePath='InprocServer32';ChildNames=@();Values=@(
                [pscustomobject]@{Name='';Kind='String';Value=$dll},
                [pscustomobject]@{Name='ThreadingModel';Kind='String';Value='Both'}
            )}
        )
    } else {
        $expectedKeys=@(
            [pscustomobject]@{RelativePath='';ChildNames=@();Values=@(
                [pscustomobject]@{Name='FriendlyName';Kind='String';Value='MicBridge APO'},
                [pscustomobject]@{Name='Copyright';Kind='String';Value='MicBridge APO'},
                [pscustomobject]@{Name='MajorVersion';Kind='DWord';Value=1},
                [pscustomobject]@{Name='MinInputConnections';Kind='DWord';Value=1},
                [pscustomobject]@{Name='MaxInputConnections';Kind='DWord';Value=1},
                [pscustomobject]@{Name='MinOutputConnections';Kind='DWord';Value=1},
                [pscustomobject]@{Name='MaxOutputConnections';Kind='DWord';Value=1},
                [pscustomobject]@{Name='NumAPOInterfaces';Kind='DWord';Value=1},
                [pscustomobject]@{Name='MinorVersion';Kind='DWord';Value=0},
                [pscustomobject]@{Name='Flags';Kind='DWord';Value=15},
                [pscustomobject]@{Name='MaxInstances';Kind='DWord';Value=-1},
                [pscustomobject]@{Name='APOInterface0';Kind='String';Value='{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}'}
            )}
        )
    }
    $relative=$script:MBComTargets[$Target].RelativeKey
    $base=if($RegistryHive -eq 'HKLM'){[Microsoft.Win32.Registry]::LocalMachine}else{[Microsoft.Win32.Registry]::CurrentUser}
    $root=$null
    $script:MBComProductRegistrationStateDiagnostic='Starting'
    try {
        $readRights=[System.Security.AccessControl.RegistryRights]::ReadKey -bor [System.Security.AccessControl.RegistryRights]::ReadPermissions
        $ownsRoot=($null -eq $OpenedRoot)
        $root=if($OpenedRoot){$OpenedRoot}else{$base.OpenSubKey($relative,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,$readRights)}
        if(-not $root){$script:MBComProductRegistrationStateDiagnostic='Invariant-1'; return $false}
        foreach($expected in $expectedKeys){
            $key=$null
            try {
                $key=if([string]::IsNullOrEmpty($expected.RelativePath)){$root}else{$root.OpenSubKey($expected.RelativePath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,$readRights)}
                if(-not $key){$script:MBComProductRegistrationStateDiagnostic='Invariant-2'; return $false}
                $security=$key.GetAccessControl([Security.AccessControl.AccessControlSections]'Access')
                if($security.AreAccessRulesProtected){$script:MBComProductRegistrationStateDiagnostic='Invariant-3'; return $false}
                $explicitRules=$security.GetAccessRules($true,$false,[Security.Principal.SecurityIdentifier])
                if($explicitRules.Count -gt 0){$script:MBComProductRegistrationStateDiagnostic='Invariant-4'; return $false}
                $actualNames=@($key.GetValueNames() | Sort-Object -CaseSensitive)
                $expectedNames=@($expected.Values | ForEach-Object {[string]$_.Name} | Sort-Object -CaseSensitive)
                if($actualNames.Count -ne $expectedNames.Count){$script:MBComProductRegistrationStateDiagnostic='Invariant-5'; return $false}
                for($i=0;$i -lt $actualNames.Count;$i++){
                    if(-not [string]::Equals([string]$actualNames[$i],[string]$expectedNames[$i],[StringComparison]::Ordinal)){$script:MBComProductRegistrationStateDiagnostic='Invariant-6'; return $false}
                }
                $actualChildren=@($key.GetSubKeyNames() | Sort-Object -CaseSensitive)
                $expectedChildren=@($expected.ChildNames | Sort-Object -CaseSensitive)
                if($actualChildren.Count -ne $expectedChildren.Count){$script:MBComProductRegistrationStateDiagnostic='Invariant-7'; return $false}
                for($i=0;$i -lt $actualChildren.Count;$i++){
                    if(-not [string]::Equals([string]$actualChildren[$i],[string]$expectedChildren[$i],[StringComparison]::OrdinalIgnoreCase)){$script:MBComProductRegistrationStateDiagnostic='Invariant-8'; return $false}
                }
                foreach($value in $expected.Values){
                    if($key.GetValueKind([string]$value.Name).ToString() -cne [string]$value.Kind){$script:MBComProductRegistrationStateDiagnostic='Invariant-9'; return $false}
                    $actual=$key.GetValue([string]$value.Name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    if($value.Kind -eq 'DWord'){
                        if([int64]$actual -ne [int64]$value.Value){$script:MBComProductRegistrationStateDiagnostic='Invariant-10'; return $false}
                    } elseif(-not [string]::Equals([string]$actual,[string]$value.Value,[StringComparison]::OrdinalIgnoreCase)){
                        $script:MBComProductRegistrationStateDiagnostic='Invariant-11'; return $false
                    }
                }
            } finally {
                if($key -and -not [object]::ReferenceEquals($key,$root)){$key.Dispose()}
            }
        }
        return $true
    } catch { $script:MBComProductRegistrationStateDiagnostic=('Invariant-12: '+$_.Exception.GetType().FullName+': '+$_.Exception.Message); return $false }
    finally {if($root -and $ownsRoot){$root.Dispose()}}
}

function Remove-MBComProductRegistrationIfUnchanged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('CLSID','AudioEngineAPO')][string]$Target,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [ValidateSet('HKLM','HKCU')][string]$RegistryHive='HKLM'
    )
    # Open the exact fixed key once with the minimum rights required to inspect
    # it and remove its subtree through this same handle. RegDeleteTree needs
    # KEY_WRITE on the parent handle; NtDeleteKey then removes that opened key.
    $spec=$script:MBComTargets[$Target]
    $base=if($RegistryHive -eq 'HKLM'){[Microsoft.Win32.Registry]::LocalMachine}else{[Microsoft.Win32.Registry]::CurrentUser}
    $rights=[System.Security.AccessControl.RegistryRights]::ReadKey -bor
        [System.Security.AccessControl.RegistryRights]::ReadPermissions -bor
        [System.Security.AccessControl.RegistryRights]::WriteKey -bor
        [System.Security.AccessControl.RegistryRights]::Delete
    $root=$null
    try {
        $root=$base.OpenSubKey($spec.RelativeKey,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,$rights)
        if(-not $root){return $true}
        if(-not (Test-MBComProductRegistrationState -Target $Target -InstallDirectory $InstallDirectory -RegistryHive $RegistryHive -OpenedRoot $root)) {
            $diagnostic=Get-MBComProductRegistrationStateDiagnostic
            throw "$Target registration changed or is not the exact MicBridge state; preserving it. $diagnostic"
        }
        if(-not ('MicBridge.NativeRegistryKeyDelete' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace MicBridge {
    public static class NativeRegistryKeyDelete {
        [DllImport("advapi32.dll", CharSet=CharSet.Unicode, EntryPoint="RegDeleteTreeW")]
        public static extern int RegDeleteTree(IntPtr hKey, IntPtr subKey);
        [DllImport("ntdll.dll", EntryPoint="NtDeleteKey")]
        public static extern int NtDeleteKey(IntPtr hKey);
    }
}
'@ -ErrorAction Stop
        }
        $handle=$root.Handle.DangerousGetHandle()
        $deleteTreeStatus=[MicBridge.NativeRegistryKeyDelete]::RegDeleteTree($handle,[IntPtr]::Zero)
        if($deleteTreeStatus -ne 0) { throw "$Target handle-bound subtree deletion failed with Win32 status $deleteTreeStatus." }
        $deleteKeyStatus=[MicBridge.NativeRegistryKeyDelete]::NtDeleteKey($handle)
        if($deleteKeyStatus -ne 0) { throw "$Target handle-bound key deletion failed with NTSTATUS 0x$('{0:X8}' -f [uint32]$deleteKeyStatus)." }
    } finally {
        if($root){$root.Dispose()}
    }
    $hivePath=if($RegistryHive -eq 'HKLM'){'HKLM:'}else{'HKCU:'}
    if(Test-Path -LiteralPath (Join-Path $hivePath $spec.RelativeKey)) {
        throw "$Target registration still exists after handle-bound deletion; stopping uninstall."
    }
    return $true
}

function Get-MBComProductRegistrationStateDiagnostic {
    return [string]$script:MBComProductRegistrationStateDiagnostic
}

Export-ModuleMember -Function Test-MBComRegistrySnapshotRestored,Restore-MBComRegistrySnapshot,Test-MBComProductRegistrationState,Remove-MBComProductRegistrationIfUnchanged,Get-MBComProductRegistrationStateDiagnostic
