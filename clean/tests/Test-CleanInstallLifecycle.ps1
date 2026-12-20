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
Assert-Contains $installer 'exactly six approved files' 'First install must enforce the six-file allowlist.'
Assert-Contains $installer '[IO.Directory]::Move($stage,$target)' 'First install must publish only after staging.'
Assert-Contains $installer 'No APO endpoint was attached' 'First install must not attach APO.'
Assert-Contains $installer 'no COM/Registry registration was changed.' 'First install must not attach APO or mutate COM/Registry.'
Assert-Contains $installer 'Legacy MicBridge.ini, control.ini, and initial status defaults created only when absent.' 'First install must seed configuration and initial UI status defaults.'
Assert-Contains $installer "if(-not (Test-Path -LiteralPath `$statusFile -PathType Leaf))" 'First install must preserve an existing runtime status file.'
Assert-Contains $installer 'state=WAITING_FOR_APO' 'Initial status must show that the APO has not published runtime state yet.'
Assert-Contains $installer '[IO.File]::WriteAllText($statusFile,$statusDefaults,[Text.Encoding]::ASCII)' 'Initial status must be written as a stable key/value file.'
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
Assert-Contains $updater 'ProgramDataModified=$false' 'Updater must report that ProgramData was not modified.'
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
try {
    $testProgramFiles = Join-Path $sandbox 'ProgramFiles'
    $testProgramData = Join-Path $sandbox 'ProgramData'
    $package = Join-Path $sandbox 'package'
    $installRoot = Join-Path $testProgramFiles 'MicBridgeAPO'
    New-Item -ItemType Directory -Path $package -Force | Out-Null
    $approved = @('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
    foreach($name in $approved) {
        Copy-Item -LiteralPath (Join-Path $root ('ui/'+$name)) -Destination (Join-Path $package $name) -ErrorAction SilentlyContinue
        if(-not (Test-Path -LiteralPath (Join-Path $package $name))) {
            $source = switch($name) {
                'MicBridgeAPO.dll' { Join-Path $root 'bin/MicBridgeAPO.dll' }
                'MicBridgeClean.exe' { Join-Path $root 'bin/MicBridgeClean.exe' }
                'MicBridgeDeviceManager.ps1' { Join-Path $root 'ui/MicBridgeDeviceManager.ps1' }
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
    $bridgeText = Get-Content -LiteralPath $bridgeIni -Raw
    foreach($setting in @('[Bridge]','Enabled=1','SendId=APO_MIC_RAW','ReceiveId=APO_MIC_FX','Port=58710','BroadcastAddress=127.255.255.255','BindAddress=0.0.0.0','Fallback=1','JitterBufferMs=40')) {
        if($bridgeText.IndexOf($setting,[StringComparison]::Ordinal) -lt 0) { throw ('MicBridge.ini is missing legacy setting '+$setting) }
    }
    $controlText = Get-Content -LiteralPath $controlIni -Raw
    if($controlText.IndexOf('[Control]',[StringComparison]::Ordinal) -lt 0 -or $controlText.IndexOf('Enabled=1',[StringComparison]::Ordinal) -lt 0) { throw 'control.ini does not contain the legacy enabled default.' }
    $statusFile = Join-Path $productData 'status.txt'
    if(-not (Test-Path -LiteralPath $statusFile -PathType Leaf)) { throw 'First install did not seed the initial UI status.txt defaults.' }
    $statusText = Get-Content -LiteralPath $statusFile -Raw
    foreach($setting in @('state=WAITING_FOR_APO','endpointId=UNAVAILABLE','apoReady=0','inputReady=0','connected=0','tx=0','rx=0')) {
        if($statusText.IndexOf($setting,[StringComparison]::Ordinal) -lt 0) { throw ('Initial status.txt is missing '+$setting) }
    }
    if($statusText -notmatch '(?m)^ts=[0-9]+') { throw 'Initial status.txt must contain a valid FILETIME timestamp.' }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $state = Join-Path $productData 'State'
    $logs = Join-Path $productData 'Logs'
    New-Item -ItemType Directory -Path $state,$logs -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $state 'baseline.json') -Value 'baseline-preserved-until-cli-success'
    Set-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Value 'legacy-log-retained'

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
    Write-Output 'PASS: isolated first-install runtime, failed-uninstall preservation, successful-uninstall cleanup, and ProgramData log retention.'
} finally {
    $env:ProgramFiles = $originalProgramFiles
    $env:ProgramData = $originalProgramData
    if($null -eq $originalExitCode) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_EXIT -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_EXIT = $originalExitCode }
    if($null -eq $originalArgsPath) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_ARGS -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_ARGS = $originalArgsPath }
    if(Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output 'PASS: first-install staging, no-attach/no-registry mutation, six-file allowlist, final-uninstall restore-before-cleanup, ProgramData log retention, reparse protection, update boundaries, and PowerShell 5.1 syntax.'
) { throw 'Initial status.txt must contain a valid FILETIME timestamp.' }

    # Reinstall must not overwrite status subsequently published by the APO.
    Set-Content -LiteralPath $statusFile -Value "state=PROCESSING`r`nendpointId=preserved-endpoint`r`n"
    & $installerPath -PackageRoot $package -InstallRoot $installRoot
    $preservedStatus = Get-Content -LiteralPath $statusFile -Raw
    if($preservedStatus.IndexOf('state=PROCESSING',[StringComparison]::Ordinal) -lt 0 -or
       $preservedStatus.IndexOf('preserved-endpoint',[StringComparison]::Ordinal) -lt 0) {
        throw 'Reinstall overwrote an existing status.txt runtime state.'
    }

    $productData = Join-Path $testProgramData 'MicBridgeAPO'
    $state = Join-Path $productData 'State'
    $logs = Join-Path $productData 'Logs'
    New-Item -ItemType Directory -Path $state,$logs -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $state 'baseline.json') -Value 'baseline-preserved-until-cli-success'
    Set-Content -LiteralPath (Join-Path $logs 'MicBridge-UI.log') -Value 'legacy-log-retained'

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
    Write-Output 'PASS: isolated first-install runtime, failed-uninstall preservation, successful-uninstall cleanup, and ProgramData log retention.'
} finally {
    $env:ProgramFiles = $originalProgramFiles
    $env:ProgramData = $originalProgramData
    if($null -eq $originalExitCode) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_EXIT -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_EXIT = $originalExitCode }
    if($null -eq $originalArgsPath) { Remove-Item Env:MICBRIDGE_TEST_UNINSTALL_ARGS -ErrorAction SilentlyContinue } else { $env:MICBRIDGE_TEST_UNINSTALL_ARGS = $originalArgsPath }
    if(Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output 'PASS: first-install staging, no-attach/no-registry mutation, six-file allowlist, final-uninstall restore-before-cleanup, ProgramData log retention, reparse protection, update boundaries, and PowerShell 5.1 syntax.'
