[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PackageRoot,
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [string]$DesktopPath = ([Environment]::GetFolderPath([Environment+SpecialFolder]::Desktop))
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
function New-MBDesktopShortcut([string]$InstallDirectory) {
    $desktopPath = $DesktopPath
    if ([string]::IsNullOrWhiteSpace($desktopPath) -or
        -not (Test-Path -LiteralPath $desktopPath -PathType Container)) {
        throw "The current user's Desktop folder is unavailable; MicBridge APO shortcut was not created."
    }

    $uiExecutable = Join-Path $InstallDirectory 'MicBridge.WebView2Prototype.exe'
    $iconPath = Join-Path $InstallDirectory 'MicBridgeAPO.ico'
    if (-not (Test-Path -LiteralPath $uiExecutable -PathType Leaf)) {
        throw 'Installed MicBridge WebView2 application is missing; cannot create Desktop shortcut.'
    }
    if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        throw 'Installed MicBridge product icon is missing; cannot create Desktop shortcut.'
    }

    $shortcutPath = Join-Path $desktopPath 'MicBridge APO.lnk'
    $shell = $null
    $shortcut = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = $uiExecutable
        $shortcut.Arguments = ''
        $shortcut.WorkingDirectory = $InstallDirectory
        $shortcut.IconLocation = $iconPath
        $shortcut.Description = 'MicBridge APO Device Manager'
        $shortcut.Save()
    } finally {
        if ($null -ne $shortcut) {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)
        }
        if ($null -ne $shell) {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }
    return $shortcutPath
}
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
function Ensure-MBEndpointControlDirectory {
    $productData = Join-Path $env:ProgramData 'MicBridgeAPO'
    $stateDirectory = Join-Path $productData 'State'
    $controlDirectory = Join-Path $stateDirectory 'EndpointControl'
    foreach ($directory in @($productData,$stateDirectory,$controlDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null
        }
        $item = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw ('MicBridge endpoint state directory must not be a reparse point: ' + $directory)
        }
    }
    $usersSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $controlAcl = Get-Acl -LiteralPath $controlDirectory -ErrorAction Stop
    $hasModify = @($controlAcl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $usersSid.Value -and
        $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
        (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Modify) -eq [Security.AccessControl.FileSystemRights]::Modify) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ContainerInherit) -ne 0) -and
        (($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit) -ne 0)
    }).Count -gt 0
    if (-not $hasModify) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            $usersSid,
            [Security.AccessControl.FileSystemRights]::Modify,
            ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$controlAcl.AddAccessRule($rule)
        Set-Acl -LiteralPath $controlDirectory -AclObject $controlAcl -ErrorAction Stop
    }
    return $controlDirectory
}
if(-not (Test-MBElevated)) { throw 'Run the first installer from an elevated Windows PowerShell 5.1 session.' }
$programFiles=Get-MBCanonicalPath $env:ProgramFiles
$target=Get-MBCanonicalPath $InstallRoot
$source=Get-MBCanonicalPath $PackageRoot
$expected=Get-MBCanonicalPath (Join-Path $programFiles 'MicBridgeAPO')
if(-not [string]::Equals($target,$expected,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'First installation target must be exactly Program Files\\MicBridgeAPO.'
}
$targetPrefix=$target.TrimEnd('\\')+'\\'
$sourcePrefix=$source.TrimEnd('\\')+'\\'
if([string]::Equals($source,$target,[StringComparison]::OrdinalIgnoreCase) -or
   $source.StartsWith($targetPrefix,[StringComparison]::OrdinalIgnoreCase) -or
   $target.StartsWith($sourcePrefix,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Package and installation directories must be separate.'
}
if(-not (Test-Path -LiteralPath $source -PathType Container)) { throw 'Package directory does not exist.' }
$sourceItem=Get-Item -LiteralPath $source -Force -ErrorAction Stop
if(($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Package root must not be a reparse point.' }
if(Test-Path -LiteralPath $target) {
    $packageUpdater=Join-Path $source 'Update-MicBridge.ps1'
    if(-not (Test-Path -LiteralPath $packageUpdater -PathType Leaf)) {
        throw 'An existing MicBridgeAPO installation was detected, but the package updater is missing.'
    }
    # The installer remains the single entry point. Run the updater from the
    # incoming package (not the old installed copy that is about to be replaced).
    & $packageUpdater -PackageRoot $source -InstallRoot $target -DesktopPath $DesktopPath
    return
}
$allowed=@(
    'MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','MicBridgeAPO.ico',
    'Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1',
    'MicBridge.WebView2Prototype.exe','Microsoft.Web.WebView2.Core.dll',
    'Microsoft.Web.WebView2.WinForms.dll','WebView2Loader.dll',
    'Web\index.html','Web\app.js','Web\styles.css','Web\webview-host.js'
)
$allowedDirectories=@('Web')
$files=@(Get-ChildItem -LiteralPath $source -File -Recurse -Force -ErrorAction Stop)
if($files.Count -ne $allowed.Count) { throw 'First-install package must contain exactly fifteen approved files.' }
foreach($file in $files) {
    if(($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse point: '+$file.FullName) }
    $relative=$file.FullName.Substring($source.Length).TrimStart([char[]]@('\','/')) -replace '/', '\'
    if($allowed -notcontains $relative) { throw ('Unexpected package file: '+$relative) }
}
foreach($relative in $allowed) {
    if(@($files | Where-Object {
        [string]::Equals(($_.FullName.Substring($source.Length).TrimStart([char[]]@('\','/')) -replace '/', '\'),$relative,[StringComparison]::OrdinalIgnoreCase)
    }).Count -ne 1) {
        throw ('Package is missing or duplicates '+$relative)
    }
}
$directories=@(Get-ChildItem -LiteralPath $source -Directory -Recurse -Force)
foreach($dir in $directories) {
    if(($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse directory: '+$dir.FullName) }
    $relative=$dir.FullName.Substring($source.Length).TrimStart([char[]]@('\','/')) -replace '/', '\'
    if($allowedDirectories -notcontains $relative) { throw ('Unexpected package directory: '+$relative) }
}
foreach($directory in $allowedDirectories) {
    if(@($directories | Where-Object {
        [string]::Equals(($_.FullName.Substring($source.Length).TrimStart([char[]]@('\','/')) -replace '/', '\'),$directory,[StringComparison]::OrdinalIgnoreCase)
    }).Count -ne 1) { throw ('Package is missing or duplicates directory '+$directory) }
}
$parent=Split-Path -Parent $target
$stage=Join-Path $parent ('.MicBridgeAPO-install-stage-'+[guid]::NewGuid().ToString('N'))
$published=$false
try {
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    foreach($file in $files) {
        $relative=$file.FullName.Substring($source.Length).TrimStart([char[]]@('\','/'))
        $destination=Join-Path $stage $relative
        $destinationParent=Split-Path -Parent $destination
        if(-not (Test-Path -LiteralPath $destinationParent -PathType Container)) {
            New-Item -ItemType Directory -Path $destinationParent -Force -ErrorAction Stop | Out-Null
        }
        Copy-Item -LiteralPath $file.FullName -Destination $destination -ErrorAction Stop
        if((Get-Item -LiteralPath $destination).Length -ne $file.Length) { throw ('Staging verification failed: '+$relative) }
    }
    # Publish only after the complete fourteen-file payload and Web assets are staged and verified.
    [IO.Directory]::Move($stage,$target)
    $published=$true

    # Preserve legacy first-install defaults; never overwrite user-edited files.
    $productData=Join-Path $env:ProgramData 'MicBridgeAPO'
    if(-not (Test-Path -LiteralPath $productData -PathType Container)) {
        New-Item -ItemType Directory -Path $productData -Force -ErrorAction Stop | Out-Null
    }
    $logsDirectory = Ensure-MBLogsDirectory
    $endpointControlDirectory = Ensure-MBEndpointControlDirectory
    $bridgeIni=Join-Path $productData 'MicBridge.ini'
    if(-not (Test-Path -LiteralPath $bridgeIni -PathType Leaf)) {
        $bridgeDefaults=@'
; ==========================================================
;  MicBridge APO - settings
;  Installed location: C:\ProgramData\MicBridgeAPO\MicBridge.ini
;  Put comments on their own line only (no comments after a value).
;  Changes apply when the mic stream restarts (close and reopen Chrome)
;  or after restarting the Windows Audio service.
;  Day-to-day ON/OFF is done from the MicBridge window, not from here.
; ==========================================================
[Bridge]
Enabled=1
SendId=APO_MIC_RAW
ReceiveId=APO_MIC_FX
Port=58710
BroadcastAddress=127.255.255.255
BindAddress=0.0.0.0
Fallback=1
JitterBufferMs=40
'@
        Set-Content -LiteralPath $bridgeIni -Value $bridgeDefaults -Encoding UTF8 -ErrorAction Stop
    }
    $controlIni=Join-Path $productData 'control.ini'
    if(-not (Test-Path -LiteralPath $controlIni -PathType Leaf)) {
        Set-Content -LiteralPath $controlIni -Value "[Control]`r`nEnabled=1`r`n" -Encoding ASCII -ErrorAction Stop
    }

    # The unelevated WinForms UI must be able to change the single global
    # processing switch. Grant Modify on control.ini only; do not alter the
    # ProgramData directory, audio endpoint keys, or any other product file.
    $usersSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $controlAcl = Get-Acl -LiteralPath $controlIni -ErrorAction Stop
    $controlRule = New-Object Security.AccessControl.FileSystemAccessRule(
        $usersSid,
        [Security.AccessControl.FileSystemRights]::Modify,
        [Security.AccessControl.AccessControlType]::Allow)
    [void]$controlAcl.AddAccessRule($controlRule)
    Set-Acl -LiteralPath $controlIni -AclObject $controlAcl -ErrorAction Stop

    $desktopShortcut = New-MBDesktopShortcut -InstallDirectory $target

    Write-Output 'MicBridgeAPO first installation completed.'
    Write-Output 'Legacy MicBridge.ini and control.ini defaults created only when absent; runtime status is published per Endpoint by the APO.'
    Write-Output ('Standard Users Modify access is scoped to Logs: '+$logsDirectory)
    Write-Output ('Standard Users Modify access is scoped to endpoint preferences: '+$endpointControlDirectory)
    Write-Output ('Desktop shortcut created: '+$desktopShortcut)
    Write-Output 'No APO endpoint was attached and no COM/Registry registration was changed.'
    Write-Output ('Launch with: "'+(Join-Path $target 'MicBridge.WebView2Prototype.exe')+'"')
} catch {
    if(Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    # If any first-install state initialization fails after publication, remove
    # only the installation directory published by this invocation so retry is safe.
    if($published -and (Test-Path -LiteralPath $target -PathType Container)) {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw
}
