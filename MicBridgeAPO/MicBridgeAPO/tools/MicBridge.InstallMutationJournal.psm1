Set-StrictMode -Version Latest

function ConvertTo-MBInstallMutationJsonLine {
    param([Parameter(Mandatory)][object]$Value)
    return (ConvertTo-Json -InputObject $Value -Depth 8 -Compress) + [char]10
}

function Get-MBInstallMutationJournalLines {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parentPath = Split-Path -Parent $fullPath
    $parentItem = Get-Item -LiteralPath $parentPath -Force -ErrorAction Stop
    if (-not $parentItem.PSIsContainer -or (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Install mutation journal parent must be a real non-reparse directory.'
    }
    $item = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Install mutation journal must be a regular non-reparse file.'
    }
    $lines = [IO.File]::ReadAllLines($Path,[Text.UTF8Encoding]::new($false,$true))
    if ($lines.Count -lt 1 -or [string]::IsNullOrWhiteSpace($lines[0])) { throw 'Install mutation journal header is missing.' }
    $header = $lines[0] | ConvertFrom-Json -ErrorAction Stop
    if ([int]$header.SchemaVersion -ne 1 -or $header.RecordType -ne 'Header' -or
        [guid]$header.TransactionId -ne $TransactionId -or [guid]$header.DeviceId -ne $DeviceId) {
        throw 'Install mutation journal identity or schema mismatch.'
    }
    if ($null -ne $header.ParentOperationId) {
        $headerParentOperationId = [guid]::Empty
        if (-not [guid]::TryParse([string]$header.ParentOperationId,[ref]$headerParentOperationId) -or $headerParentOperationId -eq [guid]::Empty) {
            throw 'Install mutation journal parent operation identity is malformed.'
        }
    }
    $raw = [IO.File]::ReadAllBytes($Path)
    try {
        if ($raw.Length -eq 0 -or $raw[$raw.Length - 1] -ne 10) { throw 'Install mutation journal has an incomplete trailing record; refusing to append.' }
    } finally { [Array]::Clear($raw,0,$raw.Length) }
    return ,$lines
}

