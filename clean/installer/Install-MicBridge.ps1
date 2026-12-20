[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PackageRoot,
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'MicBridgeAPO')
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
if(Test-Path -LiteralPath $target) { throw 'MicBridgeAPO is already installed; use Update-MicBridge.ps1 for an existing installation.' }
$allowed=@('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1','Install-MicBridge.ps1','Uninstall-MicBridge.ps1')
$files=@(Get-ChildItem -LiteralPath $source -File -Recurse -Force -ErrorAction Stop)
if($files.Count -ne $allowed.Count) { throw 'First-install package must contain exactly six approved files.' }
foreach($file in $files) {
    if(($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse point: '+$file.FullName) }
    $relative=$file.FullName.Substring($source.Length).TrimStart('\\')
    if($relative.Contains('\\') -or $allowed -notcontains $relative) { throw ('Unexpected package file: '+$relative) }
}
foreach($name in $allowed) {
    if(@($files | Where-Object { [string]::Equals($_.Name,$name,[StringComparison]::OrdinalIgnoreCase) }).Count -ne 1) {
        throw ('Package is missing or duplicates '+$name)
    }
}
foreach($dir in @(Get-ChildItem -LiteralPath $source -Directory -Recurse -Force)) {
    if(($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Package contains a reparse directory: '+$dir.FullName) }
}
$parent=Split-Path -Parent $target
$stage=Join-Path $parent ('.MicBridgeAPO-install-stage-'+[guid]::NewGuid().ToString('N'))
$published=$false
try {
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    foreach($file in $files) {
        $destination=Join-Path $stage $file.Name
        Copy-Item -LiteralPath $file.FullName -Destination $destination -ErrorAction Stop
        if((Get-Item -LiteralPath $destination).Length -ne $file.Length) { throw ('Staging verification failed: '+$file.Name) }
    }
    # Publish only after the complete six-file payload has been staged and verified.
    [IO.Directory]::Move($stage,$target)
    $published=$true

    # Preserve legacy first-install defaults; never overwrite user-edited files.
    $productData=Join-Path $env:ProgramData 'MicBridgeAPO'
    if(-not (Test-Path -LiteralPath $productData -PathType Container)) {
        New-Item -ItemType Directory -Path $productData -Force -ErrorAction Stop | Out-Null
    }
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

    # Seed the UI's initial status view on first install only. The APO owns
    # subsequent runtime updates and atomically replaces this file when loaded.
    $statusFile=Join-Path $productData 'status.txt'
    if(-not (Test-Path -LiteralPath $statusFile -PathType Leaf)) {
        $statusTimestamp=[DateTime]::UtcNow.ToFileTimeUtc()
        $statusDefaults=@"
ts=$statusTimestamp
state=WAITING_FOR_APO
endpointId=UNAVAILABLE
bridgeStartCode=0
wet=0
wetAvailable=0
wetPercent=0
dryPercent=0
bufMs=0
blockMs=0
rate=0
ch=0
tx=0
rx=0
underruns=0
bind=0
processCalls=0
processFrames=0
rxAgeMs=18446744073709551615
sendErrors=0
invalidCalls=0
processRejectCode=0
rejectConnection=0
rejectBufferInvalid=0
rejectBufferFlags=0
rejectNullBuffer=0
rejectFrameCapacity=0
rejectDecode=0
rejectEncode=0
sendDrops=0
receiveDrops=0
apoReady=0
inputReady=0
sendReady=0
connected=0
"@
        [IO.File]::WriteAllText($statusFile,$statusDefaults,[Text.Encoding]::ASCII)
    }

    Write-Output 'MicBridgeAPO first installation completed.'
    Write-Output 'Legacy MicBridge.ini, control.ini, and initial status defaults created only when absent.'
    Write-Output 'No APO endpoint was attached and no COM/Registry registration was changed.'
    Write-Output ('Launch with: powershell.exe -NoProfile -File "'+(Join-Path $target 'MicBridgeDeviceManager.ps1')+'"')
} catch {
    if(Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    # If any first-install state initialization fails after publication, remove
    # only the installation directory published by this invocation so retry is safe.
    if($published -and (Test-Path -LiteralPath $target -PathType Container)) {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw
}
