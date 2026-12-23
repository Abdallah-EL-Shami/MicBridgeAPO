Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$installerPath = Join-Path $root 'installer/Install-MicBridge.ps1'
$uninstallerPath = Join-Path $root 'installer/Uninstall-MicBridge.ps1'
$updaterPath = Join-Path $root 'installer/Update-MicBridge.ps1'
$installer = Get-Content -LiteralPath $installerPath -Raw
$uninstaller = Get-Content -LiteralPath $uninstallerPath -Raw
$updater = Get-Content -LiteralPath $updaterPath -Raw

function Assert-Contains([string]$Text, [string]$Expected, [string]$Message) {
    if ($Text.IndexOf($Expected, [StringComparison]::Ordinal) -lt 0) { throw $Message }
}
function Assert-Before([string]$Text, [string]$First, [string]$Second, [string]$Message) {
    $a = $Text.IndexOf($First, [StringComparison]::Ordinal)
    $b = $Text.IndexOf($Second, [StringComparison]::Ordinal)
    if ($a -lt 0 -or $b -lt 0 -or $a -ge $b) { throw $Message }
}

foreach ($path in @($installerPath,$uninstallerPath,$updaterPath)) {
    $tokens = $null; $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) { throw ('PowerShell parse failed: ' + $path + ': ' + ($errors -join '; ')) }
}

Assert-Contains $installer "Join-Path `$env:ProgramFiles 'MicBridgeAPO'" 'First install must target Program Files\\MicBridgeAPO.'
Assert-Contains $installer 'exactly seven approved files' 'First install must enforce the seven-file allowlist.'
Assert-Contains $installer 'MicBridgeAPO.ico' 'First install must require and use the product icon for the Desktop shortcut.'
Assert-Contains $updater 'MicBridgeAPO.ico' 'In-place update must refresh the Desktop shortcut with the installed product icon.'
Assert-Contains $installer "`$packageUpdater=Join-Path `$source 'Update-MicBridge.ps1'" 'Existing installations must dispatch to the updater supplied in the incoming package.'
Assert-Contains $installer '& $packageUpdater -PackageRoot $source -InstallRoot $target' 'Installer must delegate existing installations to the incoming package updater.'
if ($installer.Contains('MicBridgeAPO is already installed; use Update-MicBridge.ps1')) { throw 'Installer must not reject an existing installation.' }
Assert-Contains $installer '[IO.Directory]::Move($stage,$target)' 'First install must publish only after staging.'
Assert-Contains $installer 'Ensure-MBLogsDirectory' 'First install must initialize the shared Logs directory.'
Assert-Contains $installer 'Standard Users Modify access is scoped to:' 'First install must scope standard-user write access to Logs.'
Assert-Contains $installer 'No APO endpoint was attached' 'First install must not attach APO.'
Assert-Contains $installer 'no COM/Registry registration was changed.' 'First install must not attach APO or mutate COM/Registry.'
Assert-Contains $installer 'Legacy MicBridge.ini and control.ini defaults created only when absent; runtime status is published per Endpoint by the APO.' 'First install must seed only configuration defaults; runtime status belongs to the APO.'
if ($installer.Contains('status.txt')) { throw 'First install must not create the obsolete shared status.txt file.' }
Assert-Contains $installer "if(-not (Test-Path -LiteralPath `$bridgeIni -PathType Leaf))" 'First install must preserve an existing MicBridge.ini.'
Assert-Contains $installer "if(-not (Test-Path -LiteralPath `$controlIni -PathType Leaf))" 'First install must preserve an existing control.ini.'

Assert-Contains $uninstaller "Start-Process -FilePath `$cli -ArgumentList 'uninstall'" 'Final uninstall must invoke the CLI uninstall operation.'
Assert-Contains $uninstaller 'if($process.ExitCode -ne 0)' 'Final uninstall must stop on detach/restore failure.'
Assert-Before $uninstaller 'if($process.ExitCode -ne 0)' 'Remove-Item -LiteralPath $state' 'ProgramData state must not be removed before successful COM restoration.'
Assert-Before $uninstaller 'if($process.ExitCode -ne 0)' 'Remove-Item -LiteralPath $target' 'Application files must not be removed before successful COM restoration.'
Assert-Contains $uninstaller 'ProgramData logs were retained' 'Final uninstall must retain ProgramData logs.'
Assert-Contains $uninstaller "Join-Path `$env:ProgramData 'MicBridgeAPO'" 'Final uninstall must log under the legacy ProgramData product directory.'
Assert-Contains $uninstaller 'Uninstall.Start requested.' 'Final uninstall must record its start.'
Assert-Contains $uninstaller 'Uninstall.DetachStarted' 'Final uninstall must record the detach phase.'
Assert-Contains $uninstaller 'Uninstall.DetachRestoreFailed' 'Final uninstall must log detach/restore failure.'
Assert-Contains $uninstaller 'Uninstall.DetachRestoreCompleted' 'Final uninstall must log successful detach/restore.'
Assert-Contains $uninstaller 'Uninstall.Complete.' 'Final uninstall must log successful completion.'
Assert-Contains $uninstaller 'ReparsePoint' 'Final uninstall must refuse redirected state paths.'

