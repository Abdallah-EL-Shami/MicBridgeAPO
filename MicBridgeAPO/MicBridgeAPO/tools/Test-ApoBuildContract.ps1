param(
    [Parameter(Mandatory=$true)]
    [string]$DllPath
)
$ErrorActionPreference = 'Stop'
$dll = (Resolve-Path -LiteralPath $DllPath).Path
if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) { throw "APO DLL not found: $dll" }

$programFilesX86 = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFilesX86)
$vswhere = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw 'vswhere.exe not found; cannot verify PE imports.' }
$vsInstall = (& $vswhere -latest -products '*' -property installationPath | Select-Object -First 1)
if ([string]::IsNullOrWhiteSpace($vsInstall)) { throw 'Visual Studio installation was not found.' }
$dumpbinCandidates = @(Get-ChildItem -LiteralPath (Join-Path $vsInstall 'VC\Tools\MSVC') -Filter dumpbin.exe -Recurse -ErrorAction Stop |
    Where-Object { $_.FullName -match '\\Hostx64\\x64\\dumpbin\.exe$' } |
    Sort-Object FullName -Descending)
if ($dumpbinCandidates.Count -eq 0) { throw 'x64 dumpbin.exe was not found.' }
$dumpbin = $dumpbinCandidates[0].FullName
$dependencies = (& $dumpbin /nologo /dependents $dll 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) { throw "dumpbin /dependents failed: $dependencies" }
if ($dependencies -notmatch '(?i) VCRUNTIME140\.dll') { throw 'APO does not import VCRUNTIME140.dll; expected dynamic MSVC CRT (/MD).' }
if ($dependencies -notmatch '(?i) VCRUNTIME140_1\.dll') { throw 'APO does not import VCRUNTIME140_1.dll; expected the complete dynamic MSVC runtime dependency set.' }
if ($dependencies -notmatch '(?i) MSVCP140\.dll') { throw 'APO does not import MSVCP140.dll; expected dynamic C++ runtime (/MD).' }
if ($dependencies -notmatch '(?i)(api-ms-win-crt-|ucrtbase\.dll)') { throw 'APO does not show a Universal CRT import.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MBPeResourceCheck {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr LoadLibraryExW(string fileName, IntPtr file, uint flags);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern IntPtr FindResourceW(IntPtr module, IntPtr name, IntPtr type);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool FreeLibrary(IntPtr module);
}
'@
# Load as a data/image resource so DllMain and dependency loading are not executed.
$module = [MBPeResourceCheck]::LoadLibraryExW($dll, [IntPtr]::Zero, 0x22)
if ($module -eq [IntPtr]::Zero) { throw "Could not inspect APO PE resources; Win32 error $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
try {
    $manifest = [MBPeResourceCheck]::FindResourceW($module, [IntPtr]::new(2), [IntPtr]::new(24))
    if ($manifest -ne [IntPtr]::Zero) { throw 'APO DLL still contains RT_MANIFEST resource ID 2; /MANIFEST:NO was not effective.' }
} finally {
    [void][MBPeResourceCheck]::FreeLibrary($module)
}
Write-Host 'PASS: APO has no embedded RT_MANIFEST resource.'
Write-Host 'PASS: APO imports VCRUNTIME140, VCRUNTIME140_1, MSVCP140 and Universal CRT API sets.'
Write-Host $dependencies
