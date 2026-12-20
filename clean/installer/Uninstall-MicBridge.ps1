[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [switch]$SkipProcessStop
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Preserve the legacy ProgramData Uninstall.log location and timestamped format.
# Logging is best-effort and must never prevent detach, restore, or cleanup.
function Write-MBUninstallLog([string]$Level,[string]$Message) {
    $safeMessage = (($Message -replace '[\r\n\t]+',' ').Trim())
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$safeMessage
    $dataDirectory = Join-Path $env:ProgramData 'MicBridgeAPO'
    $primaryPath = Join-Path $dataDirectory 'Uninstall.log'
    $fallbackPath = Join-Path $env:TEMP 'MicBridgeAPO-Uninstall.log'
    try {
        if (-not (Test-Path -LiteralPath $dataDirectory -PathType Container)) {
            New-Item -ItemType Directory -Force -Path $dataDirectory -ErrorAction Stop | Out-Null
        }
        Add-Content -LiteralPath $primaryPath -Value $line -Encoding UTF8 -ErrorAction Stop
        return
    } catch {
        try { Add-Content -LiteralPath $fallbackPath -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}

function Get-MBCanonicalPath([string]$Path) {
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}
function Test-MBElevated {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if(-not (Test-MBElevated)) { throw 'Run final uninstall from an elevated Windows PowerShell 5.1 session.' }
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
. $updater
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
# Remove state first. If that cleanup fails, keep the application files so the
# operator can retry; ProgramData Logs are outside State and remain untouched.
if(Test-Path -LiteralPath $state) {
    Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction Stop
    Write-MBUninstallLog 'INFO' 'Uninstall.StateRemoved.'
}
Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
Write-MBUninstallLog 'INFO' 'Uninstall.InstallDirectoryRemoved.'
Write-MBUninstallLog 'INFO' 'Uninstall.Complete. ProgramData settings and logs were retained.'
Write-Output 'MicBridgeAPO was uninstalled successfully.'
Write-Output 'MicBridge CLSID endpoint links and COM registration baseline were restored before cleanup.'
Write-Output 'ProgramData logs were retained; only MicBridge endpoint State data was removed.'
