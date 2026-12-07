Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallReceiptSignature.psm1') -Force

function Get-MBReceiptCanonicalPath {
    param([Parameter(Mandatory)][string]$Path)
    [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}

function Get-MBReceiptEntropy {
    param([Parameter(Mandatory)][string]$ReceiptPath)
    $canonical = Get-MBReceiptCanonicalPath -Path $ReceiptPath
    $bytes = [Text.Encoding]::UTF8.GetBytes("MicBridgeAPO.InstallReceipt.v1|$canonical")
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return ,$sha.ComputeHash($bytes) } finally { $sha.Dispose() }
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Test-MBReceiptRegularFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Label)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw "$Label must be a regular non-reparse-point file."
    }
    return [IO.Path]::GetFullPath($Path)
}

function Set-MBReceiptRestrictedAcl {
    param([Parameter(Mandatory)][string]$Path)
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
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
    $actual = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $actual.AreAccessRulesProtected) { throw 'Receipt ACL inheritance remains enabled.' }
    $allowed = @('S-1-5-18','S-1-5-32-544')
    $rules = @($actual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    foreach ($entry in $rules) {
        if ($entry.IsInherited -or $entry.IdentityReference.Value -notin $allowed -or
            $entry.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) {
            throw 'Receipt ACL contains an unexpected principal, inherited rule, or deny rule.'
        }
    }
    foreach ($sid in $allowed) {
        $match = @($rules | Where-Object {
            $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $_.IdentityReference.Value -eq $sid
        })
        if ($match.Count -ne 1 -or
            (($match[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -ne [Security.AccessControl.FileSystemRights]::FullControl)) {
            throw ('Receipt ACL is missing a required FullControl rule: ' + $sid)
        }
    }
}

function New-MBInstallTransactionReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$ProductVersion,
        [Parameter(Mandatory)][string]$ReleaseManifestSha256,
        [Parameter(Mandatory)][string]$SignerThumbprint,
        [Parameter(Mandatory)][object[]]$InstalledFiles,
        [Parameter(Mandatory)][guid]$ReleaseManifestTransactionId,
        [guid]$TransactionId = [guid]::Empty,
        [string]$BaselineEvidenceSha256,
        [string]$CompositeBaselineEvidenceSha256,
        [string]$EndpointStateEvidenceSha256,
        [string]$PostInstallStateEvidenceSha256,
        [guid]$EndpointDeviceId = [guid]::Empty,
        [string]$MutationJournalSha256,
        [guid]$PreviousReceiptTransactionId = [guid]::Empty,
        [string]$PreviousReceiptSha256,
        [switch]$RequireDetachedSignature
    )
    Add-Type -AssemblyName System.Security
    $receiptFull = Get-MBReceiptCanonicalPath -Path $ReceiptPath
    $rootItem = Get-Item -LiteralPath $InstallRoot -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Install root must be a real directory, not a reparse point.'
    }
    $root = Get-MBReceiptCanonicalPath -Path $InstallRoot
    if ([IO.Path]::GetPathRoot($receiptFull) -ne [IO.Path]::GetPathRoot($root)) {
        # Receipt and install files may reside on different volumes; this is informational only.
    }
    if ($ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Release manifest SHA-256 is invalid.' }
    if ($SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Signer thumbprint is invalid.' }
    if ([string]::IsNullOrWhiteSpace($ProductVersion)) { throw 'Product version is required.' }
    if ($InstalledFiles.Count -lt 1) { throw 'At least one installed file is required.' }
    if ($BaselineEvidenceSha256 -and $BaselineEvidenceSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Baseline evidence SHA-256 is invalid.' }
    if ($CompositeBaselineEvidenceSha256 -and $CompositeBaselineEvidenceSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Composite baseline evidence SHA-256 is invalid.' }
    if ($EndpointStateEvidenceSha256 -and $EndpointStateEvidenceSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Endpoint state evidence SHA-256 is invalid.' }
    if ($PostInstallStateEvidenceSha256 -and $PostInstallStateEvidenceSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Post-install state evidence SHA-256 is invalid.' }
    $hasJournalBinding = -not [string]::IsNullOrWhiteSpace($MutationJournalSha256)
    $hasEndpointBinding = ($EndpointDeviceId -ne [guid]::Empty)
    if ($hasJournalBinding -ne $hasEndpointBinding) { throw 'Mutation journal digest and endpoint identity must be supplied together.' }
    if ($hasJournalBinding -and $MutationJournalSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Mutation journal SHA-256 is invalid.' }
    if ($RequireDetachedSignature -and -not $hasJournalBinding) { throw 'A signed schema 7 receipt requires endpoint identity and mutation journal binding.' }
    $hasPreviousReceiptBinding = ($PreviousReceiptTransactionId -ne [guid]::Empty)
    $hasPreviousReceiptDigest = -not [string]::IsNullOrWhiteSpace($PreviousReceiptSha256)
    if ($hasPreviousReceiptBinding -ne $hasPreviousReceiptDigest) { throw 'Previous receipt transaction identity and digest must be supplied together.' }
    if ($hasPreviousReceiptBinding -and (-not $RequireDetachedSignature -or -not $hasJournalBinding)) { throw 'A predecessor-linked receipt must require a detached signature and endpoint mutation journal binding.' }
    if ($hasPreviousReceiptDigest -and $PreviousReceiptSha256 -notmatch '^[A-Fa-f0-9]{64}

    $records = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $InstalledFiles) {
        $relative = [string]$record.RelativePath
        $expected = [string]$record.Sha256
        if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
            $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
            $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Installed-file receipt contains an unsafe path or invalid SHA-256.' }
        $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Installed-file receipt path escapes the install root.'
        }
        if (-not $seen.Add($full)) { throw 'Installed-file receipt contains a duplicate path.' }
        $cursor = $root
        $parts = $relative -split '[\\/]'
        for ($i=0; $i -lt $parts.Count; $i++) {
            $cursor = Join-Path $cursor $parts[$i]
            $entry = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Installed-file receipt path traverses a reparse point: $relative" }
            if ($i -lt ($parts.Count-1) -and -not $entry.PSIsContainer) { throw "Installed-file parent is not a directory: $relative" }
            if ($i -eq ($parts.Count-1) -and $entry.PSIsContainer) { throw "Installed-file record resolves to a directory: $relative" }
        }
        $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed-file hash does not match receipt input: $relative" }
        $records.Add([pscustomobject]@{RelativePath=$relative.Replace('\','/');Sha256=$actual})
    }

    $parent = Split-Path -Parent $receiptFull
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Receipt parent directory must already exist.' }
    $parentItem = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Receipt parent directory cannot be a reparse point.' }
    if (Test-Path -LiteralPath $receiptFull) { throw 'An install transaction receipt already exists; refusing to overwrite history.' }

    if ($ReleaseManifestTransactionId -eq [guid]::Empty) { throw 'Signed release manifest transaction ID is required.' }
    if ($TransactionId -eq [guid]::Empty) { $TransactionId = [guid]::NewGuid() }
    $payload = [ordered]@{
        SchemaVersion=$(if ($hasPreviousReceiptBinding) { 8 } elseif ($RequireDetachedSignature) { 7 } elseif ($hasJournalBinding) { 6 } else { 5 })
        DetachedSignatureRequired=[bool]$RequireDetachedSignature
        ProductId='MicBridgeAPO'
        TransactionId=$TransactionId.ToString()
        ReleaseManifestTransactionId=$ReleaseManifestTransactionId.ToString()
        ProductVersion=$ProductVersion
        ReleaseManifestSha256=$ReleaseManifestSha256.ToUpperInvariant()
        SignerThumbprint=$SignerThumbprint.ToUpperInvariant()
        InstallRoot=$root
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        BaselineEvidenceSha256=$(if ($BaselineEvidenceSha256) { $BaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        CompositeBaselineEvidenceSha256=$(if ($CompositeBaselineEvidenceSha256) { $CompositeBaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointStateEvidenceSha256=$(if ($EndpointStateEvidenceSha256) { $EndpointStateEvidenceSha256.ToUpperInvariant() } else { $null })
        PostInstallStateEvidenceSha256=$(if ($PostInstallStateEvidenceSha256) { $PostInstallStateEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointDeviceId=$(if ($hasEndpointBinding) { $EndpointDeviceId.ToString('D') } else { $null })
        MutationJournalSha256=$(if ($hasJournalBinding) { $MutationJournalSha256.ToUpperInvariant() } else { $null })
        PreviousReceiptTransactionId=$(if ($hasPreviousReceiptBinding) { $PreviousReceiptTransactionId.ToString('D') } else { $null })
        PreviousReceiptSha256=$(if ($hasPreviousReceiptDigest) { $PreviousReceiptSha256.ToUpperInvariant() } else { $null })
        InstalledFiles=@($records.ToArray())
    }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress
    $plain = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($receiptFull) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $stream.Write($protected,0,$protected.Length);$stream.Flush($true) } finally { $stream.Dispose() }
        Set-MBReceiptRestrictedAcl -Path $temp
        [IO.File]::Move($temp,$receiptFull)
        Set-MBReceiptRestrictedAcl -Path $receiptFull
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{
        Created=$true
        TransactionId=$payload.TransactionId
        ReleaseManifestTransactionId=$payload.ReleaseManifestTransactionId
        ReceiptPath=$receiptFull
        ReceiptProtection='DPAPI-LocalMachine'
        InstalledFileCount=$records.Count
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Machine-bound tamper-evident installation record. It is not a release signature, does not prove pre-install baseline ownership, and does not authorize cleanup.'
    }
}

function Test-MBInstallTransactionReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ReceiptPath,[switch]$VerifyInstalledFiles)
    Add-Type -AssemblyName System.Security
    $receiptFull = Test-MBReceiptRegularFile -Path $ReceiptPath -Label 'Install transaction receipt'
    $bytes = [IO.File]::ReadAllBytes($receiptFull)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        $transaction = [guid]::Empty
        $releaseManifestTransaction = [guid]::Empty
        if ($payload.SchemaVersion -notin @(2,3,4,5,6,7,8) -or $payload.ProductId -ne 'MicBridgeAPO' -or
            -not [guid]::TryParse([string]$payload.TransactionId,[ref]$transaction) -or $transaction -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$payload.ReleaseManifestTransactionId,[ref]$releaseManifestTransaction) -or $releaseManifestTransaction -eq [guid]::Empty -or
            [string]$payload.ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            [string]$payload.SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Install transaction receipt schema or identity is invalid.' }
        $detachedSignatureVerified = $false
        if ($payload.SchemaVersion -ge 7) {
            if ($payload.DetachedSignatureRequired -ne $true) { throw 'Schema 7 receipt must explicitly require a detached local signature.' }
            $signatureCheck = Test-MBInstallReceiptDetachedSignature -ReceiptPath $receiptFull
            if (-not $signatureCheck.Valid) { throw 'Required detached local receipt signature did not verify.' }
            $detachedSignatureVerified = $true
        } elseif ($payload.PSObject.Properties['DetachedSignatureRequired'] -and $payload.DetachedSignatureRequired -eq $true) {
            throw 'Receipt declares a detached signature requirement without using the signed receipt schema.'
        }
        $compositeDigest = $null
        if ($payload.SchemaVersion -ge 3) {
            $compositeDigest = [string]$payload.CompositeBaselineEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($compositeDigest) -and $compositeDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Composite baseline evidence SHA-256 is invalid.' }
        }
        $endpointStateDigest = $null
        if ($payload.SchemaVersion -ge 4) {
            $endpointStateDigest = [string]$payload.EndpointStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($endpointStateDigest) -and $endpointStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Endpoint state evidence SHA-256 is invalid.' }
        }
        $postInstallStateDigest = $null
        if ($payload.SchemaVersion -ge 5) {
            $postInstallStateDigest = [string]$payload.PostInstallStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($postInstallStateDigest) -and $postInstallStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Post-install state evidence SHA-256 is invalid.' }
        }
        $endpointDeviceId = $null
        $mutationJournalDigest = $null
        if ($payload.SchemaVersion -ge 6) {
            $parsedEndpointDeviceId = [guid]::Empty
            $endpointDeviceId = [string]$payload.EndpointDeviceId
            $mutationJournalDigest = [string]$payload.MutationJournalSha256
            if (-not [guid]::TryParse($endpointDeviceId,[ref]$parsedEndpointDeviceId) -or $parsedEndpointDeviceId -eq [guid]::Empty -or
                $mutationJournalDigest -notmatch '^[A-Fa-f0-9]{64}$') {
                throw 'Install transaction receipt mutation journal binding is invalid.'
            }
            $endpointDeviceId = $parsedEndpointDeviceId.ToString('D')
        }
        $previousReceiptTransactionId = $null
        $previousReceiptSha256 = $null
        if ($payload.SchemaVersion -ge 8) {
            $parsedPreviousReceiptTransactionId = [guid]::Empty
            $previousReceiptTransactionId = [string]$payload.PreviousReceiptTransactionId
            $previousReceiptSha256 = [string]$payload.PreviousReceiptSha256
            if (-not [guid]::TryParse($previousReceiptTransactionId,[ref]$parsedPreviousReceiptTransactionId) -or
                $parsedPreviousReceiptTransactionId -eq [guid]::Empty -or
                $previousReceiptSha256 -notmatch '^[A-Fa-f0-9]{64}
        if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Receipt install root is missing or is a reparse point.' }
        $root = Get-MBReceiptCanonicalPath -Path ([string]$payload.InstallRoot)
        if (-not [string]::Equals($root,[string]$payload.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt install root is not canonical.' }
        $verified = [Collections.Generic.List[object]]::new()
        foreach ($record in @($payload.InstalledFiles)) {
            $relative = [string]$record.RelativePath
            $expected = [string]$record.Sha256
            if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
                $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
                $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Receipt contains an unsafe installed-file path or digest.' }
            $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt installed-file path escapes install root.' }
            if ($VerifyInstalledFiles) {
                $cursor=$root
                foreach ($part in ($relative -split '[\\/]')) {
                    $cursor=Join-Path $cursor $part
                    $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Receipt file path traverses a reparse point: $relative" }
                }
                $actual=(Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
                if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed file no longer matches its transaction receipt: $relative" }
            }
            $verified.Add([pscustomobject]@{RelativePath=$relative;Sha256=$expected})
        }
        [pscustomobject]@{
            IsReadOnly=$true
            ReceiptIntegrityVerified=$true
            MachineBound=$true
            InstalledFilesVerified=[bool]$VerifyInstalledFiles
            TransactionId=$transaction.ToString()
            ReleaseManifestTransactionId=$releaseManifestTransaction.ToString()
            ProductVersion=[string]$payload.ProductVersion
            ReleaseManifestSha256=[string]$payload.ReleaseManifestSha256
            BaselineEvidenceSha256=[string]$payload.BaselineEvidenceSha256
            CompositeBaselineEvidenceSha256=$compositeDigest
            EndpointStateEvidenceSha256=$endpointStateDigest
            PostInstallStateEvidenceSha256=$postInstallStateDigest
            EndpointDeviceId=$endpointDeviceId
            MutationJournalSha256=$mutationJournalDigest
            PreviousReceiptTransactionId=$previousReceiptTransactionId
            PreviousReceiptSha256=$previousReceiptSha256
            ReceiptSchemaVersion=[int]$payload.SchemaVersion
            DetachedSignatureRequired=([bool]($payload.SchemaVersion -ge 7))
            DetachedSignatureVerified=$detachedSignatureVerified
            SignerThumbprint=[string]$payload.SignerThumbprint
            InstallRoot=$root
            InstalledFiles=@($verified.ToArray())
            OwnershipProven=$false
            ComOwnershipProven=$false
            IsExecutionAuthorized=$false
            Note='DPAPI integrity and machine binding verified. This receipt is not a release signature, not proof of the historical Windows baseline, and not authorization to mutate shared resources.'
        }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}


function Get-MBInstallReceiptSupersessionEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [Parameter(Mandatory)][string]$InstallLogPath,
        [Parameter(Mandatory)][string]$UpgradeLogPath
    )
    # Historical logs are correlation evidence, not cryptographic proof by themselves.
    # Both receipts are DPAPI/machine-bound verified; the replacement's installed
    # files are re-hashed, and signer/root/transaction/path/timeline must all agree.
    $receiptById = @{}
    foreach ($path in @($ReceiptPaths)) {
        $fullPath = [IO.Path]::GetFullPath($path)
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $fullPath
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification during supersession analysis: $fullPath"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptById.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptById[$id] = [pscustomobject]@{ Path=$fullPath; Check=$check }
    }
    if (-not (Test-Path -LiteralPath $InstallLogPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $UpgradeLogPath -PathType Leaf)) { return @() }

    $timePattern = '^(?<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) \[INFO\] '
    $upgradeEvents = [Collections.Generic.List[object]]::new()
    foreach ($line in [IO.File]::ReadLines($UpgradeLogPath)) {
        if ($line -match ($timePattern + "Current installer receipt verified\. TransactionId='(?<id>[0-9a-fA-F-]{36})'; Version='(?<version>[^']+)'\.")) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventVersion = [string]$Matches.version
            $eventTimeText = [string]$Matches.time
            if (-not $receiptById.ContainsKey($eventId)) { continue }
            $eventTime = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $upgradeEvents.Add([pscustomobject]@{ Time=$eventTime; Id=$eventId; Version=$eventVersion })
        }
    }

    $installEvents = [Collections.Generic.List[object]]::new()
    $installLines = [IO.File]::ReadAllLines($InstallLogPath)
    for ($i=0; $i -lt $installLines.Length; $i++) {
        if ($installLines[$i] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation provenance receipt created and verified\. TransactionId=''(?<id>[0-9a-fA-F-]{36})''; Receipt=''(?<path>[^'']+)''\.')) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventPath = [string]$Matches.path
            $eventTimeText = [string]$Matches.time
            $createdAt = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $successAt = $null
            for ($j=$i+1; $j -lt [Math]::Min($installLines.Length,$i+8); $j++) {
                if ($installLines[$j] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation completed successfully\.')) {
                    $successTimeText = [string]$Matches.time
                    $successAt = [DateTime]::ParseExact($successTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
                    break
                }
                if ($installLines[$j] -match ($timePattern + '.*Installation failed:')) { break }
            }
            if ($null -ne $successAt -and $successAt -ge $createdAt -and $receiptById.ContainsKey($eventId)) {
                $expectedPath = [IO.Path]::GetFullPath($receiptById[$eventId].Path)
                $loggedPath = [IO.Path]::GetFullPath($eventPath)
                if ([string]::Equals($expectedPath,$loggedPath,[StringComparison]::OrdinalIgnoreCase)) {
                    $installEvents.Add([pscustomobject]@{ Time=$createdAt; SuccessTime=$successAt; Id=$eventId; Path=$loggedPath })
                }
            }
        }
    }

    $edges = [Collections.Generic.List[object]]::new()
    $edgeKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($prior in $upgradeEvents) {
        $old = $receiptById[$prior.Id].Check
        if (-not [string]::Equals([string]$old.ProductVersion,$prior.Version,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $nextEvents = @($installEvents | Where-Object { $_.Time -gt $prior.Time -and $_.Id -ne $prior.Id } | Sort-Object Time)
        if ($nextEvents.Count -eq 0) { continue }
        $next = $nextEvents[0]
        $new = Test-MBInstallTransactionReceipt -ReceiptPath $next.Path -VerifyInstalledFiles
        if (-not $new.ReceiptIntegrityVerified -or -not $new.MachineBound -or -not $new.InstalledFilesVerified) { continue }
        if (-not [string]::Equals([string]$old.InstallRoot,[string]$new.InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$old.SignerThumbprint,[string]$new.SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = $prior.Id + '>' + $next.Id
        if (-not $edgeKeys.Add($key)) { continue }
        $edges.Add([pscustomobject]@{
            PreviousTransactionId=$prior.Id
            ReplacementTransactionId=$next.Id
            PreviousVersion=[string]$old.ProductVersion
            ReplacementVersion=[string]$new.ProductVersion
            UpgradeVerifiedAtUtc=$prior.Time
            ReplacementInstalledAtUtc=$next.Time
            ReplacementInstallCompletedAtUtc=$next.SuccessTime
            EvidenceKind='VerifiedReceiptsAndCorrelatedSuccessfulInstallLogs'
            CryptographicLogProof=$false
        })
    }
    return @($edges.ToArray())
}

function Select-MBActiveInstallTransactionReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [string[]]$CompletedRollbackTransactionIds = @(),
        [string]$InstallLogPath,
        [string]$UpgradeLogPath
    )
    $completed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($identity in @($CompletedRollbackTransactionIds)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$identity,[ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'Completed rollback inventory contains an invalid transaction identity.'
        }
        [void]$completed.Add($parsed.ToString('D'))
    }
    if (($InstallLogPath -and -not $UpgradeLogPath) -or ($UpgradeLogPath -and -not $InstallLogPath)) {
        throw 'Both install and upgrade log paths are required for historical supersession correlation.'
    }
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $receiptChecks = @{}
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptChecks.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptChecks[$id] = $check
    }
    $supersessionEvidence = @()
    if ($InstallLogPath -and $UpgradeLogPath) {
        $supersessionEvidence = @(Get-MBInstallReceiptSupersessionEvidence -ReceiptPaths @($receiptItems | ForEach-Object { $_.FullName }) -InstallLogPath $InstallLogPath -UpgradeLogPath $UpgradeLogPath)
    }
    $superseded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $replacementById = @{}
    foreach ($edge in $supersessionEvidence) {
        $previous = [guid]::Empty; $replacement = [guid]::Empty
        if (-not [guid]::TryParse([string]$edge.PreviousTransactionId,[ref]$previous) -or $previous -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$edge.ReplacementTransactionId,[ref]$replacement) -or $replacement -eq [guid]::Empty -or
            $previous -eq $replacement) {
            throw 'Supersession evidence contains an invalid or self-referential transaction identity.'
        }
        $previousId=$previous.ToString('D'); $replacementId=$replacement.ToString('D')
        if (-not $receiptChecks.ContainsKey($previousId) -or -not $receiptChecks.ContainsKey($replacementId)) {
            throw 'Supersession evidence references a receipt that is not present in the authenticated receipt inventory.'
        }
        if (-not [string]::Equals([string]$receiptChecks[$previousId].InstallRoot,[string]$receiptChecks[$replacementId].InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$receiptChecks[$previousId].SignerThumbprint,[string]$receiptChecks[$replacementId].SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Supersession evidence crosses an install root or release signer boundary.'
        }
        if ($completed.Contains($previousId) -or $completed.Contains($replacementId)) { continue }
        if ($replacementById.ContainsKey($previousId) -and $replacementById[$previousId] -ne $replacementId) {
            throw "Conflicting supersession replacements make receipt history ambiguous: $previousId"
        }
        [void]$superseded.Add($previousId)
        $replacementById[$previousId]=$replacementId
    }

    # Authenticate every receipt before classifying any candidate. A receipt
    # cannot be hidden by either rollback or supersession evidence if it is corrupt.
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $skipped = [Collections.Generic.List[object]]::new()
    $supersededItems = [Collections.Generic.List[object]]::new()
    $active = [Collections.Generic.List[object]]::new()
    $seenTransactions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $transactionId = [string]$check.TransactionId
        if (-not $seenTransactions.Add($transactionId)) {
            throw "Duplicate install receipt transaction identity is ambiguous: $transactionId"
        }
        if ($completed.Contains($transactionId)) {
            $skipped.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId; Reason='CompletedInstallRollback' })
        } elseif ($superseded.Contains($transactionId)) {
            $supersededItems.Add([pscustomobject]@{
                ReceiptPath=$receiptItem.FullName
                TransactionId=$transactionId
                ReplacementTransactionId=$replacementById[$transactionId]
                Reason='VerifiedSuccessfulUpgrade'
            })
        } else {
            $active.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId })
        }
    }
    if ($active.Count -gt 1) {
        $ids = @($active | ForEach-Object { $_.TransactionId }) -join ','
        throw "Multiple non-rolled-back install receipts are present; active selection is ambiguous: $ids"
    }
    if ($active.Count -eq 1) {
        return [pscustomobject]@{
            ActiveReceiptPath=$active[0].ReceiptPath
            ActiveTransactionId=$active[0].TransactionId
            SkippedRolledBackReceipts=@($skipped.ToArray())
            SupersededReceipts=@($supersededItems.ToArray())
            SelectionBasis='UniqueReceiptAfterVerifiedCompletedRollbacks'
        }
    }
    return [pscustomobject]@{
        ActiveReceiptPath=$null
        ActiveTransactionId=$null
        SkippedRolledBackReceipts=@($skipped.ToArray())
        SupersededReceipts=@($supersededItems.ToArray())
        SelectionBasis='NoNonRolledBackNonSupersededReceipts'
    }
}

Export-ModuleMember -Function New-MBInstallTransactionReceipt,Test-MBInstallTransactionReceipt,Get-MBInstallReceiptSupersessionEvidence,Select-MBActiveInstallTransactionReceipt
) { throw 'Previous receipt SHA-256 is invalid.' }

    $records = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $InstalledFiles) {
        $relative = [string]$record.RelativePath
        $expected = [string]$record.Sha256
        if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
            $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
            $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Installed-file receipt contains an unsafe path or invalid SHA-256.' }
        $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Installed-file receipt path escapes the install root.'
        }
        if (-not $seen.Add($full)) { throw 'Installed-file receipt contains a duplicate path.' }
        $cursor = $root
        $parts = $relative -split '[\\/]'
        for ($i=0; $i -lt $parts.Count; $i++) {
            $cursor = Join-Path $cursor $parts[$i]
            $entry = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Installed-file receipt path traverses a reparse point: $relative" }
            if ($i -lt ($parts.Count-1) -and -not $entry.PSIsContainer) { throw "Installed-file parent is not a directory: $relative" }
            if ($i -eq ($parts.Count-1) -and $entry.PSIsContainer) { throw "Installed-file record resolves to a directory: $relative" }
        }
        $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed-file hash does not match receipt input: $relative" }
        $records.Add([pscustomobject]@{RelativePath=$relative.Replace('\','/');Sha256=$actual})
    }

    $parent = Split-Path -Parent $receiptFull
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Receipt parent directory must already exist.' }
    $parentItem = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Receipt parent directory cannot be a reparse point.' }
    if (Test-Path -LiteralPath $receiptFull) { throw 'An install transaction receipt already exists; refusing to overwrite history.' }

    if ($ReleaseManifestTransactionId -eq [guid]::Empty) { throw 'Signed release manifest transaction ID is required.' }
    if ($TransactionId -eq [guid]::Empty) { $TransactionId = [guid]::NewGuid() }
    $payload = [ordered]@{
        SchemaVersion=$(if ($RequireDetachedSignature) { 7 } elseif ($hasJournalBinding) { 6 } else { 5 })
        DetachedSignatureRequired=[bool]$RequireDetachedSignature
        ProductId='MicBridgeAPO'
        TransactionId=$TransactionId.ToString()
        ReleaseManifestTransactionId=$ReleaseManifestTransactionId.ToString()
        ProductVersion=$ProductVersion
        ReleaseManifestSha256=$ReleaseManifestSha256.ToUpperInvariant()
        SignerThumbprint=$SignerThumbprint.ToUpperInvariant()
        InstallRoot=$root
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        BaselineEvidenceSha256=$(if ($BaselineEvidenceSha256) { $BaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        CompositeBaselineEvidenceSha256=$(if ($CompositeBaselineEvidenceSha256) { $CompositeBaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointStateEvidenceSha256=$(if ($EndpointStateEvidenceSha256) { $EndpointStateEvidenceSha256.ToUpperInvariant() } else { $null })
        PostInstallStateEvidenceSha256=$(if ($PostInstallStateEvidenceSha256) { $PostInstallStateEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointDeviceId=$(if ($hasEndpointBinding) { $EndpointDeviceId.ToString('D') } else { $null })
        MutationJournalSha256=$(if ($hasJournalBinding) { $MutationJournalSha256.ToUpperInvariant() } else { $null })
        InstalledFiles=@($records.ToArray())
    }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress
    $plain = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($receiptFull) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $stream.Write($protected,0,$protected.Length);$stream.Flush($true) } finally { $stream.Dispose() }
        Set-MBReceiptRestrictedAcl -Path $temp
        [IO.File]::Move($temp,$receiptFull)
        Set-MBReceiptRestrictedAcl -Path $receiptFull
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{
        Created=$true
        TransactionId=$payload.TransactionId
        ReleaseManifestTransactionId=$payload.ReleaseManifestTransactionId
        ReceiptPath=$receiptFull
        ReceiptProtection='DPAPI-LocalMachine'
        InstalledFileCount=$records.Count
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Machine-bound tamper-evident installation record. It is not a release signature, does not prove pre-install baseline ownership, and does not authorize cleanup.'
    }
}

function Test-MBInstallTransactionReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ReceiptPath,[switch]$VerifyInstalledFiles)
    Add-Type -AssemblyName System.Security
    $receiptFull = Test-MBReceiptRegularFile -Path $ReceiptPath -Label 'Install transaction receipt'
    $bytes = [IO.File]::ReadAllBytes($receiptFull)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        $transaction = [guid]::Empty
        $releaseManifestTransaction = [guid]::Empty
        if ($payload.SchemaVersion -notin @(2,3,4,5,6,7) -or $payload.ProductId -ne 'MicBridgeAPO' -or
            -not [guid]::TryParse([string]$payload.TransactionId,[ref]$transaction) -or $transaction -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$payload.ReleaseManifestTransactionId,[ref]$releaseManifestTransaction) -or $releaseManifestTransaction -eq [guid]::Empty -or
            [string]$payload.ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            [string]$payload.SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Install transaction receipt schema or identity is invalid.' }
        $detachedSignatureVerified = $false
        if ($payload.SchemaVersion -ge 7) {
            if ($payload.DetachedSignatureRequired -ne $true) { throw 'Schema 7 receipt must explicitly require a detached local signature.' }
            $signatureCheck = Test-MBInstallReceiptDetachedSignature -ReceiptPath $receiptFull
            if (-not $signatureCheck.Valid) { throw 'Required detached local receipt signature did not verify.' }
            $detachedSignatureVerified = $true
        } elseif ($payload.PSObject.Properties['DetachedSignatureRequired'] -and $payload.DetachedSignatureRequired -eq $true) {
            throw 'Receipt declares a detached signature requirement without using the signed receipt schema.'
        }
        $compositeDigest = $null
        if ($payload.SchemaVersion -ge 3) {
            $compositeDigest = [string]$payload.CompositeBaselineEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($compositeDigest) -and $compositeDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Composite baseline evidence SHA-256 is invalid.' }
        }
        $endpointStateDigest = $null
        if ($payload.SchemaVersion -ge 4) {
            $endpointStateDigest = [string]$payload.EndpointStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($endpointStateDigest) -and $endpointStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Endpoint state evidence SHA-256 is invalid.' }
        }
        $postInstallStateDigest = $null
        if ($payload.SchemaVersion -ge 5) {
            $postInstallStateDigest = [string]$payload.PostInstallStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($postInstallStateDigest) -and $postInstallStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Post-install state evidence SHA-256 is invalid.' }
        }
        $endpointDeviceId = $null
        $mutationJournalDigest = $null
        if ($payload.SchemaVersion -ge 6) {
            $parsedEndpointDeviceId = [guid]::Empty
            $endpointDeviceId = [string]$payload.EndpointDeviceId
            $mutationJournalDigest = [string]$payload.MutationJournalSha256
            if (-not [guid]::TryParse($endpointDeviceId,[ref]$parsedEndpointDeviceId) -or $parsedEndpointDeviceId -eq [guid]::Empty -or
                $mutationJournalDigest -notmatch '^[A-Fa-f0-9]{64}$') {
                throw 'Install transaction receipt mutation journal binding is invalid.'
            }
            $endpointDeviceId = $parsedEndpointDeviceId.ToString('D')
        }
        $rootItem = Get-Item -LiteralPath ([string]$payload.InstallRoot) -Force -ErrorAction Stop
        if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Receipt install root is missing or is a reparse point.' }
        $root = Get-MBReceiptCanonicalPath -Path ([string]$payload.InstallRoot)
        if (-not [string]::Equals($root,[string]$payload.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt install root is not canonical.' }
        $verified = [Collections.Generic.List[object]]::new()
        foreach ($record in @($payload.InstalledFiles)) {
            $relative = [string]$record.RelativePath
            $expected = [string]$record.Sha256
            if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
                $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
                $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Receipt contains an unsafe installed-file path or digest.' }
            $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt installed-file path escapes install root.' }
            if ($VerifyInstalledFiles) {
                $cursor=$root
                foreach ($part in ($relative -split '[\\/]')) {
                    $cursor=Join-Path $cursor $part
                    $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Receipt file path traverses a reparse point: $relative" }
                }
                $actual=(Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
                if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed file no longer matches its transaction receipt: $relative" }
            }
            $verified.Add([pscustomobject]@{RelativePath=$relative;Sha256=$expected})
        }
        [pscustomobject]@{
            IsReadOnly=$true
            ReceiptIntegrityVerified=$true
            MachineBound=$true
            InstalledFilesVerified=[bool]$VerifyInstalledFiles
            TransactionId=$transaction.ToString()
            ReleaseManifestTransactionId=$releaseManifestTransaction.ToString()
            ProductVersion=[string]$payload.ProductVersion
            ReleaseManifestSha256=[string]$payload.ReleaseManifestSha256
            BaselineEvidenceSha256=[string]$payload.BaselineEvidenceSha256
            CompositeBaselineEvidenceSha256=$compositeDigest
            EndpointStateEvidenceSha256=$endpointStateDigest
            PostInstallStateEvidenceSha256=$postInstallStateDigest
            EndpointDeviceId=$endpointDeviceId
            MutationJournalSha256=$mutationJournalDigest
            ReceiptSchemaVersion=[int]$payload.SchemaVersion
            DetachedSignatureRequired=([bool]($payload.SchemaVersion -ge 7))
            DetachedSignatureVerified=$detachedSignatureVerified
            SignerThumbprint=[string]$payload.SignerThumbprint
            InstallRoot=$root
            InstalledFiles=@($verified.ToArray())
            OwnershipProven=$false
            ComOwnershipProven=$false
            IsExecutionAuthorized=$false
            Note='DPAPI integrity and machine binding verified. This receipt is not a release signature, not proof of the historical Windows baseline, and not authorization to mutate shared resources.'
        }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}


function Get-MBInstallReceiptSupersessionEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [Parameter(Mandatory)][string]$InstallLogPath,
        [Parameter(Mandatory)][string]$UpgradeLogPath
    )
    # Historical logs are correlation evidence, not cryptographic proof by themselves.
    # Both receipts are DPAPI/machine-bound verified; the replacement's installed
    # files are re-hashed, and signer/root/transaction/path/timeline must all agree.
    $receiptById = @{}
    foreach ($path in @($ReceiptPaths)) {
        $fullPath = [IO.Path]::GetFullPath($path)
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $fullPath
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification during supersession analysis: $fullPath"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptById.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptById[$id] = [pscustomobject]@{ Path=$fullPath; Check=$check }
    }
    if (-not (Test-Path -LiteralPath $InstallLogPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $UpgradeLogPath -PathType Leaf)) { return @() }

    $timePattern = '^(?<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) \[INFO\] '
    $upgradeEvents = [Collections.Generic.List[object]]::new()
    foreach ($line in [IO.File]::ReadLines($UpgradeLogPath)) {
        if ($line -match ($timePattern + "Current installer receipt verified\. TransactionId='(?<id>[0-9a-fA-F-]{36})'; Version='(?<version>[^']+)'\.")) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventVersion = [string]$Matches.version
            $eventTimeText = [string]$Matches.time
            if (-not $receiptById.ContainsKey($eventId)) { continue }
            $eventTime = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $upgradeEvents.Add([pscustomobject]@{ Time=$eventTime; Id=$eventId; Version=$eventVersion })
        }
    }

    $installEvents = [Collections.Generic.List[object]]::new()
    $installLines = [IO.File]::ReadAllLines($InstallLogPath)
    for ($i=0; $i -lt $installLines.Length; $i++) {
        if ($installLines[$i] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation provenance receipt created and verified\. TransactionId=''(?<id>[0-9a-fA-F-]{36})''; Receipt=''(?<path>[^'']+)''\.')) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventPath = [string]$Matches.path
            $eventTimeText = [string]$Matches.time
            $createdAt = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $successAt = $null
            for ($j=$i+1; $j -lt [Math]::Min($installLines.Length,$i+8); $j++) {
                if ($installLines[$j] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation completed successfully\.')) {
                    $successTimeText = [string]$Matches.time
                    $successAt = [DateTime]::ParseExact($successTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
                    break
                }
                if ($installLines[$j] -match ($timePattern + '.*Installation failed:')) { break }
            }
            if ($null -ne $successAt -and $successAt -ge $createdAt -and $receiptById.ContainsKey($eventId)) {
                $expectedPath = [IO.Path]::GetFullPath($receiptById[$eventId].Path)
                $loggedPath = [IO.Path]::GetFullPath($eventPath)
                if ([string]::Equals($expectedPath,$loggedPath,[StringComparison]::OrdinalIgnoreCase)) {
                    $installEvents.Add([pscustomobject]@{ Time=$createdAt; SuccessTime=$successAt; Id=$eventId; Path=$loggedPath })
                }
            }
        }
    }

    $edges = [Collections.Generic.List[object]]::new()
    $edgeKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($prior in $upgradeEvents) {
        $old = $receiptById[$prior.Id].Check
        if (-not [string]::Equals([string]$old.ProductVersion,$prior.Version,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $nextEvents = @($installEvents | Where-Object { $_.Time -gt $prior.Time -and $_.Id -ne $prior.Id } | Sort-Object Time)
        if ($nextEvents.Count -eq 0) { continue }
        $next = $nextEvents[0]
        $new = Test-MBInstallTransactionReceipt -ReceiptPath $next.Path -VerifyInstalledFiles
        if (-not $new.ReceiptIntegrityVerified -or -not $new.MachineBound -or -not $new.InstalledFilesVerified) { continue }
        if (-not [string]::Equals([string]$old.InstallRoot,[string]$new.InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$old.SignerThumbprint,[string]$new.SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = $prior.Id + '>' + $next.Id
        if (-not $edgeKeys.Add($key)) { continue }
        $edges.Add([pscustomobject]@{
            PreviousTransactionId=$prior.Id
            ReplacementTransactionId=$next.Id
            PreviousVersion=[string]$old.ProductVersion
            ReplacementVersion=[string]$new.ProductVersion
            UpgradeVerifiedAtUtc=$prior.Time
            ReplacementInstalledAtUtc=$next.Time
            ReplacementInstallCompletedAtUtc=$next.SuccessTime
            EvidenceKind='VerifiedReceiptsAndCorrelatedSuccessfulInstallLogs'
            CryptographicLogProof=$false
        })
    }
    return @($edges.ToArray())
}

function Select-MBActiveInstallTransactionReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [string[]]$CompletedRollbackTransactionIds = @(),
        [string]$InstallLogPath,
        [string]$UpgradeLogPath
    )
    $completed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($identity in @($CompletedRollbackTransactionIds)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$identity,[ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'Completed rollback inventory contains an invalid transaction identity.'
        }
        [void]$completed.Add($parsed.ToString('D'))
    }
    if (($InstallLogPath -and -not $UpgradeLogPath) -or ($UpgradeLogPath -and -not $InstallLogPath)) {
        throw 'Both install and upgrade log paths are required for historical supersession correlation.'
    }
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $receiptChecks = @{}
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptChecks.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptChecks[$id] = $check
    }
    $supersessionEvidence = @()
    if ($InstallLogPath -and $UpgradeLogPath) {
        $supersessionEvidence = @(Get-MBInstallReceiptSupersessionEvidence -ReceiptPaths @($receiptItems | ForEach-Object { $_.FullName }) -InstallLogPath $InstallLogPath -UpgradeLogPath $UpgradeLogPath)
    }
    $superseded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $replacementById = @{}
    foreach ($edge in $supersessionEvidence) {
        $previous = [guid]::Empty; $replacement = [guid]::Empty
        if (-not [guid]::TryParse([string]$edge.PreviousTransactionId,[ref]$previous) -or $previous -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$edge.ReplacementTransactionId,[ref]$replacement) -or $replacement -eq [guid]::Empty -or
            $previous -eq $replacement) {
            throw 'Supersession evidence contains an invalid or self-referential transaction identity.'
        }
        $previousId=$previous.ToString('D'); $replacementId=$replacement.ToString('D')
        if (-not $receiptChecks.ContainsKey($previousId) -or -not $receiptChecks.ContainsKey($replacementId)) {
            throw 'Supersession evidence references a receipt that is not present in the authenticated receipt inventory.'
        }
        if (-not [string]::Equals([string]$receiptChecks[$previousId].InstallRoot,[string]$receiptChecks[$replacementId].InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$receiptChecks[$previousId].SignerThumbprint,[string]$receiptChecks[$replacementId].SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Supersession evidence crosses an install root or release signer boundary.'
        }
        if ($completed.Contains($previousId) -or $completed.Contains($replacementId)) { continue }
        if ($replacementById.ContainsKey($previousId) -and $replacementById[$previousId] -ne $replacementId) {
            throw "Conflicting supersession replacements make receipt history ambiguous: $previousId"
        }
        [void]$superseded.Add($previousId)
        $replacementById[$previousId]=$replacementId
    }

    # Authenticate every receipt before classifying any candidate. A receipt
    # cannot be hidden by either rollback or supersession evidence if it is corrupt.
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $skipped = [Collections.Generic.List[object]]::new()
    $supersededItems = [Collections.Generic.List[object]]::new()
    $active = [Collections.Generic.List[object]]::new()
    $seenTransactions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $transactionId = [string]$check.TransactionId
        if (-not $seenTransactions.Add($transactionId)) {
            throw "Duplicate install receipt transaction identity is ambiguous: $transactionId"
        }
        if ($completed.Contains($transactionId)) {
            $skipped.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId; Reason='CompletedInstallRollback' })
        } elseif ($superseded.Contains($transactionId)) {
            $supersededItems.Add([pscustomobject]@{
                ReceiptPath=$receiptItem.FullName
                TransactionId=$transactionId
                ReplacementTransactionId=$replacementById[$transactionId]
                Reason='VerifiedSuccessfulUpgrade'
            })
        } else {
            $active.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId })
        }
    }
    if ($active.Count -gt 1) {
        $ids = @($active | ForEach-Object { $_.TransactionId }) -join ','
        throw "Multiple non-rolled-back install receipts are present; active selection is ambiguous: $ids"
    }
    if ($active.Count -eq 1) {
        return [pscustomobject]@{
            ActiveReceiptPath=$active[0].ReceiptPath
            ActiveTransactionId=$active[0].TransactionId
            SkippedRolledBackReceipts=@($skipped.ToArray())
            SupersededReceipts=@($supersededItems.ToArray())
            SelectionBasis='UniqueReceiptAfterVerifiedCompletedRollbacks'
        }
    }
    return [pscustomobject]@{
        ActiveReceiptPath=$null
        ActiveTransactionId=$null
        SkippedRolledBackReceipts=@($skipped.ToArray())
        SupersededReceipts=@($supersededItems.ToArray())
        SelectionBasis='NoNonRolledBackNonSupersededReceipts'
    }
}

Export-ModuleMember -Function New-MBInstallTransactionReceipt,Test-MBInstallTransactionReceipt,Get-MBInstallReceiptSupersessionEvidence,Select-MBActiveInstallTransactionReceipt
 -or
                $parsedPreviousReceiptTransactionId -eq $transaction) {
                throw 'Schema 8 receipt predecessor binding is invalid or self-referential.'
            }
            $previousReceiptTransactionId = $parsedPreviousReceiptTransactionId.ToString('D')
        }
        $rootItem = Get-Item -LiteralPath ([string]$payload.InstallRoot) -Force -ErrorAction Stop
        if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Receipt install root is missing or is a reparse point.' }
        $root = Get-MBReceiptCanonicalPath -Path ([string]$payload.InstallRoot)
        if (-not [string]::Equals($root,[string]$payload.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt install root is not canonical.' }
        $verified = [Collections.Generic.List[object]]::new()
        foreach ($record in @($payload.InstalledFiles)) {
            $relative = [string]$record.RelativePath
            $expected = [string]$record.Sha256
            if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
                $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
                $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Receipt contains an unsafe installed-file path or digest.' }
            $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt installed-file path escapes install root.' }
            if ($VerifyInstalledFiles) {
                $cursor=$root
                foreach ($part in ($relative -split '[\\/]')) {
                    $cursor=Join-Path $cursor $part
                    $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Receipt file path traverses a reparse point: $relative" }
                }
                $actual=(Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
                if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed file no longer matches its transaction receipt: $relative" }
            }
            $verified.Add([pscustomobject]@{RelativePath=$relative;Sha256=$expected})
        }
        [pscustomobject]@{
            IsReadOnly=$true
            ReceiptIntegrityVerified=$true
            MachineBound=$true
            InstalledFilesVerified=[bool]$VerifyInstalledFiles
            TransactionId=$transaction.ToString()
            ReleaseManifestTransactionId=$releaseManifestTransaction.ToString()
            ProductVersion=[string]$payload.ProductVersion
            ReleaseManifestSha256=[string]$payload.ReleaseManifestSha256
            BaselineEvidenceSha256=[string]$payload.BaselineEvidenceSha256
            CompositeBaselineEvidenceSha256=$compositeDigest
            EndpointStateEvidenceSha256=$endpointStateDigest
            PostInstallStateEvidenceSha256=$postInstallStateDigest
            EndpointDeviceId=$endpointDeviceId
            MutationJournalSha256=$mutationJournalDigest
            ReceiptSchemaVersion=[int]$payload.SchemaVersion
            DetachedSignatureRequired=([bool]($payload.SchemaVersion -ge 7))
            DetachedSignatureVerified=$detachedSignatureVerified
            SignerThumbprint=[string]$payload.SignerThumbprint
            InstallRoot=$root
            InstalledFiles=@($verified.ToArray())
            OwnershipProven=$false
            ComOwnershipProven=$false
            IsExecutionAuthorized=$false
            Note='DPAPI integrity and machine binding verified. This receipt is not a release signature, not proof of the historical Windows baseline, and not authorization to mutate shared resources.'
        }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}


function Get-MBInstallReceiptSupersessionEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [Parameter(Mandatory)][string]$InstallLogPath,
        [Parameter(Mandatory)][string]$UpgradeLogPath
    )
    # Historical logs are correlation evidence, not cryptographic proof by themselves.
    # Both receipts are DPAPI/machine-bound verified; the replacement's installed
    # files are re-hashed, and signer/root/transaction/path/timeline must all agree.
    $receiptById = @{}
    foreach ($path in @($ReceiptPaths)) {
        $fullPath = [IO.Path]::GetFullPath($path)
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $fullPath
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification during supersession analysis: $fullPath"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptById.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptById[$id] = [pscustomobject]@{ Path=$fullPath; Check=$check }
    }
    if (-not (Test-Path -LiteralPath $InstallLogPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $UpgradeLogPath -PathType Leaf)) { return @() }

    $timePattern = '^(?<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) \[INFO\] '
    $upgradeEvents = [Collections.Generic.List[object]]::new()
    foreach ($line in [IO.File]::ReadLines($UpgradeLogPath)) {
        if ($line -match ($timePattern + "Current installer receipt verified\. TransactionId='(?<id>[0-9a-fA-F-]{36})'; Version='(?<version>[^']+)'\.")) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventVersion = [string]$Matches.version
            $eventTimeText = [string]$Matches.time
            if (-not $receiptById.ContainsKey($eventId)) { continue }
            $eventTime = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $upgradeEvents.Add([pscustomobject]@{ Time=$eventTime; Id=$eventId; Version=$eventVersion })
        }
    }

    $installEvents = [Collections.Generic.List[object]]::new()
    $installLines = [IO.File]::ReadAllLines($InstallLogPath)
    for ($i=0; $i -lt $installLines.Length; $i++) {
        if ($installLines[$i] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation provenance receipt created and verified\. TransactionId=''(?<id>[0-9a-fA-F-]{36})''; Receipt=''(?<path>[^'']+)''\.')) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventPath = [string]$Matches.path
            $eventTimeText = [string]$Matches.time
            $createdAt = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $successAt = $null
            for ($j=$i+1; $j -lt [Math]::Min($installLines.Length,$i+8); $j++) {
                if ($installLines[$j] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation completed successfully\.')) {
                    $successTimeText = [string]$Matches.time
                    $successAt = [DateTime]::ParseExact($successTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
                    break
                }
                if ($installLines[$j] -match ($timePattern + '.*Installation failed:')) { break }
            }
            if ($null -ne $successAt -and $successAt -ge $createdAt -and $receiptById.ContainsKey($eventId)) {
                $expectedPath = [IO.Path]::GetFullPath($receiptById[$eventId].Path)
                $loggedPath = [IO.Path]::GetFullPath($eventPath)
                if ([string]::Equals($expectedPath,$loggedPath,[StringComparison]::OrdinalIgnoreCase)) {
                    $installEvents.Add([pscustomobject]@{ Time=$createdAt; SuccessTime=$successAt; Id=$eventId; Path=$loggedPath })
                }
            }
        }
    }

    $edges = [Collections.Generic.List[object]]::new()
    $edgeKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($prior in $upgradeEvents) {
        $old = $receiptById[$prior.Id].Check
        if (-not [string]::Equals([string]$old.ProductVersion,$prior.Version,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $nextEvents = @($installEvents | Where-Object { $_.Time -gt $prior.Time -and $_.Id -ne $prior.Id } | Sort-Object Time)
        if ($nextEvents.Count -eq 0) { continue }
        $next = $nextEvents[0]
        $new = Test-MBInstallTransactionReceipt -ReceiptPath $next.Path -VerifyInstalledFiles
        if (-not $new.ReceiptIntegrityVerified -or -not $new.MachineBound -or -not $new.InstalledFilesVerified) { continue }
        if (-not [string]::Equals([string]$old.InstallRoot,[string]$new.InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$old.SignerThumbprint,[string]$new.SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = $prior.Id + '>' + $next.Id
        if (-not $edgeKeys.Add($key)) { continue }
        $edges.Add([pscustomobject]@{
            PreviousTransactionId=$prior.Id
            ReplacementTransactionId=$next.Id
            PreviousVersion=[string]$old.ProductVersion
            ReplacementVersion=[string]$new.ProductVersion
            UpgradeVerifiedAtUtc=$prior.Time
            ReplacementInstalledAtUtc=$next.Time
            ReplacementInstallCompletedAtUtc=$next.SuccessTime
            EvidenceKind='VerifiedReceiptsAndCorrelatedSuccessfulInstallLogs'
            CryptographicLogProof=$false
        })
    }
    return @($edges.ToArray())
}

function Select-MBActiveInstallTransactionReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [string[]]$CompletedRollbackTransactionIds = @(),
        [string]$InstallLogPath,
        [string]$UpgradeLogPath
    )
    $completed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($identity in @($CompletedRollbackTransactionIds)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$identity,[ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'Completed rollback inventory contains an invalid transaction identity.'
        }
        [void]$completed.Add($parsed.ToString('D'))
    }
    if (($InstallLogPath -and -not $UpgradeLogPath) -or ($UpgradeLogPath -and -not $InstallLogPath)) {
        throw 'Both install and upgrade log paths are required for historical supersession correlation.'
    }
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $receiptChecks = @{}
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptChecks.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptChecks[$id] = $check
    }
    $supersessionEvidence = @()
    if ($InstallLogPath -and $UpgradeLogPath) {
        $supersessionEvidence = @(Get-MBInstallReceiptSupersessionEvidence -ReceiptPaths @($receiptItems | ForEach-Object { $_.FullName }) -InstallLogPath $InstallLogPath -UpgradeLogPath $UpgradeLogPath)
    }
    $superseded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $replacementById = @{}
    foreach ($edge in $supersessionEvidence) {
        $previous = [guid]::Empty; $replacement = [guid]::Empty
        if (-not [guid]::TryParse([string]$edge.PreviousTransactionId,[ref]$previous) -or $previous -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$edge.ReplacementTransactionId,[ref]$replacement) -or $replacement -eq [guid]::Empty -or
            $previous -eq $replacement) {
            throw 'Supersession evidence contains an invalid or self-referential transaction identity.'
        }
        $previousId=$previous.ToString('D'); $replacementId=$replacement.ToString('D')
        if (-not $receiptChecks.ContainsKey($previousId) -or -not $receiptChecks.ContainsKey($replacementId)) {
            throw 'Supersession evidence references a receipt that is not present in the authenticated receipt inventory.'
        }
        if (-not [string]::Equals([string]$receiptChecks[$previousId].InstallRoot,[string]$receiptChecks[$replacementId].InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$receiptChecks[$previousId].SignerThumbprint,[string]$receiptChecks[$replacementId].SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Supersession evidence crosses an install root or release signer boundary.'
        }
        if ($completed.Contains($previousId) -or $completed.Contains($replacementId)) { continue }
        if ($replacementById.ContainsKey($previousId) -and $replacementById[$previousId] -ne $replacementId) {
            throw "Conflicting supersession replacements make receipt history ambiguous: $previousId"
        }
        [void]$superseded.Add($previousId)
        $replacementById[$previousId]=$replacementId
    }

    # Authenticate every receipt before classifying any candidate. A receipt
    # cannot be hidden by either rollback or supersession evidence if it is corrupt.
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $skipped = [Collections.Generic.List[object]]::new()
    $supersededItems = [Collections.Generic.List[object]]::new()
    $active = [Collections.Generic.List[object]]::new()
    $seenTransactions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $transactionId = [string]$check.TransactionId
        if (-not $seenTransactions.Add($transactionId)) {
            throw "Duplicate install receipt transaction identity is ambiguous: $transactionId"
        }
        if ($completed.Contains($transactionId)) {
            $skipped.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId; Reason='CompletedInstallRollback' })
        } elseif ($superseded.Contains($transactionId)) {
            $supersededItems.Add([pscustomobject]@{
                ReceiptPath=$receiptItem.FullName
                TransactionId=$transactionId
                ReplacementTransactionId=$replacementById[$transactionId]
                Reason='VerifiedSuccessfulUpgrade'
            })
        } else {
            $active.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId })
        }
    }
    if ($active.Count -gt 1) {
        $ids = @($active | ForEach-Object { $_.TransactionId }) -join ','
        throw "Multiple non-rolled-back install receipts are present; active selection is ambiguous: $ids"
    }
    if ($active.Count -eq 1) {
        return [pscustomobject]@{
            ActiveReceiptPath=$active[0].ReceiptPath
            ActiveTransactionId=$active[0].TransactionId
            SkippedRolledBackReceipts=@($skipped.ToArray())
            SupersededReceipts=@($supersededItems.ToArray())
            SelectionBasis='UniqueReceiptAfterVerifiedCompletedRollbacks'
        }
    }
    return [pscustomobject]@{
        ActiveReceiptPath=$null
        ActiveTransactionId=$null
        SkippedRolledBackReceipts=@($skipped.ToArray())
        SupersededReceipts=@($supersededItems.ToArray())
        SelectionBasis='NoNonRolledBackNonSupersededReceipts'
    }
}

Export-ModuleMember -Function New-MBInstallTransactionReceipt,Test-MBInstallTransactionReceipt,Get-MBInstallReceiptSupersessionEvidence,Select-MBActiveInstallTransactionReceipt
) { throw 'Previous receipt SHA-256 is invalid.' }

    $records = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $InstalledFiles) {
        $relative = [string]$record.RelativePath
        $expected = [string]$record.Sha256
        if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
            $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
            $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Installed-file receipt contains an unsafe path or invalid SHA-256.' }
        $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Installed-file receipt path escapes the install root.'
        }
        if (-not $seen.Add($full)) { throw 'Installed-file receipt contains a duplicate path.' }
        $cursor = $root
        $parts = $relative -split '[\\/]'
        for ($i=0; $i -lt $parts.Count; $i++) {
            $cursor = Join-Path $cursor $parts[$i]
            $entry = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Installed-file receipt path traverses a reparse point: $relative" }
            if ($i -lt ($parts.Count-1) -and -not $entry.PSIsContainer) { throw "Installed-file parent is not a directory: $relative" }
            if ($i -eq ($parts.Count-1) -and $entry.PSIsContainer) { throw "Installed-file record resolves to a directory: $relative" }
        }
        $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed-file hash does not match receipt input: $relative" }
        $records.Add([pscustomobject]@{RelativePath=$relative.Replace('\','/');Sha256=$actual})
    }

    $parent = Split-Path -Parent $receiptFull
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Receipt parent directory must already exist.' }
    $parentItem = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Receipt parent directory cannot be a reparse point.' }
    if (Test-Path -LiteralPath $receiptFull) { throw 'An install transaction receipt already exists; refusing to overwrite history.' }

    if ($ReleaseManifestTransactionId -eq [guid]::Empty) { throw 'Signed release manifest transaction ID is required.' }
    if ($TransactionId -eq [guid]::Empty) { $TransactionId = [guid]::NewGuid() }
    $payload = [ordered]@{
        SchemaVersion=$(if ($RequireDetachedSignature) { 7 } elseif ($hasJournalBinding) { 6 } else { 5 })
        DetachedSignatureRequired=[bool]$RequireDetachedSignature
        ProductId='MicBridgeAPO'
        TransactionId=$TransactionId.ToString()
        ReleaseManifestTransactionId=$ReleaseManifestTransactionId.ToString()
        ProductVersion=$ProductVersion
        ReleaseManifestSha256=$ReleaseManifestSha256.ToUpperInvariant()
        SignerThumbprint=$SignerThumbprint.ToUpperInvariant()
        InstallRoot=$root
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        BaselineEvidenceSha256=$(if ($BaselineEvidenceSha256) { $BaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        CompositeBaselineEvidenceSha256=$(if ($CompositeBaselineEvidenceSha256) { $CompositeBaselineEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointStateEvidenceSha256=$(if ($EndpointStateEvidenceSha256) { $EndpointStateEvidenceSha256.ToUpperInvariant() } else { $null })
        PostInstallStateEvidenceSha256=$(if ($PostInstallStateEvidenceSha256) { $PostInstallStateEvidenceSha256.ToUpperInvariant() } else { $null })
        EndpointDeviceId=$(if ($hasEndpointBinding) { $EndpointDeviceId.ToString('D') } else { $null })
        MutationJournalSha256=$(if ($hasJournalBinding) { $MutationJournalSha256.ToUpperInvariant() } else { $null })
        InstalledFiles=@($records.ToArray())
    }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress
    $plain = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($receiptFull) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $stream.Write($protected,0,$protected.Length);$stream.Flush($true) } finally { $stream.Dispose() }
        Set-MBReceiptRestrictedAcl -Path $temp
        [IO.File]::Move($temp,$receiptFull)
        Set-MBReceiptRestrictedAcl -Path $receiptFull
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{
        Created=$true
        TransactionId=$payload.TransactionId
        ReleaseManifestTransactionId=$payload.ReleaseManifestTransactionId
        ReceiptPath=$receiptFull
        ReceiptProtection='DPAPI-LocalMachine'
        InstalledFileCount=$records.Count
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='Machine-bound tamper-evident installation record. It is not a release signature, does not prove pre-install baseline ownership, and does not authorize cleanup.'
    }
}

function Test-MBInstallTransactionReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ReceiptPath,[switch]$VerifyInstalledFiles)
    Add-Type -AssemblyName System.Security
    $receiptFull = Test-MBReceiptRegularFile -Path $ReceiptPath -Label 'Install transaction receipt'
    $bytes = [IO.File]::ReadAllBytes($receiptFull)
    $entropy = Get-MBReceiptEntropy -ReceiptPath $receiptFull
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        $transaction = [guid]::Empty
        $releaseManifestTransaction = [guid]::Empty
        if ($payload.SchemaVersion -notin @(2,3,4,5,6,7) -or $payload.ProductId -ne 'MicBridgeAPO' -or
            -not [guid]::TryParse([string]$payload.TransactionId,[ref]$transaction) -or $transaction -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$payload.ReleaseManifestTransactionId,[ref]$releaseManifestTransaction) -or $releaseManifestTransaction -eq [guid]::Empty -or
            [string]$payload.ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            [string]$payload.SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Install transaction receipt schema or identity is invalid.' }
        $detachedSignatureVerified = $false
        if ($payload.SchemaVersion -ge 7) {
            if ($payload.DetachedSignatureRequired -ne $true) { throw 'Schema 7 receipt must explicitly require a detached local signature.' }
            $signatureCheck = Test-MBInstallReceiptDetachedSignature -ReceiptPath $receiptFull
            if (-not $signatureCheck.Valid) { throw 'Required detached local receipt signature did not verify.' }
            $detachedSignatureVerified = $true
        } elseif ($payload.PSObject.Properties['DetachedSignatureRequired'] -and $payload.DetachedSignatureRequired -eq $true) {
            throw 'Receipt declares a detached signature requirement without using the signed receipt schema.'
        }
        $compositeDigest = $null
        if ($payload.SchemaVersion -ge 3) {
            $compositeDigest = [string]$payload.CompositeBaselineEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($compositeDigest) -and $compositeDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Composite baseline evidence SHA-256 is invalid.' }
        }
        $endpointStateDigest = $null
        if ($payload.SchemaVersion -ge 4) {
            $endpointStateDigest = [string]$payload.EndpointStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($endpointStateDigest) -and $endpointStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Endpoint state evidence SHA-256 is invalid.' }
        }
        $postInstallStateDigest = $null
        if ($payload.SchemaVersion -ge 5) {
            $postInstallStateDigest = [string]$payload.PostInstallStateEvidenceSha256
            if (-not [string]::IsNullOrWhiteSpace($postInstallStateDigest) -and $postInstallStateDigest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Post-install state evidence SHA-256 is invalid.' }
        }
        $endpointDeviceId = $null
        $mutationJournalDigest = $null
        if ($payload.SchemaVersion -ge 6) {
            $parsedEndpointDeviceId = [guid]::Empty
            $endpointDeviceId = [string]$payload.EndpointDeviceId
            $mutationJournalDigest = [string]$payload.MutationJournalSha256
            if (-not [guid]::TryParse($endpointDeviceId,[ref]$parsedEndpointDeviceId) -or $parsedEndpointDeviceId -eq [guid]::Empty -or
                $mutationJournalDigest -notmatch '^[A-Fa-f0-9]{64}$') {
                throw 'Install transaction receipt mutation journal binding is invalid.'
            }
            $endpointDeviceId = $parsedEndpointDeviceId.ToString('D')
        }
        $rootItem = Get-Item -LiteralPath ([string]$payload.InstallRoot) -Force -ErrorAction Stop
        if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Receipt install root is missing or is a reparse point.' }
        $root = Get-MBReceiptCanonicalPath -Path ([string]$payload.InstallRoot)
        if (-not [string]::Equals($root,[string]$payload.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt install root is not canonical.' }
        $verified = [Collections.Generic.List[object]]::new()
        foreach ($record in @($payload.InstalledFiles)) {
            $relative = [string]$record.RelativePath
            $expected = [string]$record.Sha256
            if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or
                $relative -match '(^|[\\/])\.\.?([\\/]|$)' -or $relative.Contains(':') -or
                $expected -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Receipt contains an unsafe installed-file path or digest.' }
            $full = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Receipt installed-file path escapes install root.' }
            if ($VerifyInstalledFiles) {
                $cursor=$root
                foreach ($part in ($relative -split '[\\/]')) {
                    $cursor=Join-Path $cursor $part
                    $item=Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Receipt file path traverses a reparse point: $relative" }
                }
                $actual=(Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
                if (-not $actual.Equals($expected,[StringComparison]::OrdinalIgnoreCase)) { throw "Installed file no longer matches its transaction receipt: $relative" }
            }
            $verified.Add([pscustomobject]@{RelativePath=$relative;Sha256=$expected})
        }
        [pscustomobject]@{
            IsReadOnly=$true
            ReceiptIntegrityVerified=$true
            MachineBound=$true
            InstalledFilesVerified=[bool]$VerifyInstalledFiles
            TransactionId=$transaction.ToString()
            ReleaseManifestTransactionId=$releaseManifestTransaction.ToString()
            ProductVersion=[string]$payload.ProductVersion
            ReleaseManifestSha256=[string]$payload.ReleaseManifestSha256
            BaselineEvidenceSha256=[string]$payload.BaselineEvidenceSha256
            CompositeBaselineEvidenceSha256=$compositeDigest
            EndpointStateEvidenceSha256=$endpointStateDigest
            PostInstallStateEvidenceSha256=$postInstallStateDigest
            EndpointDeviceId=$endpointDeviceId
            MutationJournalSha256=$mutationJournalDigest
            ReceiptSchemaVersion=[int]$payload.SchemaVersion
            DetachedSignatureRequired=([bool]($payload.SchemaVersion -ge 7))
            DetachedSignatureVerified=$detachedSignatureVerified
            SignerThumbprint=[string]$payload.SignerThumbprint
            InstallRoot=$root
            InstalledFiles=@($verified.ToArray())
            OwnershipProven=$false
            ComOwnershipProven=$false
            IsExecutionAuthorized=$false
            Note='DPAPI integrity and machine binding verified. This receipt is not a release signature, not proof of the historical Windows baseline, and not authorization to mutate shared resources.'
        }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}


function Get-MBInstallReceiptSupersessionEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [Parameter(Mandatory)][string]$InstallLogPath,
        [Parameter(Mandatory)][string]$UpgradeLogPath
    )
    # Historical logs are correlation evidence, not cryptographic proof by themselves.
    # Both receipts are DPAPI/machine-bound verified; the replacement's installed
    # files are re-hashed, and signer/root/transaction/path/timeline must all agree.
    $receiptById = @{}
    foreach ($path in @($ReceiptPaths)) {
        $fullPath = [IO.Path]::GetFullPath($path)
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $fullPath
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification during supersession analysis: $fullPath"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptById.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptById[$id] = [pscustomobject]@{ Path=$fullPath; Check=$check }
    }
    if (-not (Test-Path -LiteralPath $InstallLogPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $UpgradeLogPath -PathType Leaf)) { return @() }

    $timePattern = '^(?<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) \[INFO\] '
    $upgradeEvents = [Collections.Generic.List[object]]::new()
    foreach ($line in [IO.File]::ReadLines($UpgradeLogPath)) {
        if ($line -match ($timePattern + "Current installer receipt verified\. TransactionId='(?<id>[0-9a-fA-F-]{36})'; Version='(?<version>[^']+)'\.")) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventVersion = [string]$Matches.version
            $eventTimeText = [string]$Matches.time
            if (-not $receiptById.ContainsKey($eventId)) { continue }
            $eventTime = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $upgradeEvents.Add([pscustomobject]@{ Time=$eventTime; Id=$eventId; Version=$eventVersion })
        }
    }

    $installEvents = [Collections.Generic.List[object]]::new()
    $installLines = [IO.File]::ReadAllLines($InstallLogPath)
    for ($i=0; $i -lt $installLines.Length; $i++) {
        if ($installLines[$i] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation provenance receipt created and verified\. TransactionId=''(?<id>[0-9a-fA-F-]{36})''; Receipt=''(?<path>[^'']+)''\.')) {
            $eventId = ([guid]$Matches.id).ToString('D')
            $eventPath = [string]$Matches.path
            $eventTimeText = [string]$Matches.time
            $createdAt = [DateTime]::ParseExact($eventTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
            $successAt = $null
            for ($j=$i+1; $j -lt [Math]::Min($installLines.Length,$i+8); $j++) {
                if ($installLines[$j] -match ($timePattern + '(?:\[ParentOperationId=[0-9a-fA-F-]{36}\] )?Installation completed successfully\.')) {
                    $successTimeText = [string]$Matches.time
                    $successAt = [DateTime]::ParseExact($successTimeText,'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
                    break
                }
                if ($installLines[$j] -match ($timePattern + '.*Installation failed:')) { break }
            }
            if ($null -ne $successAt -and $successAt -ge $createdAt -and $receiptById.ContainsKey($eventId)) {
                $expectedPath = [IO.Path]::GetFullPath($receiptById[$eventId].Path)
                $loggedPath = [IO.Path]::GetFullPath($eventPath)
                if ([string]::Equals($expectedPath,$loggedPath,[StringComparison]::OrdinalIgnoreCase)) {
                    $installEvents.Add([pscustomobject]@{ Time=$createdAt; SuccessTime=$successAt; Id=$eventId; Path=$loggedPath })
                }
            }
        }
    }

    $edges = [Collections.Generic.List[object]]::new()
    $edgeKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($prior in $upgradeEvents) {
        $old = $receiptById[$prior.Id].Check
        if (-not [string]::Equals([string]$old.ProductVersion,$prior.Version,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $nextEvents = @($installEvents | Where-Object { $_.Time -gt $prior.Time -and $_.Id -ne $prior.Id } | Sort-Object Time)
        if ($nextEvents.Count -eq 0) { continue }
        $next = $nextEvents[0]
        $new = Test-MBInstallTransactionReceipt -ReceiptPath $next.Path -VerifyInstalledFiles
        if (-not $new.ReceiptIntegrityVerified -or -not $new.MachineBound -or -not $new.InstalledFilesVerified) { continue }
        if (-not [string]::Equals([string]$old.InstallRoot,[string]$new.InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$old.SignerThumbprint,[string]$new.SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = $prior.Id + '>' + $next.Id
        if (-not $edgeKeys.Add($key)) { continue }
        $edges.Add([pscustomobject]@{
            PreviousTransactionId=$prior.Id
            ReplacementTransactionId=$next.Id
            PreviousVersion=[string]$old.ProductVersion
            ReplacementVersion=[string]$new.ProductVersion
            UpgradeVerifiedAtUtc=$prior.Time
            ReplacementInstalledAtUtc=$next.Time
            ReplacementInstallCompletedAtUtc=$next.SuccessTime
            EvidenceKind='VerifiedReceiptsAndCorrelatedSuccessfulInstallLogs'
            CryptographicLogProof=$false
        })
    }
    return @($edges.ToArray())
}

function Select-MBActiveInstallTransactionReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ReceiptPaths,
        [string[]]$CompletedRollbackTransactionIds = @(),
        [string]$InstallLogPath,
        [string]$UpgradeLogPath
    )
    $completed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($identity in @($CompletedRollbackTransactionIds)) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse([string]$identity,[ref]$parsed) -or $parsed -eq [guid]::Empty) {
            throw 'Completed rollback inventory contains an invalid transaction identity.'
        }
        [void]$completed.Add($parsed.ToString('D'))
    }
    if (($InstallLogPath -and -not $UpgradeLogPath) -or ($UpgradeLogPath -and -not $InstallLogPath)) {
        throw 'Both install and upgrade log paths are required for historical supersession correlation.'
    }
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $receiptChecks = @{}
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $id = ([guid]$check.TransactionId).ToString('D')
        if ($receiptChecks.ContainsKey($id)) { throw "Duplicate install receipt transaction identity is ambiguous: $id" }
        $receiptChecks[$id] = $check
    }
    $supersessionEvidence = @()
    if ($InstallLogPath -and $UpgradeLogPath) {
        $supersessionEvidence = @(Get-MBInstallReceiptSupersessionEvidence -ReceiptPaths @($receiptItems | ForEach-Object { $_.FullName }) -InstallLogPath $InstallLogPath -UpgradeLogPath $UpgradeLogPath)
    }
    $superseded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $replacementById = @{}
    foreach ($edge in $supersessionEvidence) {
        $previous = [guid]::Empty; $replacement = [guid]::Empty
        if (-not [guid]::TryParse([string]$edge.PreviousTransactionId,[ref]$previous) -or $previous -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$edge.ReplacementTransactionId,[ref]$replacement) -or $replacement -eq [guid]::Empty -or
            $previous -eq $replacement) {
            throw 'Supersession evidence contains an invalid or self-referential transaction identity.'
        }
        $previousId=$previous.ToString('D'); $replacementId=$replacement.ToString('D')
        if (-not $receiptChecks.ContainsKey($previousId) -or -not $receiptChecks.ContainsKey($replacementId)) {
            throw 'Supersession evidence references a receipt that is not present in the authenticated receipt inventory.'
        }
        if (-not [string]::Equals([string]$receiptChecks[$previousId].InstallRoot,[string]$receiptChecks[$replacementId].InstallRoot,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$receiptChecks[$previousId].SignerThumbprint,[string]$receiptChecks[$replacementId].SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Supersession evidence crosses an install root or release signer boundary.'
        }
        if ($completed.Contains($previousId) -or $completed.Contains($replacementId)) { continue }
        if ($replacementById.ContainsKey($previousId) -and $replacementById[$previousId] -ne $replacementId) {
            throw "Conflicting supersession replacements make receipt history ambiguous: $previousId"
        }
        [void]$superseded.Add($previousId)
        $replacementById[$previousId]=$replacementId
    }

    # Authenticate every receipt before classifying any candidate. A receipt
    # cannot be hidden by either rollback or supersession evidence if it is corrupt.
    $receiptItems = @($ReceiptPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction Stop })
    $skipped = [Collections.Generic.List[object]]::new()
    $supersededItems = [Collections.Generic.List[object]]::new()
    $active = [Collections.Generic.List[object]]::new()
    $seenTransactions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receiptItem in $receiptItems) {
        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receiptItem.FullName
        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound) {
            throw "Install receipt failed integrity or machine-binding verification: $($receiptItem.FullName)"
        }
        $transactionId = [string]$check.TransactionId
        if (-not $seenTransactions.Add($transactionId)) {
            throw "Duplicate install receipt transaction identity is ambiguous: $transactionId"
        }
        if ($completed.Contains($transactionId)) {
            $skipped.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId; Reason='CompletedInstallRollback' })
        } elseif ($superseded.Contains($transactionId)) {
            $supersededItems.Add([pscustomobject]@{
                ReceiptPath=$receiptItem.FullName
                TransactionId=$transactionId
                ReplacementTransactionId=$replacementById[$transactionId]
                Reason='VerifiedSuccessfulUpgrade'
            })
        } else {
            $active.Add([pscustomobject]@{ ReceiptPath=$receiptItem.FullName; TransactionId=$transactionId })
        }
    }
    if ($active.Count -gt 1) {
        $ids = @($active | ForEach-Object { $_.TransactionId }) -join ','
        throw "Multiple non-rolled-back install receipts are present; active selection is ambiguous: $ids"
    }
    if ($active.Count -eq 1) {
        return [pscustomobject]@{
            ActiveReceiptPath=$active[0].ReceiptPath
            ActiveTransactionId=$active[0].TransactionId
            SkippedRolledBackReceipts=@($skipped.ToArray())
            SupersededReceipts=@($supersededItems.ToArray())
            SelectionBasis='UniqueReceiptAfterVerifiedCompletedRollbacks'
        }
    }
    return [pscustomobject]@{
        ActiveReceiptPath=$null
        ActiveTransactionId=$null
        SkippedRolledBackReceipts=@($skipped.ToArray())
        SupersededReceipts=@($supersededItems.ToArray())
        SelectionBasis='NoNonRolledBackNonSupersededReceipts'
    }
}

Export-ModuleMember -Function New-MBInstallTransactionReceipt,Test-MBInstallTransactionReceipt,Get-MBInstallReceiptSupersessionEvidence,Select-MBActiveInstallTransactionReceipt
