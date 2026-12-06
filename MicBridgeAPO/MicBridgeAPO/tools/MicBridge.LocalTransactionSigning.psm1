Set-StrictMode -Version Latest

$script:MBLocalKeyProvider = [Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider
$script:MBLocalKeyNamePattern = '^MicBridgeAPO\.InstallTransaction\.[A-Fa-f0-9]{32}$'

function Test-MBLocalTransactionKeyNotFoundException {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [Security.Cryptography.CryptographicException] -and $current.HResult -eq -2146893802) { return $true }
        $current = $current.InnerException
    }
    return $false
}

function Get-MBLocalTransactionKeyFilePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$KeyName)
    if ($KeyName -notmatch $script:MBLocalKeyNamePattern) { throw 'Local transaction key name is invalid.' }
    $key = [Security.Cryptography.CngKey]::Open($KeyName,$script:MBLocalKeyProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
    try {
        $uniqueName = [string]$key.UniqueName
        $keyDirectory = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'Microsoft\Crypto\Keys'))
        if ([string]::IsNullOrWhiteSpace($uniqueName) -or $uniqueName.Length -gt 255 -or
            [IO.Path]::IsPathRooted($uniqueName) -or
            [IO.Path]::GetFileName($uniqueName) -cne $uniqueName -or
            $uniqueName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $uniqueName -eq '.' -or $uniqueName -eq '..') {
            throw 'CNG provider returned an invalid machine-key file identity.'
        }
        $path = [IO.Path]::GetFullPath((Join-Path $keyDirectory $uniqueName))
        if ([IO.Path]::GetDirectoryName($path) -ine $keyDirectory) {
            throw 'CNG machine-key identity escaped the protected key directory.'
        }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Machine CNG key file is missing.' }
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Machine CNG key file cannot be a reparse point.' }
        return $path
    } finally { $key.Dispose() }
}

function Set-MBLocalTransactionKeyAcl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$KeyFilePath)
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true,$false)
    $system = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
    $admins = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
    foreach ($sid in @($system,$admins)) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid,
            [Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $KeyFilePath -AclObject $acl -ErrorAction Stop
    Test-MBLocalTransactionKeyAcl -KeyFilePath $KeyFilePath
}

function Test-MBLocalTransactionKeyAcl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$KeyFilePath)
    $acl = Get-Acl -LiteralPath $KeyFilePath -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected) { throw 'Machine CNG key file still inherits access rules.' }
    $allowed = @('S-1-5-18','S-1-5-32-544')
    foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $rule.IdentityReference.Value -notin $allowed) {
            throw ('Machine CNG key file grants access to an unexpected principal: ' + $rule.IdentityReference.Value)
        }
        if ($rule.IsInherited) { throw 'Machine CNG key file contains an inherited access rule.' }
    }
    foreach ($sid in $allowed) {
        $found = @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) |
            Where-Object { $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $_.IdentityReference.Value -eq $sid })
        if ($found.Count -ne 1 -or (($found[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -ne [Security.AccessControl.FileSystemRights]::FullControl)) {
            throw ('Machine CNG key file is missing the required restricted FullControl rule: ' + $sid)
        }
    }
    return $true
}

