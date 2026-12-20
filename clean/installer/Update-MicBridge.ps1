[CmdletBinding()]
param(
    [string]$PackageRoot,
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [switch]$SkipProcessStop
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Keep the legacy Upgrade.log location and line format. Logging is best-effort:
# an unavailable ProgramData destination falls back to the user's TEMP folder.
function Write-MBUpgradeLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,(($Message -replace '[\\r\\n\\t]+',' ').Trim())
    $dataDirectory = Join-Path $env:ProgramData 'MicBridgeAPO'
    $primaryPath = Join-Path $dataDirectory 'Upgrade.log'
    $fallbackPath = Join-Path $env:TEMP 'MicBridgeAPO-Upgrade.log'
    try {
        if (-not (Test-Path -LiteralPath $dataDirectory -PathType Container)) {
            New-Item -ItemType Directory -Force -Path $dataDirectory -ErrorAction Stop | Out-Null
        }
        Add-Content -LiteralPath $primaryPath -Value $line -Encoding UTF8 -ErrorAction Stop
        return
    } catch {
        try {
            Add-Content -LiteralPath $fallbackPath -Value $line -Encoding UTF8 -ErrorAction Stop
        } catch {
            # Match the legacy updater: logging failure must not block file update.
        }
    }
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
    $knownNames=@('MicBridgeUI.exe','MicBridgeDeviceManager.exe','MicBridgeClean.exe')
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
function Invoke-MBInPlaceUpdate {
    [CmdletBinding()]
    param(
        [string]$Source,
        [string]$Destination,
        [switch]$NoProcessStop,
        [scriptblock]$MoveFile = {
            param([string]$LiteralPath,[string]$Destination,[switch]$Force)
            if($Force) {
                Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop
            } else {
                Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop
            }
        }
    )
    Write-MBUpgradeLog 'INFO' ("Update.Start source='{0}' destination='{1}'." -f $Source,$Destination)
    $sourcePath=Get-MBCanonicalPath $Source
    $targetPath=Get-MBCanonicalPath $Destination
    if(-not (Test-Path -LiteralPath $sourcePath -PathType Container)) { throw 'Update package directory does not exist.' }
    if(-not (Test-Path -LiteralPath $targetPath -PathType Container)) { throw 'Target installation directory does not exist; update never performs first installation.' }
    $programFiles=Get-MBCanonicalPath $env:ProgramFiles
    $programData=Get-MBCanonicalPath $env:ProgramData
    if(-not [string]::Equals($targetPath,(Join-Path $programFiles 'MicBridgeAPO'),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Update target must be exactly Program Files\\MicBridgeAPO.'
    }
    if((Test-MBPathInside $sourcePath $targetPath) -or (Test-MBPathInside $targetPath $sourcePath)) {
        throw 'Package and installation directories must be separate.'
    }
    if([string]::Equals($targetPath,$programData,[StringComparison]::OrdinalIgnoreCase) -or
       (Test-MBPathInside $targetPath $programData)) { throw 'ProgramData is never an update target.' }

    $files=@(Get-ChildItem -LiteralPath $sourcePath -File -Recurse -Force -ErrorAction Stop)
    if($files.Count -eq 0) { throw 'Update package contains no files.' }
    Write-MBUpgradeLog 'INFO' ("Update.Preflight accepted package. FileCount={0}; installRoot='{1}'." -f $files.Count,$targetPath)
    $allowedPackageFiles=@('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
    foreach($file in $files) {
        if(($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse point: '+$file.FullName) }
        $relative=$file.FullName.Substring($sourcePath.Length).TrimStart('\')
        if([string]::IsNullOrWhiteSpace($relative) -or $relative.Contains('\') -or $allowedPackageFiles -notcontains $relative) {
            throw ('Update package contains an unexpected path or file: '+$relative)
        }
    }
    foreach($requiredFile in $allowedPackageFiles) {
        if(@($files | Where-Object { [string]::Equals($_.Name,$requiredFile,[StringComparison]::OrdinalIgnoreCase) }).Count -ne 1) {
            throw ('Update package is incomplete or contains a duplicate: '+$requiredFile)
        }
    }
    $directories=@(Get-ChildItem -LiteralPath $sourcePath -Directory -Recurse -Force -ErrorAction Stop)
    foreach($directory in $directories) {
        if(($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse directory: '+$directory.FullName) }
    }

    $parent=Split-Path -Parent $targetPath
    $stage=Join-Path $parent ('.MicBridgeAPO-update-stage-'+[guid]::NewGuid().ToString('N'))
    $backup=Join-Path $parent ('.MicBridgeAPO-update-backup-'+[guid]::NewGuid().ToString('N'))
    $changed=New-Object 'System.Collections.Generic.List[string]'
    $preserveBackup=$false
    try {
        New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
        New-Item -ItemType Directory -Path $backup -ErrorAction Stop | Out-Null
        Write-MBUpgradeLog 'INFO' ("Update.Staging started. Stage='{0}'." -f $stage)
        foreach($file in $files) {
            $relative=$file.FullName.Substring($sourcePath.Length).TrimStart('\\')
            $staged=Join-Path $stage $relative
            $stagedParent=Split-Path -Parent $staged
            if(-not (Test-Path -LiteralPath $stagedParent -PathType Container)) { New-Item -ItemType Directory -Path $stagedParent -Force | Out-Null }
            Copy-Item -LiteralPath $file.FullName -Destination $staged -ErrorAction Stop
            if((Get-Item -LiteralPath $staged).Length -ne $file.Length) { throw ('Staging size verification failed: '+$relative) }
        }
        if(-not $NoProcessStop) { Stop-MBInstalledProcesses -Root $targetPath }

        foreach($file in $files) {
            $relative=$file.FullName.Substring($sourcePath.Length).TrimStart('\\')
            $destinationFile=Join-Path $targetPath $relative
            $stagedFile=Join-Path $stage $relative
            $destinationParent=Split-Path -Parent $destinationFile
            if(-not (Test-Path -LiteralPath $destinationParent -PathType Container)) { New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null }
            if(Test-Path -LiteralPath $destinationFile -PathType Leaf) {
                $backupFile=Join-Path $backup $relative
                $backupParent=Split-Path -Parent $backupFile
                if(-not (Test-Path -LiteralPath $backupParent -PathType Container)) { New-Item -ItemType Directory -Path $backupParent -Force | Out-Null }
                & $MoveFile -LiteralPath $destinationFile -Destination $backupFile
            }
            try { & $MoveFile -LiteralPath $stagedFile -Destination $destinationFile }
            catch {
                $backupFile=Join-Path $backup $relative
                if(Test-Path -LiteralPath $backupFile -PathType Leaf) {
                    try {
                        & $MoveFile -LiteralPath $backupFile -Destination $destinationFile -Force
                    } catch {
                        # Never delete the only surviving copy of an original
                        # application file when immediate restoration fails.
                        $preserveBackup=$true
                        Write-MBUpgradeLog 'ERROR' ("Update.ImmediateRestore failed; original retained at '{0}'." -f $backupFile)
                        Write-Warning ('Immediate restore failed for '+$relative+'. Original file remains in '+$backupFile+': '+$_.Exception.Message)
                    }
                }
                throw
            }
            [void]$changed.Add($relative)
            Write-MBUpgradeLog 'INFO' ("Update.FilePublished name='{0}'." -f $relative)
        }
        Write-MBUpgradeLog 'INFO' ("Update.Complete updatedFiles={0}; installRoot='{1}'; ProgramDataExceptUpgradeLogPreserved=true; ApoBindingsModified=false; ComRegistrationModified=false." -f $changed.Count,$targetPath)
        return [pscustomobject]@{ Success=$true; UpdatedFiles=$changed.Count; InstallRoot=$targetPath; ProgramDataModified=$false; ApoBindingsModified=$false; ComRegistrationModified=$false }
    } catch {
        Write-MBUpgradeLog 'ERROR' ("Update.Failed error='{0}'." -f $_.Exception.Message)
        Write-MBUpgradeLog 'WARN' 'Update.Rollback started.'
        $rollbackComplete=$true
        for($i=$changed.Count-1;$i -ge 0;$i--) {
            $relative=$changed[$i]
            $destinationFile=Join-Path $targetPath $relative
            if(Test-Path -LiteralPath $destinationFile -PathType Leaf) {
                try { Remove-Item -LiteralPath $destinationFile -Force -ErrorAction Stop }
                catch { $rollbackComplete=$false; Write-Warning ('Rollback could not remove '+$relative+': '+$_.Exception.Message) }
            }
            $backupFile=Join-Path $backup $relative
            if(Test-Path -LiteralPath $backupFile -PathType Leaf) {
                $destinationParent=Split-Path -Parent $destinationFile
                if(-not (Test-Path -LiteralPath $destinationParent -PathType Container)) { New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null }
                try { & $MoveFile -LiteralPath $backupFile -Destination $destinationFile -Force }
                catch { $rollbackComplete=$false; Write-Warning ('Rollback could not restore '+$relative+': '+$_.Exception.Message) }
            }
        }
        if($rollbackComplete) {
            Write-MBUpgradeLog 'INFO' 'Update.Rollback completed; original application files restored.'
        }
        if(-not $rollbackComplete) {
            Write-MBUpgradeLog 'ERROR' ("Update.Rollback incomplete; original files preserved at '{0}'." -f $backup)
            $preserveBackup=$true
            Write-Warning ('Rollback was incomplete. Original files were preserved in: '+$backup)
        }
        throw
    } finally {
        if(Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
        if(-not $preserveBackup -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
if(-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
    if(-not $SkipProcessStop -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run the update from an elevated PowerShell session.'
    }
    $result=Invoke-MBInPlaceUpdate -Source $PackageRoot -Destination $InstallRoot -NoProcessStop:$SkipProcessStop
    if(-not $result.Success) { throw 'In-place update failed.' }
    Write-Output ('Updated '+$result.UpdatedFiles+' application files. APO links, COM registration and ProgramData state were not modified.')
}
