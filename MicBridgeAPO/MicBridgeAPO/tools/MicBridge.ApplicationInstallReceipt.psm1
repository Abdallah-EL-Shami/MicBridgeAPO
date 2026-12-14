Set-StrictMode -Version Latest

function Get-MBApplicationReceiptCanonicalPath {
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $root = [IO.Path]::GetPathRoot($full)
    if ([string]::Equals($full,$root,[StringComparison]::OrdinalIgnoreCase)) { return $root }
    return $full.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}

function Get-MBApplicationReceiptEntropy {
    param([Parameter(Mandatory)][string]$ReceiptPath)
    $canonical = Get-MBApplicationReceiptCanonicalPath -Path $ReceiptPath
    $bytes = [Text.Encoding]::UTF8.GetBytes("MicBridgeAPO.ApplicationInstallReceipt.v1|$canonical")
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return ,$sha.ComputeHash($bytes) } finally { $sha.Dispose() }
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Get-MBApplicationIndexedReceiptTransactionId {
    param([Parameter(Mandatory)][string]$ReceiptPath)
    $receiptFull = Get-MBApplicationReceiptCanonicalPath -Path $ReceiptPath
    $directory = Split-Path -Parent $receiptFull
    $storeRoot = Split-Path -Parent $directory
    $programDataRoot = Split-Path -Parent $storeRoot
    $commonDataRoot = Split-Path -Parent $programDataRoot
    if ([IO.Path]::GetFileName($receiptFull) -cne 'receipt.bin' -or
        [IO.Path]::GetFileName($storeRoot) -cne 'ApplicationReceipts' -or
        [IO.Path]::GetFileName($programDataRoot) -cne 'MicBridgeAPO' -or
        [IO.Path]::GetFileName($commonDataRoot) -cne 'ProgramData') {
        throw 'Indexed application receipt must be stored under ProgramData\MicBridgeAPO\ApplicationReceipts\<transaction>\receipt.bin.'
    }
    foreach ($path in @($commonDataRoot,$programDataRoot,$storeRoot,$directory)) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'Indexed application receipt directory cannot be a reparse point or non-directory.'
        }
    }
    if (Test-Path -LiteralPath $receiptFull) {
        $receiptItem = Get-Item -LiteralPath $receiptFull -Force -ErrorAction Stop
        if ($receiptItem.PSIsContainer -or (($receiptItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'Indexed application receipt must be a regular non-reparse-point file.'
        }
    }
    $transactionId = [guid]::Empty
    if (-not [guid]::TryParse([IO.Path]::GetFileName($directory),[ref]$transactionId) -or $transactionId -eq [guid]::Empty) {
        throw 'Indexed application receipt directory must be its non-empty transaction GUID.'
    }
    return $transactionId
}

function ConvertTo-MBApplicationReceiptRelativePath {
    param([Parameter(Mandatory)][string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath) -or [IO.Path]::IsPathRooted($RelativePath) -or
        $RelativePath.Contains(':') -or $RelativePath -match '(^|[\\/])\.\.?([\\/]|$)') {
        throw 'Application receipt contains an unsafe relative path.'
    }
    $normalized = $RelativePath.Replace('\','/')
    $parts = @($normalized -split '/')
    if ($parts.Count -eq 0 -or @($parts | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw 'Application receipt contains an invalid relative path.'
    }
    return ($parts -join '/')
}

function Get-MBApplicationReceiptVerifiedFile {
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    $relative = ConvertTo-MBApplicationReceiptRelativePath -RelativePath $RelativePath
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw "Invalid SHA-256 for application file: $relative" }
    $root = Get-MBApplicationReceiptCanonicalPath -Path $InstallRoot
    $full = [IO.Path]::GetFullPath((Join-Path $root ($relative.Replace('/',[IO.Path]::DirectorySeparatorChar))))
    $prefix = $root
    if (-not $prefix.EndsWith([IO.Path]::DirectorySeparatorChar.ToString()) -and
        -not $prefix.EndsWith([IO.Path]::AltDirectorySeparatorChar.ToString())) {
        $prefix += [IO.Path]::DirectorySeparatorChar
    }
    if (-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Application receipt path escapes install root: $relative"
    }
    $cursor = $root
    $parts = @($relative -split '/')
    for ($i=0; $i -lt $parts.Count; $i++) {
        $cursor = Join-Path $cursor $parts[$i]
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Application receipt path traverses a reparse point: $relative"
        }
        if ($i -lt ($parts.Count - 1) -and -not $item.PSIsContainer) {
            throw "Application receipt parent is not a directory: $relative"
        }
        if ($i -eq ($parts.Count - 1) -and $item.PSIsContainer) {
            throw "Application receipt file resolves to a directory: $relative"
        }
    }
    $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Application receipt file hash mismatch: $relative"
    }
    return [pscustomobject]@{ RelativePath=$relative; Sha256=$actual; Path=$full }
}