function New-MBInstallMutationJournal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][guid]$TransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [guid]$ParentOperationId = [guid]::Empty
    )
    if ($TransactionId -eq [guid]::Empty -or $DeviceId -eq [guid]::Empty) { throw 'Install mutation journal requires non-empty transaction and endpoint identities.' }
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Parent $fullPath
    $directory = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (-not $directory.PSIsContainer -or (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Install mutation journal parent must be an existing non-reparse directory.' }
    if (Test-Path -LiteralPath $fullPath) { throw 'Install mutation journal already exists; refusing to overwrite.' }
    $header = [ordered]@{
        SchemaVersion = 1
        RecordType = 'Header'
        Operation = 'InstallRollback'
        TransactionId = $TransactionId.ToString('D')
        DeviceId = $DeviceId.ToString('D')
        ParentOperationId = if ($ParentOperationId -ne [guid]::Empty) { $ParentOperationId.ToString('D') } else { $null }
        CreatedUtc = [DateTimeOffset]::Now.ToString('o')
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-MBInstallMutationJsonLine -Value ([pscustomobject]$header)))
    $stream = $null
    try {
        $stream = New-Object IO.FileStream($fullPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read,4096,[IO.FileOptions]::WriteThrough)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally {
        if ($stream) { $stream.Dispose() }
        [Array]::Clear($bytes,0,$bytes.Length)
    }
    [pscustomobject]@{ Created=$true; Path=$fullPath; TransactionId=$TransactionId.ToString('D'); DeviceId=$DeviceId.ToString('D'); Durable=$true }
}

function Write-MBInstallMutationEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][ValidateSet('Intent','Succeeded','Failed')][string]$State,
        [Parameter(Mandatory)][string]$Operation,
        [string]$Detail = ''
    )
    if ([string]::IsNullOrWhiteSpace($Operation) -or $Operation.Length -gt 160) { throw 'Install mutation operation label is invalid.' }

    # Serialize writers through a sidecar lock. Validate/read the journal
    # before opening its append handle so readers never collide with our own
    # write handle and competing writers cannot allocate the same Sequence.
    $fullPath = [IO.Path]::GetFullPath($JournalPath)
    $lockStream = $null
    $stream = $null
    $bytes = $null
    try {
        # Validate the target and its parent before creating the lock file.
        $lines = Get-MBInstallMutationJournalLines -Path $fullPath -TransactionId $TransactionId -DeviceId $DeviceId
        $lockPath = $fullPath + '.lock'
        if (Test-Path -LiteralPath $lockPath) {
            $lockItem = Get-Item -LiteralPath $lockPath -Force -ErrorAction Stop
            if ($lockItem.PSIsContainer -or (($lockItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw 'Install mutation journal writer lock must be a regular non-reparse file.'
            }
        }
        # FileShare.None rejects a competing opener immediately; retry only
        # Windows sharing/lock violations so concurrent writers are serialized
        # instead of spuriously failing. Other I/O errors remain fail-closed.
        $lockDeadlineUtc = [DateTime]::UtcNow.AddSeconds(10)
        while ($null -eq $lockStream) {
            try {
                $lockStream = New-Object IO.FileStream($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,1,[IO.FileOptions]::WriteThrough)
            } catch [IO.IOException] {
                $lockErrorCode = $_.Exception.HResult -band 0xFFFF
                if ($lockErrorCode -notin @(32,33) -or [DateTime]::UtcNow -ge $lockDeadlineUtc) {
                    throw
                }
                Start-Sleep -Milliseconds 25
            }
        }
        # Re-read after acquiring the writer lock; another writer may have
        # completed between the initial path validation and lock acquisition.
        $lines = Get-MBInstallMutationJournalLines -Path $fullPath -TransactionId $TransactionId -DeviceId $DeviceId
        $report = Get-MBInstallMutationJournalReport -Path $fullPath -TransactionId $TransactionId -DeviceId $DeviceId
        $operationPending = @($report.PendingOperations | Where-Object { $_.Operation -ceq $Operation }).Count -gt 0
        if ($State -eq 'Intent' -and $operationPending) {
            throw "Cannot append Intent: operation '$Operation' already has an unresolved Intent."
        }
        if ($State -ne 'Intent' -and -not $operationPending) {
            throw "Cannot append ${State}: operation '$Operation' has no unresolved Intent."
        }
        $header = $lines[0] | ConvertFrom-Json -ErrorAction Stop
        $parentOperationId = if ($null -ne $header.ParentOperationId) { [string]$header.ParentOperationId } else { $null }
        if ($null -ne $parentOperationId) {
            $parsedParentOperationId = [guid]::Empty
            if (-not [guid]::TryParse($parentOperationId,[ref]$parsedParentOperationId) -or $parsedParentOperationId -eq [guid]::Empty) {
                throw 'Install mutation journal parent operation identity is malformed; refusing to append.'
            }
        }
        $sequence = [long]($lines.Count - 1)
        $record = [ordered]@{
            SchemaVersion = 1
            RecordType = 'Mutation'
            Sequence = $sequence
            State = $State
            Operation = $Operation
            TransactionId = $TransactionId.ToString('D')
            DeviceId = $DeviceId.ToString('D')
            ParentOperationId = $parentOperationId
            Timestamp = [DateTimeOffset]::Now.ToString('o')
            Detail = (($Detail -replace '[\r\n\t]+',' ').Trim())
        }
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-MBInstallMutationJsonLine -Value ([pscustomobject]$record)))
        $stream = New-Object IO.FileStream($fullPath,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::Read,4096,[IO.FileOptions]::WriteThrough)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
        [pscustomobject]@{ Sequence=$sequence; State=$State; Operation=$Operation; Durable=$true }
    } finally {
        if ($stream) { $stream.Dispose() }
        if ($lockStream) { $lockStream.Dispose() }
        if ($bytes) { [Array]::Clear($bytes,0,$bytes.Length) }
    }
}
function Invoke-MBInstallMutation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Intent -Operation $Operation)
    try {
        $result = & $Action
        [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Succeeded -Operation $Operation)
        return $result
    } catch {
        $failure = $_
        [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Failed -Operation $Operation -Detail $failure.Exception.Message)
        throw $failure
    }
}

