Set-StrictMode -Version Latest

function Get-MBEndpointDetachBindingEntropy {
    param([Parameter(Mandatory)][string]$JournalPath)
    $canonical = [IO.Path]::GetFullPath($JournalPath)
    $inputBytes = [Text.Encoding]::UTF8.GetBytes("MicBridgeAPO.EndpointDetachBinding.v1|$canonical")
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ,$sha.ComputeHash($inputBytes)
    } finally {
        $sha.Dispose()
        [Array]::Clear($inputBytes,0,$inputBytes.Length)
    }
}

function Test-MBEndpointDetachBoundFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$ExpectedSha256,
        [Parameter(Mandatory)][string]$Label
    )
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {
        throw "Detach binding $Label digest is invalid."
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw "Detach binding $Label must be a regular non-reparse file."
    }
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not $actual.Equals($ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Detach binding $Label does not match the authenticated receipt digest."
    }
    return [IO.Path]::GetFullPath($Path)
}

function Get-MBEndpointDetachAuthenticatedReceipt {
    param([Parameter(Mandatory)][string]$ReceiptPath)
    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $verification = Test-MBInstallTransactionReceipt -ReceiptPath $ReceiptPath
    if (-not $verification.ReceiptIntegrityVerified -or -not $verification.MachineBound) {
        throw 'Install receipt authentication failed.'
    }
    $installTransaction = [guid]::Empty
    if (-not [guid]::TryParse([string]$verification.TransactionId,[ref]$installTransaction) -or $installTransaction -eq [guid]::Empty) {
        throw 'Install transaction identity is invalid.'
    }
    foreach ($name in @('ReleaseManifestSha256','BaselineEvidenceSha256','CompositeBaselineEvidenceSha256','PostInstallStateEvidenceSha256')) {
        if ([string]$verification.$name -notmatch '^[A-Fa-f0-9]{64}$') {
            throw "Authenticated receipt digest '$name' is invalid."
        }
    }
    return $verification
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
    if ($DetachTransactionId -eq [guid]::Empty -or $DeviceId -eq [guid]::Empty) {
        throw 'Detach binding transaction and endpoint IDs must be non-empty.'
    }
    $receipt = Get-MBEndpointDetachAuthenticatedReceipt -ReceiptPath $ReceiptPath
    $paths = [ordered]@{}
    $paths.ReceiptPath = [IO.Path]::GetFullPath($ReceiptPath)
    $receiptItem = Get-Item -LiteralPath $paths.ReceiptPath -Force -ErrorAction Stop
    if ($receiptItem.PSIsContainer -or (($receiptItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Detach binding receipt must be a regular non-reparse file.'
    }
    $paths.BaselinePath = Test-MBEndpointDetachBoundFile -Path $BaselinePath -ExpectedSha256 ([string]$receipt.BaselineEvidenceSha256) -Label 'baseline'
    $paths.CompositeBaselinePath = Test-MBEndpointDetachBoundFile -Path $CompositeBaselinePath -ExpectedSha256 ([string]$receipt.CompositeBaselineEvidenceSha256) -Label 'composite baseline'
    $paths.PostInstallStatePath = Test-MBEndpointDetachBoundFile -Path $PostInstallStatePath -ExpectedSha256 ([string]$receipt.PostInstallStateEvidenceSha256) -Label 'post-install state'

    $payload = [ordered]@{
        SchemaVersion = 1
        Operation = 'EndpointDetach'
        DetachTransactionId = $DetachTransactionId.ToString('D')
        InstallTransactionId = ([guid]$receipt.TransactionId).ToString('D')
        DeviceId = $DeviceId.ToString('D')
        CreatedUtc = [DateTime]::UtcNow.ToString('o')
        Paths = $paths
        Digests = [ordered]@{
            ReleaseManifestSha256 = ([string]$receipt.ReleaseManifestSha256).ToUpperInvariant()
            BaselineEvidenceSha256 = ([string]$receipt.BaselineEvidenceSha256).ToUpperInvariant()
            CompositeBaselineEvidenceSha256 = ([string]$receipt.CompositeBaselineEvidenceSha256).ToUpperInvariant()
            PostInstallStateEvidenceSha256 = ([string]$receipt.PostInstallStateEvidenceSha256).ToUpperInvariant()
        }
    }

    $canonicalJournal = [IO.Path]::GetFullPath($JournalPath)
    $target = $canonicalJournal + '.binding'
    $parent = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        throw 'Detach binding parent directory must already exist.'
    }
    if (Test-Path -LiteralPath $target) {
        throw 'Detach journal binding already exists; refusing to overwrite.'
    }

    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $canonicalJournal
    $plain = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 8 -Compress))
    $protected = $null
    $temp = Join-Path $parent ('.' + [IO.Path]::GetFileName($target) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = New-Object IO.FileStream($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None,4096,[IO.FileOptions]::WriteThrough)
        try {
            $stream.Write($protected,0,$protected.Length)
            $stream.Flush($true)
        } finally {
            $stream.Dispose()
        }
        [IO.File]::Move($temp,$target)
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($protected) { [Array]::Clear($protected,0,$protected.Length) }
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    return [pscustomobject]@{
        Created = $true
        BindingPath = $target
        DetachTransactionId = $DetachTransactionId.ToString('D')
        InstallTransactionId = ([guid]$receipt.TransactionId).ToString('D')
        DeviceId = $DeviceId.ToString('D')
        Protection = 'DPAPI-LocalMachine'
        IsExecutionAuthorized = $false
        OwnershipProven = $false
    }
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
    $receipt = Get-MBEndpointDetachAuthenticatedReceipt -ReceiptPath $ReceiptPath
    $canonicalJournal = [IO.Path]::GetFullPath($JournalPath)
    $journal = Get-Content -LiteralPath $canonicalJournal -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($journal.Operation -ne 'EndpointDetach' -or
        [guid]$journal.DeviceId -ne $ExpectedDeviceId -or
        [guid]$journal.TransactionId -ne $ExpectedDetachTransactionId) {
        throw 'Detach journal operation or identity does not match the requested transaction.'
    }

    $bindingPath = $canonicalJournal + '.binding'
    $bindingItem = Get-Item -LiteralPath $bindingPath -Force -ErrorAction Stop
    if ($bindingItem.PSIsContainer -or (($bindingItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Detach journal binding must be a regular non-reparse file.'
    }

    $bytes = [IO.File]::ReadAllBytes($bindingPath)
    $entropy = Get-MBEndpointDetachBindingEntropy -JournalPath $canonicalJournal
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes,$entropy,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        $payload = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json -ErrorAction Stop

        if (-not [string]::Equals([IO.Path]::GetFullPath([string]$payload.Paths.ReceiptPath),[IO.Path]::GetFullPath($ReceiptPath),[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Detach binding receipt path does not match the supplied authenticated receipt.'
        }
        [void](Test-MBEndpointDetachBoundFile -Path ([string]$payload.Paths.BaselinePath) -ExpectedSha256 ([string]$receipt.BaselineEvidenceSha256) -Label 'baseline')
        [void](Test-MBEndpointDetachBoundFile -Path ([string]$payload.Paths.CompositeBaselinePath) -ExpectedSha256 ([string]$receipt.CompositeBaselineEvidenceSha256) -Label 'composite baseline')
        [void](Test-MBEndpointDetachBoundFile -Path ([string]$payload.Paths.PostInstallStatePath) -ExpectedSha256 ([string]$receipt.PostInstallStateEvidenceSha256) -Label 'post-install state')

        if ($payload.SchemaVersion -ne 1 -or
            $payload.Operation -ne 'EndpointDetach' -or
            [guid]$payload.DetachTransactionId -ne $ExpectedDetachTransactionId -or
            [guid]$payload.DeviceId -ne $ExpectedDeviceId -or
            [guid]$payload.InstallTransactionId -ne [guid]$receipt.TransactionId -or
            -not [string]::Equals([string]$payload.Digests.ReleaseManifestSha256,[string]$receipt.ReleaseManifestSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.BaselineEvidenceSha256,[string]$receipt.BaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.CompositeBaselineEvidenceSha256,[string]$receipt.CompositeBaselineEvidenceSha256,[StringComparison]::OrdinalIgnoreCase) -or
            -not [string]::Equals([string]$payload.Digests.PostInstallStateEvidenceSha256,[string]$receipt.PostInstallStateEvidenceSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'DPAPI detach journal binding does not match the authenticated install receipt and journal identity.'
        }

        return [pscustomobject]@{
            IsReadOnly = $true
            BindingIntegrityVerified = $true
            JournalIdentityVerified = $true
            InstallTransactionBound = $true
            DeviceIdentityVerified = $true
            Paths = $payload.Paths
            Digests = $payload.Digests
            OwnershipProven = $false
            IsExecutionAuthorized = $false
        }
    } finally {
        [Array]::Clear($bytes,0,$bytes.Length)
        [Array]::Clear($entropy,0,$entropy.Length)
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}


function Read-MBEndpointDetachJournalForResume {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$ExpectedDeviceId,
        [Parameter(Mandatory)][guid]$ExpectedDetachTransactionId,
        [Parameter(Mandatory)][string]$ReceiptPath
    )

    # Authenticate the sidecar, install receipt, evidence digests, and journal
    # identity BEFORE invoking the generic reader. The generic reader may repair
    # a .previous journal, so it must never run ahead of this gate.
    $binding = Test-MBEndpointDetachJournalBinding -JournalPath $JournalPath -ExpectedDeviceId $ExpectedDeviceId -ExpectedDetachTransactionId $ExpectedDetachTransactionId -ReceiptPath $ReceiptPath
    if (-not $binding.IsReadOnly -or
        -not $binding.BindingIntegrityVerified -or
        -not $binding.JournalIdentityVerified -or
        -not $binding.InstallTransactionBound -or
        -not $binding.DeviceIdentityVerified -or
        [bool]$binding.OwnershipProven -or
        [bool]$binding.IsExecutionAuthorized) {
        throw 'EndpointDetach resume: journal binding failed its read-only, identity, or fail-closed capability contract.'
    }

    if (-not (Get-Command -Name Read-MBRecoveryJournal -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'EndpointDetach resume: recovery journal module must be imported by the caller before the binding-gated reader is used.'
    }
    $stepIds = @('RestoreEndpointValues','RestoreEndpointAcl')
    $journal = Read-MBRecoveryJournal -Path $JournalPath -ExpectedOperation EndpointDetach -ExpectedDeviceId $ExpectedDeviceId -ExpectedStepIds $stepIds
    if ($journal.TransactionId -ne $ExpectedDetachTransactionId.ToString('D')) {
        throw 'EndpointDetach resume: recovery journal transaction identity changed after binding verification.'
    }

    $journal | Add-Member -NotePropertyName BindingVerified -NotePropertyValue $true -Force
    $journal | Add-Member -NotePropertyName OwnershipProven -NotePropertyValue $false -Force
    $journal | Add-Member -NotePropertyName IsExecutionAuthorized -NotePropertyValue $false -Force
    return $journal
}

Export-ModuleMember -Function New-MBEndpointDetachJournalBinding,Test-MBEndpointDetachJournalBinding,Read-MBEndpointDetachJournalForResume
