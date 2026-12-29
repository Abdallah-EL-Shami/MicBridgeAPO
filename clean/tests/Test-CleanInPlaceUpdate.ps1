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
$desktop=Join-Path $root 'Desktop'
$desktopShortcut=Join-Path $desktop 'MicBridge APO.lnk'
$state=Join-Path $programData 'MicBridgeAPO\RegistrationBaseline\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\baseline.json'
$originalProgramFiles=$env:ProgramFiles
$originalProgramData=$env:ProgramData

function Reset-MBInstallTree {
    if(Test-Path -LiteralPath $install) { Remove-Item -LiteralPath $install -Recurse -Force }
    New-Item -ItemType Directory -Path $install -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $install 'legacy-only.txt') -Value 'must-be-removed'
    New-Item -ItemType Directory -Path (Join-Path $install 'old-subtree') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $install 'old-subtree\stale.bin') -Value 'must-also-be-removed'
    Set-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Value 'original-binary'
}
function New-MBPackageTree {
    if(Test-Path -LiteralPath $package) { Remove-Item -LiteralPath $package -Recurse -Force }
    New-Item -ItemType Directory -Path (Join-Path $package 'modules\audio') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $package 'MicBridgeClean.exe') -Value 'updated-binary'
    Set-Content -LiteralPath (Join-Path $package 'new-root-file.dat') -Value 'new-root-content'
    Set-Content -LiteralPath (Join-Path $package 'modules\audio\processor.dat') -Value 'nested-content'
}

