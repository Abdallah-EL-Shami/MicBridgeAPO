Set-StrictMode -Version Latest

function Get-MBEndpointDetachBindingEntropy {
    param([Parameter(Mandatory)][string]$JournalPath)
    $canonical = [IO.Path]::GetFullPath($JournalPath)
    $bytes = [Text.Encoding]::UTF8.GetBytes("MicBridgeAPO.EndpointDetachBinding.v1|$canonical")
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ,$sha.ComputeHash($bytes) } finally { $sha.Dispose(); [Array]::Clear($bytes,0,$bytes.Length) }
}

function Test-MBEndpointDetachBoundFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$ExpectedSha256,[Parameter(Mandatory)][string]$Label)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$DetachTransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$CompositeBaselinePath,
        [Parameter(Mandatory)][string]$PostInstallStatePath
    )
    Add-Type -AssemblyName System.Security
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $ReceiptVerification = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if ($DetachTransactionId -eq [guid]::Empty -or $DeviceId -eq [guid]::Empty) { throw 'Detach binding transaction and endpoint IDs must be non-empty.' }
    foreach ($name in @('ReceiptIntegrityVerified','MachineBound','TransactionId','ReleaseManifestSha256','BaselineEvidenceSha256','CompositeBaselineEvidenceSha256','PostInstallStateEvidenceSha256')) {
        if ($ReceiptVerification.PSObject.Properties.Name -notcontains $name) { throw "Authenticated receipt is missing '$name'." }
    }
    if (-not $ReceiptVerification.ReceiptIntegrityVerified -or -not $ReceiptVerification.MachineBound) { throw 'Authenticated install receipt is not verified.' }
    $installTransaction = [guid]::Empty
    if (-not [guid]::TryParse([string]$ReceiptVerification.TransactionId,[ref]$installTransaction) -or $installTransaction -eq [guid]::Empty) { throw 'Install transaction identity is invalid.' }
    $paths = [ordered]@{}
    foreach ($entry in @(
        @{Name='ReceiptPath';Value=$ReceiptPath},
        @{Name='BaselinePath';Value=$BaselinePath},
        @{Name='CompositeBaselinePath';Value=$CompositeBaselinePath},
        @{Name='PostInstallStatePath';Value=$PostInstallStatePath}
    )) {
        $digestName = switch ($entry.Name) {
            'BaselinePath' { 'BaselineEvidenceSha256' }
            'CompositeBaselinePath' { 'CompositeBaselineEvidenceSha256' }
            'PostInstallStatePath' { 'PostInstallStateEvidenceSha256' }
            default { $null }
        }
        $full = [IO.Path]::GetFullPath([string]$entry.Value)
        if ($digestName) { $full = Test-MBEndpointDetachBoundFile -Path $full -ExpectedSha256 ([string]$ReceiptVerification.$digestName) -Label $entry.Name }
        else {
            $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
            if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw "Detach binding input $($entry.Name) must be a regular non-reparse file." }
        }
        $paths[$entry.Name] = $full
    }
    $digests = [ordered]@{
        ReleaseManifestSha256=[string]$ReceiptVerification.ReleaseManifestSha256
        BaselineEvidenceSha256=[string]$ReceiptVerification.BaselineEvidenceSha256
        CompositeBaselineEvidenceSha256=[string]$ReceiptVerification.CompositeBaselineEvidenceSha256
        PostInstallStateEvidenceSha256=[string]$ReceiptVerification.PostInstallStateEvidenceSha256
    }
    foreach ($name in $digests.Keys) {
        if ([string]$digests[$name] -notmatch '^[A-Fa-f0-9]{64}$') { throw "Detach binding digest '$name' is invalid." }
        $digests[$name] = ([string]$digests[$name]).ToUpperInvariant()
    }
    $payload = [ordered]@{
        SchemaVersion=1
        Operation='EndpointDetach'
        DetachTransactionId=$DetachTransactionId.ToString('D')
        InstallTransactionId=$installTransaction.ToString('D')
        DeviceId=$DeviceId.ToString('D')
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        Paths=$paths
        Digests=$digests
    }
    $target = [IO.Path]::GetFullPath($JournalPath) + '.binding'
    $parent = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Detach binding parent directory must already exist.' }
    if (Test-Path -LiteralPath $target) { throw 'Detach journal binding already exists; refusing to overwrite.' }
    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $JournalPath
    $plain = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress))
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($target) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None,4096,[IO.FileOptions]::WriteThrough)
        try { $stream.Write($protected,0,$protected.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        [IO.File]::Move($temp,$target)
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    return [pscustomobject]@{ Created=$true; BindingPath=$target; DetachTransactionId=$DetachTransactionId.ToString('D'); InstallTransactionId=$installTransaction.ToString('D'); DeviceId=$DeviceId.ToString('D'); Protection='DPAPI-LocalMachine'; IsExecutionAuthorized=$false; OwnershipProven=$false }
}

function Test-MBEndpointDetachJournalBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId,
        [Parameter(Mandatory)][guid]$ExpectedDetachTransactionId,
        [Parameter(Mandatory)][string]$ReceiptPath
    )
    Add-Type -AssemblyName System.Security
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $ReceiptVerification = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if (-not $ReceiptVerification.ReceiptIntegrityVerified -or -not $ReceiptVerification.MachineBound) { throw 'Install receipt authentication failed.' }
    $journal = Get-Content -LiteralPath $JournalPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($journal.Operation -ne 'EndpointDetach' -or [guid]$journal.DeviceId -ne $ExpectedDeviceId -or [guid]$journal.TransactionId -ne $ExpectedDetachTransactionId) { throw 'Detach journal operation or identity does not match the requested transaction.' }
    $bindingPath = [IO.Path]::GetFullPath($JournalPath) + '.binding'
    $item = Get-Item -LiteralPath $bindingPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Detach journal binding must be a regular non-reparse file.' }
    $bytes = [IO.File]::ReadAllBytes($bindingPath)
    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $JournalPath
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        foreach ($entry in @(
            @{Path=[string]$payload.Paths.BaselinePath;Digest=[string]$ReceiptVerification.BaselineEvidenceSha256;Label='baseline'},
            @{Path=[string]$payload.Paths.CompositeBaselinePath;Digest=[string]$ReceiptVerification.CompositeBaselineEvidenceSha256;Label='composite baseline'},
            @{Path=[string]$payload.Paths.PostInstallStatePath;Digest=[string]$ReceiptVerification.PostInstallStateEvidenceSha256;Label='post-install state'}
        )) { [void](Test-MBEndpointDetachBoundFile -Path $entry.Path -ExpectedSha256 $entry.Digest -Label $entry.Label) }
        if ($payload.SchemaVersion -ne 1 -or $payload.Operation -ne 'EndpointDetach' -or
            [guid]$payload.DetachTransactionId -ne $ExpectedDetachTransactionId -or
            [guid]$payload.DeviceId -ne $ExpectedDeviceId -or
            [guid]$payload.InstallTransactionId -ne [guid]$ReceiptVerification.TransactionId -or
            -not [string]::Equals([string]$payload.Digests.ReleaseManifestSha256,[string]$ReceiptVerification.ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.BaselineEvidenceSha256,[string]$ReceiptVerification.BaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.CompositeBaselineEvidenceSha256,[string]$ReceiptVerification.CompositeBaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.PostInstallStateEvidenceSha256,[string]$ReceiptVerification.PostInstallStateEvidenceSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'DPAPI detach journal binding does not match the authenticated install receipt and journal identity.'
        }
        [pscustomobject]@{ IsReadOnly=$true; BindingIntegrityVerified=$true; JournalIdentityVerified=$true; InstallTransactionBound=$true; DeviceIdentityVerified=$true; Paths=$payload.Paths; Digests=$payload.Digests; OwnershipProven=$false; IsExecutionAuthorized=$false }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}

