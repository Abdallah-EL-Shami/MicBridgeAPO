$ErrorActionPreference = 'Stop'

function Test-MBIsElevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-MBIsElevated)) {
    throw 'HKLM ACL rollback integration test requires an elevated Windows process.'
}

$module = Join-Path $PSScriptRoot 'MicBridge.RegistryAclRollback.psm1'
Import-Module $module -Force -ErrorAction Stop

$subKey = 'SOFTWARE\MicBridgeAPO-ACL-Rollback-Test-' + [guid]::NewGuid().ToString('N')
$registryKey = $null
$originalSddl = $null
$created = $false

try {
    $registryKey = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey(
        $subKey,
        [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree
    )
    if (-not $registryKey) { throw 'Could not create isolated HKLM ACL fixture.' }
    $created = $true

    $sections = [System.Security.AccessControl.AccessControlSections]'Owner,Group,Access'
    $originalSecurity = $registryKey.GetAccessControl($sections)
    $originalSddl = $originalSecurity.GetSecurityDescriptorSddlForm($sections)
    if ([string]::IsNullOrWhiteSpace($originalSddl)) {
        throw 'Could not capture the original HKLM owner and DACL.'
    }
    $originalOwner = $originalSecurity.GetOwner([System.Security.Principal.SecurityIdentifier])
    if (-not $originalOwner) { throw 'The HKLM fixture has no readable owner SID.' }

    # Prime the production restore path. This enables and validates both
    # required privileges on this process token before the fixture is changed.
    Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -Sddl $originalSddl
    if (-not (Test-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -ExpectedSddl $originalSddl)) {
        throw 'Initial HKLM ACL round-trip did not preserve the captured descriptor.'
    }

    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $administratorsSid = New-Object Security.Principal.SecurityIdentifier(
        [Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid,
        $null
    )
    if ($originalOwner -eq $currentSid) {
        $alternateOwner = $administratorsSid
    } else {
        $alternateOwner = $currentSid
    }
    if ($alternateOwner -eq $originalOwner) {
        throw 'Could not select a distinct owner SID for the isolated HKLM fixture.'
    }

    # Change both owner and DACL, without denying the test identity access.
    $changedSecurity = $registryKey.GetAccessControl($sections)
    $changedSecurity.SetOwner($alternateOwner)
    $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
        $currentSid,
        [System.Security.AccessControl.RegistryRights]::ReadKey,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $changedSecurity.AddAccessRule($rule)
    $registryKey.SetAccessControl($changedSecurity)
    $registryKey.Close()
    $registryKey = $null

    $changedSddl = Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey
    if ([string]::IsNullOrWhiteSpace($changedSddl) -or $changedSddl -eq $originalSddl) {
        throw 'HKLM fixture mutation did not produce a distinct security descriptor.'
    }
    $changedSecurityCheck = New-Object System.Security.AccessControl.RegistrySecurity
    $changedSecurityCheck.SetSecurityDescriptorSddlForm($changedSddl)
    $changedOwner = $changedSecurityCheck.GetOwner([Security.Principal.SecurityIdentifier])
    if ($changedOwner -eq $originalOwner) {
        throw 'HKLM fixture owner mutation did not take effect.'
    }

    Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -Sddl $originalSddl
    $restoredSddl = Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey
    if (-not (Test-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -ExpectedSddl $originalSddl)) {
        throw ("HKLM ACL restore did not reproduce original owner and DACL. Expected=[{0}] Actual=[{1}]" -f $originalSddl,$restoredSddl)
    }

    $restoredSecurity = New-Object System.Security.AccessControl.RegistrySecurity
    $restoredSecurity.SetSecurityDescriptorSddlForm($restoredSddl)
    $restoredOwner = $restoredSecurity.GetOwner([Security.Principal.SecurityIdentifier])
    if ($restoredOwner -ne $originalOwner) {
        throw ("HKLM owner mismatch after restore. Expected={0} Actual={1}" -f $originalOwner.Value,$restoredOwner.Value)
    }

    # A second restore must remain exact and must not damage the key.
    Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -Sddl $originalSddl
    if (-not (Test-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -ExpectedSddl $originalSddl)) {
        throw 'HKLM ACL restore is not idempotent.'
    }

    Write-Host 'PASS: real HKLM ACL integration test restored the original owner and DACL, verified exact SDDL, and passed idempotency.'
}
finally {
    if ($registryKey) { $registryKey.Close() }
    if ($created) {
        try {
            # Restore the original descriptor before deletion so cleanup does
            # not depend on the mutated owner or DACL.
            if ($originalSddl) {
                Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $subKey -Sddl $originalSddl
            }
        } catch {
            Write-Warning ("Could not restore fixture ACL during cleanup: {0}" -f $_.Exception.Message)
        }
        try {
            $parent = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE',$true)
            if ($parent) {
                $parent.DeleteSubKeyTree(($subKey -replace '^SOFTWARE\\',''),$false)
                $parent.Close()
            }
        } catch {
            Write-Warning ("Could not remove isolated HKLM ACL fixture [{0}]: {1}" -f $subKey,$_.Exception.Message)
        }
    }
}