try {
    New-Item -ItemType Directory -Path $programFiles,(Split-Path -Parent $state),$desktop -Force | Out-Null
    $env:ProgramFiles=$programFiles
    $env:ProgramData=$programData
    Set-Content -LiteralPath $state -Value 'baseline-preserved'
    $endpointControl=Join-Path $programData 'MicBridgeAPO\State\EndpointControl'
    New-Item -ItemType Directory -Path $endpointControl -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $endpointControl 'existing-endpoint.ini') -Value 'endpoint-state-preserved'
    $endpointControlDaclBefore=(Get-Acl -LiteralPath $endpointControl -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    Set-Content -LiteralPath $desktopShortcut -Value 'previous-desktop-shortcut' -NoNewline
    New-MBPackageTree
    Reset-MBInstallTree

    # Add narrow explicit ACE markers to the existing root and executable.
    $testSid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $installRootAcl=Get-Acl -LiteralPath $install -ErrorAction Stop
    $rootMarker=New-Object Security.AccessControl.FileSystemAccessRule(
        $testSid,[Security.AccessControl.FileSystemRights]::ReadAndExecute,
        [Security.AccessControl.InheritanceFlags]::None,
        [Security.AccessControl.PropagationFlags]::None,
        [Security.AccessControl.AccessControlType]::Allow)
    [void]$installRootAcl.AddAccessRule($rootMarker)
    Set-Acl -LiteralPath $install -AclObject $installRootAcl -ErrorAction Stop
    $installedExe=Join-Path $install 'MicBridgeClean.exe'
    $exeAcl=Get-Acl -LiteralPath $installedExe -ErrorAction Stop
    $exeMarker=New-Object Security.AccessControl.FileSystemAccessRule(
        $testSid,[Security.AccessControl.FileSystemRights]::ReadAndExecute,
        [Security.AccessControl.AccessControlType]::Allow)
    [void]$exeAcl.AddAccessRule($exeMarker)
    Set-Acl -LiteralPath $installedExe -AclObject $exeAcl -ErrorAction Stop
    $expectedRootDacl=(Get-Acl -LiteralPath $install -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    $expectedExeDacl=(Get-Acl -LiteralPath $installedExe -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)

    $successfulShortcutCreator={
        param([string]$InstallDirectory,[string]$DesktopDirectory)
        Set-Content -LiteralPath (Join-Path $DesktopDirectory 'MicBridge APO.lnk') -Value ('updated-shortcut:'+ $InstallDirectory) -NoNewline
        return (Join-Path $DesktopDirectory 'MicBridge APO.lnk')
    }.GetNewClosure()
    $result=Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -DesktopDirectory $desktop -CreateDesktopShortcut $successfulShortcutCreator
    if(-not $result.Success -or $result.UpdatedFiles -ne 3 -or $result.UpdatedDirectories -ne 2) {
        throw 'Updater did not report the complete package file/directory counts.'
    }
    if((Get-Content -LiteralPath $desktopShortcut -Raw) -ne ('updated-shortcut:'+ $install)) {
        throw 'Updater did not create the new Desktop shortcut inside the update transaction.'
    }
    if(@(Get-ChildItem -LiteralPath $desktop -Filter '.MicBridge APO.update-backup-*.lnk' -Force).Count -ne 0) {
        throw 'Successful update left an obsolete Desktop shortcut backup.'
    }
    $endpointControlDaclAfter=(Get-Acl -LiteralPath $endpointControl -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    if($endpointControlDaclAfter -ne $endpointControlDaclBefore -or
       (Get-Content -LiteralPath (Join-Path $endpointControl 'existing-endpoint.ini') -Raw) -ne 'endpoint-state-preserved') {
        throw 'Updater changed EndpointControl ACL or existing endpoint state in ProgramData.'
    }
    $updaterText=Get-Content -LiteralPath $modulePath -Raw
    if($updaterText -match '\[void\]\(Ensure-MBEndpointControlDirectory\)') {
        throw 'Updater must not initialize or modify EndpointControl during application updates.'
    }
    $shortcutFailureCreator={
        param([string]$InstallDirectory,[string]$DesktopDirectory)
        Set-Content -LiteralPath (Join-Path $DesktopDirectory 'MicBridge APO.lnk') -Value 'partial-new-shortcut' -NoNewline
        throw 'Injected Desktop shortcut creation failure.'
    }.GetNewClosure()
    $shortcutUpdateFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -DesktopDirectory $desktop -CreateDesktopShortcut $shortcutFailureCreator | Out-Null
    } catch { $shortcutUpdateFailed=$true }
    if(-not $shortcutUpdateFailed) { throw 'Injected Desktop shortcut creation failure did not fail the update.' }
    if((Get-Content -LiteralPath $desktopShortcut -Raw) -ne ('updated-shortcut:'+ $install)) {
        throw 'Failed update did not restore the exact previous Desktop shortcut content.'
    }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw).Trim() -ne 'updated-binary') {
        throw 'Failed shortcut creation did not restore the complete previous application tree.'
    }
    if(@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*').Count -ne 0) {
        throw 'Successful application rollback after shortcut failure retained an obsolete install backup.'
    }
    if(@(Get-ChildItem -LiteralPath $desktop -Filter '.MicBridge APO.update-backup-*.lnk' -Force).Count -ne 0) {
        throw 'Successful shortcut rollback left an obsolete shortcut backup.'
    }
    $endpointControlDaclAfterFailure=(Get-Acl -LiteralPath $endpointControl -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    if($endpointControlDaclAfterFailure -ne $endpointControlDaclBefore) {
        throw 'Failed update changed EndpointControl ACL in ProgramData.'
    }
    foreach($relative in @('MicBridgeClean.exe','new-root-file.dat','modules\audio\processor.dat')) {
        if(-not (Test-Path -LiteralPath (Join-Path $install $relative) -PathType Leaf)) {
            throw ('Full-directory update omitted package file: '+$relative)
        }
        $sourceHash=(Get-FileHash -LiteralPath (Join-Path $package $relative) -Algorithm SHA256).Hash
        $installedHash=(Get-FileHash -LiteralPath (Join-Path $install $relative) -Algorithm SHA256).Hash
        if($sourceHash -ne $installedHash) { throw ('Published SHA-256 differs from package: '+$relative) }
    }
    foreach($relative in @('legacy-only.txt','old-subtree','old-subtree\stale.bin')) {
        if(Test-Path -LiteralPath (Join-Path $install $relative)) {
            throw ('Full-directory update retained obsolete installation content: '+$relative)
        }
    }
    if((Get-Content -LiteralPath $state -Raw).Trim() -ne 'baseline-preserved') {
        throw 'ProgramData registration baseline was modified.'
    }
    $upgradeLog=Join-Path (Join-Path (Join-Path $programData 'MicBridgeAPO') 'Logs') 'Upgrade.log'
    if(-not (Test-Path -LiteralPath $upgradeLog -PathType Leaf)) { throw 'Updater did not create ProgramData Upgrade.log.' }
    $logText=Get-Content -LiteralPath $upgradeLog -Raw
    foreach($entry in @('Update.Start','Update.Preflight accepted complete tree','Update.StagingVerified','Update.OriginalDirectoryBackedUp','Update.Complete')) {
        if($logText.IndexOf($entry,[StringComparison]::Ordinal) -lt 0) { throw ('Upgrade.log is missing '+$entry) }
    }
    if($result.ProgramDataSettingsModified -or $result.ProgramDataStateModified -or
       $result.ApoBindingsModified -or $result.ComRegistrationModified -or
       -not $result.ProgramDataLogsInitialized) {
        throw 'Updater reported a forbidden ProgramData/APO/COM mutation or missing log initialization.'
    }

    $empty=Join-Path $root 'empty-package'
    New-Item -ItemType Directory -Path $empty -Force | Out-Null
    $before=(Get-FileHash -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Algorithm SHA256).Hash
    $emptyRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $empty -Destination $install -NoProcessStop | Out-Null } catch { $emptyRejected=$true }
    if(-not $emptyRejected) { throw 'Empty package was not rejected.' }
    if((Get-FileHash -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Algorithm SHA256).Hash -ne $before) {
        throw 'Empty package rejection modified the installed binary.'
    }

    # Reject a source-root junction before any installation work.
    $sourceJunction=Join-Path $root 'package-junction'
    New-Item -ItemType Junction -Path $sourceJunction -Target $package -ErrorAction Stop | Out-Null
    $sourceJunctionRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $sourceJunction -Destination $install -NoProcessStop | Out-Null }
    catch { $sourceJunctionRejected=($_.Exception.Message -like '*Package root must not be a reparse point*') }
    if(-not $sourceJunctionRejected) { throw 'Updater did not reject a reparse-point package root during preflight.' }
    if((Get-FileHash -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Algorithm SHA256).Hash -ne $before) {
        throw 'Rejecting a source-root junction modified the installed binary.'
    }
    [IO.Directory]::Delete($sourceJunction)

    # A junction nested in the package must be rejected before its external
    # target is enumerated. Verify the external sentinel and installed binary.
    $outsidePackage=Join-Path $root 'outside-package-target'
    New-Item -ItemType Directory -Path $outsidePackage -Force | Out-Null
    $outsideSentinel=Join-Path $outsidePackage 'must-not-be-read-or-changed.txt'
    Set-Content -LiteralPath $outsideSentinel -Value 'external-content'
    $nestedJunction=Join-Path $package 'modules\audio\external-link'
    New-Item -ItemType Junction -Path $nestedJunction -Target $outsidePackage -ErrorAction Stop | Out-Null
    $nestedJunctionRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop | Out-Null }
    catch { $nestedJunctionRejected=($_.Exception.Message -like '*Package contains a reparse point*') }
    if(-not $nestedJunctionRejected) { throw 'Updater did not reject a nested package junction.' }
    if((Get-Content -LiteralPath $outsideSentinel -Raw).Trim() -ne 'external-content') {
        throw 'Nested junction traversal changed the external target content.'
    }
    if((Get-FileHash -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Algorithm SHA256).Hash -ne $before) {
        throw 'Rejecting a nested package junction modified the installed binary.'
    }
    [IO.Directory]::Delete($nestedJunction)

    # Symbolic-link directories and files must be rejected before their
    # targets are traversed or copied into the staged package.
    $directoryLink=Join-Path $package 'modules\audio\external-directory-link'
    New-Item -ItemType SymbolicLink -Path $directoryLink -Target $outsidePackage -ErrorAction Stop | Out-Null
    $directoryLinkRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop | Out-Null }
    catch { $directoryLinkRejected=($_.Exception.Message -like '*Package contains a reparse point*') }
    if(-not $directoryLinkRejected) { throw 'Updater did not reject a nested directory symbolic link.' }
    if((Get-Content -LiteralPath $outsideSentinel -Raw).Trim() -ne 'external-content') {
        throw 'Directory symbolic-link rejection changed external target content.'
    }
    [IO.Directory]::Delete($directoryLink)

    $outsideFile=Join-Path $outsidePackage 'external-file-target.txt'
    Set-Content -LiteralPath $outsideFile -Value 'external-file-content'
    $fileLink=Join-Path $package 'modules\audio\external-file-link.dat'
    New-Item -ItemType SymbolicLink -Path $fileLink -Target $outsideFile -ErrorAction Stop | Out-Null
    $fileLinkRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop | Out-Null }
    catch { $fileLinkRejected=($_.Exception.Message -like '*Package contains a reparse point*') }
    if(-not $fileLinkRejected) { throw 'Updater did not reject a nested file symbolic link.' }
    if((Get-Content -LiteralPath $outsideFile -Raw).Trim() -ne 'external-file-content') {
        throw 'File symbolic-link rejection changed external target content.'
    }
    [IO.File]::Delete($fileLink)

    # Replace the canonical target with a junction and prove it is rejected
    # before the target tree can be moved or changed.
    $realInstall=Join-Path $programFiles 'MicBridgeAPO-real'
    Move-Item -LiteralPath $install -Destination $realInstall -ErrorAction Stop
    New-Item -ItemType Junction -Path $install -Target $realInstall -ErrorAction Stop | Out-Null
    $targetJunctionRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop | Out-Null }
    catch { $targetJunctionRejected=($_.Exception.Message -like '*Installation target must not be a reparse point*') }
    if(-not $targetJunctionRejected) { throw 'Updater did not reject a reparse-point installation target during preflight.' }
    if((Get-FileHash -LiteralPath (Join-Path $realInstall 'MicBridgeClean.exe') -Algorithm SHA256).Hash -ne $before) {
        throw 'Rejecting a target-root junction modified the real installation directory.'
    }
    [IO.Directory]::Delete($install)
    Move-Item -LiteralPath $realInstall -Destination $install -ErrorAction Stop

    # Hold the installed executable without FILE_SHARE_DELETE. Windows must
    # reject the directory rename; the original tree must remain untouched.
    $lockedExecutable=Join-Path $install 'MicBridgeClean.exe'
    $lockedStream=[IO.File]::Open($lockedExecutable,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
    try {
        $lockedUpdateFailed=$false
        try { Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop | Out-Null }
        catch { $lockedUpdateFailed=$true }
        if(-not $lockedUpdateFailed) { throw 'Updater unexpectedly replaced an installation while its executable was locked.' }
        if((Get-Content -LiteralPath $lockedExecutable -Raw).Trim() -ne 'updated-binary') {
            throw 'A failed update with a locked executable changed the installed file.'
        }
        if(@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*').Count -ne 0) {
            throw 'A failed locked-file update left an unexpected backup directory.'
        }
    } finally {
        $lockedStream.Dispose()
    }

    Reset-MBInstallTree
    # The rollback scenario uses a freshly recreated original tree. Capture
    # its DACLs now, rather than comparing against the earlier successful
    # update fixture that Reset-MBInstallTree deliberately replaced.
    $expectedRootDacl=(Get-Acl -LiteralPath $install -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    $expectedExeDacl=(Get-Acl -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    $publicationState=[pscustomobject]@{ MoveCount=0; PublicationInjected=$false }
    $publicationFault={
        param([string]$From,[string]$To)
        $publicationState.MoveCount++
        if($publicationState.MoveCount -eq 2) {
            $publicationState.PublicationInjected=$true
            throw 'Injected stage publication failure.'
        }
        [IO.Directory]::Move($From,$To)
    }.GetNewClosure()
    $publicationFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveDirectory $publicationFault | Out-Null
    } catch { $publicationFailed=$true }
    if(-not $publicationState.PublicationInjected -or -not $publicationFailed) {
        throw 'Injected publication failure was not executed and surfaced.'
    }
    $actualRootDacl=(Get-Acl -LiteralPath $install -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    $actualExeDacl=(Get-Acl -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -ErrorAction Stop).GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
    if($actualRootDacl -ne $expectedRootDacl) { throw 'Updater did not preserve the original installation-root DACL exactly.' }
    if($actualExeDacl -ne $expectedExeDacl) { throw 'Updater did not preserve the existing executable DACL exactly.' }

    foreach($relative in @('legacy-only.txt','old-subtree\\stale.bin','MicBridgeClean.exe')) {
        if(-not (Test-Path -LiteralPath (Join-Path $install $relative) -PathType Leaf)) {
            throw ('Rollback omitted original installation content: '+$relative)
        }
    }
    if((Get-Content -LiteralPath (Join-Path $install 'legacy-only.txt') -Raw).Trim() -ne 'must-be-removed' -or
       (Get-Content -LiteralPath (Join-Path $install 'old-subtree\\stale.bin') -Raw).Trim() -ne 'must-also-be-removed' -or
       (Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw).Trim() -ne 'original-binary') {
        throw 'Updater did not restore the complete original directory after publication failure.'
    }
    if(@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*').Count -ne 0) {
        throw 'Updater retained a backup after successful full-directory rollback.'
    }

    $restoreState=[pscustomobject]@{ MoveCount=0; PublicationInjected=$false; RestoreInjected=$false }
    $restoreFault={
        param([string]$From,[string]$To)
        $restoreState.MoveCount++
        if($restoreState.MoveCount -eq 2) {
            $restoreState.PublicationInjected=$true
            throw 'Injected stage publication failure.'
        }
        if($restoreState.MoveCount -eq 3) {
            $restoreState.RestoreInjected=$true
            throw 'Injected original-directory restoration failure.'
        }
        [IO.Directory]::Move($From,$To)
    }.GetNewClosure()
    $restoreFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveDirectory $restoreFault | Out-Null
    } catch { $restoreFailed=$true }
    if(-not $restoreState.PublicationInjected -or -not $restoreState.RestoreInjected -or -not $restoreFailed) {
        throw 'Injected publication and restoration failures were not both executed and surfaced.'
    }
    $backups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*')
    if($backups.Count -ne 1) { throw 'Updater did not retain exactly one full backup after failed restoration.' }
    foreach($relative in @('legacy-only.txt','old-subtree\stale.bin','MicBridgeClean.exe')) {
        if(-not (Test-Path -LiteralPath (Join-Path $backups[0].FullName $relative) -PathType Leaf)) {
            throw ('Preserved full backup is missing original content: '+$relative)
        }
    }

    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $wrongTargetRejected=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $wrongTargetRejected=$true }
    if(-not $wrongTargetRejected) { throw 'Non-canonical installation target was not rejected.' }

    $webViewExecutable=Join-Path $install 'MicBridge.WebView2Prototype.exe'
    $webViewProcess=[pscustomobject]@{ ExecutablePath=$webViewExecutable; CommandLine='MicBridge.WebView2Prototype.exe' }
    $otherProcess=[pscustomobject]@{ ExecutablePath=(Join-Path $root 'MicBridge.WebView2Prototype.exe'); CommandLine='MicBridge.WebView2Prototype.exe' }
    $legacyUiPath=Join-Path $install 'MicBridgeDeviceManager.ps1'
    $powershellExe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $legacyUiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File "'+$legacyUiPath+'"') }
    $unrelatedPowerShell=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine='powershell.exe -NoProfile -File C:\Temp\unrelated.ps1' }
    if(-not (Test-MBInstalledProcess -Process $webViewProcess -Root $install)) { throw 'Updater failed to recognize the installed WebView2 UI process.' }
    if(-not (Test-MBInstalledProcess -Process $legacyUiProcess -Root $install)) { throw 'Updater failed to recognize the legacy UI process during transition.' }
    if((Test-MBInstalledProcess -Process $otherProcess -Root $install) -or (Test-MBInstalledProcess -Process $unrelatedPowerShell -Root $install)) {
        throw 'Updater matched a process outside the installed application.'
    }
    Write-Output 'PASS: transactional Desktop shortcut replacement and rollback, unchanged EndpointControl ACL/state, complete directory replacement, SHA-256 validation, obsolete-content removal, ProgramData/APO/COM boundaries, and full-directory rollback/backup retention.'
} finally {
    $env:ProgramFiles=$originalProgramFiles
    $env:ProgramData=$originalProgramData
    if(Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}