[CmdletBinding()]
param(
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

# Preserve the legacy Uninstall.log timestamped format under ProgramData\MicBridgeAPO\Logs.
# Logging is best-effort and must never prevent detach, restore, or cleanup.
function Write-MBUninstallLog([string]$Level,[string]$Message) {
    $safeMessage = (($Message -replace '[\r\n\t]+',' ').Trim())
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$safeMessage
    try {
        $logsDirectory = Ensure-MBLogsDirectory
        Add-Content -LiteralPath (Join-Path $logsDirectory 'Uninstall.log') -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {}
}

function Get-MBCanonicalPath([string]$Path) {
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}
function Test-MBNoReparseTree([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    $rootItem = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    if ($rootItem.PSIsContainer) {
        foreach ($child in @(Get-ChildItem -LiteralPath $Path -Force -Recurse -ErrorAction Stop)) {
            if (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        }
    }
    return $true
}
function Remove-MBOwnedProgramDataPath([string]$ProductData,[string]$Path) {
    $root = Get-MBCanonicalPath $ProductData
    $targetPath = Get-MBCanonicalPath $Path
    $prefix = $root.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $targetPath.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
        throw ('Refusing to remove a path outside MicBridge ProgramData: ' + $targetPath)
    }
    if (Test-Path -LiteralPath $targetPath) {
        if (-not (Test-MBNoReparseTree $targetPath)) {
            throw ('Refusing to remove a MicBridge path containing a reparse point: ' + $targetPath)
        }
        Remove-Item -LiteralPath $targetPath -Recurse -Force -ErrorAction Stop
        Write-MBUninstallLog 'INFO' ('Uninstall.ProgramDataPathRemoved path=' + $targetPath)
    }
}
function Remove-MBDesktopShortcut([string]$InstallDirectory) {
    $desktopPath = $DesktopPath
    if ([string]::IsNullOrWhiteSpace($desktopPath) -or
        -not (Test-Path -LiteralPath $desktopPath -PathType Container)) {
        Write-MBUninstallLog 'WARN' 'Uninstall.DesktopShortcutSkipped desktop folder unavailable.'
        return
    }
    $shortcutPath = Join-Path $desktopPath 'MicBridge APO.lnk'
    if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { return }
    $expectedTarget = Get-MBCanonicalPath (Join-Path $InstallDirectory 'MicBridge.WebView2Prototype.exe')
    $shell = $null
    $shortcut = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $actualTarget = [string]$shortcut.TargetPath
        if ([string]::IsNullOrWhiteSpace($actualTarget)) {
            Write-MBUninstallLog 'WARN' 'Uninstall.DesktopShortcutPreserved target is empty.'
            return
        }
        $actualTarget = Get-MBCanonicalPath $actualTarget
        if (-not [string]::Equals($actualTarget,$expectedTarget,[StringComparison]::OrdinalIgnoreCase)) {
            Write-MBUninstallLog 'WARN' ('Uninstall.DesktopShortcutPreserved target does not belong to this installation: ' + $actualTarget)
            return
        }
    } finally {
        if ($null -ne $shortcut) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
        if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
    }
    Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction Stop
    Write-MBUninstallLog 'INFO' 'Uninstall.DesktopShortcutRemoved.'
}
function Test-MBElevated {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if(-not (Test-MBElevated)) { throw 'Run final uninstall from an elevated Windows PowerShell 5.1 session.' }
# The logger initializes Logs best-effort; logging failure must not block uninstall.
Write-MBUninstallLog 'INFO' 'Uninstall.Start requested.'
$programFiles=Get-MBCanonicalPath $env:ProgramFiles
$programData=Get-MBCanonicalPath $env:ProgramData
$target=Get-MBCanonicalPath $InstallRoot
$expected=Get-MBCanonicalPath (Join-Path $programFiles 'MicBridgeAPO')
if(-not [string]::Equals($target,$expected,[StringComparison]::OrdinalIgnoreCase)) {
    Write-MBUninstallLog 'ERROR' 'Uninstall rejected: target is outside the MicBridge Program Files directory.'
    throw 'Uninstall target must be exactly Program Files\\MicBridgeAPO.'
}
$cli=Join-Path $target 'MicBridgeClean.exe'
if(-not (Test-Path -LiteralPath $cli -PathType Leaf)) { Write-MBUninstallLog 'ERROR' 'Uninstall stopped: MicBridgeClean.exe is missing.'; throw 'MicBridgeClean.exe is missing; refusing to delete installation or state.' }
$updater=Join-Path $target 'Update-MicBridge.ps1'
if(-not (Test-Path -LiteralPath $updater -PathType Leaf)) { Write-MBUninstallLog 'ERROR' 'Uninstall stopped: installed process-matching updater is missing.'; throw 'Installed process-matching updater is missing; refusing unsafe process shutdown.' }
# Dot-sourcing the updater imports its helpers but also runs its param block in this scope.
# Preserve the caller-selected Desktop override across that parameter binding.
$uninstallDesktopPath = $DesktopPath
. $updater
$DesktopPath = $uninstallDesktopPath
if(-not $SkipProcessStop) { Stop-MBInstalledProcesses -Root $target }
Write-MBUninstallLog 'INFO' ("Uninstall.DetachStarted installRoot='{0}'." -f $target)
# CLI uninstall detaches only endpoints containing the exact MicBridge CLSID,
# verifies a complete second inventory scan, and restores the saved COM baseline.
$process=Start-Process -FilePath $cli -ArgumentList 'uninstall' -Wait -PassThru
if($process.ExitCode -ne 0) {
    Write-MBUninstallLog 'ERROR' ("Uninstall.DetachRestoreFailed exitCode={0}; application and ProgramData state retained." -f $process.ExitCode)
    throw ('MicBridge APO detach/COM baseline restoration failed (exit '+$process.ExitCode+'). Installation and ProgramData state were retained.')
}
Write-MBUninstallLog 'INFO' 'Uninstall.DetachRestoreCompleted successfully.'
# Only a successful CLI uninstall permits file/state cleanup. Logs are retained.
$productData=Join-Path $programData 'MicBridgeAPO'
$state=Join-Path $productData 'State'
$expectedState=Get-MBCanonicalPath (Join-Path (Join-Path $programData 'MicBridgeAPO') 'State')
if(-not [string]::Equals((Get-MBCanonicalPath $state),$expectedState,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'ProgramData state path validation failed.'
}
# Never traverse a redirected/reparse ProgramData path during cleanup.
foreach($ownedPath in @($productData,$state)) {
    if(Test-Path -LiteralPath $ownedPath) {
        $item=Get-Item -LiteralPath $ownedPath -Force -ErrorAction Stop
        if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw ('Refusing to remove redirected MicBridge state path: '+$ownedPath)
        }
    }
}
# All product-owned cleanup is gated by successful CLI detach/COM restoration.
# Keep Logs intact; remove only State, WebView2 profile, and MicBridge INI defaults.
foreach($ownedPath in @(
    (Join-Path $productData 'State'),
    (Join-Path $productData 'WebView2UserData'),
    (Join-Path $productData 'control.ini'),
    (Join-Path $productData 'MicBridge.ini')
)) {
    Remove-MBOwnedProgramDataPath -ProductData $productData -Path $ownedPath
}
Write-MBUninstallLog 'INFO' 'Uninstall.ProgramDataOwnedDataRemoved; Logs retained.'
# Remove only the shortcut whose target resolves to this exact installation.
Remove-MBDesktopShortcut -InstallDirectory $target
Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
Write-MBUninstallLog 'INFO' 'Uninstall.InstallDirectoryRemoved.'
Write-MBUninstallLog 'INFO' 'Uninstall.Complete. ProgramData Logs were retained.'
Write-Output 'MicBridgeAPO was uninstalled successfully.'
Write-Output 'MicBridge CLSID endpoint links and COM registration baseline were restored before cleanup.'
Write-Output 'ProgramData logs were retained; only MicBridge endpoint State data was removed.'
