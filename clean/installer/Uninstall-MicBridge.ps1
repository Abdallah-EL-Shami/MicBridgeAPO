[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [switch]$SkipProcessStop
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-MBCanonicalPath([string]$Path) {
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}
function Test-MBElevated {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if(-not (Test-MBElevated)) { throw 'Run final uninstall from an elevated Windows PowerShell 5.1 session.' }
$programFiles=Get-MBCanonicalPath $env:ProgramFiles
$programData=Get-MBCanonicalPath $env:ProgramData
$target=Get-MBCanonicalPath $InstallRoot
$expected=Get-MBCanonicalPath (Join-Path $programFiles 'MicBridgeAPO')
if(-not [string]::Equals($target,$expected,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Uninstall target must be exactly Program Files\\MicBridgeAPO.'
}
$cli=Join-Path $target 'MicBridgeClean.exe'
if(-not (Test-Path -LiteralPath $cli -PathType Leaf)) { throw 'MicBridgeClean.exe is missing; refusing to delete installation or state.' }
$updater=Join-Path $target 'Update-MicBridge.ps1'
if(-not (Test-Path -LiteralPath $updater -PathType Leaf)) { throw 'Installed process-matching updater is missing; refusing unsafe process shutdown.' }
. $updater
if(-not $SkipProcessStop) { Stop-MBInstalledProcesses -Root $target }
# CLI uninstall detaches only endpoints containing the exact MicBridge CLSID,
# verifies a complete second inventory scan, and restores the saved COM baseline.
$process=Start-Process -FilePath $cli -ArgumentList 'uninstall' -Wait -PassThru
if($process.ExitCode -ne 0) {
    throw ('MicBridge APO detach/COM baseline restoration failed (exit '+$process.ExitCode+'). Installation and ProgramData state were retained.')
}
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
}
Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
Write-Output 'MicBridgeAPO was uninstalled successfully.'
Write-Output 'MicBridge CLSID endpoint links and COM registration baseline were restored before cleanup.'
Write-Output 'ProgramData logs were retained; only MicBridge endpoint State data was removed.'
