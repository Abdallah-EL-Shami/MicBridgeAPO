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
    $packageNames=@('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1')
    foreach($name in $packageNames) {
        Set-Content -LiteralPath (Join-Path $install $name) -Value ('old-'+$name)
        Set-Content -LiteralPath (Join-Path $package $name) -Value ('new-'+$name)
    }
    Set-Content -LiteralPath $state -Value 'baseline-preserved'
    $env:ProgramFiles=$programFiles
    $env:ProgramData=$programData
    $result=Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop
    if(-not $result.Success -or $result.UpdatedFiles -ne 4) { throw 'Update did not report the expected four-file application replacement.' }
    foreach($name in $packageNames) {
        if((Get-Content -LiteralPath (Join-Path $install $name) -Raw).Trim() -ne ('new-'+$name)) { throw ('Application file was not replaced: '+$name) }
    }
    if((Get-Content -LiteralPath $state -Raw).Trim() -ne 'baseline-preserved') { throw 'ProgramData baseline was modified.' }
    if($result.ProgramDataModified -or $result.ApoBindingsModified -or $result.ComRegistrationModified) { throw 'Update reported forbidden system mutations.' }

    $empty=Join-Path $root 'empty-package'
    New-Item -ItemType Directory -Path $empty -Force | Out-Null
    $before=(Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw)
    $failed=$false
    try { Invoke-MBInPlaceUpdate -Source $empty -Destination $install -NoProcessStop | Out-Null } catch { $failed=$true }
    if(-not $failed) { throw 'Empty package was not rejected.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw) -ne $before) { throw 'Failed preflight modified the installed binary.' }

    $unexpected=Join-Path $root 'unexpected-package'
    New-Item -ItemType Directory -Path $unexpected -Force | Out-Null
    foreach($name in $packageNames) { Copy-Item -LiteralPath (Join-Path $package $name) -Destination $unexpected }
    Set-Content -LiteralPath (Join-Path $unexpected 'unrelated.txt') -Value 'must-not-install'
    $rejected=$false
    try { Invoke-MBInPlaceUpdate -Source $unexpected -Destination $install -NoProcessStop | Out-Null } catch { $rejected=$true }
    if(-not $rejected) { throw 'Package containing an unapproved file was not rejected.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw) -ne $before) { throw 'Rejected package modified the installed binary.' }

    $uiPath=Join-Path $install 'MicBridgeDeviceManager.ps1'
    $powershellExe=Join-Path $env:SystemRoot 'System32\\WindowsPowerShell\\v1.0\\powershell.exe'
    $uiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File "'+$uiPath+'"') }
    $otherProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine='powershell.exe -NoProfile -File C:\\Temp\\unrelated.ps1' }
    $falsePositive=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -Command "Write-Output '+$uiPath+'"') }
    $unquotedUiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File '+$uiPath) }
    $equalsUiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File="'+$uiPath+'"') }
    if(-not (Test-MBInstalledProcess -Process $uiProcess -Root $install)) { throw 'Updater did not recognize the quoted installed UI PowerShell host.' }
    if(-not (Test-MBInstalledProcess -Process $unquotedUiProcess -Root $install)) { throw 'Updater did not recognize the unquoted installed UI PowerShell host.' }
    if(-not (Test-MBInstalledProcess -Process $equalsUiProcess -Root $install)) { throw 'Updater did not recognize the equals-form installed UI PowerShell host.' }
    if(Test-MBInstalledProcess -Process $otherProcess -Root $install) { throw 'Updater matched an unrelated PowerShell script.' }
    if(Test-MBInstalledProcess -Process $falsePositive -Root $install) { throw 'Updater matched a path mentioned only in a PowerShell command string.' }

    # Simulate failure moving the staged replacement and failure restoring
    # the original file. The updater must preserve the backup directory.
    # Use the canonical install root so the updater reaches the transaction
    # and exercises rollback rather than correctly rejecting a noncanonical target.
    $failureInstall=$install
    $failureTarget=Join-Path $failureInstall 'MicBridgeClean.exe'
    Set-Content -LiteralPath $failureTarget -Value 'original-binary-must-survive'
    $failurePackage=Join-Path $root 'rollback-failure-package'
    New-Item -ItemType Directory -Path $failurePackage -Force | Out-Null
    foreach($name in $packageNames) { Set-Content -LiteralPath (Join-Path $failurePackage $name) -Value ('replacement-'+$name) }
    $realMoveItem=(Get-Command Move-Item -CommandType Cmdlet)
    function Move-Item {
        param([string]$LiteralPath,[string]$Destination,[switch]$Force,[string]$ErrorAction)
        if(($LiteralPath -like '*MicBridgeAPO-update-stage-*' -and $Destination -like '*MicBridgeClean.exe') -or
           ($LiteralPath -like '*MicBridgeAPO-update-backup-*' -and $Destination -like '*MicBridgeClean.exe')) {
            throw 'Injected staged replacement and immediate restore failure.'
        }
        Microsoft.PowerShell.Management\\Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force -ErrorAction Stop
    }
    $rollbackFailed=$false
    try { Invoke-MBInPlaceUpdate -Source $failurePackage -Destination $failureInstall -NoProcessStop | Out-Null }
    catch { $rollbackFailed=$true }
    Remove-Item Function:\\Move-Item -ErrorAction SilentlyContinue
    if(-not $rollbackFailed) { throw 'Injected replacement failure was not surfaced.' }
    $preservedBackups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*' -ErrorAction SilentlyContinue)
    $preservedOriginal=$false
    foreach($backupDirectory in $preservedBackups) {
        $candidate=Join-Path $backupDirectory 'MicBridgeClean.exe'
        if(Test-Path -LiteralPath $candidate -PathType Leaf) {
            if((Get-Content -LiteralPath $candidate -Raw).Trim() -eq 'original-binary-must-survive') { $preservedOriginal=$true }
        }
    }
    if(-not $preservedOriginal) { throw 'Updater deleted or lost the only backup of the original executable after rollback failure.' }
    foreach($backupDirectory in $preservedBackups) { Remove-Item -LiteralPath $backupDirectory.FullName -Recurse -Force -ErrorAction SilentlyContinue }

    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: four-file in-place update replaces only approved package files, preserves ProgramData baseline, rejects unexpected files, and matches only the installed UI PowerShell host.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
