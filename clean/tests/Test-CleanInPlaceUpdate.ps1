$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$modulePath=Join-Path $PSScriptRoot '..\installer\Update-MicBridge.ps1'
$tokens=$null;$errors=$null
[System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $modulePath),[ref]$tokens,[ref]$errors) | Out-Null
if($errors.Count -gt 0) { throw ($errors | Out-String) }
. $modulePath
$root=Join-Path $env:TEMP ('MicBridgeUpdateTest-'+[guid]::NewGuid().ToString('N'))
$programFiles=Join-Path $root 'ProgramFiles'
$programData=Join-Path $root 'ProgramData'
$install=Join-Path $programFiles 'MicBridgeAPO'
$package=Join-Path $root 'package'
$state=Join-Path $programData 'MicBridgeAPO\RegistrationBaseline\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\baseline.json'
try {
    New-Item -ItemType Directory -Path $install,$package,(Split-Path -Parent $state) -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Value 'old-binary'
    Set-Content -LiteralPath (Join-Path $package 'MicBridgeClean.exe') -Value 'new-binary'
    Set-Content -LiteralPath $state -Value 'baseline-preserved'
    $env:ProgramFiles=$programFiles
    $env:ProgramData=$programData
    $result=Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop
    if(-not $result.Success -or $result.UpdatedFiles -ne 1) { throw 'Update did not report the expected file replacement.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw).Trim() -ne 'new-binary') { throw 'Application binary was not replaced.' }
    if((Get-Content -LiteralPath $state -Raw).Trim() -ne 'baseline-preserved') { throw 'ProgramData baseline was modified.' }
    if($result.ProgramDataModified -or $result.ApoBindingsModified -or $result.ComRegistrationModified) { throw 'Update reported forbidden system mutations.' }

    $empty=Join-Path $root 'empty-package'
    New-Item -ItemType Directory -Path $empty -Force | Out-Null
    $before=(Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw)
    $failed=$false
    try { Invoke-MBInPlaceUpdate -Source $empty -Destination $install -NoProcessStop | Out-Null } catch { $failed=$true }
    if(-not $failed) { throw 'Empty package was not rejected.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw) -ne $before) { throw 'Failed preflight modified the installed binary.' }

    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: in-place update replaces only package files and preserves ProgramData baseline; invalid preflight leaves install untouched.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