Export-ModuleMember -Function New-MBEndpointDetachJournalBinding,Test-MBEndpointDetachJournalBinding
) { throw "Detach binding $Label digest is invalid." }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw "Detach binding $Label must be a regular non-reparse file." }
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) { throw "Detach binding $Label does not match the authenticated receipt digest." }
    return [IO.Path]::GetFullPath($Path)
}

function New-MBEndpointDetachJournalBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$DetachTransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][string]$ReceiptPath,
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$CompositeBaselinePath,
        [Parameter(Mandatory)][string]$PostInstallStatePath
    )
    Add-Type -AssemblyName System.Security
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $ReceiptVerification = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if ($DetachTransactionId -eq [guid]::Empty -or $DeviceId -eq [guid]::Empty) { throw 'Detach binding transaction and endpoint IDs must be non-empty.' }
    foreach ($name in @('ReceiptIntegrityVerified','MachineBound','TransactionId','ReleaseManifestSha256','BaselineEvidenceSha256','CompositeBaselineEvidenceSha256','PostInstallStateEvidenceSha256')) {
        if ($ReceiptVerification.PSObject.Properties.Name -notcontains $name) { throw "Authenticated receipt is missing '$name'." }
    }
    if (-not $ReceiptVerification.ReceiptIntegrityVerified -or -not $ReceiptVerification.MachineBound) { throw 'Authenticated install receipt is not verified.' }
    $installTransaction = [guid]::Empty
    if (-not [guid]::TryParse([string]$ReceiptVerification.TransactionId,[ref]$installTransaction) -or $installTransaction -eq [guid]::Empty) { throw 'Install transaction identity is invalid.' }
    $paths = [ordered]@{}
    foreach ($entry in @(
        @{Name='ReceiptPath';Value=$ReceiptPath},
        @{Name='BaselinePath';Value=$BaselinePath},
        @{Name='CompositeBaselinePath';Value=$CompositeBaselinePath},
        @{Name='PostInstallStatePath';Value=$PostInstallStatePath}
    )) {
        $full = [IO.Path]::GetFullPath([string]$entry.Value)
        $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
        if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw "Detach binding input $($entry.Name) must be a regular non-reparse file." }
        $paths[$entry.Name] = $full
    }
    $digests = [ordered]@{
        ReleaseManifestSha256=[string]$ReceiptVerification.ReleaseManifestSha256
        BaselineEvidenceSha256=[string]$ReceiptVerification.BaselineEvidenceSha256
        CompositeBaselineEvidenceSha256=[string]$ReceiptVerification.CompositeBaselineEvidenceSha256
        PostInstallStateEvidenceSha256=[string]$ReceiptVerification.PostInstallStateEvidenceSha256
    }
    foreach ($name in $digests.Keys) {
        if ([string]$digests[$name] -notmatch '^[A-Fa-f0-9]{64}$') { throw "Detach binding digest '$name' is invalid." }
        $digests[$name] = ([string]$digests[$name]).ToUpperInvariant()
    }
    $payload = [ordered]@{
        SchemaVersion=1
        Operation='EndpointDetach'
        DetachTransactionId=$DetachTransactionId.ToString('D')
        InstallTransactionId=$installTransaction.ToString('D')
        DeviceId=$DeviceId.ToString('D')
        CreatedUtc=[DateTime]::UtcNow.ToString('o')
        Paths=$paths
        Digests=$digests
    }
    $target = [IO.Path]::GetFullPath($JournalPath) + '.binding'
    $parent = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Detach binding parent directory must already exist.' }
    if (Test-Path -LiteralPath $target) { throw 'Detach journal binding already exists; refusing to overwrite.' }
    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $JournalPath
    $plain = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress))
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($target) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None,4096,[IO.FileOptions]::WriteThrough)
        try { $stream.Write($protected,0,$protected.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        [IO.File]::Move($temp,$target)
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    return [pscustomobject]@{ Created=$true; BindingPath=$target; DetachTransactionId=$DetachTransactionId.ToString('D'); InstallTransactionId=$installTransaction.ToString('D'); DeviceId=$DeviceId.ToString('D'); Protection='DPAPI-LocalMachine'; IsExecutionAuthorized=$false; OwnershipProven=$false }
}

function Test-MBEndpointDetachJournalBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId,
        [Parameter(Mandatory)][guid]$ExpectedDetachTransactionId,
        [Parameter(Mandatory)][string]$ReceiptPath
    )
    Add-Type -AssemblyName System.Security
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $ReceiptVerification = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if (-not $ReceiptVerification.ReceiptIntegrityVerified -or -not $ReceiptVerification.MachineBound) { throw 'Install receipt authentication failed.' }
    $journal = Get-Content -LiteralPath $JournalPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($journal.Operation -ne 'EndpointDetach' -or [guid]$journal.DeviceId -ne $ExpectedDeviceId -or [guid]$journal.TransactionId -ne $ExpectedDetachTransactionId) { throw 'Detach journal operation or identity does not match the requested transaction.' }
    $bindingPath = [IO.Path]::GetFullPath($JournalPath) + '.binding'
    $item = Get-Item -LiteralPath $bindingPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Detach journal binding must be a regular non-reparse file.' }
    $bytes = [IO.File]::ReadAllBytes($bindingPath)
    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $JournalPath
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop
        if ($payload.SchemaVersion -ne 1 -or $payload.Operation -ne 'EndpointDetach' -or
            [guid]$payload.DetachTransactionId -ne $ExpectedDetachTransactionId -or
            [guid]$payload.DeviceId -ne $ExpectedDeviceId -or
            [guid]$payload.InstallTransactionId -ne [guid]$ReceiptVerification.TransactionId -or
            -not [string]::Equals([string]$payload.Digests.ReleaseManifestSha256,[string]$ReceiptVerification.ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.BaselineEvidenceSha256,[string]$ReceiptVerification.BaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.CompositeBaselineEvidenceSha256,[string]$ReceiptVerification.CompositeBaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.PostInstallStateEvidenceSha256,[string]$ReceiptVerification.PostInstallStateEvidenceSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'DPAPI detach journal binding does not match the authenticated install receipt and journal identity.'
        }
        [pscustomobject]@{ IsReadOnly=$true; BindingIntegrityVerified=$true; JournalIdentityVerified=$true; InstallTransactionBound=$true; DeviceIdentityVerified=$true; Paths=$payload.Paths; Digests=$payload.Digests; OwnershipProven=$false; IsExecutionAuthorized=$false }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}

Export-ModuleMember -Function New-MBEndpointDetachJournalBinding,Test-MBEndpointDetachJournalBinding
