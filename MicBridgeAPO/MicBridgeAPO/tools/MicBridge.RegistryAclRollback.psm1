Set-StrictMode -Version Latest

# Checked privilege activation shared by installer and durable rollback.
if (-not ('MicBridge.Security.TokenPrivilegeEnabler' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace MicBridge.Security {
 public static class TokenPrivilegeEnabler {
  const UInt32 TOKEN_QUERY=0x8, TOKEN_ADJUST_PRIVILEGES=0x20, SE_PRIVILEGE_ENABLED=2;
  const Int32 ERROR_NOT_ALL_ASSIGNED=1300;
  [StructLayout(LayoutKind.Sequential)] struct LUID { public UInt32 LowPart; public Int32 HighPart; }
  [StructLayout(LayoutKind.Sequential)] struct LUID_AND_ATTRIBUTES { public LUID Luid; public UInt32 Attributes; }
  [StructLayout(LayoutKind.Sequential)] struct TOKEN_PRIVILEGES { public UInt32 PrivilegeCount; public LUID_AND_ATTRIBUTES Privileges; }
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll",SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)] static extern bool CloseHandle(IntPtr h);
  [DllImport("advapi32.dll",SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)] static extern bool OpenProcessToken(IntPtr p,UInt32 a,out IntPtr t);
  [DllImport("advapi32.dll",CharSet=CharSet.Unicode,SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)] static extern bool LookupPrivilegeValue(string s,string n,out LUID l);
  [DllImport("advapi32.dll",SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)] static extern bool AdjustTokenPrivileges(IntPtr t,bool d,ref TOKEN_PRIVILEGES n,UInt32 len,IntPtr prev,IntPtr ret);
  public static void Enable(string name) {
   IntPtr token=IntPtr.Zero;
   if(!OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY|TOKEN_ADJUST_PRIVILEGES,out token))
    throw new Win32Exception(Marshal.GetLastWin32Error(),"OpenProcessToken failed for "+name);
   try {
    LUID luid;
    if(!LookupPrivilegeValue(null,name,out luid)) throw new Win32Exception(Marshal.GetLastWin32Error(),"LookupPrivilegeValue failed for "+name);
    TOKEN_PRIVILEGES p=new TOKEN_PRIVILEGES(); p.PrivilegeCount=1; p.Privileges.Luid=luid; p.Privileges.Attributes=SE_PRIVILEGE_ENABLED;
    bool ok=AdjustTokenPrivileges(token,false,ref p,0,IntPtr.Zero,IntPtr.Zero);
    int error=Marshal.GetLastWin32Error();
    if(!ok) throw new Win32Exception(error,"AdjustTokenPrivileges failed for "+name);
    if(error==ERROR_NOT_ALL_ASSIGNED) throw new InvalidOperationException("Required token privilege is not assigned: "+name+" (1300).");
    if(error!=0) throw new Win32Exception(error,"AdjustTokenPrivileges reported an error for "+name);
   } finally { if(token!=IntPtr.Zero) CloseHandle(token); }
  }
 }
}
'@ -Language CSharp -ErrorAction Stop
}
function Enable-MBRegistryAclRestorePrivileges {
 [CmdletBinding()] param()
 [MicBridge.Security.TokenPrivilegeEnabler]::Enable('SeTakeOwnershipPrivilege')
 [MicBridge.Security.TokenPrivilegeEnabler]::Enable('SeRestorePrivilege')
}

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
    # HKCU fixture restores are user-owned and must remain testable without admin token privileges.
    # The protected machine-wide endpoint ACLs restored by the installer require both privileges.
    if ($Hive -eq 'HKLM') { Enable-MBRegistryAclRestorePrivileges }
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

Export-ModuleMember -Function Enable-MBRegistryAclRestorePrivileges,Get-MBRegistryAclSddl,Restore-MBRegistryAclSddl,Test-MBRegistryAclSddl