function Get-MBInstallMutationJournalReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    $lines = Get-MBInstallMutationJournalLines -Path $Path -TransactionId $TransactionId -DeviceId $DeviceId
    $header = $lines[0] | ConvertFrom-Json -ErrorAction Stop
    if ($header.Operation -ne 'InstallRollback') { throw 'Mutation journal operation is not InstallRollback.' }
    $headerParentOperationId = if ($header.PSObject.Properties['ParentOperationId'] -and -not [string]::IsNullOrWhiteSpace([string]$header.ParentOperationId)) { [string]$header.ParentOperationId } else { $null }
    if (-not [string]::IsNullOrWhiteSpace($headerParentOperationId)) {
        $parsedParentOperationId = [guid]::Empty
        if (-not [guid]::TryParse($headerParentOperationId,[ref]$parsedParentOperationId) -or $parsedParentOperationId -eq [guid]::Empty) {
            throw 'Install mutation journal parent operation identity is malformed.'
        }
    }
    $operations = New-Object 'System.Collections.Generic.List[object]'
    $pending = @{}
    for ($index = 1; $index -lt $lines.Count; $index++) {
        $record = $lines[$index] | ConvertFrom-Json -ErrorAction Stop
        $recordParentOperationId = if ($record.PSObject.Properties['ParentOperationId'] -and -not [string]::IsNullOrWhiteSpace([string]$record.ParentOperationId)) { [string]$record.ParentOperationId } else { $null }
        if ([int]$record.SchemaVersion -ne 1 -or $record.RecordType -ne 'Mutation' -or
            [long]$record.Sequence -ne ($index - 1) -or
            [guid]$record.TransactionId -ne $TransactionId -or [guid]$record.DeviceId -ne $DeviceId -or
            $recordParentOperationId -cne $headerParentOperationId -or
            [string]::IsNullOrWhiteSpace([string]$record.Operation) -or
            $record.State -notin @('Intent','Succeeded','Failed')) {
            throw "Mutation journal record $index is malformed or out of sequence."
        }
        $key = [string]$record.Operation
        if ($record.State -eq 'Intent') {
            if ($pending.ContainsKey($key)) { throw "Mutation journal contains a second Intent without a terminal event for operation '$key'." }
            $pending[$key] = [pscustomobject]@{ Operation=$key; IntentSequence=[long]$record.Sequence; IntentTimestamp=[string]$record.Timestamp }
        } else {
            if (-not $pending.ContainsKey($key)) { throw "Mutation journal contains a terminal event without a matching Intent for operation '$key'." }
            $intent = $pending[$key]
            $operations.Add([pscustomobject]@{
                Operation=$key; State=[string]$record.State; IntentSequence=$intent.IntentSequence
                CompletionSequence=[long]$record.Sequence; IntentTimestamp=$intent.IntentTimestamp
                CompletionTimestamp=[string]$record.Timestamp; Detail=[string]$record.Detail
            })
            $pending.Remove($key)
        }
    }
    $pendingItems = @($pending.Values | Sort-Object IntentSequence)
    return [pscustomobject]@{
        Valid=$true; Operation='InstallRollback'; TransactionId=$TransactionId.ToString('D')
        DeviceId=$DeviceId.ToString('D'); ParentOperationId=$headerParentOperationId; RecordCount=$lines.Count
        CompletedOperations=@($operations.ToArray())
        PendingOperations=$pendingItems
        HasInterruptedOperations=($pendingItems.Count -gt 0)
        FailedOperations=@($operations.ToArray() | Where-Object State -eq 'Failed')
    }
}

function Get-MBInstallMutationRecoveryAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Report,
        [Parameter(Mandatory)][hashtable]$VerificationResults
    )
    if (-not [bool]$Report.Valid -or [string]$Report.Operation -cne 'InstallRollback') {
        throw 'Recovery assessment requires a valid InstallRollback mutation report.'
    }
    $review = New-Object 'System.Collections.Generic.List[object]'
    $pendingNames = @{}
    foreach ($pendingEntry in @($Report.PendingOperations)) {
        if ($null -ne $pendingEntry -and -not [string]::IsNullOrWhiteSpace([string]$pendingEntry.Operation)) {
            $pendingNames[[string]$pendingEntry.Operation] = $true
        }
    }
    $seen = @{}
    $entries = @()
    $entries += @($Report.PendingOperations)
    $entries += @($Report.FailedOperations)
    foreach ($entry in $entries) {
        if ($null -eq $entry) { continue }
        $name = [string]$entry.Operation
        if ([string]::IsNullOrWhiteSpace($name)) { throw 'Recovery assessment encountered an operation without a name.' }
        if ($seen.ContainsKey($name)) { continue }
        $seen[$name] = $true
        $evidence = 'Unknown'
        if ($VerificationResults.ContainsKey($name)) { $evidence = [string]$VerificationResults[$name] }
        if ($evidence -notin @('Restored','NotRestored','Unknown')) {
            throw "Recovery verification result for '$name' is invalid."
        }
        if ($evidence -ceq 'Restored') { $classification = 'AppliedButUnconfirmed' }
        elseif ($evidence -ceq 'NotRestored') { $classification = 'NotProvenRestored' }
        else { $classification = 'Indeterminate' }
        if ($pendingNames.ContainsKey($name)) { $journalState = 'Interrupted' }
        else { $journalState = 'Failed' }
        $review.Add([pscustomobject]@{
            Operation = $name
            JournalState = $journalState
            Verification = $evidence
            Classification = $classification
            RequiresManualReview = $true
            AutomaticResumeAllowed = $false
        })
    }
    return [pscustomobject]@{
        Valid = $true
        TransactionId = [string]$Report.TransactionId
        DeviceId = [string]$Report.DeviceId
        Items = @($review.ToArray())
        RequiresManualReview = ($review.Count -gt 0)
        AutomaticResumeAllowed = $false
        IsReadOnly = $true
    }
}

function Test-MBInstallMutationJournal {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    $lines = Get-MBInstallMutationJournalLines -Path $Path -TransactionId $TransactionId -DeviceId $DeviceId
    return [pscustomobject]@{ Valid=$true; RecordCount=$lines.Count; TransactionId=$TransactionId.ToString('D'); DeviceId=$DeviceId.ToString('D') }
}

Export-ModuleMember -Function New-MBInstallMutationJournal,Test-MBInstallMutationJournal,Get-MBInstallMutationJournalReport,Get-MBInstallMutationRecoveryAssessment,Write-MBInstallMutationEvent,Invoke-MBInstallMutation
