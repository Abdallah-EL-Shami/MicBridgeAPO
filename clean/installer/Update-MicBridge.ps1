[CmdletBinding()]
param(
    [string]$PackageRoot,
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [switch]$SkipProcessStop,
    [string]$DesktopPath = ([Environment]::GetFolderPath([Environment+SpecialFolder]::Desktop))
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Ensure-MBLogsDirectory {
    $productData = Join-Path $env:ProgramData 'MicBridgeAPO'
    if (-not (Test-Path -LiteralPath $productData -PathType Container)) {
        New-Item -ItemType Directory -Path $productData -Force -ErrorAction Stop | Out-Null
    }
    $logsDirectory = Join-Path $productData 'Logs'
    if (-not (Test-Path -LiteralPath $logsDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $logsDirectory -Force -ErrorAction Stop | Out-Null
    }
    $logsItem = Get-Item -LiteralPath $logsDirectory -Force -ErrorAction Stop
    if (($logsItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'MicBridge Logs directory must not be a reparse point.' }
    $usersSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $logsAcl = Get-Acl -LiteralPath $logsDirectory -ErrorAction Stop
    $hasModify = @($logsAcl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $usersSid.Value -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ContainerInherit) -ne 0) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit) -ne 0)
    }).Count -gt 0
    if (-not $hasModify) {
        $logsRule = New-Object Security.AccessControl.FileSystemAccessRule(
            $usersSid,
            [Security.AccessControl.FileSystemRights]::Modify,
            ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$logsAcl.AddAccessRule($logsRule)
        Set-Acl -LiteralPath $logsDirectory -AclObject $logsAcl -ErrorAction Stop
    }
    return $logsDirectory
}

function Ensure-MBEndpointControlDirectory {
    $productData = Join-Path $env:ProgramData 'MicBridgeAPO'
    $stateDirectory = Join-Path $productData 'State'
    $controlDirectory = Join-Path $stateDirectory 'EndpointControl'
    foreach ($directory in @($productData,$stateDirectory,$controlDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null
        }
        $item = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw ('MicBridge endpoint state directory must not be a reparse point: ' + $directory)
        }
    }
    $usersSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $controlAcl = Get-Acl -LiteralPath $controlDirectory -ErrorAction Stop
    $hasModify = @($controlAcl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $usersSid.Value -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ContainerInherit) -ne 0) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit) -ne 0)
    }).Count -gt 0
    if (-not $hasModify) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            $usersSid,
            [Security.AccessControl.FileSystemRights]::Modify,
            ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$controlAcl.AddAccessRule($rule)
        Set-Acl -LiteralPath $controlDirectory -AclObject $controlAcl -ErrorAction Stop
    }
    return $controlDirectory
}
# Keep the legacy Upgrade.log timestamped format under ProgramData\MicBridgeAPO\Logs.
function Write-MBUpgradeLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,(($Message -replace '[\r\n\t]+',' ').Trim())
    try {
        $logsDirectory = Ensure-MBLogsDirectory
        Add-Content -LiteralPath (Join-Path $logsDirectory 'Upgrade.log') -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        # Logging remains best-effort; update behavior is never redirected to TEMP.
    }
}

