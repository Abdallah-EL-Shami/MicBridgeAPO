$ErrorActionPreference = 'Stop'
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

    $actionObservedIntent = $false
    $result = Invoke-MBInstallMutation -JournalPath $journal -TransactionId $transactionId -DeviceId $deviceId -Operation 'Test.Registry.Write' -Action {
        $records = @([IO.File]::ReadAllLines($journal) | ForEach-Object { $_ | ConvertFrom-Json })
        $actionObservedIntent = ($records.Count -eq 2 -and $records[1].State -eq 'Intent' -and $records[1].Sequence -eq 0)
        return 'action-result'
    }
    if (-not $actionObservedIntent -or $result -ne 'action-result') { throw 'Mutation action ran without a durable Intent record or lost its return value.' }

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

    Write-Host 'PASS: durable mutation intent precedes action; success/failure events, identity binding, and truncated-tail rejection verified.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