function Set-MBApplicationReceiptRestrictedAcl {
    param([Parameter(Mandatory)][string]$Path)
    $acl = [Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sidText in @('S-1-5-18','S-1-5-32-544')) {
        $sid = [Security.Principal.SecurityIdentifier]::new($sidText)
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $sid,[Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}


function Test-MBApplicationReceiptManifestBinding {
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$ExpectedManifestSha256,
        [Parameter(Mandatory)][string]$ExpectedSignerThumbprint,
        [Parameter(Mandatory)][string]$ExpectedProductVersion,
        [Parameter(Mandatory)][guid]$ExpectedTransactionId,
        [switch]$RequireReleaseId
    )
    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $manifestPath = Join-Path $InstallRoot 'install-manifest.json'
    $signaturePath = Join-Path $InstallRoot 'install-manifest.p7s'
    $manifestBytes = [IO.File]::ReadAllBytes($manifestPath)
    $signatureBytes = [IO.File]::ReadAllBytes($signaturePath)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $actualManifestHash = [BitConverter]::ToString($sha.ComputeHash($manifestBytes)).Replace('-','') } finally { $sha.Dispose() }
        if (-not $actualManifestHash.Equals($ExpectedManifestSha256,[StringComparison]::OrdinalIgnoreCase)) { throw 'Application receipt manifest digest does not match the installed manifest.' }
        $cms = [Security.Cryptography.Pkcs.SignedCms]::new()
        $cms.Decode($signatureBytes)
        if ($cms.SignerInfos.Count -ne 1) { throw 'Application release manifest must have exactly one signer.' }
        $cms.CheckSignature($true)
        $signer = $cms.SignerInfos[0].Certificate
        if ($null -eq $signer -or -not $signer.Thumbprint.Equals($ExpectedSignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) { throw 'Application receipt signer does not match the signed manifest signer.' }
        if (-not ([Convert]::ToBase64String([byte[]]$cms.ContentInfo.Content) -ceq [Convert]::ToBase64String([byte[]]$manifestBytes))) { throw 'Application manifest bytes differ from signed CMS content.' }
        $manifest = [Text.Encoding]::UTF8.GetString($manifestBytes) | ConvertFrom-Json -ErrorAction Stop
        $releaseId=[guid]::Empty
        $hasReleaseId=($null -ne $manifest.PSObject.Properties['ReleaseId'])
        if(($RequireReleaseId -and -not $hasReleaseId) -or ($hasReleaseId -and (-not [guid]::TryParse([string]$manifest.ReleaseId,[ref]$releaseId) -or $releaseId -eq [guid]::Empty))) { throw 'Application release manifest ReleaseId is missing or invalid.' }
        $transaction = [guid]::Empty
        if ($manifest.SchemaVersion -ne 1 -or $manifest.ProductId -ne 'MicBridgeAPO' -or [string]$manifest.ProductVersion -cne $ExpectedProductVersion -or -not [guid]::TryParse([string]$manifest.InstallTransactionId,[ref]$transaction) -or $transaction -ne $ExpectedTransactionId) { throw 'Application receipt identity does not match the signed release manifest.' }
        return [pscustomobject]@{ Verified=$true; ReleaseId=$(if($hasReleaseId){$releaseId.ToString('D')}else{$null}) }
    } finally {
        [Array]::Clear($manifestBytes,0,$manifestBytes.Length)
        [Array]::Clear($signatureBytes,0,$signatureBytes.Length)
    }
}