Assert-Contains $updater 'ProgramData' 'Updater must explicitly preserve ProgramData boundaries.'
Assert-Contains $updater 'MicBridgeAPO' 'Updater must remain scoped to the MicBridge installation.'
Assert-Contains $updater 'ProgramDataSettingsModified=$false' 'Updater must preserve ProgramData settings.'
Assert-Contains $updater 'ProgramDataStateModified=$false' 'Updater must preserve ProgramData device state.'
Assert-Contains $updater 'ProgramDataLogsInitialized=$true' 'Updater must initialize ProgramData Logs.'
Assert-Contains $updater 'ApoBindingsModified=$false' 'Updater must report that APO bindings were not modified.'
Assert-Contains $updater 'ComRegistrationModified=$false' 'Updater must report that COM registration was not modified.'

# Exercise first-install and final-uninstall against an isolated temporary
# ProgramFiles/ProgramData tree. The fake CLI never touches Windows Registry.
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Lifecycle integration test requires the elevated Windows Actions runner.'
}
$sandbox = Join-Path $env:TEMP ('MicBridgeLifecycleTest-'+[guid]::NewGuid().ToString('N'))
$originalProgramFiles = $env:ProgramFiles
$originalProgramData = $env:ProgramData
$originalExitCode = $env:MICBRIDGE_TEST_UNINSTALL_EXIT
$originalArgsPath = $env:MICBRIDGE_TEST_UNINSTALL_ARGS
$desktopPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::Desktop)
if ([string]::IsNullOrWhiteSpace($desktopPath) -or -not (Test-Path -LiteralPath $desktopPath -PathType Container)) { throw 'Lifecycle runner Desktop folder is unavailable for shortcut integration testing.' }
$desktopShortcutPath = Join-Path $desktopPath 'MicBridge APO.lnk'
$originalDesktopShortcutBytes = if (Test-Path -LiteralPath $desktopShortcutPath -PathType Leaf) { [IO.File]::ReadAllBytes($desktopShortcutPath) } else { $null }
$desktopShortcutTouched = $false
function Assert-MBDesktopShortcut([string]$InstallDirectory) {
    $expectedUi = Join-Path $InstallDirectory 'MicBridgeDeviceManager.ps1'
    $expectedIcon = Join-Path $InstallDirectory 'MicBridgeAPO.ico'
    if (-not (Test-Path -LiteralPath $expectedIcon -PathType Leaf)) { throw 'Installed product icon file is missing.' }
    Add-Type -AssemblyName System.Drawing
    $icon = [Drawing.Icon]::new($expectedIcon)
    $icon.Dispose()
    $shell = $null; $link = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($desktopShortcutPath)
        $expectedPowerShell = Join-Path (Join-Path (Join-Path $env:SystemRoot 'System32') 'WindowsPowerShell') 'v1.0/powershell.exe'
        if (-not [string]::Equals([IO.Path]::GetFullPath($link.TargetPath),[IO.Path]::GetFullPath($expectedPowerShell),[StringComparison]::OrdinalIgnoreCase)) { throw 'Desktop shortcut target was not refreshed to Windows PowerShell 5.1.' }
        if (-not [string]::Equals([IO.Path]::GetFullPath($link.WorkingDirectory),[IO.Path]::GetFullPath($InstallDirectory),[StringComparison]::OrdinalIgnoreCase)) { throw 'Desktop shortcut working directory was not refreshed.' }
        if ($link.Arguments.IndexOf($expectedUi,[StringComparison]::OrdinalIgnoreCase) -lt 0) { throw 'Desktop shortcut does not launch the installed UI script.' }
        $actualIcon = ([string]$link.IconLocation) -replace ',0
    $testProgramFiles = Join-Path $sandbox 'ProgramFiles'
    $testProgramData = Join-Path $sandbox 'ProgramData'
    $package = Join-Path $sandbox 'package'
    $installRoot = Join-Path $testProgramFiles 'MicBridgeAPO'
    New-Item -ItemType Directory -Path $package -Force | Out-Null
    $approved = @('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','MicBridgeAPO.ico','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
    foreach($name in $approved) {
        Copy-Item -LiteralPath (Join-Path $root ('ui/'+$name)) -Destination (Join-Path $package $name) -ErrorAction SilentlyContinue
        if(-not (Test-Path -LiteralPath (Join-Path $package $name))) {
            $source = switch($name) {
                'MicBridgeAPO.dll' { Join-Path $root 'bin/MicBridgeAPO.dll' }
                'MicBridgeClean.exe' { Join-Path $root 'bin/MicBridgeClean.exe' }
                'MicBridgeDeviceManager.ps1' { Join-Path $root 'ui/MicBridgeDeviceManager.ps1' }
                'MicBridgeAPO.ico' { Join-Path $root 'assets/MicBridgeAPO.ico' }
                'Update-MicBridge.ps1' { $updaterPath }
                'Install-MicBridge.ps1' { $installerPath }
                'Uninstall-MicBridge.ps1' { $uninstallerPath }
            }
            if(Test-Path -LiteralPath $source -PathType Leaf) { Copy-Item -LiteralPath $source -Destination (Join-Path $package $name) }
            else { Set-Content -LiteralPath (Join-Path $package $name) -Value ('isolated-test-payload-'+$name) }
        }
    }
    $env:ProgramFiles = $testProgramFiles
    $env:ProgramData = $testProgramData
    # Force a deterministic failure after the app directory has been published:
    # ProgramData is deliberately a file, so initialization must fail and roll back.
    Set-Content -LiteralPath $testProgramData -Value 'block ProgramData directory creation'
    $publishFailureObserved = $false
    try { & $installerPath -PackageRoot $package -InstallRoot $installRoot } catch { $publishFailureObserved = $true }
    if(-not $publishFailureObserved) { throw 'First-install failure injection did not fail after publication.' }
    if(Test-Path -LiteralPath $installRoot) { throw 'First-install rollback left the published application directory behind.' }
    $stageResidue = @(Get-ChildItem -LiteralPath $testProgramFiles -Force | Where-Object { $_.Name -like '.MicBridgeAPO-install-stage-*' })
    if($stageResidue.Count -ne 0) { throw 'First-install rollback left a staging directory behind.' }
    Remove-Item -LiteralPath $testProgramData -Force
    $desktopShortcutTouched = $true
    $shell = New-Object -ComObject WScript.Shell
    $staleLink = $shell.CreateShortcut($desktopShortcutPath)
    $staleLink.TargetPath = Join-Path $env:SystemRoot 'System32/cmd.exe'
    $staleLink.IconLocation = Join-Path $env:SystemRoot 'System32/shell32.dll,0'
    $staleLink.Save()
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($staleLink)
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    & $installerPath -PackageRoot $package -InstallRoot $installRoot
    Assert-MBDesktopShortcut -InstallDirectory $installRoot
    if(-not (Test-Path -LiteralPath $installRoot -PathType Container)) { throw 'First-install runtime test did not publish the installation directory.' }
    foreach($name in $approved) {
        if(-not (Test-Path -LiteralPath (Join-Path $installRoot $name) -PathType Leaf)) { throw ('First-install runtime test is missing '+$name) }
    }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $bridgeIni = Join-Path $productData 'MicBridge.ini'
    $controlIni = Join-Path $productData 'control.ini'
    if(-not (Test-Path -LiteralPath $bridgeIni -PathType Leaf)) { throw 'First install did not create the legacy MicBridge.ini defaults.' }
    if(-not (Test-Path -LiteralPath $controlIni -PathType Leaf)) { throw 'First install did not create the legacy control.ini defaults.' }
    $logs = Join-Path $productData 'Logs'
    if(-not (Test-Path -LiteralPath $logs -PathType Container)) { throw 'First install did not create ProgramData Logs.' }
    $logsAcl = Get-Acl -LiteralPath $logs
    $usersCanModifyLogs = @($logsAcl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-545' -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ContainerInherit) -ne 0) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit) -ne 0)
    }).Count -gt 0
    if(-not $usersCanModifyLogs) { throw 'First install did not grant Users Modify on Logs with child inheritance.' }
    $bridgeText = Get-Content -LiteralPath $bridgeIni -Raw
    foreach($setting in @('[Bridge]','Enabled=1','SendId=APO_MIC_RAW','ReceiveId=APO_MIC_FX','Port=58710','BroadcastAddress=127.255.255.255','BindAddress=0.0.0.0','Fallback=1','JitterBufferMs=40')) {
        if($bridgeText.IndexOf($setting,[StringComparison]::Ordinal) -lt 0) { throw ('MicBridge.ini is missing legacy setting '+$setting) }
    }
    $controlText = Get-Content -LiteralPath $controlIni -Raw
    if($controlText.IndexOf('[Control]',[StringComparison]::Ordinal) -lt 0 -or $controlText.IndexOf('Enabled=1',[StringComparison]::Ordinal) -lt 0) { throw 'control.ini does not contain the legacy enabled default.' }
    $usersSidValue = 'S-1-5-32-545'
    $controlAcl = Get-Acl -LiteralPath $controlIni
    $usersCanModifyControl = @($controlAcl.Access | Where-Object {
        $identitySid = $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        $identitySid -eq $usersSidValue -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify)
    }).Count -gt 0
    if(-not $usersCanModifyControl) { throw 'First install did not grant standard Users Modify access to control.ini.' }
    if(Test-Path -LiteralPath (Join-Path $productData 'status.txt')) { throw 'First install created the obsolete shared status.txt file.' }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $state = Join-Path $productData 'State'
    New-Item -ItemType Directory -Path $state -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $state 'baseline.json') -Value 'baseline-preserved-until-cli-success'
    Set-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Value 'legacy-log-retained'

    # Re-enter through the installer with an existing installation. The incoming
    # package deliberately has a nested new file; an obsolete installed file must
    # disappear, while ProgramData settings, device state, and logs remain intact.
    Set-Content -LiteralPath (Join-Path $installRoot 'obsolete-old-file.dat') -Value 'remove-on-update'
    $newComponentDirectory=Join-Path $package 'new-component'
    New-Item -ItemType Directory -Path $newComponentDirectory -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $newComponentDirectory 'component.dat') -Value 'incoming-nested-component'
    & $installerPath -PackageRoot $package -InstallRoot $installRoot
    Assert-MBDesktopShortcut -InstallDirectory $installRoot
    if(Test-Path -LiteralPath (Join-Path $installRoot 'obsolete-old-file.dat')) {
        throw 'Installer did not route the existing installation through complete-directory update.'
    }
    if((Get-Content -LiteralPath (Join-Path $installRoot 'new-component/component.dat') -Raw).Trim() -ne 'incoming-nested-component') {
        throw 'Installer-dispatched update did not publish the nested incoming package file.'
    }
    if((Get-Content -LiteralPath $bridgeIni -Raw) -notmatch 'SendId=APO_MIC_RAW' -or
       (Get-Content -LiteralPath (Join-Path $productData 'control.ini') -Raw) -notmatch 'Enabled=1' -or
       (Get-Content -LiteralPath (Join-Path $state 'baseline.json') -Raw).Trim() -ne 'baseline-preserved-until-cli-success' -or
       (Get-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Raw).Trim() -ne 'legacy-log-retained') {
        throw 'Installer-dispatched update modified or lost ProgramData settings, device state, or logs.'
    }

    $fakeCli = Join-Path $installRoot 'MicBridgeClean.exe'
    $fakeSource = @'