function New-MBDesktopShortcut([string]$InstallDirectory,[string]$DesktopDirectory = $DesktopPath) {
    $desktopPath = $DesktopDirectory
    if ([string]::IsNullOrWhiteSpace($desktopPath) -or
        -not (Test-Path -LiteralPath $desktopPath -PathType Container)) {
        throw "The current user's Desktop folder is unavailable; MicBridge APO shortcut was not updated."
    }
    $uiExecutable = Join-Path $InstallDirectory 'MicBridge.WebView2Prototype.exe'
    $iconPath = Join-Path $InstallDirectory 'MicBridgeAPO.ico'
    if (-not (Test-Path -LiteralPath $uiExecutable -PathType Leaf)) {
        throw 'Installed MicBridge WebView2 application is missing; cannot update Desktop shortcut.'
    }
    if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        throw 'Installed MicBridge product icon is missing; cannot update Desktop shortcut.'
    }
    $shortcutPath = Join-Path $desktopPath 'MicBridge APO.lnk'
    $shell = $null
    $shortcut = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = $uiExecutable
        $shortcut.Arguments = ''
        $shortcut.WorkingDirectory = $InstallDirectory
        $shortcut.IconLocation = $iconPath
        $shortcut.Description = 'MicBridge APO Device Manager'
        $shortcut.Save()
    } finally {
        if ($null -ne $shortcut) {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)
        }
        if ($null -ne $shell) {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }
    return $shortcutPath
}
function Get-MBCanonicalPath([string]$Path) {
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}
function Test-MBPathInside([string]$Path,[string]$Root) {
    $p=(Get-MBCanonicalPath $Path)+'\'
    $r=(Get-MBCanonicalPath $Root)+'\'
    return $p.StartsWith($r,[StringComparison]::OrdinalIgnoreCase)
}
function Test-MBInstalledProcess {
    param([Parameter(Mandatory=$true)]$Process,[Parameter(Mandatory=$true)][string]$Root)
    if ([string]::IsNullOrWhiteSpace([string]$Process.ExecutablePath)) { return $false }
    $exePath=[IO.Path]::GetFullPath([string]$Process.ExecutablePath)
    $rootPath=(Get-MBCanonicalPath $Root)+'\'
    $exeName=[IO.Path]::GetFileName($exePath)
    $knownNames=@('MicBridgeUI.exe','MicBridgeDeviceManager.exe','MicBridgeClean.exe','MicBridge.WebView2Prototype.exe')
    if ($knownNames -contains $exeName) {
        return $exePath.StartsWith($rootPath,[StringComparison]::OrdinalIgnoreCase)
    }
    # The legacy WinForms UI is hosted by Windows PowerShell 5.1. Match only
    # a powershell.exe command whose -File argument is this exact installed
    # script; never terminate unrelated PowerShell sessions.
    if (-not [string]::Equals($exeName,'powershell.exe',[StringComparison]::OrdinalIgnoreCase)) { return $false }
    $uiPath=Join-Path (Get-MBCanonicalPath $Root) 'MicBridgeDeviceManager.ps1'
    $escaped=[regex]::Escape($uiPath)
    $command=[string]$Process.CommandLine
    $match=[regex]::Match($command,'(?i)(?:^|\s)-file(?:\s+|=)(?:"([^"]+)"|(\S+))')
    if (-not $match.Success) { return $false }
    $argument=$match.Groups[1].Value
    if ([string]::IsNullOrWhiteSpace($argument)) { $argument=$match.Groups[2].Value }
    if ([string]::IsNullOrWhiteSpace($argument)) { return $false }
    try { $argumentPath=[IO.Path]::GetFullPath($argument) } catch { return $false }
    return [string]::Equals($argumentPath,[IO.Path]::GetFullPath($uiPath),[StringComparison]::OrdinalIgnoreCase)
}
function Stop-MBInstalledProcesses([string]$Root) {
    $processes=@(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        Test-MBInstalledProcess -Process $_ -Root $Root
    })
    foreach($process in $processes) {
        Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction Stop
    }
    foreach($process in $processes) {
        try { Wait-Process -Id ([int]$process.ProcessId) -Timeout 15 -ErrorAction Stop }
        catch { throw ('MicBridge process did not exit before update: PID '+$process.ProcessId) }
    }
}
function Get-MBTreeAclManifest([string]$Root) {
    $rootPath=Get-MBCanonicalPath $Root
    $rootItem=Get-Item -LiteralPath $rootPath -Force -ErrorAction Stop
    if(($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw ('Installation tree contains a reparse-point root: '+$rootPath)
    }
    $manifest=New-Object 'System.Collections.Generic.List[object]'
    $rootAcl=Get-Acl -LiteralPath $rootPath -ErrorAction Stop
    $manifest.Add([pscustomobject]@{
        RelativePath=''; IsDirectory=$true
        AccessSddl=$rootAcl.GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    })
    $pending=New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($rootPath)
    while($pending.Count -gt 0) {
        $currentDirectory=$pending.Pop()
        foreach($item in @(Get-ChildItem -LiteralPath $currentDirectory -Force -ErrorAction Stop)) {
            if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw ('Installation tree contains a reparse point; ACL capture stopped before entering it: '+$item.FullName)
            }
            $relative=$item.FullName.Substring($rootPath.Length).TrimStart([char[]]@([char]92,[char]47))
            $itemAcl=Get-Acl -LiteralPath $item.FullName -ErrorAction Stop
            $manifest.Add([pscustomobject]@{
                RelativePath=$relative; IsDirectory=[bool]$item.PSIsContainer
                AccessSddl=$itemAcl.GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
            })
            if($item.PSIsContainer) { $pending.Push($item.FullName) }
        }
    }
    return $manifest.ToArray()
}
function Restore-MBTreeAclManifest([string]$Root,[object[]]$Manifest) {
    $rootPath=Get-MBCanonicalPath $Root
    $ordered=@($Manifest | Where-Object { $_.RelativePath -eq '' }) +
        @($Manifest | Where-Object { $_.RelativePath -ne '' -and $_.IsDirectory } |
            Sort-Object @{Expression={($_.RelativePath -split '[\\/]').Count}},RelativePath) +
        @($Manifest | Where-Object { -not $_.IsDirectory } | Sort-Object RelativePath)
    foreach($entry in $ordered) {
        $path=$rootPath
        if(-not [string]::IsNullOrEmpty($entry.RelativePath)) { $path=Join-Path $rootPath $entry.RelativePath }
        if(-not (Test-Path -LiteralPath $path)) { continue }
        $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw ('Published staging tree unexpectedly contains a reparse point: '+$path)
        }
        if([bool]$item.PSIsContainer -ne [bool]$entry.IsDirectory) { continue }
        if($entry.IsDirectory) { $acl=New-Object System.Security.AccessControl.DirectorySecurity }
        else { $acl=New-Object System.Security.AccessControl.FileSecurity }
        $acl.SetSecurityDescriptorSddlForm([string]$entry.AccessSddl,[Security.AccessControl.AccessControlSections]::Access)
        Set-Acl -LiteralPath $path -AclObject $acl -ErrorAction Stop
    }
}
function Get-MBTreeManifest([string]$Root) {
    $rootPath=Get-MBCanonicalPath $Root
    $rootItem=Get-Item -LiteralPath $rootPath -Force -ErrorAction Stop
    if(($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw ('Package root is a reparse point: '+$rootPath)
    }

    # Enumerate one directory at a time. Never use -Recurse: a child directory
    # is pushed onto the work stack only after its attributes prove it is not
    # a junction, symbolic link, or other reparse point.
    $manifest=New-Object 'System.Collections.Generic.List[object]'
    $pending=New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($rootPath)
    while($pending.Count -gt 0) {
        $currentDirectory=$pending.Pop()
        $children=@(Get-ChildItem -LiteralPath $currentDirectory -Force -ErrorAction Stop)
        foreach($item in $children) {
            if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw ('Package contains a reparse point; traversal stopped before entering it: '+$item.FullName)
            }
            [string]$relative=$item.FullName.Substring($rootPath.Length).TrimStart([char[]]@([char]92,[char]47))
            if([string]::IsNullOrWhiteSpace($relative) -or
               [IO.Path]::IsPathRooted($relative) -or
               $relative -match '(^|[\\/])\.\.([\\/]|$)') {
                throw ('Package contains an unsafe relative path: '+$relative)
            }
            if($item.PSIsContainer) {
                $manifest.Add([pscustomobject]@{ RelativePath=$relative; IsDirectory=$true; Length=0; Hash=$null })
                $pending.Push($item.FullName)
            } else {
                $hash=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
                $manifest.Add([pscustomobject]@{ RelativePath=$relative; IsDirectory=$false; Length=[long]$item.Length; Hash=$hash })
            }
        }
    }
    if(@($manifest | Where-Object { -not $_.IsDirectory }).Count -eq 0) {
        throw 'Update package contains no files.'
    }
    return $manifest.ToArray()
}
function Assert-MBTreeMatchesManifest([string]$Root,[object[]]$Manifest) {
    $actual=@(Get-MBTreeManifest -Root $Root)
    if($actual.Count -ne $Manifest.Count) { throw 'Published directory entry count does not match the verified package.' }
    $expectedByPath=@{}
    foreach($entry in $Manifest) { $expectedByPath[$entry.RelativePath.ToLowerInvariant()]=$entry }
    foreach($entry in $actual) {
        $key=$entry.RelativePath.ToLowerInvariant()
        if(-not $expectedByPath.ContainsKey($key)) { throw ('Unexpected published path: '+$entry.RelativePath) }
        $expected=$expectedByPath[$key]
        if($entry.IsDirectory -ne $expected.IsDirectory) { throw ('Published entry type mismatch: '+$entry.RelativePath) }
        if(-not $entry.IsDirectory -and ($entry.Length -ne $expected.Length -or $entry.Hash -ne $expected.Hash)) {
            throw ('Published SHA-256 verification failed: '+$entry.RelativePath)
        }
    }
}
function Invoke-MBInPlaceUpdate {
    [CmdletBinding()]
    param(
        [string]$Source,
        [string]$Destination,
        [switch]$NoProcessStop,
        [string]$DesktopDirectory = $DesktopPath,
        [scriptblock]$CreateDesktopShortcut,
        [scriptblock]$MoveShortcut = {
            param([string]$From,[string]$To)
            [IO.File]::Move($From,$To)
        },
        [scriptblock]$MoveDirectory = {
            param([string]$From,[string]$To)
            [IO.Directory]::Move($From,$To)
        }
    )
    Write-MBUpgradeLog 'INFO' ("Update.Start source='{0}' destination='{1}'." -f $Source,$Destination)
    $sourcePath=Get-MBCanonicalPath $Source
    $targetPath=Get-MBCanonicalPath $Destination
    if(-not (Test-Path -LiteralPath $sourcePath -PathType Container)) { throw 'Update package directory does not exist.' }
    if(-not (Test-Path -LiteralPath $targetPath -PathType Container)) { throw 'Target installation directory does not exist; update never performs first installation.' }

    # Validate both directory roots before logging, staging, stopping processes,
    # or moving either tree. A root junction/symlink would redirect the update.
    $sourceItem=Get-Item -LiteralPath $sourcePath -Force -ErrorAction Stop
    if(($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Package root must not be a reparse point.'
    }
    $targetItem=Get-Item -LiteralPath $targetPath -Force -ErrorAction Stop
    if(($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Installation target must not be a reparse point.'
    }

    $programFiles=Get-MBCanonicalPath $env:ProgramFiles
    $programData=Get-MBCanonicalPath $env:ProgramData
    if(-not [string]::Equals($targetPath,(Join-Path $programFiles 'MicBridgeAPO'),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Update target must be exactly Program Files\MicBridgeAPO.'
    }
    if((Test-MBPathInside $sourcePath $targetPath) -or (Test-MBPathInside $targetPath $sourcePath)) {
        throw 'Package and installation directories must be separate.'
    }
    if([string]::Equals($targetPath,$programData,[StringComparison]::OrdinalIgnoreCase) -or
       (Test-MBPathInside $targetPath $programData) -or
       (Test-MBPathInside $programData $targetPath)) { throw 'ProgramData is never an update target or staging location.' }
    [void](Ensure-MBLogsDirectory)

    $manifest=@(Get-MBTreeManifest -Root $sourcePath)
    # Capture the existing installation DACLs before staging or renaming.
    $aclManifest=@(Get-MBTreeAclManifest -Root $targetPath)
    $fileCount=@($manifest | Where-Object { -not $_.IsDirectory }).Count
    $directoryCount=@($manifest | Where-Object { $_.IsDirectory }).Count
    Write-MBUpgradeLog 'INFO' ("Update.Preflight accepted complete tree. Files={0}; Directories={1}; installRoot='{2}'." -f $fileCount,$directoryCount,$targetPath)

    $parent=Split-Path -Parent $targetPath
    $stage=Join-Path $parent ('.MicBridgeAPO-update-stage-'+[guid]::NewGuid().ToString('N'))
    $backup=Join-Path $parent ('.MicBridgeAPO-update-backup-'+[guid]::NewGuid().ToString('N'))
    $oldMoved=$false
    $newPublished=$false
    $preserveBackup=$false
    $rollbackComplete=$true
    $shortcutPath=$null
    $shortcutBackup=$null
    $shortcutBackupMoved=$false
    $shortcutCreationAttempted=$false
    $shortcutCreated=$false
    $preserveShortcutBackup=$false
    try {
        New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
        Write-MBUpgradeLog 'INFO' ("Update.Staging started. Stage='{0}'. SHA256 verification enabled." -f $stage)
        foreach($entry in $manifest) {
            $stagedPath=Join-Path $stage $entry.RelativePath
            if($entry.IsDirectory) {
                New-Item -ItemType Directory -Path $stagedPath -Force -ErrorAction Stop | Out-Null
            } else {
                $sourceFile=Join-Path $sourcePath $entry.RelativePath
                $stagedParent=Split-Path -Parent $stagedPath
                if(-not (Test-Path -LiteralPath $stagedParent -PathType Container)) {
                    New-Item -ItemType Directory -Path $stagedParent -Force -ErrorAction Stop | Out-Null
                }
                Copy-Item -LiteralPath $sourceFile -Destination $stagedPath -ErrorAction Stop
                $stagedItem=Get-Item -LiteralPath $stagedPath -Force -ErrorAction Stop
                $stagedHash=(Get-FileHash -LiteralPath $stagedPath -Algorithm SHA256 -ErrorAction Stop).Hash
                if($stagedItem.Length -ne $entry.Length -or $stagedHash -ne $entry.Hash) {
                    throw ('Staging SHA-256 verification failed: '+$entry.RelativePath)
                }
            }
        }
        Assert-MBTreeMatchesManifest -Root $stage -Manifest $manifest
        Restore-MBTreeAclManifest -Root $stage -Manifest $aclManifest
        Write-MBUpgradeLog 'INFO' ("Update.StagingVerified files={0}; directories={1}; existingDaclEntriesRestored={2}." -f $fileCount,$directoryCount,$aclManifest.Count)
        if(-not $NoProcessStop) { Stop-MBInstalledProcesses -Root $targetPath }

        # The two directories are siblings on the same volume. Rename the old
        # tree as one unit, then publish the already verified complete new tree.
        & $MoveDirectory $targetPath $backup
        $oldMoved=$true
        Write-MBUpgradeLog 'INFO' ("Update.OriginalDirectoryBackedUp path='{0}'." -f $backup)
        & $MoveDirectory $stage $targetPath
        $newPublished=$true
        Assert-MBTreeMatchesManifest -Root $targetPath -Manifest $manifest

        # Keep the previous desktop shortcut until both the new application
        # tree and the replacement shortcut have been verified.
        if ([string]::IsNullOrWhiteSpace($DesktopDirectory) -or
            -not (Test-Path -LiteralPath $DesktopDirectory -PathType Container)) {
            throw 'The current user Desktop folder is unavailable; update transaction cannot publish its shortcut.'
        }
        $shortcutPath=Join-Path $DesktopDirectory 'MicBridge APO.lnk'
        $shortcutBackup=Join-Path $DesktopDirectory ('.MicBridge APO.update-backup-'+[guid]::NewGuid().ToString('N')+'.lnk')
        if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
            & $MoveShortcut $shortcutPath $shortcutBackup
            $shortcutBackupMoved=$true
        } elseif (Test-Path -LiteralPath $shortcutPath) {
            throw 'The existing MicBridge APO Desktop shortcut path is not a regular file.'
        }
        $shortcutCreationAttempted=$true
        if ($null -ne $CreateDesktopShortcut) {
            & $CreateDesktopShortcut $targetPath $DesktopDirectory
        } else {
            [void](New-MBDesktopShortcut -InstallDirectory $targetPath -DesktopDirectory $DesktopDirectory)
        }
        if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) {
            throw 'Desktop shortcut creation did not produce the expected shortcut file.'
        }
        $shortcutCreated=$true
        Write-MBUpgradeLog 'INFO' ("Update.DesktopShortcutCreated path='{0}'." -f $shortcutPath)
        Write-MBUpgradeLog 'INFO' ("Update.Complete files={0}; directories={1}; installRoot='{2}'; ProgramDataSettingsAndStatePreserved=true; ProgramDataLogsUpdated=true; ApoBindingsModified=false; ComRegistrationModified=false." -f $fileCount,$directoryCount,$targetPath)
        return [pscustomobject]@{
            Success=$true; UpdatedFiles=$fileCount; UpdatedDirectories=$directoryCount
            InstallRoot=$targetPath; ProgramDataSettingsModified=$false; ProgramDataStateModified=$false
            ProgramDataLogsInitialized=$true; ApoBindingsModified=$false; ComRegistrationModified=$false
        }
    } catch {
        $updateError=$_.Exception.Message
        Write-MBUpgradeLog 'ERROR' ("Update.Failed error='{0}'." -f $updateError)
        if ($null -ne $shortcutPath) {
            try {
                if ($shortcutCreationAttempted) {
                    if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                        Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction Stop
                    } elseif (Test-Path -LiteralPath $shortcutPath) {
                        throw 'The failed shortcut path is not a regular file and cannot be safely removed.'
                    }
                }
                if ($shortcutBackupMoved) {
                    if (Test-Path -LiteralPath $shortcutPath) { throw 'Cannot restore the previous shortcut because the destination is occupied.' }
                    [IO.File]::Move($shortcutBackup,$shortcutPath)
                    $shortcutBackupMoved=$false
                }
            } catch {
                $preserveShortcutBackup=$shortcutBackupMoved
                Write-MBUpgradeLog 'ERROR' ("Update.DesktopShortcutRollbackFailed backup='{0}' error='{1}'." -f $shortcutBackup,$_.Exception.Message)
                Write-Warning ('Desktop shortcut rollback failed. Preserve the previous shortcut backup at '+$shortcutBackup+'. '+$_.Exception.Message)
            }
        }
        if($oldMoved) {
            try {
                if(Test-Path -LiteralPath $targetPath) {
                    Remove-Item -LiteralPath $targetPath -Recurse -Force -ErrorAction Stop
                }
                if(-not (Test-Path -LiteralPath $backup -PathType Container)) {
                    throw 'The complete original installation backup is missing.'
                }
                & $MoveDirectory $backup $targetPath
                $oldMoved=$false
                $newPublished=$false
                Write-MBUpgradeLog 'INFO' 'Update.Rollback completed; complete original installation directory restored.'
            } catch {
                $rollbackComplete=$false
                $preserveBackup=$true
                Write-MBUpgradeLog 'ERROR' ("Update.Rollback incomplete; original installation preserved at '{0}'. RestoreError='{1}'." -f $backup,$_.Exception.Message)
                Write-Warning ('Full-directory rollback failed. Preserve the original backup at '+$backup+'. '+$_.Exception.Message)
            }
        }
        if(-not $rollbackComplete) {
            throw ("Update failed: {0}. Full original backup retained at: {1}" -f $updateError,$backup)
        }
        throw
    } finally {
        if(Test-Path -LiteralPath $stage) {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        }
        if($oldMoved -and $preserveBackup) {
            Write-MBUpgradeLog 'ERROR' ("Update.BackupRetained path='{0}'." -f $backup)
        } elseif(Test-Path -LiteralPath $backup) {
            Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($shortcutBackupMoved -and $preserveShortcutBackup) {
            Write-MBUpgradeLog 'ERROR' ("Update.DesktopShortcutBackupRetained path='{0}'." -f $shortcutBackup)
        } elseif ($shortcutBackupMoved -and (Test-Path -LiteralPath $shortcutBackup -PathType Leaf)) {
            # This branch is reached only after an otherwise successful update.
            Remove-Item -LiteralPath $shortcutBackup -Force -ErrorAction SilentlyContinue
        }
    }
}
if(-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
    if(-not $SkipProcessStop -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run the update from an elevated PowerShell session.'
    }
    $result=Invoke-MBInPlaceUpdate -Source $PackageRoot -Destination $InstallRoot -NoProcessStop:$SkipProcessStop -DesktopDirectory $DesktopPath
    if(-not $result.Success) { throw 'In-place update failed.' }
    $desktopShortcut = Join-Path $DesktopPath 'MicBridge APO.lnk'
    Write-Output ('Desktop shortcut created/updated: '+$desktopShortcut)
    Write-Output ('Updated '+$result.UpdatedFiles+' application files. APO links, COM registration, ProgramData settings and device state were not modified; ProgramData Logs were initialized/updated.')
}