function New-MBApplicationInstallReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$ProductVersion,
        [Parameter(Mandatory)][string]$ReleaseManifestSha256,
        [Parameter(Mandatory)][string]$SignerThumbprint,
        [Parameter(Mandatory)][guid]$ReleaseManifestTransactionId,
        [Parameter(Mandatory)][object[]]$InstalledFiles,
        [object]$ComponentManifestBinding,
        [guid]$ApplicationTransactionId = [guid]::Empty,
        [switch]$IndexedReceipt
    )
    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $rootItem = Get-Item -LiteralPath $InstallRoot -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Application install root must be a real directory, not a reparse point.'
    }
    $root = Get-MBApplicationReceiptCanonicalPath -Path $InstallRoot
    $receiptFull = Get-MBApplicationReceiptCanonicalPath -Path $ReceiptPath
    if ($IndexedReceipt) {
        $indexedTransactionId = Get-MBApplicationIndexedReceiptTransactionId -ReceiptPath $receiptFull
        if ($ApplicationTransactionId -eq [guid]::Empty -or $ApplicationTransactionId -ne $indexedTransactionId) {
            throw 'Indexed receipt requires an explicit transaction ID matching its immutable directory.'
        }
    } else {
        $expectedReceipt = Get-MBApplicationReceiptCanonicalPath -Path (Join-Path $root 'application-install.receipt')
        if (-not $receiptFull.Equals($expectedReceipt,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Application receipt must be stored as application-install.receipt inside the install root.'
        }
        if ($ApplicationTransactionId -eq [guid]::Empty) { $ApplicationTransactionId = [guid]::NewGuid() }
    }
    if ($ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        $SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$' -or
        $ReleaseManifestTransactionId -eq [guid]::Empty -or
        [string]::IsNullOrWhiteSpace($ProductVersion)) {
        throw 'Application receipt release identity is invalid.'
    }
    if (@($InstalledFiles).Count -lt 3) { throw 'Application receipt must cover payload, manifest, and signature.' }

    $records = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $InstalledFiles) {
        $verified = Get-MBApplicationReceiptVerifiedFile -InstallRoot $root -RelativePath ([string]$record.RelativePath) -ExpectedSha256 ([string]$record.Sha256)
        if (-not $seen.Add($verified.RelativePath)) { throw "Duplicate application receipt file: $($verified.RelativePath)" }
        $records.Add([pscustomobject]@{ RelativePath=$verified.RelativePath; Sha256=$verified.Sha256 })
    }
    $manifestRecords = @($records | Where-Object { $_.RelativePath -ceq 'install-manifest.json' })
    $signatureRecords = @($records | Where-Object { $_.RelativePath -ceq 'install-manifest.p7s' })
    if ($manifestRecords.Count -ne 1 -or $signatureRecords.Count -ne 1) {
        throw 'Application receipt must explicitly cover install-manifest.json and install-manifest.p7s.'
    }
    if (-not $manifestRecords[0].Sha256.Equals($ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Application receipt manifest digest differs from the verified release manifest digest.'
    }
    $releaseManifestVerification=Test-MBApplicationReceiptManifestBinding -InstallRoot $root -ExpectedManifestSha256 $ReleaseManifestSha256 -ExpectedSignerThumbprint $SignerThumbprint -ExpectedProductVersion $ProductVersion -ExpectedTransactionId $ReleaseManifestTransactionId -RequireReleaseId:($PSBoundParameters.ContainsKey('ComponentManifestBinding'))
    $schemaVersion=1
    $componentBindingPayload=$null
    if($PSBoundParameters.ContainsKey('ComponentManifestBinding')) {
        $bindingModule=Join-Path $PSScriptRoot 'MicBridge.ApplicationComponentReceiptBinding.psm1'
        if(-not (Test-Path -LiteralPath $bindingModule -PathType Leaf)) { throw 'Application component receipt binding verifier is missing.' }
        Import-Module -Name $bindingModule -Force -ErrorAction Stop
        $componentVerification=$null
        try {
            $componentVerification=Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId $ReleaseManifestTransactionId -ExpectedReleaseId ([guid]::Parse([string]$releaseManifestVerification.ReleaseId)) -Binding $ComponentManifestBinding -InstalledFiles @($records.ToArray()) -TrustedSignerThumbprints @($SignerThumbprint) -PinFiles
            if(-not $componentVerification.ComponentManifestVerified -or -not $componentVerification.ComponentFilesVerified -or -not $componentVerification.ComponentFilesPinned -or $componentVerification.ComponentId -cne 'MicBridgeAPO.Application' -or $componentVerification.OwnershipProven -or $componentVerification.ComOwnershipProven -or $componentVerification.IsExecutionAuthorized) { throw 'Application component manifest binding returned an invalid verification or capability result.' }
            $componentBindingPayload=[ordered]@{
                ManifestRelativePath=[string]$ComponentManifestBinding.ManifestRelativePath
                SignatureRelativePath=[string]$ComponentManifestBinding.SignatureRelativePath
                ComponentId=[string]$componentVerification.ComponentId
                ReleaseId=[string]$componentVerification.ReleaseId
                ComponentTransactionId=[string]$componentVerification.ComponentTransactionId
                ComponentVersion=[string]$componentVerification.ComponentVersion
                ProductVersion=[string]$ProductVersion
                ManifestSha256=[string]$componentVerification.ManifestSha256
                SignatureSha256=[string]$componentVerification.SignatureSha256
                SignerThumbprint=[string]$componentVerification.SignerThumbprint
            }
            $schemaVersion=2
        } finally {
            if($null -ne $componentVerification) { Close-MBApplicationComponentReceiptBinding -Verification $componentVerification }
        }
    }
    if (Test-Path -LiteralPath $receiptFull) { throw 'Application receipt already exists; refusing to overwrite installation history.' }

    $parent = Split-Path -Parent $receiptFull
    $parentItem = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Application receipt parent cannot be a reparse point.' }
    $payload = [ordered]@{
        SchemaVersion=$schemaVersion
        ProductId='MicBridgeAPO'
        ReceiptType='ApplicationInstallation'
        ApplicationTransactionId=$ApplicationTransactionId.ToString('D')
        ReleaseManifestTransactionId=$ReleaseManifestTransactionId.ToString('D')
        ProductVersion=$ProductVersion
        ReleaseManifestSha256=$ReleaseManifestSha256.ToUpperInvariant()
        SignerThumbprint=$SignerThumbprint.ToUpperInvariant()
        InstallRoot=$root
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        InstalledFiles=@($records.ToArray())
    }
    if($schemaVersion -eq 2) { $payload.ComponentManifestBinding=$componentBindingPayload }
    $plain = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress))
    $entropy = Get-MBApplicationReceiptEntropy -ReceiptPath $receiptFull
    $protected = $null
    $temp = Join-Path $parent ('.application-install.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = [IO.FileStream]::new($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $stream.Write($protected,0,$protected.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        Set-MBApplicationReceiptRestrictedAcl -Path $temp
        [IO.File]::Move($temp,$receiptFull)
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{
        Created=$true
        ReceiptPath=$receiptFull
        ApplicationTransactionId=$payload.ApplicationTransactionId
        ReleaseManifestTransactionId=$payload.ReleaseManifestTransactionId
        ProductVersion=$ProductVersion
        InstalledFileCount=$records.Count
        SchemaVersion=$schemaVersion
        ComponentManifestBindingVerified=($schemaVersion -eq 2)
        ReceiptProtection='DPAPI-LocalMachine'
        ApplicationFilesIntegrityVerified=$true
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function Test-MBApplicationInstallReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$ExpectedInstallRoot,
        [string]$ExpectedReleaseManifestSha256,
        [string]$ExpectedSignerThumbprint,
        [switch]$VerifyInstalledFiles,
        [switch]$IndexedReceipt
    )
    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $item = Get-Item -LiteralPath $ReceiptPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Application receipt must be a regular non-reparse-point file.'
    }
    $receiptFull = Get-MBApplicationReceiptCanonicalPath -Path $ReceiptPath
    $root = Get-MBApplicationReceiptCanonicalPath -Path $ExpectedInstallRoot
    if ($IndexedReceipt) {
        $indexedTransactionId = Get-MBApplicationIndexedReceiptTransactionId -ReceiptPath $receiptFull
    } else {
        $expectedReceipt = Get-MBApplicationReceiptCanonicalPath -Path (Join-Path $root 'application-install.receipt')
        if (-not $receiptFull.Equals($expectedReceipt,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Application receipt is not at the expected install-root location.'
        }
        $indexedTransactionId = [guid]::Empty
    }
    $bytes = [IO.File]::ReadAllBytes($receiptFull)
    $entropy = Get-MBApplicationReceiptEntropy -ReceiptPath $receiptFull
    $plain = $null
    $componentBindingVerification=$null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        $appId = [guid]::Empty
        $manifestId = [guid]::Empty
        $schemaVersion=[int]$payload.SchemaVersion
        $hasComponentBinding=($null -ne $payload.PSObject.Properties['ComponentManifestBinding'])
        if (($schemaVersion -notin @(1,2)) -or ($schemaVersion -eq 1 -and $hasComponentBinding) -or ($schemaVersion -eq 2 -and -not $hasComponentBinding) -or $payload.ProductId -ne 'MicBridgeAPO' -or
            $payload.ReceiptType -ne 'ApplicationInstallation' -or
            -not [guid]::TryParse([string]$payload.ApplicationTransactionId,[ref]$appId) -or $appId -eq [guid]::Empty -or
            -not [guid]::TryParse([string]$payload.ReleaseManifestTransactionId,[ref]$manifestId) -or $manifestId -eq [guid]::Empty -or
            [string]$payload.ReleaseManifestSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            [string]$payload.SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$' -or
            [string]::IsNullOrWhiteSpace([string]$payload.ProductVersion)) {
            throw 'Application receipt schema or release identity is invalid.'
        }
        if ($IndexedReceipt -and $appId -ne $indexedTransactionId) { throw 'Indexed application receipt transaction identity does not match its immutable directory.' }
        $recordedRoot = Get-MBApplicationReceiptCanonicalPath -Path ([string]$payload.InstallRoot)
        if (-not $recordedRoot.Equals($root,[StringComparison]::OrdinalIgnoreCase)) { throw 'Application receipt belongs to another install root.' }
        if ($ExpectedReleaseManifestSha256 -and -not $ExpectedReleaseManifestSha256.Equals([string]$payload.ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Application receipt manifest digest mismatch.'
        }
        if ($ExpectedSignerThumbprint -and -not $ExpectedSignerThumbprint.Equals([string]$payload.SignerThumbprint,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Application receipt signer mismatch.'
        }
        $records = [Collections.Generic.List[object]]::new()
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($record in @($payload.InstalledFiles)) {
            $relative = ConvertTo-MBApplicationReceiptRelativePath -RelativePath ([string]$record.RelativePath)
            if (-not $seen.Add($relative)) { throw "Duplicate application receipt file: $relative" }
            $verified = Get-MBApplicationReceiptVerifiedFile -InstallRoot $root -RelativePath $relative -ExpectedSha256 ([string]$record.Sha256)
            if ($VerifyInstalledFiles -or $relative -ceq 'install-manifest.json' -or $relative -ceq 'install-manifest.p7s') {
                $records.Add([pscustomobject]@{ RelativePath=$relative; Sha256=$verified.Sha256 })
            } else {
                $records.Add([pscustomobject]@{ RelativePath=$relative; Sha256=([string]$record.Sha256).ToUpperInvariant() })
            }
        }
        if (-not $seen.Contains('install-manifest.json') -or -not $seen.Contains('install-manifest.p7s')) {
            throw 'Application receipt does not cover the release manifest and signature.'
        }
        $manifestRecord = @($payload.InstalledFiles | Where-Object { ([string]$_.RelativePath).Replace('\','/') -ceq 'install-manifest.json' })
        if ($manifestRecord.Count -ne 1 -or -not ([string]$manifestRecord[0].Sha256).Equals([string]$payload.ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Application receipt manifest digest is inconsistent.'
        }
        $releaseManifestVerification=Test-MBApplicationReceiptManifestBinding -InstallRoot $root -ExpectedManifestSha256 ([string]$payload.ReleaseManifestSha256) -ExpectedSignerThumbprint ([string]$payload.SignerThumbprint) -ExpectedProductVersion ([string]$payload.ProductVersion) -ExpectedTransactionId $manifestId -RequireReleaseId:($schemaVersion -eq 2)
        $componentBindingVerified=$false
        if($schemaVersion -eq 2) {
            $bindingModule=Join-Path $PSScriptRoot 'MicBridge.ApplicationComponentReceiptBinding.psm1'
            if(-not (Test-Path -LiteralPath $bindingModule -PathType Leaf)) { throw 'Application component receipt binding verifier is missing.' }
            Import-Module -Name $bindingModule -Force -ErrorAction Stop
            $componentBindingVerification=Test-MBApplicationComponentReceiptBinding -InstallRoot $root -ExpectedInstallTransactionId $manifestId -ExpectedReleaseId ([guid]::Parse([string]$releaseManifestVerification.ReleaseId)) -Binding $payload.ComponentManifestBinding -InstalledFiles @($records.ToArray()) -TrustedSignerThumbprints @([string]$payload.SignerThumbprint) -PinFiles
            if(-not $componentBindingVerification.ComponentManifestVerified -or -not $componentBindingVerification.ComponentFilesVerified -or -not $componentBindingVerification.ComponentFilesPinned -or $componentBindingVerification.ComponentId -cne 'MicBridgeAPO.Application' -or $componentBindingVerification.OwnershipProven -or $componentBindingVerification.ComOwnershipProven -or $componentBindingVerification.IsExecutionAuthorized) { throw 'Application component receipt binding failed independent verification.' }
            $componentBindingVerified=$true
        }
        [pscustomobject]@{
            IsReadOnly=$true
            ReceiptIntegrityVerified=$true
            SchemaVersion=$schemaVersion
            ComponentManifestBindingVerified=$componentBindingVerified
            MachineBound=$true
            InstalledFilesVerified=[bool]$VerifyInstalledFiles
            ApplicationFilesIntegrityVerified=$true
            ApplicationTransactionId=$appId.ToString('D')
            ReleaseManifestTransactionId=$manifestId.ToString('D')
            ProductVersion=[string]$payload.ProductVersion
            ReleaseManifestSha256=[string]$payload.ReleaseManifestSha256
            SignerThumbprint=[string]$payload.SignerThumbprint
            ComponentReleaseId=$(if($schemaVersion -eq 2){[string]$componentBindingVerification.ReleaseId}else{$null})
            ComponentTransactionId=$(if($schemaVersion -eq 2){[string]$componentBindingVerification.ComponentTransactionId}else{$null})
            InstallRoot=$root
            InstalledFiles=@($records.ToArray())
            OwnershipProven=$false
            ComOwnershipProven=$false
            IsExecutionAuthorized=$false
        }
    } finally {
        if($null -ne $componentBindingVerification) { Close-MBApplicationComponentReceiptBinding -Verification $componentBindingVerification }
        [Array]::Clear($bytes,0,$bytes.Length)
        if ($entropy) { [Array]::Clear($entropy,0,$entropy.Length) }
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}

Export-ModuleMember -Function New-MBApplicationInstallReceipt,Test-MBApplicationInstallReceipt