using System;
using System.IO;
public static class MicBridgeLifecycleFakeCli {
    public static int Main(string[] args) {
        string path = Environment.GetEnvironmentVariable("MICBRIDGE_TEST_UNINSTALL_ARGS");
        if (!String.IsNullOrEmpty(path)) File.WriteAllText(path, String.Join(" ", args));
        return Int32.Parse(Environment.GetEnvironmentVariable("MICBRIDGE_TEST_UNINSTALL_EXIT") ?? "0");
    }
}
'@
    Add-Type -TypeDefinition $fakeSource -Language CSharp -OutputAssembly $fakeCli -OutputType ConsoleApplication
    $env:MICBRIDGE_TEST_UNINSTALL_ARGS = Join-Path $sandbox 'cli-arguments.txt'
    $env:MICBRIDGE_TEST_UNINSTALL_EXIT = '23'
    $uninstallFailed = $false
    try { & $uninstallerPath -InstallRoot $installRoot -SkipProcessStop } catch { $uninstallFailed = $true }
    if(-not $uninstallFailed) { throw 'Uninstaller did not stop when the CLI reported detach/restore failure.' }
    if(-not (Test-Path -LiteralPath $installRoot) -or -not (Test-Path -LiteralPath (Join-Path $state 'baseline.json'))) {
        throw 'Failed CLI uninstall removed application files or ProgramData state.'
    }
    if((Get-Content -LiteralPath $env:MICBRIDGE_TEST_UNINSTALL_ARGS -Raw).Trim() -ne 'uninstall') {
        throw 'Uninstaller did not invoke the CLI with the uninstall operation.'
    }

    $env:MICBRIDGE_TEST_UNINSTALL_EXIT = '0'
    & $uninstallerPath -InstallRoot $installRoot -SkipProcessStop
    if(Test-Path -LiteralPath $installRoot) { throw 'Successful final uninstall did not remove application files.' }
    if(Test-Path -LiteralPath $state) { throw 'Successful final uninstall did not remove MicBridge State data.' }
    if(-not (Test-Path -LiteralPath (Join-Path $logs 'MicBridge-UI.log'))) { throw 'Successful final uninstall removed the retained ProgramData log.' }
    Write-Output 'PASS: isolated first-install runtime, Logs-only Users ACL, failed-uninstall preservation, successful-uninstall cleanup, and ProgramData log retention.'
} finally {
    $env:ProgramFiles = $originalProgramFiles
    $env:ProgramData = $originalProgramData
    if($null -eq $originalExitCode) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_EXIT -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_EXIT = $originalExitCode }
    if($null -eq $originalArgsPath) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_ARGS -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_ARGS = $originalArgsPath }
    if ($null -ne $originalDesktopShortcutBytes) { [IO.File]::WriteAllBytes($desktopShortcutPath,$originalDesktopShortcutBytes) }
    elseif ($desktopShortcutTouched -and (Test-Path -LiteralPath $desktopShortcutPath)) { Remove-Item -LiteralPath $desktopShortcutPath -Force -ErrorAction SilentlyContinue }
    if(Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output 'PASS: first-install staging, no-attach/no-registry mutation, seven-file allowlist, final-uninstall restore-before-cleanup, ProgramData log retention, reparse protection, update boundaries, and PowerShell 5.1 syntax.'
,''
        if (-not [string]::Equals([IO.Path]::GetFullPath($actualIcon),[IO.Path]::GetFullPath($expectedIcon),[StringComparison]::OrdinalIgnoreCase)) { throw 'Desktop shortcut icon does not point to the installed MicBridge APO icon.' }
    } finally {
        if ($null -ne $link) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link) }
        if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
    }
}
try {
    $testProgramFiles = Join-Path $sandbox 'ProgramFiles'
    $testProgramData = Join-Path $sandbox 'ProgramData'
    $package = Join-Path $sandbox 'package'
    $installRoot = Join-Path $testProgramFiles 'MicBridgeAPO'
    New-Item -ItemType Directory -Path $package -Force | Out-Null
    $approved = @('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','MicBridgeAPO.ico','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
    foreach($name in $approved) {
        Copy-Item -LiteralPath (Join-Path $root ('ui/'+$name)) -Destination (Join-Path $package $name) -ErrorAction SilentlyContinue
        if(-not (Test-Path -LiteralPath (Join-Path $package $name))) {
            $source = switch($name) {
                'MicBridgeAPO.dll' { Join-Path $root 'bin/MicBridgeAPO.dll' }
                'MicBridgeClean.exe' { Join-Path $root 'bin/MicBridgeClean.exe' }
                'MicBridgeDeviceManager.ps1' { Join-Path $root 'ui/MicBridgeDeviceManager.ps1' }
                'MicBridgeAPO.ico' { Join-Path $root 'assets/MicBridgeAPO.ico' }
                'Update-MicBridge.ps1' { $updaterPath }
                'Install-MicBridge.ps1' { $installerPath }
                'Uninstall-MicBridge.ps1' { $uninstallerPath }
            }
            if(Test-Path -LiteralPath $source -PathType Leaf) { Copy-Item -LiteralPath $source -Destination (Join-Path $package $name) }
            else { Set-Content -LiteralPath (Join-Path $package $name) -Value ('isolated-test-payload-'+$name) }
        }
    }
    $env:ProgramFiles = $testProgramFiles
    $env:ProgramData = $testProgramData
    # Force a deterministic failure after the app directory has been published:
    # ProgramData is deliberately a file, so initialization must fail and roll back.
    Set-Content -LiteralPath $testProgramData -Value 'block ProgramData directory creation'
    $publishFailureObserved = $false
    try { & $installerPath -PackageRoot $package -InstallRoot $installRoot } catch { $publishFailureObserved = $true }
    if(-not $publishFailureObserved) { throw 'First-install failure injection did not fail after publication.' }
    if(Test-Path -LiteralPath $installRoot) { throw 'First-install rollback left the published application directory behind.' }
    $stageResidue = @(Get-ChildItem -LiteralPath $testProgramFiles -Force | Where-Object { $_.Name -like '.MicBridgeAPO-install-stage-*' })
    if($stageResidue.Count -ne 0) { throw 'First-install rollback left a staging directory behind.' }
    Remove-Item -LiteralPath $testProgramData -Force
    & $installerPath -PackageRoot $package -InstallRoot $installRoot
    if(-not (Test-Path -LiteralPath $installRoot -PathType Container)) { throw 'First-install runtime test did not publish the installation directory.' }
    foreach($name in $approved) {
        if(-not (Test-Path -LiteralPath (Join-Path $installRoot $name) -PathType Leaf)) { throw ('First-install runtime test is missing '+$name) }
    }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $bridgeIni = Join-Path $productData 'MicBridge.ini'
    $controlIni = Join-Path $productData 'control.ini'
    if(-not (Test-Path -LiteralPath $bridgeIni -PathType Leaf)) { throw 'First install did not create the legacy MicBridge.ini defaults.' }
    if(-not (Test-Path -LiteralPath $controlIni -PathType Leaf)) { throw 'First install did not create the legacy control.ini defaults.' }
    $logs = Join-Path $productData 'Logs'
    if(-not (Test-Path -LiteralPath $logs -PathType Container)) { throw 'First install did not create ProgramData Logs.' }
    $logsAcl = Get-Acl -LiteralPath $logs
    $usersCanModifyLogs = @($logsAcl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-545' -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ContainerInherit) -ne 0) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit) -ne 0)
    }).Count -gt 0
    if(-not $usersCanModifyLogs) { throw 'First install did not grant Users Modify on Logs with child inheritance.' }
    $bridgeText = Get-Content -LiteralPath $bridgeIni -Raw
    foreach($setting in @('[Bridge]','Enabled=1','SendId=APO_MIC_RAW','ReceiveId=APO_MIC_FX','Port=58710','BroadcastAddress=127.255.255.255','BindAddress=0.0.0.0','Fallback=1','JitterBufferMs=40')) {
        if($bridgeText.IndexOf($setting,[StringComparison]::Ordinal) -lt 0) { throw ('MicBridge.ini is missing legacy setting '+$setting) }
    }
    $controlText = Get-Content -LiteralPath $controlIni -Raw
    if($controlText.IndexOf('[Control]',[StringComparison]::Ordinal) -lt 0 -or $controlText.IndexOf('Enabled=1',[StringComparison]::Ordinal) -lt 0) { throw 'control.ini does not contain the legacy enabled default.' }
    $usersSidValue = 'S-1-5-32-545'
    $controlAcl = Get-Acl -LiteralPath $controlIni
    $usersCanModifyControl = @($controlAcl.Access | Where-Object {
        $identitySid = $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        $identitySid -eq $usersSidValue -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify)
    }).Count -gt 0
    if(-not $usersCanModifyControl) { throw 'First install did not grant standard Users Modify access to control.ini.' }
    if(Test-Path -LiteralPath (Join-Path $productData 'status.txt')) { throw 'First install created the obsolete shared status.txt file.' }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $state = Join-Path $productData 'State'
    New-Item -ItemType Directory -Path $state -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $state 'baseline.json') -Value 'baseline-preserved-until-cli-success'
    Set-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Value 'legacy-log-retained'

    # Re-enter through the installer with an existing installation. The incoming
    # package deliberately has a nested new file; an obsolete installed file must
    # disappear, while ProgramData settings, device state, and logs remain intact.
    Set-Content -LiteralPath (Join-Path $installRoot 'obsolete-old-file.dat') -Value 'remove-on-update'
    $newComponentDirectory=Join-Path $package 'new-component'
    New-Item -ItemType Directory -Path $newComponentDirectory -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $newComponentDirectory 'component.dat') -Value 'incoming-nested-component'
    & $installerPath -PackageRoot $package -InstallRoot $installRoot
    if(Test-Path -LiteralPath (Join-Path $installRoot 'obsolete-old-file.dat')) {
        throw 'Installer did not route the existing installation through complete-directory update.'
    }
    if((Get-Content -LiteralPath (Join-Path $installRoot 'new-component/component.dat') -Raw).Trim() -ne 'incoming-nested-component') {
        throw 'Installer-dispatched update did not publish the nested incoming package file.'
    }
    if((Get-Content -LiteralPath $bridgeIni -Raw) -notmatch 'SendId=APO_MIC_RAW' -or
       (Get-Content -LiteralPath (Join-Path $productData 'control.ini') -Raw) -notmatch 'Enabled=1' -or
       (Get-Content -LiteralPath (Join-Path $state 'baseline.json') -Raw).Trim() -ne 'baseline-preserved-until-cli-success' -or
       (Get-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Raw).Trim() -ne 'legacy-log-retained') {
        throw 'Installer-dispatched update modified or lost ProgramData settings, device state, or logs.'
    }

    $fakeCli = Join-Path $installRoot 'MicBridgeClean.exe'
    $fakeSource = @'
