Set-StrictMode -Version Latest

function Get-MBInstallerCanonicalPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}

function Get-MBInstallerCleanupCandidate {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$AllowedRoot,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Cleanup candidate SHA-256 is invalid.' }
    $rootItem = Get-Item -LiteralPath $AllowedRoot -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Cleanup root must be a real, non-reparse-point directory.'
    }
    $root = Get-MBInstallerCanonicalPath -Path $AllowedRoot
    $full = [IO.Path]::GetFullPath($Path)
    $parent = Get-MBInstallerCanonicalPath -Path (Split-Path -Parent $full)
    if (-not [string]::Equals($parent,$root,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Cleanup candidate must be a direct child of the installer-owned directory.'
    }
    $leaf = [IO.Path]::GetFileName($full)
    if ($leaf -notmatch '^\.MicBridgeAPO\.publish\.[0-9a-fA-F]{32}\.bak$' -or $leaf.Contains(':')) {
        throw 'Cleanup candidate name is outside the installer publish-backup namespace.'
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Cleanup candidate must be a regular, non-reparse-point file.'
    }
    $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not [string]::Equals($actual,$ExpectedSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Cleanup candidate hash differs from the transaction-recorded original DLL; preserving it.'
    }
    return [pscustomobject]@{ Path=$full; Sha256=$actual }
}

function Read-MBInstallerCleanupQueue {
    param([Parameter(Mandatory)][string]$QueuePath)
    if (-not (Test-Path -LiteralPath $QueuePath -PathType Leaf)) { return @() }
    $item = Get-Item -LiteralPath $QueuePath -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Deferred cleanup queue cannot be a reparse point.' }
    $document = Get-Content -LiteralPath $QueuePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($document.SchemaVersion -ne 1 -or $document.ProductId -ne 'MicBridgeAPO' -or
        $document.PSObject.Properties.Name -notcontains 'Entries') {
        throw 'Deferred cleanup queue schema or product identity is invalid.'
    }
    $entries = @($document.Entries)
    foreach ($entry in $entries) {
        if ([string]::IsNullOrWhiteSpace([string]$entry.Path) -or
            [string]$entry.Sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            [string]$entry.TransactionId -notmatch '^[A-Fa-f0-9-]{36}$') {
            throw 'Deferred cleanup queue contains an invalid record; no queued file was deleted.'
        }
    }
    return $entries
}

function Write-MBInstallerCleanupQueue {
    param([Parameter(Mandatory)][string]$QueuePath,[object[]]$Entries = @())
    $fullQueue = [IO.Path]::GetFullPath($QueuePath)
    $parent = Split-Path -Parent $fullQueue
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw 'Deferred cleanup queue parent directory is missing.' }
    $parentItem = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Deferred cleanup queue parent cannot be a reparse point.' }
    $payload = [ordered]@{ SchemaVersion=1; ProductId='MicBridgeAPO'; UpdatedUtc=[DateTime]::UtcNow.ToString('o'); Entries=@($Entries) }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$payload) -Depth 6
    $temp = Join-Path $parent ('.MicBridgeAPO-cleanup-queue.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp,$json,(New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $fullQueue -PathType Leaf) {
            $backup = Join-Path $parent ('.MicBridgeAPO-cleanup-queue.' + [guid]::NewGuid().ToString('N') + '.bak')
            if (Test-Path -LiteralPath $backup) { throw 'Deferred cleanup queue replacement backup already exists.' }
            [IO.File]::Replace($temp,$fullQueue,$backup,$true)
            if (Test-Path -LiteralPath $backup -PathType Leaf) {
                try { [IO.File]::Delete($backup) } catch {}
            }
        } elseif (Test-Path -LiteralPath $fullQueue) {
            throw 'Deferred cleanup queue destination is not a regular file.'
        } else {
            [IO.File]::Move($temp,$fullQueue)
        }
    } finally {
        if (Test-Path -LiteralPath $temp -PathType Leaf) {
            try { [IO.File]::Delete($temp) } catch {}
        }
    }
}

function Invoke-MBInstallerPendingFileCleanup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$QueuePath,
        [Parameter(Mandatory)][string]$AllowedRoot
    )
    $entries = @(Read-MBInstallerCleanupQueue -QueuePath $QueuePath)
    $remaining = New-Object 'System.Collections.Generic.List[object]'
    $results = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $entries) {
        try {
            $candidate = Get-MBInstallerCleanupCandidate -Path ([string]$entry.Path) -AllowedRoot $AllowedRoot -ExpectedSha256 ([string]$entry.Sha256)
            if ($null -eq $candidate) {
                $results.Add([pscustomobject]@{Path=[string]$entry.Path;Status='AlreadyAbsent';Message='Previously queued file is already absent.'})
                continue
            }
            [IO.File]::Delete($candidate.Path)
            if (Test-Path -LiteralPath $candidate.Path) { throw 'Delete API returned without removing the candidate.' }
            $results.Add([pscustomobject]@{Path=$candidate.Path;Status='Deleted';Message='Verified installer-owned transient backup was deleted.'})
        } catch {
            $remaining.Add($entry)
            $results.Add([pscustomobject]@{Path=[string]$entry.Path;Status='Deferred';Message=$_.Exception.Message})
        }
    }
    Write-MBInstallerCleanupQueue -QueuePath $QueuePath -Entries @($remaining.ToArray())
    return $results.ToArray()
}

function Register-MBInstallerPendingFileCleanup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$AllowedRoot,
        [Parameter(Mandatory)][string]$ExpectedSha256,
        [Parameter(Mandatory)][string]$QueuePath,
        [Parameter(Mandatory)][string]$TransactionId
    )
    $candidate = Get-MBInstallerCleanupCandidate -Path $Path -AllowedRoot $AllowedRoot -ExpectedSha256 $ExpectedSha256
    if ($null -eq $candidate) {
        return [pscustomobject]@{Path=[IO.Path]::GetFullPath($Path);Status='AlreadyAbsent';Message='Transient publish backup is already absent.'}
    }
    $tx = [guid]::Empty
    if (-not [guid]::TryParse($TransactionId,[ref]$tx) -or $tx -eq [guid]::Empty) { throw 'Cleanup transaction ID is invalid.' }
    $entries = @(Read-MBInstallerCleanupQueue -QueuePath $QueuePath)
    $existing = @($entries | Where-Object { [string]::Equals([IO.Path]::GetFullPath([string]$_.Path),$candidate.Path,[StringComparison]::OrdinalIgnoreCase) })
    if ($existing.Count -gt 0) {
        if (-not [string]::Equals([string]$existing[0].Sha256,$candidate.Sha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'An existing deferred cleanup record has a conflicting hash; preserving the file.'
        }
    } else {
        $entries += [pscustomobject]@{Path=$candidate.Path;Sha256=$candidate.Sha256;TransactionId=$tx.ToString();CreatedUtc=[DateTime]::UtcNow.ToString('o')}
        Write-MBInstallerCleanupQueue -QueuePath $QueuePath -Entries $entries
    }
    $results = @(Invoke-MBInstallerPendingFileCleanup -QueuePath $QueuePath -AllowedRoot $AllowedRoot)
    $match = @($results | Where-Object { [string]::Equals([string]$_.Path,$candidate.Path,[StringComparison]::OrdinalIgnoreCase) } | Select-Object -Last 1)
    if ($match.Count -eq 0) { throw 'Cleanup manager did not return a result for the registered publish backup.' }
    return $match[0]
}

Export-ModuleMember -Function Register-MBInstallerPendingFileCleanup,Invoke-MBInstallerPendingFileCleanup
