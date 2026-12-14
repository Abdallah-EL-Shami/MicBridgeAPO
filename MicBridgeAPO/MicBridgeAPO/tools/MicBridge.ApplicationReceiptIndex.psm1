Set-StrictMode -Version Latest

function Get-MBApplicationReceiptIndexCanonicalPath {
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $root = [IO.Path]::GetPathRoot($full)
    if ([string]::Equals($full,$root,[StringComparison]::OrdinalIgnoreCase)) { return $root }
    return $full.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}

function ConvertTo-MBApplicationReceiptIndexRelativePath {
    param([Parameter(Mandatory)][string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath) -or [IO.Path]::IsPathRooted($RelativePath) -or
        $RelativePath.Contains(':') -or $RelativePath -match '(^|[\\/])\.?\.([\\/]|$)' -or
        $RelativePath -match '[\x00-\x1f]') {
        throw 'Application receipt index path is unsafe.'
    }
    $normalized = $RelativePath.Replace('\','/')
    $parts = @($normalized -split '/')
    if ($parts.Count -eq 0 -or @($parts | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw 'Application receipt index path is invalid.'
    }
    return ($parts -join '/')
}

function Get-MBApplicationReceiptIndexSha256 {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-','') }
    finally { $sha.Dispose() }
}

function Assert-MBApplicationReceiptIndexPath {
    param([Parameter(Mandatory)][string]$Path,[switch]$AllowMissingLeaf)
    $full = Get-MBApplicationReceiptIndexCanonicalPath -Path $Path
    $root = [IO.Path]::GetPathRoot($full)
    $cursor = $root
    $relative = $full.Substring($root.Length)
    foreach ($part in @($relative -split '[\\/]+' | Where-Object { $_ })) {
        $cursor = Join-Path $cursor $part
        if (-not (Test-Path -LiteralPath $cursor)) {
            if ($AllowMissingLeaf -and [string]::Equals($cursor,$full,[StringComparison]::OrdinalIgnoreCase)) { break }
            throw "Application receipt index path component is missing: $cursor"
        }
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Application receipt index path traverses a reparse point: $cursor"
        }
    }
    return $full
}

function Assert-MBApplicationReceiptIndexStoreRoot {
    param([Parameter(Mandatory)][string]$StoreRoot)
    $full = Assert-MBApplicationReceiptIndexPath -Path $StoreRoot
    $leaf = [IO.Path]::GetFileName($full)
    $parent = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($full))
    if (-not [string]::Equals($leaf,'ApplicationReceipts',[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($parent,'MicBridgeAPO',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Application receipt index store must be the dedicated MicBridgeAPO\\ApplicationReceipts directory; the legacy APO receipt root is never a valid store.'
    }
    return $full
}

function Initialize-MBApplicationReceiptIndexStore {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StoreRoot)

    $full = Get-MBApplicationReceiptIndexCanonicalPath -Path $StoreRoot
    $parent = [IO.Path]::GetDirectoryName($full)
    if ([string]::IsNullOrWhiteSpace($parent) -or
        -not [string]::Equals([IO.Path]::GetFileName($full),'ApplicationReceipts',[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([IO.Path]::GetFileName($parent),'MicBridgeAPO',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Application receipt index store must be the dedicated MicBridgeAPO\\ApplicationReceipts directory.'
    }
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        throw 'Application receipt index parent must already exist; initialization will not create or alter the APO data root.'
    }
    [void](Assert-MBApplicationReceiptIndexPath -Path $parent)
    if (-not (Test-Path -LiteralPath $full)) {
        [void][IO.Directory]::CreateDirectory($full)
    }
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if (-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Application receipt index store must be a regular directory, not a reparse point.'
    }
    [void](Assert-MBApplicationReceiptIndexStoreRoot -StoreRoot $full)
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $full -Directory)
    return [pscustomobject]@{Initialized=$true;StoreRoot=$full;LegacyApoDataPreserved=$true}
}

function Set-MBApplicationReceiptIndexPrivateAcl {
    param([Parameter(Mandatory)][string]$Path,[switch]$Directory)
    $full = Assert-MBApplicationReceiptIndexPath -Path $Path
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if ($null -eq $currentSid) { throw 'Could not determine current Windows identity for receipt index ACL.' }
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $adminsSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $acl = Get-Acl -LiteralPath $full -ErrorAction Stop
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($entry in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($entry) }
    foreach ($sid in @($systemSid,$adminsSid,$currentSid)) {
        if ($Directory) {
            $inheritance = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
            $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,$inheritance,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
        } else {
            $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,[Security.AccessControl.AccessControlType]::Allow)
        }
        [void]$acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $full -AclObject $acl -ErrorAction Stop
    $verified = Get-Acl -LiteralPath $full -ErrorAction Stop
    if (-not $verified.AreAccessRulesProtected) { throw 'Application receipt index ACL inheritance could not be disabled.' }
    $allowed = @($systemSid.Value,$adminsSid.Value,$currentSid.Value)
    foreach ($entry in $verified.Access) {
        $entrySid = $entry.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($entry.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or $allowed -notcontains $entrySid) {
            throw 'Application receipt index ACL contains an unexpected principal or access rule.'
        }
    }
    return $true
}

function New-MBApplicationReceiptIndexPointerPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptRelativePath,
        [Parameter(Mandatory)][string]$ReceiptSha256,
        [Parameter(Mandatory)][guid]$ApplicationTransactionId,
        [Parameter(Mandatory)][guid]$ReleaseId,
        [Parameter(Mandatory)][long]$Generation
    )
    $relative = ConvertTo-MBApplicationReceiptIndexRelativePath -RelativePath $ReceiptRelativePath
    $expected = $ApplicationTransactionId.ToString('D') + '/receipt.bin'
    if ($ApplicationTransactionId -eq [guid]::Empty -or $ReleaseId -eq [guid]::Empty -or
        $Generation -lt 1 -or $ReceiptSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        -not $relative.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Application receipt index pointer identity or schema is invalid.'
    }
    return [pscustomobject][ordered]@{
        SchemaVersion=1
        ReceiptRelativePath=$relative
        ReceiptSha256=$ReceiptSha256.ToUpperInvariant()
        ApplicationTransactionId=$ApplicationTransactionId.ToString('D')
        ReleaseId=$ReleaseId.ToString('D')
        Generation=$Generation
    }
}

function Protect-MBApplicationReceiptIndexPointer {
    param([Parameter(Mandatory)][object]$Payload,[Parameter(Mandatory)][string]$PointerPath)
    if ($Payload.SchemaVersion -ne 1) { throw 'Unsupported application receipt index pointer schema.' }
    $json = ConvertTo-Json -InputObject $Payload -Depth 4 -Compress
    $plain = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $entropy = [Text.Encoding]::UTF8.GetBytes('MicBridgeAPO.ApplicationReceiptIndex.v1|' + (Get-MBApplicationReceiptIndexCanonicalPath -Path $PointerPath))
    try {
        Add-Type -AssemblyName System.Security -ErrorAction Stop
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        return ,$protected
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
    }
}

function Unprotect-MBApplicationReceiptIndexPointer {
    param([Parameter(Mandatory)][byte[]]$ProtectedBytes,[Parameter(Mandatory)][string]$PointerPath)
    $entropy = [Text.Encoding]::UTF8.GetBytes('MicBridgeAPO.ApplicationReceiptIndex.v1|' + (Get-MBApplicationReceiptIndexCanonicalPath -Path $PointerPath))
    $plain = $null
    try {
        Add-Type -AssemblyName System.Security -ErrorAction Stop
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($ProtectedBytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        $validated = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath ([string]$payload.ReceiptRelativePath) -ReceiptSha256 ([string]$payload.ReceiptSha256) -ApplicationTransactionId ([guid]$payload.ApplicationTransactionId) -ReleaseId ([guid]$payload.ReleaseId) -Generation ([long]$payload.Generation)
        $properties = @($payload.PSObject.Properties.Name | Sort-Object)
        $expectedProperties = @('ApplicationTransactionId','Generation','ReceiptRelativePath','ReceiptSha256','ReleaseId','SchemaVersion')
        if ($payload.SchemaVersion -ne 1 -or (Compare-Object $properties $expectedProperties)) { throw 'Application receipt index pointer contains unknown or missing fields.' }
        return $validated
    } finally {
        if ($null -ne $plain) { [Array]::Clear($plain,0,$plain.Length) }
        [Array]::Clear($entropy,0,$entropy.Length)
    }
}


function New-MBApplicationReceiptIndexSlot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StoreRoot,
        [guid]$ApplicationTransactionId = [guid]::NewGuid()
    )
    if ($ApplicationTransactionId -eq [guid]::Empty) {
        throw 'Application receipt index slot requires a non-empty transaction ID.'
    }
    $root = Assert-MBApplicationReceiptIndexStoreRoot -StoreRoot $StoreRoot
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $root -Directory)
    $directory = Join-Path $root $ApplicationTransactionId.ToString('D')
    $receiptPath = Join-Path $directory 'receipt.bin'
    if (Test-Path -LiteralPath $directory) {
        throw 'Application receipt transaction directory already exists; an existing slot will never be reused or overwritten.'
    }
    [void][IO.Directory]::CreateDirectory($directory)
    try {
        $item = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if (-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'New application receipt slot is not a regular directory.'
        }
        [void](Assert-MBApplicationReceiptIndexPath -Path $directory)
        [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $directory -Directory)
        $entries = @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop)
        if ($entries.Count -ne 0) {
            throw 'New application receipt slot is not empty; unexpected content will be preserved.'
        }
        return [pscustomobject]@{
            Created=$true
            StoreRoot=$root
            ApplicationTransactionId=$ApplicationTransactionId.ToString('D')
            ReceiptDirectory=$directory
            ReceiptPath=$receiptPath
            ReceiptRelativePath=$ApplicationTransactionId.ToString('D') + '/receipt.bin'
        }
    } catch {
        # Preserve the directory and any unexpected content as evidence.
        throw
    }
}

function Publish-MBApplicationReceiptIndexReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StoreRoot,
        [Parameter(Mandatory)][guid]$ApplicationTransactionId,
        [Parameter(Mandatory)][byte[]]$ReceiptBytes
    )
    if ($ApplicationTransactionId -eq [guid]::Empty -or $ReceiptBytes.Length -eq 0) {
        throw 'Application receipt publication identity or content is invalid.'
    }
    $root = Assert-MBApplicationReceiptIndexStoreRoot -StoreRoot $StoreRoot
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $root -Directory)
    $relative = $ApplicationTransactionId.ToString('D') + '/receipt.bin'
    $directory = Join-Path $root $ApplicationTransactionId.ToString('D')
    if (Test-Path -LiteralPath $directory) {
        throw 'Application receipt transaction directory already exists; immutable receipt will not be overwritten.'
    }
    [void][IO.Directory]::CreateDirectory($directory)
    [void](Assert-MBApplicationReceiptIndexPath -Path $directory)
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $directory -Directory)
    $receiptPath = Join-Path $directory 'receipt.bin'
    $stream = $null
    try {
        $stream = [IO.FileStream]::new($receiptPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $stream.Write($ReceiptBytes,0,$ReceiptBytes.Length)
        $stream.Flush($true)
        $stream.Dispose()
        $stream = $null
        [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $receiptPath)
        $written = [IO.File]::ReadAllBytes($receiptPath)
        try {
            $hash = Get-MBApplicationReceiptIndexSha256 -Bytes $written
            if ($written.Length -ne $ReceiptBytes.Length) { throw 'Published application receipt length verification failed.' }
        } finally { [Array]::Clear($written,0,$written.Length) }
        return [pscustomobject]@{
            Published=$true
            ReceiptRelativePath=$relative
            ReceiptPath=$receiptPath
            ReceiptSha256=$hash
            ApplicationTransactionId=$ApplicationTransactionId.ToString('D')
        }
    } catch {
        # Keep any created bytes as evidence; never overwrite or silently delete a partial receipt.
        throw
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Enter-MBApplicationReceiptIndexWriterLock {
    param([Parameter(Mandatory)][string]$StoreRoot,[int]$TimeoutSeconds=30)
    if ($TimeoutSeconds -lt 1 -or $TimeoutSeconds -gt 300) { throw 'Application receipt index lock timeout is outside the permitted range.' }
    $lockPath = Join-Path $StoreRoot '.active.pointer.lock'
    if (Test-Path -LiteralPath $lockPath) {
        [void](Assert-MBApplicationReceiptIndexPath -Path $lockPath)
    }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $lock = [IO.FileStream]::new($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
            return $lock
        } catch [IO.IOException] {
            Start-Sleep -Milliseconds 50
        }
    }
    throw 'Timed out waiting for the exclusive application receipt index writer lock.'
}

function Write-MBApplicationReceiptIndexPointer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StoreRoot,
        [Parameter(Mandatory)][object]$Payload,
        [ValidateRange(1,300)][int]$LockTimeoutSeconds=30
    )
    $expectedProperties = @('ApplicationTransactionId','Generation','ReceiptRelativePath','ReceiptSha256','ReleaseId','SchemaVersion')
    $providedProperties = @($Payload.PSObject.Properties.Name | Sort-Object)
    if (Compare-Object $providedProperties $expectedProperties) {
        throw 'Application receipt index pointer payload contains unknown or missing fields.'
    }
    $Payload = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath ([string]$Payload.ReceiptRelativePath) -ReceiptSha256 ([string]$Payload.ReceiptSha256) -ApplicationTransactionId ([guid]$Payload.ApplicationTransactionId) -ReleaseId ([guid]$Payload.ReleaseId) -Generation ([long]$Payload.Generation)
    $root = Assert-MBApplicationReceiptIndexStoreRoot -StoreRoot $StoreRoot
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $root -Directory)
    $lock = Enter-MBApplicationReceiptIndexWriterLock -StoreRoot $root -TimeoutSeconds $LockTimeoutSeconds
    try {
        # Preserve crash-recovery evidence and block writes until it is inspected.
        $recoveryArtifacts = @(Get-ChildItem -LiteralPath $root -Force -File -ErrorAction Stop |
            Where-Object { $_.Name.EndsWith('.tmp',[StringComparison]::OrdinalIgnoreCase) -or $_.Name.EndsWith('.bak',[StringComparison]::OrdinalIgnoreCase) } |
            Where-Object { $_.Name.StartsWith('.active.pointer.',[StringComparison]::OrdinalIgnoreCase) })
        if ($recoveryArtifacts.Count -gt 0) {
            throw 'Application receipt index has orphaned pointer recovery artifacts; automatic overwrite is blocked.'
        }
        $pointerPath = Join-Path $root 'active.pointer'
        $receiptRelative = ConvertTo-MBApplicationReceiptIndexRelativePath -RelativePath ([string]$Payload.ReceiptRelativePath)
        $receiptPath = Join-Path $root ($receiptRelative.Replace('/',[IO.Path]::DirectorySeparatorChar))
        [void](Assert-MBApplicationReceiptIndexPath -Path $receiptPath)
        $receiptBytes = [IO.File]::ReadAllBytes($receiptPath)
        try {
            $actualHash = Get-MBApplicationReceiptIndexSha256 -Bytes $receiptBytes
            if (-not $actualHash.Equals([string]$Payload.ReceiptSha256,[StringComparison]::OrdinalIgnoreCase)) {
                throw 'Application receipt index target digest does not match the receipt bytes.'
            }
        } finally { [Array]::Clear($receiptBytes,0,$receiptBytes.Length) }

        if (Test-Path -LiteralPath $pointerPath -PathType Leaf) {
            [void](Assert-MBApplicationReceiptIndexPath -Path $pointerPath)
            $currentBytes = [IO.File]::ReadAllBytes($pointerPath)
            try { $current = Unprotect-MBApplicationReceiptIndexPointer -ProtectedBytes $currentBytes -PointerPath $pointerPath }
            finally { [Array]::Clear($currentBytes,0,$currentBytes.Length) }
            if ([long]$Payload.Generation -le [long]$current.Generation) {
                throw 'Application receipt index generation must advance monotonically.'
            }
        } elseif (Test-Path -LiteralPath $pointerPath) {
            throw 'Application receipt index pointer path is not a regular file.'
        }

        $protected = Protect-MBApplicationReceiptIndexPointer -Payload $Payload -PointerPath $pointerPath
        $tempPath = Join-Path $root ('.active.pointer.' + [guid]::NewGuid().ToString('N') + '.tmp')
        $stream = $null
        try {
            $stream = [IO.FileStream]::new($tempPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $stream.Write($protected,0,$protected.Length)
            $stream.Flush($true)
            $stream.Dispose()
            $stream = $null
            [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $tempPath)
            if (Test-Path -LiteralPath $pointerPath -PathType Leaf) {
                $backupPath = Join-Path $root ('.active.pointer.' + [guid]::NewGuid().ToString('N') + '.bak')
                try {
                    [IO.File]::Replace($tempPath,$pointerPath,$backupPath,$true)
                    if (Test-Path -LiteralPath $backupPath -PathType Leaf) {
                        try {
                            Remove-Item -LiteralPath $backupPath -Force -ErrorAction Stop
                        } catch {
                            # File.Replace has already committed the new pointer. Report that
                            # durable fact instead of throwing and inviting a caller to roll back
                            # application files against a newly published receipt pointer.
                            return [pscustomobject]@{
                                Published=$true
                                PointerPath=$pointerPath
                                Generation=[long]$Payload.Generation
                                RecoveryCleanupPending=$true
                                RecoveryArtifactPath=$backupPath
                                ActiveReceiptSelectionBlocked=$true
                                RequiresRecoveryBeforeNextUpdate=$true
                            }
                        }
                    }
                    if (Test-Path -LiteralPath $backupPath -PathType Leaf) {
                        return [pscustomobject]@{
                            Published=$true
                            PointerPath=$pointerPath
                            Generation=[long]$Payload.Generation
                            RecoveryCleanupPending=$true
                            RecoveryArtifactPath=$backupPath
                            ActiveReceiptSelectionBlocked=$true
                            RequiresRecoveryBeforeNextUpdate=$true
                        }
                    }
                } finally {
                    if (Test-Path -LiteralPath $backupPath -PathType Leaf) {
                        # Preserve a replacement backup if cleanup fails; never risk deleting recovery evidence.
                    }
                }
            } else {
                [IO.File]::Move($tempPath,$pointerPath)
            }
            return [pscustomobject]@{
                Published=$true
                PointerPath=$pointerPath
                Generation=[long]$Payload.Generation
                RecoveryCleanupPending=$false
                RecoveryArtifactPath=$null
                ActiveReceiptSelectionBlocked=$false
                RequiresRecoveryBeforeNextUpdate=$false
            }
        } finally {
            if ($null -ne $stream) { $stream.Dispose() }
            if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
            [Array]::Clear($protected,0,$protected.Length)
        }
    } finally {
        if ($null -ne $lock) { $lock.Dispose() }
    }
}


function Get-MBApplicationReceiptIndexActiveReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StoreRoot)

    $root = Assert-MBApplicationReceiptIndexStoreRoot -StoreRoot $StoreRoot
    $pointerPath = Join-Path $root 'active.pointer'
    if (-not (Test-Path -LiteralPath $pointerPath -PathType Leaf)) {
        throw 'No authenticated active application receipt pointer exists; no receipt can be selected.'
    }
    [void](Assert-MBApplicationReceiptIndexPath -Path $pointerPath)

    $recoveryArtifacts = @(Get-ChildItem -LiteralPath $root -Force -File -ErrorAction Stop |
        Where-Object { $_.Name -match '^\.active\.pointer\..+\.(tmp|bak)$' })
    if ($recoveryArtifacts.Count -gt 0) {
        throw 'Application receipt selection is blocked by orphaned pointer recovery artifacts.'
    }

    $protected = [IO.File]::ReadAllBytes($pointerPath)
    try {
        $payload = Unprotect-MBApplicationReceiptIndexPointer -ProtectedBytes $protected -PointerPath $pointerPath
    } finally {
        [Array]::Clear($protected,0,$protected.Length)
    }

    $relative = ConvertTo-MBApplicationReceiptIndexRelativePath -RelativePath ([string]$payload.ReceiptRelativePath)
    $expectedRelative = ([guid]$payload.ApplicationTransactionId).ToString('D') + '/receipt.bin'
    if (-not $relative.Equals($expectedRelative,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Authenticated application receipt pointer path does not match its transaction identity.'
    }
    $receiptPath = Join-Path $root ($relative.Replace('/',[IO.Path]::DirectorySeparatorChar))
    $receiptPath = Assert-MBApplicationReceiptIndexPath -Path $receiptPath
    $rootPrefix = $root.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $receiptPath.StartsWith($rootPrefix,[StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) {
        throw 'Active application receipt path is missing or escapes the dedicated receipt store.'
    }

    $receiptBytes = [IO.File]::ReadAllBytes($receiptPath)
    try {
        $actualHash = Get-MBApplicationReceiptIndexSha256 -Bytes $receiptBytes
        if (-not [string]::Equals($actualHash,[string]$payload.ReceiptSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Active application receipt digest does not match its authenticated pointer.'
        }
        return [pscustomobject]@{
            Found=$true
            ReceiptPath=$receiptPath
            ReceiptBytes=$receiptBytes
            ReceiptSha256=$actualHash
            ApplicationTransactionId=[string]$payload.ApplicationTransactionId
            ReleaseId=[string]$payload.ReleaseId
            Generation=[long]$payload.Generation
            ReceiptSemanticVerificationRequired=$true
            OwnershipProven=$false
            IsExecutionAuthorized=$false
        }
    } catch {
        [Array]::Clear($receiptBytes,0,$receiptBytes.Length)
        throw
    }
}

Export-ModuleMember -Function Initialize-MBApplicationReceiptIndexStore,New-MBApplicationReceiptIndexSlot,Set-MBApplicationReceiptIndexPrivateAcl,Get-MBApplicationReceiptIndexCanonicalPath,ConvertTo-MBApplicationReceiptIndexRelativePath,New-MBApplicationReceiptIndexPointerPayload,Protect-MBApplicationReceiptIndexPointer,Unprotect-MBApplicationReceiptIndexPointer,Publish-MBApplicationReceiptIndexReceipt,Write-MBApplicationReceiptIndexPointer,Get-MBApplicationReceiptIndexActiveReceipt
