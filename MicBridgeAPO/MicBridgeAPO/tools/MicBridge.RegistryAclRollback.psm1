Set-StrictMode -Version Latest

function Get-MBRegistryBaseKey([ValidateSet('HKCU','HKLM')][string]$Hive) {
    if ($Hive -eq 'HKCU') { return [Microsoft.Win32.Registry]::CurrentUser }
    return [Microsoft.Win32.Registry]::LocalMachine
}

function Assert-MBRegistrySubKeyPath([string]$SubKeyPath) {
    if ([string]::IsNullOrWhiteSpace($SubKeyPath) -or
        $SubKeyPath.StartsWith('\') -or $SubKeyPath.EndsWith('\') -or
        $SubKeyPath -match '(^|\\)\.\.?($|\\)' -or $SubKeyPath -match '[:/]') {
        throw 'Registry subkey path is not a safe relative path.'
    }
}

# Enable the privileges needed to restore both the original registry owner and
# DACL. AdjustTokenPrivileges can return success while assigning none of the
# requested privileges, so ERROR_NOT_ALL_ASSIGNED must be treated as failure.
function Enable-MBRegistryRestorePrivileges {
    if (-not ('MicBridge.RegistryAclPrivilege' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace MicBridge
{
public static class RegistryAclPrivilege
{
    private const UInt32 TOKEN_ADJUST_PRIVILEGES = 0x0020;
    private const UInt32 TOKEN_QUERY = 0x0008;
    private const UInt32 SE_PRIVILEGE_ENABLED = 0x00000002;
    private const Int32 ERROR_NOT_ALL_ASSIGNED = 1300;

    [StructLayout(LayoutKind.Sequential)]
    private struct LUID
    {
        public UInt32 LowPart;
        public Int32 HighPart;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LUID_AND_ATTRIBUTES
    {
        public LUID Luid;
        public UInt32 Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TOKEN_PRIVILEGES_ONE
    {
        public UInt32 PrivilegeCount;
        public LUID_AND_ATTRIBUTES Privileges;
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, UInt32 access, out IntPtr token);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "LookupPrivilegeValueW")]
    private static extern bool LookupPrivilegeValue(string systemName, string name, out LUID luid);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll,
        ref TOKEN_PRIVILEGES_ONE newState, UInt32 bufferLength, IntPtr previousState, IntPtr returnLength);

    public static void EnableRequired(string privilegeName)
    {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, out token))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenProcessToken failed.");

        try
        {
            LUID luid;
            if (!LookupPrivilegeValue(null, privilegeName, out luid))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "LookupPrivilegeValue failed for " + privilegeName + ".");

            TOKEN_PRIVILEGES_ONE privileges = new TOKEN_PRIVILEGES_ONE();
            privileges.PrivilegeCount = 1;
            privileges.Privileges.Luid = luid;
            privileges.Privileges.Attributes = SE_PRIVILEGE_ENABLED;

            if (!AdjustTokenPrivileges(token, false, ref privileges, 0, IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "AdjustTokenPrivileges failed for " + privilegeName + ".");

            Int32 error = Marshal.GetLastWin32Error();
            if (error == ERROR_NOT_ALL_ASSIGNED)
                throw new Win32Exception(error, "The process token does not contain required privilege " + privilegeName + ".");
            if (error != 0)
                throw new Win32Exception(error, "Could not enable required privilege " + privilegeName + ".");
        }
        finally
        {
            CloseHandle(token);
        }
    }
}
}
'@ -ErrorAction Stop
    }
    [MicBridge.RegistryAclPrivilege]::EnableRequired('SeTakeOwnershipPrivilege')
    [MicBridge.RegistryAclPrivilege]::EnableRequired('SeRestorePrivilege')
}

function Get-MBRegistryAclSddl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('HKCU','HKLM')][string]$Hive,
        [Parameter(Mandatory)][string]$SubKeyPath
    )
    Assert-MBRegistrySubKeyPath $SubKeyPath
    $base = Get-MBRegistryBaseKey $Hive
    $key = $base.OpenSubKey($SubKeyPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree,[System.Security.AccessControl.RegistryRights]::ReadPermissions)
    if (-not $key) { return $null }
    try {
        $sections = [System.Security.AccessControl.AccessControlSections]'Owner,Group,Access'
        $security = $key.GetAccessControl($sections)
        return $security.GetSecurityDescriptorSddlForm($sections)
    } finally { $key.Close() }
}

function Restore-MBRegistryAclSddl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('HKCU','HKLM')][string]$Hive,
        [Parameter(Mandatory)][string]$SubKeyPath,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Sddl
    )
    Assert-MBRegistrySubKeyPath $SubKeyPath

    # Full installer rollback invokes this module directly, not install.ps1's
    # local Restore-Sddl wrapper. Keep the privilege requirement at the point
    # of use so every HKLM recovery path is covered. HKCU fixtures remain
    # unprivileged and continue to exercise the same ACL round-trip behavior.
    if ($Hive -eq 'HKLM') {
        Enable-MBRegistryRestorePrivileges
    }

    $base = Get-MBRegistryBaseKey $Hive
    $rights = [System.Security.AccessControl.RegistryRights]'TakeOwnership,ChangePermissions'
    $key = $base.OpenSubKey($SubKeyPath,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,$rights)
    if (-not $key) { throw "Registry key does not exist: $Hive\$SubKeyPath" }
    try {
        $security = New-Object System.Security.AccessControl.RegistrySecurity
        $security.SetSecurityDescriptorSddlForm($Sddl)
        $key.SetAccessControl($security)
    } finally { $key.Close() }
}

function Test-MBRegistryAclSddl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('HKCU','HKLM')][string]$Hive,
        [Parameter(Mandatory)][string]$SubKeyPath,
        [Parameter(Mandatory)][AllowNull()][string]$ExpectedSddl
    )
    $actual = Get-MBRegistryAclSddl -Hive $Hive -SubKeyPath $SubKeyPath
    if ($null -eq $ExpectedSddl) { return ($null -eq $actual) }
    # Windows may add the SDDL D:AI control marker when it materializes
    # inherited registry ACEs. AI is descriptor bookkeeping; compare the
    # owner/group and the complete ACE sequence without treating that marker
    # alone as an ACL change.
    $normalize = {
        param([string]$value)
        return $value.Replace('D:AI(', 'D:(')
    }
    $expectedCanonical = & $normalize ([string]$ExpectedSddl)
    $actualCanonical = & $normalize ([string]$actual)
    return [string]::Equals($actualCanonical,$expectedCanonical,[StringComparison]::Ordinal)
}

Export-ModuleMember -Function Get-MBRegistryAclSddl,Restore-MBRegistryAclSddl,Test-MBRegistryAclSddl
