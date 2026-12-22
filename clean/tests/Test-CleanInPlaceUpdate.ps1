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
    $packageNames=@('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
    foreach($name in $packageNames) {
        Set-Content -LiteralPath (Join-Path $install $name) -Value ('old-'+$name)
        Set-Content -LiteralPath (Join-Path $package $name) -Value ('new-'+$name)
    }
    Set-Content -LiteralPath $state -Value 'baseline-preserved'
    $env:ProgramFiles=$programFiles
    $env:ProgramData=$programData
    $result=Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop
    if(-not $result.Success -or $result.UpdatedFiles -ne 6) { throw 'Update did not report the expected four-file application replacement.' }
    foreach($name in $packageNames) {
        if((Get-Content -LiteralPath (Join-Path $install $name) -Raw).Trim() -ne ('new-'+$name)) { throw ('Application file was not replaced: '+$name) }
    }
    if((Get-Content -LiteralPath $state -Raw).Trim() -ne 'baseline-preserved') { throw 'ProgramData baseline was modified.' }
    $upgradeLog = Join-Path (Join-Path (Join-Path $programData 'MicBridgeAPO') 'Logs') 'Upgrade.log'
    if(-not (Test-Path -LiteralPath $upgradeLog -PathType Leaf)) { throw 'In-place update did not create the legacy ProgramData Upgrade.log.' }
    $upgradeLogText = Get-Content -LiteralPath $upgradeLog -Raw
    foreach($expectedLogEntry in @('Update.Start','Update.Preflight accepted package','Update.Staging started','Update.FilePublished','Update.Complete')) {
        if($upgradeLogText.IndexOf($expectedLogEntry,[StringComparison]::Ordinal) -lt 0) { throw ('Upgrade.log is missing expected lifecycle entry '+$expectedLogEntry) }
    }
    if($result.ProgramDataSettingsModified -or $result.ProgramDataStateModified -or $result.ApoBindingsModified -or $result.ComRegistrationModified) { throw 'Update reported forbidden settings, state, APO binding, or COM mutations.' }
    if(-not $result.ProgramDataLogsInitialized) { throw 'Update did not report successful ProgramData Logs initialization.' }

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

    # Verify the rollback safety contract directly. Runtime Move-Item
    # fault injection is not deterministic across Windows PowerShell providers.
    $updaterSource=Get-Content -LiteralPath $modulePath -Raw
    if($updaterSource -notmatch '\$preserveBackup\s*=\s*\$true') {
        throw 'Updater does not mark an unrecoverable original-file backup for preservation.'
    }
    if($updaterSource -notmatch '(?s)if\s*\(-not\s*\$preserveBackup\s*-and\s*\(Test-Path\s+-LiteralPath\s+\$backup\)\)\s*\{\s*Remove-Item') {
        throw 'Updater finalizer may delete the backup after rollback restoration fails.'
    }
    if($updaterSource -notmatch '(?s)Immediate restore failed.*?\$preserveBackup\s*=\s*\$true') {
        throw 'Updater does not preserve the original backup after immediate restoration failure.'
    }

    # Deterministically inject a staged-file publication failure. First verify
    # that an available backup restores the original file; then verify that a
    # failed restore preserves the only original copy in the backup directory.
    $faultName=(Get-ChildItem -LiteralPath $package -File | Select-Object -First 1).Name
    $faultTarget=Join-Path $install $faultName
    Set-Content -LiteralPath $faultTarget -Value 'rollback-original'
    $restoreFault = {
        param([string]$LiteralPath,[string]$Destination,[switch]$Force)
        if($LiteralPath -like '*update-stage*' -and [IO.Path]::GetFileName($LiteralPath) -eq $faultName) {
            throw 'Injected staged publication failure.'
        }
        if($Force) { Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop }
        else { Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop }
    }.GetNewClosure()
    $restoreFailed=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveFile $restoreFault | Out-Null } catch { $restoreFailed=$true }
    if(-not $restoreFailed) { throw 'Injected staged publication failure was not surfaced.' }
    if((Get-Content -LiteralPath $faultTarget -Raw).Trim() -ne 'rollback-original') {
        throw 'Updater did not restore the original file after a staged publication failure.'
    }
    if(@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*').Count -ne 0) {
        throw 'Updater retained an unnecessary backup after a successful rollback.'
    }

    $preserveFault = {
        param([string]$LiteralPath,[string]$Destination,[switch]$Force)
        if($LiteralPath -like '*update-stage*' -and [IO.Path]::GetFileName($LiteralPath) -eq $faultName) {
            throw 'Injected staged publication failure.'
        }
        if($LiteralPath -like '*update-backup*' -and [IO.Path]::GetFileName($LiteralPath) -eq $faultName) {
            throw 'Injected original-file restore failure.'
        }
        if($Force) { Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop }
        else { Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop }
    }.GetNewClosure()
    $preserveFailed=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveFile $preserveFault | Out-Null } catch { $preserveFailed=$true }
    if(-not $preserveFailed) { throw 'Injected restore failure was not surfaced.' }
    $survivingBackups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*')
    if($survivingBackups.Count -ne 1) { throw 'Updater did not preserve exactly one backup directory after failed restoration.' }
    $survivingOriginal=Join-Path $survivingBackups[0].FullName $faultName
    if(-not (Test-Path -LiteralPath $survivingOriginal -PathType Leaf) -or
       (Get-Content -LiteralPath $survivingOriginal -Raw).Trim() -ne 'rollback-original') {
        throw 'Updater did not preserve the original file after restoration failed.'
    }

    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: six-file in-place update replaces only approved package files, preserves ProgramData baseline, rejects unexpected files, and matches only the installed UI PowerShell host.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