function New-MBLocalTransactionSigningKey {
    [CmdletBinding()]
    param([string]$KeyName = 'MicBridgeAPO.InstallTransaction.00000000000000000000000000000000')
    if ($KeyName -notmatch $script:MBLocalKeyNamePattern) { throw 'Local transaction key name is invalid.' }
    $existing = $null
    try {
        $existing = [Security.Cryptography.CngKey]::Open($KeyName,$script:MBLocalKeyProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
        throw 'Local transaction signing key already exists; refusing to replace it.'
    } catch {
        # Windows PowerShell may wrap CNG Open failures in MethodInvocationException.
        # Only nested NTE_BAD_KEYSET is treated as a missing key.
        if (-not (Test-MBLocalTransactionKeyNotFoundException -Exception $_.Exception)) { throw }
    } finally { if ($null -ne $existing) { $existing.Dispose() } }

    $creation = New-Object Security.Cryptography.CngKeyCreationParameters
    $creation.Provider = $script:MBLocalKeyProvider
    $creation.KeyUsage = [Security.Cryptography.CngKeyUsages]::Signing
    $creation.ExportPolicy = [Security.Cryptography.CngExportPolicies]::None
    $creation.KeyCreationOptions = [Security.Cryptography.CngKeyCreationOptions]::MachineKey
    $length = [BitConverter]::GetBytes([int]3072)
    [void]$creation.Parameters.Add((New-Object Security.Cryptography.CngProperty('Length',$length,[Security.Cryptography.CngPropertyOptions]::None)))
    $key = $null
    try {
        $key = [Security.Cryptography.CngKey]::Create([Security.Cryptography.CngAlgorithm]::Rsa,$KeyName,$creation)
        $keyFile = Get-MBLocalTransactionKeyFilePath -KeyName $KeyName
        Set-MBLocalTransactionKeyAcl -KeyFilePath $keyFile | Out-Null
        [pscustomobject]@{
            Created=$true
            KeyName=$KeyName
            Provider='Microsoft Software Key Storage Provider'
            KeyScope='Machine'
            KeyAlgorithm='RSA-3072'
            ExportPolicy='None'
            KeyFileAclVerified=$true
            ProtectionBoundary='Ordinary non-elevated users; local administrators and SYSTEM are outside the guarantee'
            ExternalTrustRequired=$false
        }
    } catch {
        if ($null -ne $key) { try { $key.Delete() } catch {} }
        throw
    } finally { if ($null -ne $key) { $key.Dispose() } }
}

function Initialize-MBLocalTransactionSigningKey {
    [CmdletBinding()]
    param([string]$KeyName = 'MicBridgeAPO.InstallTransaction.00000000000000000000000000000000')
    if ($KeyName -notmatch $script:MBLocalKeyNamePattern) { throw 'Local transaction key name is invalid.' }
    try {
        $status = Get-MBLocalTransactionSigningKeyStatus -KeyName $KeyName
        return [pscustomobject]@{Created=$false;Exists=$true;KeyName=$status.KeyName;KeySize=$status.KeySize;Algorithm=$status.Algorithm;ExportPolicy=$status.ExportPolicy;KeyFileAclVerified=$status.KeyFileAclVerified;IsReadOnly=$true}
    } catch {
        # Access denied, provider failures and corruption remain fail-closed.
        if (-not (Test-MBLocalTransactionKeyNotFoundException -Exception $_.Exception)) { throw }
    }
    return New-MBLocalTransactionSigningKey -KeyName $KeyName
}

function Get-MBLocalTransactionSigningKeyStatus {
    [CmdletBinding()]
    param([string]$KeyName = 'MicBridgeAPO.InstallTransaction.00000000000000000000000000000000')
    if ($KeyName -notmatch $script:MBLocalKeyNamePattern) { throw 'Local transaction key name is invalid.' }
    $key = [Security.Cryptography.CngKey]::Open($KeyName,$script:MBLocalKeyProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
    try {
        $keyFile = Get-MBLocalTransactionKeyFilePath -KeyName $KeyName
        Test-MBLocalTransactionKeyAcl -KeyFilePath $keyFile | Out-Null
        if ($key.Algorithm.Algorithm -ne 'RSA' -or $key.KeySize -lt 3072 -or
            ($key.ExportPolicy -band [Security.Cryptography.CngExportPolicies]::AllowPlaintextExport) -ne 0 -or
            ($key.ExportPolicy -band [Security.Cryptography.CngExportPolicies]::AllowExport) -ne 0) {
            throw 'Local transaction signing key algorithm, size, or export policy is unsafe.'
        }
        [pscustomobject]@{Exists=$true;KeyName=$KeyName;KeySize=$key.KeySize;Algorithm='RSA';ExportPolicy='None';KeyFileAclVerified=$true;IsReadOnly=$true}
    } finally { $key.Dispose() }
}

function Sign-MBLocalTransactionEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PayloadPath,
        [string]$KeyName = 'MicBridgeAPO.InstallTransaction.00000000000000000000000000000000'
    )
    $item = Get-Item -LiteralPath $PayloadPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Transaction evidence payload must be a regular non-reparse-point file.' }
    if ($item.Length -lt 1 -or $item.Length -gt 16777216) { throw 'Transaction evidence payload size is outside the supported 1-byte to 16-MiB range.' }
    $keyFile = Get-MBLocalTransactionKeyFilePath -KeyName $KeyName
    Test-MBLocalTransactionKeyAcl -KeyFilePath $keyFile | Out-Null
    $key = [Security.Cryptography.CngKey]::Open($KeyName,$script:MBLocalKeyProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
    $bytes = [IO.File]::ReadAllBytes($item.FullName)
    $rsa = $null
    try {
        if ($key.KeySize -lt 3072 -or $key.Algorithm.Algorithm -ne 'RSA' -or $key.ExportPolicy -ne [Security.Cryptography.CngExportPolicies]::None) {
            throw 'Local transaction signing key does not meet the required RSA-3072 non-exportable policy.'
        }
        $rsa = New-Object Security.Cryptography.RSACng($key)
        $signature = $rsa.SignData($bytes,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') } finally { $sha.Dispose() }
        [pscustomobject]@{
            SchemaVersion=1
            Algorithm='RSA-SHA256-PKCS1'
            KeyName=$KeyName
            PayloadSha256=$digest
            SignatureBase64=[Convert]::ToBase64String($signature)
            CreatedUtc=[DateTime]::UtcNow.ToString('o')
            ExternalTrustRequired=$false
            AdministratorResistant=$false
        }
        [Array]::Clear($signature,0,$signature.Length)
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($null -ne $rsa) { $rsa.Dispose() }
        $key.Dispose()
    }
}

function Test-MBLocalTransactionEvidenceSignature {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PayloadPath,
        [Parameter(Mandatory)][psobject]$SignatureEvidence
    )
    if ([int]$SignatureEvidence.SchemaVersion -ne 1 -or $SignatureEvidence.Algorithm -cne 'RSA-SHA256-PKCS1' -or
        [string]::IsNullOrWhiteSpace([string]$SignatureEvidence.KeyName) -or
        [string]$SignatureEvidence.PayloadSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        [string]::IsNullOrWhiteSpace([string]$SignatureEvidence.SignatureBase64)) {
        throw 'Local transaction signature evidence schema is invalid.'
    }
    $item = Get-Item -LiteralPath $PayloadPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Transaction evidence payload must be a regular non-reparse-point file.' }
    if ($item.Length -lt 1 -or $item.Length -gt 16777216) { throw 'Transaction evidence payload size is outside the supported 1-byte to 16-MiB range.' }
    $keyName = [string]$SignatureEvidence.KeyName
    $keyFile = Get-MBLocalTransactionKeyFilePath -KeyName $keyName
    Test-MBLocalTransactionKeyAcl -KeyFilePath $keyFile | Out-Null
    $key = [Security.Cryptography.CngKey]::Open($keyName,$script:MBLocalKeyProvider,[Security.Cryptography.CngKeyOpenOptions]::MachineKey)
    $bytes = [IO.File]::ReadAllBytes($item.FullName)
    $rsa = $null
    $signature = $null
    try {
        if ($key.KeySize -lt 3072 -or $key.Algorithm.Algorithm -ne 'RSA' -or $key.ExportPolicy -ne [Security.Cryptography.CngExportPolicies]::None) {
            throw 'Local transaction verification key does not meet the required RSA-3072 non-exportable policy.'
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') } finally { $sha.Dispose() }
        if (-not $digest.Equals([string]$SignatureEvidence.PayloadSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Transaction evidence payload digest does not match its signature record.'
        }
        try { $signature = [Convert]::FromBase64String([string]$SignatureEvidence.SignatureBase64) } catch { throw 'Transaction evidence signature encoding is invalid.' }
        $rsa = New-Object Security.Cryptography.RSACng($key)
        $valid = $rsa.VerifyData($bytes,$signature,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        if (-not $valid) { throw 'Transaction evidence signature verification failed.' }
        [pscustomobject]@{Valid=$true;IsReadOnly=$true;KeyName=$keyName;PayloadSha256=$digest;Algorithm='RSA-SHA256-PKCS1';AdministratorResistant=$false;ExternalTrustRequired=$false}
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($signature) { [Array]::Clear($signature,0,$signature.Length) }
        if ($null -ne $rsa) { $rsa.Dispose() }
        $key.Dispose()
    }
}

Export-ModuleMember -Function New-MBLocalTransactionSigningKey,Initialize-MBLocalTransactionSigningKey,Get-MBLocalTransactionSigningKeyStatus,Sign-MBLocalTransactionEvidence,Test-MBLocalTransactionEvidenceSignature
