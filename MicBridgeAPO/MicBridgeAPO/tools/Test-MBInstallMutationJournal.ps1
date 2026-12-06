$ErrorActionPreference = 'Stop'

# Static contract: every journal read/append validates both the journal file
# and its containing directory against reparse-point redirection.
$moduleSource = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'MicBridge.InstallMutationJournal.psm1'))
$readerStart = $moduleSource.IndexOf('function Get-MBInstallMutationJournalLines',[StringComparison]::Ordinal)
$readerEnd = $moduleSource.IndexOf('function New-MBInstallMutationJournal',$readerStart,[StringComparison]::Ordinal)
if ($readerStart -lt 0 -or $readerEnd -le $readerStart) { throw 'FAIL: mutation journal reader function is missing.' }
$readerSource = $moduleSource.Substring($readerStart,$readerEnd-$readerStart)
foreach ($required in @('$parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint','$item.Attributes -band [IO.FileAttributes]::ReparsePoint')) {
    if (-not $readerSource.Contains($required)) { throw "FAIL: mutation journal reader is missing path validation: $required" }
}
Set-StrictMode -Version Latest
$modulePath = Join-Path $PSScriptRoot 'MicBridge.InstallMutationJournal.psm1'
Import-Module $modulePath -Force
$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridge-MutationJournal-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
try {
    $journal = Join-Path $root 'install-mutations.jsonl'
    $transactionId = [guid]::NewGuid()
    $deviceId = [guid]::NewGuid()
    $created = New-MBInstallMutationJournal -Path $journal -TransactionId $transactionId -DeviceId $deviceId
    if (-not $created.Created -or -not $created.Durable) { throw 'Mutation journal was not durably created.' }
    $header = [IO.File]::ReadAllLines($journal) | Select-Object -First 1 | ConvertFrom-Json
    if ($header.Operation -ne 'InstallRollback') { throw 'Mutation journal operation must identify full rollback, not install apply.' }

    $result = Invoke-MBInstallMutation -JournalPath $journal -TransactionId $transactionId -DeviceId $deviceId -Operation 'Test.Registry.Write' -Action {
        $recordsInsideAction = @([IO.File]::ReadAllLines($journal) | ForEach-Object { $_ | ConvertFrom-Json })
        if ($recordsInsideAction.Count -ne 2 -or $recordsInsideAction[1].State -ne 'Intent' -or $recordsInsideAction[1].Sequence -ne 0) {
            throw 'Mutation action started before a durable Intent record was visible.'
        }
        return 'action-result'
    }
    if ($result -ne 'action-result') { throw 'Mutation action return value was not preserved.' }

    $records = @([IO.File]::ReadAllLines($journal) | ForEach-Object { $_ | ConvertFrom-Json })
    if ($records.Count -ne 3 -or $records[2].State -ne 'Succeeded' -or $records[2].Sequence -ne 1) {
        throw 'Successful mutation outcome was not durably appended in sequence.'
    }

    $failed = $false
    try {
        Invoke-MBInstallMutation -JournalPath $journal -TransactionId $transactionId -DeviceId $deviceId -Operation 'Test.Registry.Failure' -Action { throw 'expected-fixture-failure' } | Out-Null
    } catch { $failed = $_.Exception.Message -like '*expected-fixture-failure*' }
    if (-not $failed) { throw 'Failing mutation did not propagate its original error.' }

    $records = @([IO.File]::ReadAllLines($journal) | ForEach-Object { $_ | ConvertFrom-Json })
    if ($records.Count -ne 5 -or $records[3].State -ne 'Intent' -or $records[4].State -ne 'Failed' -or
        $records[4].Operation -ne 'Test.Registry.Failure') {
        throw 'Failed mutation did not preserve both intent and failure outcome.'
    }

    # Invalid state transitions must fail without changing the durable event stream.
    $transitionJournal = Join-Path $root 'transition-validation.jsonl'
    $transitionCreated = New-MBInstallMutationJournal -Path $transitionJournal -TransactionId $transactionId -DeviceId $deviceId
    if (-not $transitionCreated.Created) { throw 'Transition-validation journal was not created.' }

    foreach ($terminalState in @('Succeeded','Failed')) {
        $before = [IO.File]::ReadAllLines($transitionJournal).Count
        $rejected = $false
        try {
            Write-MBInstallMutationEvent -JournalPath $transitionJournal -TransactionId $transactionId -DeviceId $deviceId -State $terminalState -Operation ('Test.NoIntent.' + $terminalState) | Out-Null
        } catch { $rejected = $true }
        if (-not $rejected -or [IO.File]::ReadAllLines($transitionJournal).Count -ne $before) {
            throw "Mutation journal accepted $terminalState without a preceding Intent or changed the file."
        }
    }

    [void](Write-MBInstallMutationEvent -JournalPath $transitionJournal -TransactionId $transactionId -DeviceId $deviceId -State Intent -Operation 'Test.DuplicateIntent')
    $beforeDuplicate = [IO.File]::ReadAllLines($transitionJournal).Count
    $duplicateRejected = $false
    try {
        Write-MBInstallMutationEvent -JournalPath $transitionJournal -TransactionId $transactionId -DeviceId $deviceId -State Intent -Operation 'Test.DuplicateIntent' | Out-Null
    } catch { $duplicateRejected = $true }
    if (-not $duplicateRejected -or [IO.File]::ReadAllLines($transitionJournal).Count -ne $beforeDuplicate) {
        throw 'Mutation journal accepted a duplicate unresolved Intent or changed the file.'
    }
    [void](Write-MBInstallMutationEvent -JournalPath $transitionJournal -TransactionId $transactionId -DeviceId $deviceId -State Succeeded -Operation 'Test.DuplicateIntent')
    $transitionReport = Get-MBInstallMutationJournalReport -Path $transitionJournal -TransactionId $transactionId -DeviceId $deviceId
    if (-not $transitionReport.Valid -or $transitionReport.HasInterruptedOperations -or $transitionReport.CompletedOperations.Count -ne 1) {
        throw 'Valid Intent-to-Succeeded transition was not accepted after rejected transitions.'
    }

    $report = Get-MBInstallMutationJournalReport -Path $journal -TransactionId $transactionId -DeviceId $deviceId
    if (-not $report.Valid -or $report.HasInterruptedOperations -or $report.CompletedOperations.Count -ne 2 -or
        $report.FailedOperations.Count -ne 1 -or $report.FailedOperations[0].Operation -ne 'Test.Registry.Failure') {
        throw 'Mutation journal diagnostic report did not classify completed and failed operations correctly.'
    }

    $interrupted = Join-Path $root 'interrupted.jsonl'
    [IO.File]::Copy($transitionJournal,$interrupted)
    $intent = [ordered]@{
        SchemaVersion=1; RecordType='Mutation'; Sequence=([IO.File]::ReadAllLines($interrupted).Count - 1); State='Intent'; Operation='Test.Interrupted'
        TransactionId=$transactionId.ToString('D'); DeviceId=$deviceId.ToString('D')
        Timestamp=[DateTimeOffset]::Now.ToString('o'); Detail=''
    }
    [IO.File]::AppendAllText($interrupted,(ConvertTo-Json -InputObject ([pscustomobject]$intent) -Compress) + [char]10,[Text.UTF8Encoding]::new($false))
    $interruptedReport = Get-MBInstallMutationJournalReport -Path $interrupted -TransactionId $transactionId -DeviceId $deviceId
    if (-not $interruptedReport.HasInterruptedOperations -or $interruptedReport.PendingOperations.Count -ne 1 -or
        $interruptedReport.PendingOperations[0].Operation -ne 'Test.Interrupted') {
        throw 'Diagnostic report failed to identify an operation interrupted after Intent.'
    }

    $assessment = Get-MBInstallMutationRecoveryAssessment -Report $interruptedReport -VerificationResults @{ 'Test.Interrupted'='Restored' }
    if (-not $assessment.Valid -or -not $assessment.IsReadOnly -or $assessment.AutomaticResumeAllowed -or
        -not $assessment.RequiresManualReview -or $assessment.Items.Count -ne 1 -or
        $assessment.Items[0].Classification -ne 'AppliedButUnconfirmed' -or -not $assessment.Items[0].RequiresManualReview) {
        throw ('Recovery assessment mismatch: Valid=' + [string]$assessment.Valid + '; ReadOnly=' + [string]$assessment.IsReadOnly + '; Auto=' + [string]$assessment.AutomaticResumeAllowed + '; Review=' + [string]$assessment.RequiresManualReview + '; Items=' + [string]$assessment.Items.Count + '; Classification=' + [string]$assessment.Items[0].Classification + '; JournalState=' + [string]$assessment.Items[0].JournalState + '; Manual=' + [string]$assessment.Items[0].RequiresManualReview)
    }
    $notRestoredAssessment = Get-MBInstallMutationRecoveryAssessment -Report $interruptedReport -VerificationResults @{ 'Test.Interrupted'='NotRestored' }
    if ($notRestoredAssessment.Items[0].Classification -ne 'NotProvenRestored' -or $notRestoredAssessment.AutomaticResumeAllowed) {
        throw 'Recovery assessment incorrectly treated a non-restored verification as proof that an operation never started.'
    }
    $unknownAssessment = Get-MBInstallMutationRecoveryAssessment -Report $interruptedReport -VerificationResults @{}
    if ($unknownAssessment.Items[0].Classification -ne 'Indeterminate' -or $unknownAssessment.AutomaticResumeAllowed) {
        throw 'Recovery assessment did not fail closed when verification evidence was absent.'
    }
    $invalidEvidenceRejected = $false
    try { Get-MBInstallMutationRecoveryAssessment -Report $interruptedReport -VerificationResults @{ 'Test.Interrupted'='SafeToRetry' } | Out-Null } catch { $invalidEvidenceRejected = $true }
    if (-not $invalidEvidenceRejected) { throw 'Recovery assessment accepted an unsupported verification classification.' }
    $failedAssessment = Get-MBInstallMutationRecoveryAssessment -Report $report -VerificationResults @{ 'Test.Registry.Failure'='Unknown' }
    if (-not $failedAssessment.Valid -or -not $failedAssessment.IsReadOnly -or $failedAssessment.AutomaticResumeAllowed -or
        -not $failedAssessment.RequiresManualReview -or $failedAssessment.Items.Count -ne 1 -or
        $failedAssessment.Items[0].Operation -ne 'Test.Registry.Failure' -or
        $failedAssessment.Items[0].JournalState -ne 'Failed' -or
        $failedAssessment.Items[0].Classification -ne 'Indeterminate') {
        throw 'Recovery assessment did not conservatively classify a failed mutation.'
    }

    $completedOnlyReport = Get-MBInstallMutationJournalReport -Path $transitionJournal -TransactionId $transactionId -DeviceId $deviceId
    $completedOnlyAssessment = Get-MBInstallMutationRecoveryAssessment -Report $completedOnlyReport -VerificationResults @{}
    if (-not $completedOnlyAssessment.Valid -or -not $completedOnlyAssessment.IsReadOnly -or
        $completedOnlyAssessment.RequiresManualReview -or $completedOnlyAssessment.Items.Count -ne 0 -or
        $completedOnlyAssessment.AutomaticResumeAllowed) {
        throw 'Recovery assessment incorrectly flagged a journal with only completed operations.'
    }

    $journalHashBeforeAssessment = (Get-FileHash -LiteralPath $interrupted -Algorithm SHA256).Hash
    [void](Get-MBInstallMutationRecoveryAssessment -Report $interruptedReport -VerificationResults @{ 'Test.Interrupted'='Restored' })
    $journalHashAfterAssessment = (Get-FileHash -LiteralPath $interrupted -Algorithm SHA256).Hash
    if ($journalHashBeforeAssessment -cne $journalHashAfterAssessment) {
        throw 'Read-only recovery assessment modified the mutation journal.'
    }


    $badSequence = Join-Path $root 'bad-sequence.jsonl'
    [IO.File]::Copy($journal,$badSequence)
    $badLines = [IO.File]::ReadAllLines($badSequence)
    $badRecord = $badLines[1] | ConvertFrom-Json
    $badRecord.Sequence = 99
    $badLines[1] = ConvertTo-Json -InputObject $badRecord -Compress
    [IO.File]::WriteAllLines($badSequence,$badLines,[Text.UTF8Encoding]::new($false))
    $sequenceRejected = $false
    try { Get-MBInstallMutationJournalReport -Path $badSequence -TransactionId $transactionId -DeviceId $deviceId | Out-Null } catch { $sequenceRejected = $true }
    if (-not $sequenceRejected) { throw 'Diagnostic report accepted a non-sequential event stream.' }

    $wrongIdentityRejected = $false
    try {
        Write-MBInstallMutationEvent -JournalPath $journal -TransactionId ([guid]::NewGuid()) -DeviceId $deviceId -State Intent -Operation 'Wrong.Identity' | Out-Null
    } catch { $wrongIdentityRejected = $true }
    if (-not $wrongIdentityRejected) { throw 'Mutation journal accepted a different transaction identity.' }

    $truncated = Join-Path $root 'truncated.jsonl'
    [IO.File]::WriteAllText($truncated,'{"SchemaVersion":1,"RecordType":"Header","TransactionId":"' + $transactionId.ToString('D') + '","DeviceId":"' + $deviceId.ToString('D') + '"}',[Text.UTF8Encoding]::new($false))
    $truncatedRejected = $false
    try {
        Write-MBInstallMutationEvent -JournalPath $truncated -TransactionId $transactionId -DeviceId $deviceId -State Intent -Operation 'Truncated.Test' | Out-Null
    } catch { $truncatedRejected = $true }
    if (-not $truncatedRejected) { throw 'Mutation journal accepted a truncated record stream.' }

    Write-Host 'PASS: durable intent, outcomes, identity, interrupted-operation diagnosis, sequence validation, and truncated-tail rejection verified.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