using System;
using System.IO;
public static class MicBridgeLifecycleFakeCli {
    public static int Main(string[] args) {
        string path = Environment.GetEnvironmentVariable("MICBRIDGE_TEST_UNINSTALL_ARGS");
        if (!String.IsNullOrEmpty(path)) File.WriteAllText(path, String.Join(" ", args));
        return Int32.Parse(Environment.GetEnvironmentVariable("MICBRIDGE_TEST_UNINSTALL_EXIT") ?? "0");
    }
}
'@
    Add-Type -TypeDefinition $fakeSource -Language CSharp -OutputAssembly $fakeCli -OutputType ConsoleApplication
    $env:MICBRIDGE_TEST_UNINSTALL_ARGS = Join-Path $sandbox 'cli-arguments.txt'
    $env:MICBRIDGE_TEST_UNINSTALL_EXIT = '23'
    $uninstallFailed = $false
    try { & $uninstallerPath -InstallRoot $installRoot -SkipProcessStop } catch { $uninstallFailed = $true }
    if(-not $uninstallFailed) { throw 'Uninstaller did not stop when the CLI reported detach/restore failure.' }
    if(-not (Test-Path -LiteralPath $installRoot) -or -not (Test-Path -LiteralPath (Join-Path $state 'baseline.json'))) {
        throw 'Failed CLI uninstall removed application files or ProgramData state.'
    }
    if((Get-Content -LiteralPath $env:MICBRIDGE_TEST_UNINSTALL_ARGS -Raw).Trim() -ne 'uninstall') {
        throw 'Uninstaller did not invoke the CLI with the uninstall operation.'
    }

    $env:MICBRIDGE_TEST_UNINSTALL_EXIT = '0'
    & $uninstallerPath -InstallRoot $installRoot -SkipProcessStop
    if(Test-Path -LiteralPath $installRoot) { throw 'Successful final uninstall did not remove application files.' }
    if(Test-Path -LiteralPath $state) { throw 'Successful final uninstall did not remove MicBridge State data.' }
    if(-not (Test-Path -LiteralPath (Join-Path $logs 'MicBridge-UI.log'))) { throw 'Successful final uninstall removed the retained ProgramData log.' }
    Write-Output 'PASS: isolated first-install runtime, Logs-only Users ACL, failed-uninstall preservation, successful-uninstall cleanup, and ProgramData log retention.'
} finally {
    $env:ProgramFiles = $originalProgramFiles
    $env:ProgramData = $originalProgramData
    if($null -eq $originalExitCode) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_EXIT -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_EXIT = $originalExitCode }
    if($null -eq $originalArgsPath) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_ARGS -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_ARGS = $originalArgsPath }
    if(Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output 'PASS: first-install staging, no-attach/no-registry mutation, seven-file allowlist, desktop shortcut refresh, final-uninstall restore-before-cleanup, ProgramData log retention, reparse protection, update boundaries, and PowerShell 5.1 syntax.'
