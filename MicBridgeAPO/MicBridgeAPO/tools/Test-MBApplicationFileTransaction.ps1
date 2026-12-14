$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationFileTransaction.psm1') -Force
$root=Join-Path ([IO.Path]::GetTempPath()) ('MBApplicationFileTx-'+[guid]::NewGuid().ToString('N'))
$src=Join-Path $root 'source'; $install=Join-Path $root 'install'
New-Item -ItemType Directory -Path $src,$install -Force | Out-Null
function New-TxPath { Join-Path $root ('application-files-'+[guid]::NewGuid().ToString()) }
function New-Payload {
    param([string]$Name,[string]$Text)
    $p=Join-Path $src $Name; $d=Split-Path -Parent $p
    if(-not(Test-Path $d)){New-Item -ItemType Directory -Path $d -Force|Out-Null}
    [IO.File]::WriteAllText($p,$Text)
    return [pscustomobject]@{RelativePath=$Name;Sha256=(Get-FileHash $p -Algorithm SHA256).Hash}
}
try {
    [IO.File]::WriteAllText((Join-Path $install 'existing.txt'),'original')
    $files=@((New-Payload 'existing.txt' 'replacement'),(New-Payload 'nested/new.txt' 'new-content'))
    $tx=New-TxPath
    $r=New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx -Files $files -ProtectedFiles @()
    if(-not $r.Success -or [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content'){throw 'FAIL: publish and hash verification.'}

    # The append-only event log must record successful creation and rollback with Windows local-time records.
    $eventPath=Join-Path $tx 'events.jsonl'
    if(-not (Test-Path -LiteralPath $eventPath -PathType Leaf)){throw 'FAIL: successful transaction did not create events.jsonl.'}
    $events=@(Get-Content -LiteralPath $eventPath | ForEach-Object { $_ | ConvertFrom-Json })
    if($events.Count -lt 4 -or
        @($events | Where-Object { $_.Status -eq 'Started' }).Count -lt 1 -or
        @($events | Where-Object { $_.Status -eq 'Succeeded' }).Count -lt 1 -or
        @($events | Where-Object { [string]$_.TransactionId -ne [IO.Path]::GetFileName($tx).Substring(18) }).Count -gt 0) {
        throw 'FAIL: successful transaction event log is incomplete or has invalid transaction identity.'
    }
    # Event timestamps must use the active Windows local time zone and preserve its actual UTC offset.
    foreach($event in $events) {
        $parsedTime=[DateTimeOffset]::MinValue
        $styles=[Globalization.DateTimeStyles]::RoundtripKind
        if($null -eq $event.TimestampLocal -or
            $null -eq $event.TimeZone -or
            $null -eq $event.UtcOffset -or
            -not [DateTimeOffset]::TryParse([string]$event.TimestampLocal,[Globalization.CultureInfo]::InvariantCulture,$styles,[ref]$parsedTime)) {
            throw 'FAIL: transaction event is missing a parseable Windows local timestamp.'
        }
        $expectedOffset=[TimeZoneInfo]::Local.GetUtcOffset($parsedTime.DateTime)
        if([string]$event.TimeZone -ne [TimeZoneInfo]::Local.Id -or
            $parsedTime.Offset -ne $expectedOffset -or
            [string]$event.UtcOffset -ne $parsedTime.Offset.ToString() -or
            $null -ne $event.PSObject.Properties['TimestampUtc']) {
            throw 'FAIL: transaction event timestamp does not match the active Windows local time zone and offset.'
        }
    }

    # The transaction root must have a protected ACL with only the trusted principals.
    $aclCheck=& (Get-Module MicBridge.ApplicationFileTransaction) { param($p) Test-MBApplicationTransactionAcl -Path $p } $tx
    if(-not $aclCheck){throw 'FAIL: newly created transaction root ACL is not trusted.'}
    $txAclBefore=Get-Acl -LiteralPath $tx
    try {
        $everyone=[Security.Principal.SecurityIdentifier]::new('S-1-1-0')
        $writeRule=[Security.AccessControl.FileSystemAccessRule]::new($everyone,[Security.AccessControl.FileSystemRights]::WriteData,[Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
        $txAclUnsafe=Get-Acl -LiteralPath $tx
        [void]$txAclUnsafe.AddAccessRule($writeRule)
        Set-Acl -LiteralPath $tx -AclObject $txAclUnsafe -ErrorAction Stop
        $unsafeAclCheck=& (Get-Module MicBridge.ApplicationFileTransaction) { param($p) Test-MBApplicationTransactionAcl -Path $p } $tx
        if($unsafeAclCheck){throw 'FAIL: transaction ACL accepted an untrusted writable principal.'}
    } finally {
        Set-Acl -LiteralPath $tx -AclObject $txAclBefore -ErrorAction Stop
    }
    Restore-MBApplicationFileTransaction -TransactionDirectory $tx -InstallDirectory $install | Out-Null
    if([IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original' -or (Test-Path (Join-Path $install 'nested/new.txt'))){throw 'FAIL: rollback did not restore original state.'}

    $finalTx=New-TxPath
    New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $finalTx -Files $files -ProtectedFiles @() | Out-Null
    $unknownEvidence=Join-Path (Join-Path $finalTx 'backup') 'unmanaged-evidence.keep'
    [IO.File]::WriteAllText($unknownEvidence,'preserve')
    $done=Complete-MBApplicationFileTransaction -TransactionDirectory $finalTx -InstallDirectory $install
    # Commit, cleanup and finalization events must retain the same Windows-local timestamp contract.
    $finalEvents=@(Get-Content -LiteralPath (Join-Path $finalTx 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
    foreach($requiredPhase in @('Commit','Cleanup','Finalization')) {
        if(@($finalEvents | Where-Object { $_.Operation -eq 'Complete' -and $_.Phase -eq $requiredPhase -and $_.Status -eq 'Succeeded' }).Count -lt 1) {
            throw "FAIL: completed transaction is missing its successful $requiredPhase event."
        }
    }
    foreach($event in $finalEvents) {
        $parsedTime=[DateTimeOffset]::MinValue
        if($null -eq $event.TimestampLocal -or $null -eq $event.TimeZone -or $null -eq $event.UtcOffset -or
            -not [DateTimeOffset]::TryParse([string]$event.TimestampLocal,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$parsedTime)) {
            throw 'FAIL: completion event is missing a parseable Windows local timestamp.'
        }
        $expectedOffset=[TimeZoneInfo]::Local.GetUtcOffset($parsedTime.DateTime)
        if([string]$event.TimeZone -ne [TimeZoneInfo]::Local.Id -or $parsedTime.Offset -ne $expectedOffset -or
            [string]$event.UtcOffset -ne $parsedTime.Offset.ToString() -or $null -ne $event.PSObject.Properties['TimestampUtc']) {
            throw 'FAIL: completion event timestamp does not match the active Windows local time zone and offset.'
        }
    }
    $finalJournal=Get-Content -LiteralPath (Join-Path $finalTx 'transaction.json') -Raw | ConvertFrom-Json
    if(-not $done.Success -or $done.State -ne 'Finalized' -or [string]$finalJournal.State -ne 'Finalized' -or
       -not (Test-Path -LiteralPath (Join-Path $finalTx 'transaction.json')) -or
       -not (Test-Path -LiteralPath (Join-Path $finalTx 'events.jsonl')) -or
       (Test-Path -LiteralPath (Join-Path (Join-Path $finalTx 'backup') 'existing.txt')) -or
       (Test-Path -LiteralPath (Join-Path (Join-Path $finalTx 'stage') 'existing.txt')) -or
       -not (Test-Path -LiteralPath $unknownEvidence) -or
       [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or
       [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content') {
       throw 'FAIL: finalization did not preserve published files and unknown evidence while cleaning journal-listed files.'
    }
    $again=Complete-MBApplicationFileTransaction -TransactionDirectory $finalTx -InstallDirectory $install
    if(-not $again.Success -or -not $again.AlreadyFinalized) { throw 'FAIL: finalization is not idempotent.' }
    $rollbackRejected=$false
    try { Restore-MBApplicationFileTransaction -TransactionDirectory $finalTx -InstallDirectory $install | Out-Null } catch { $rollbackRejected=$_.Exception.Message -match 'cannot be rolled back' }
    if(-not $rollbackRejected) { throw 'FAIL: rollback was allowed after commit.' }

    # Fault injection at the staging and backup checkpoints must leave the install root untouched.
    # Each interrupted transaction must retain its journal, staged payload and verified backup so recovery can resume.
    foreach($faultCase in @(
        [pscustomobject]@{FaultAt='AfterStage';ExpectedState='Staged'},
        [pscustomobject]@{FaultAt='AfterBackup';ExpectedState='BackedUp'}
    )) {
        [IO.File]::WriteAllText((Join-Path $install 'existing.txt'),'original')
        if(Test-Path -LiteralPath (Join-Path $install 'nested/new.txt')) { Remove-Item -LiteralPath (Join-Path $install 'nested/new.txt') -Force }
        [IO.File]::WriteAllText((Join-Path $install 'unmanaged-sentinel.txt'),'must-remain-untouched')
        $faultTx=New-TxPath
        $injected=$false
        try {
            New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $faultTx -Files $files -ProtectedFiles @() -FaultAt $faultCase.FaultAt | Out-Null
        } catch {
            $expectedFaultMessage = switch ($faultCase.FaultAt) {
                'AfterStage' { 'Injected fault after staging.'; break }
                'AfterBackup' { 'Injected fault after backup.'; break }
                default { throw "FAIL: unexpected transaction fault checkpoint: $($faultCase.FaultAt)" }
            }
            $injected = $_.Exception.Message -eq $expectedFaultMessage
        }
        if(-not $injected) { throw "FAIL: $($faultCase.FaultAt) fault injection did not fire." }
        $faultJournal=Get-Content -LiteralPath (Join-Path $faultTx 'transaction.json') -Raw | ConvertFrom-Json
        $faultBackup=Join-Path (Join-Path $faultTx 'backup') 'existing.txt'
        $faultStage=Join-Path (Join-Path $faultTx 'stage') 'existing.txt'
        $faultEvents=@(Get-Content -LiteralPath (Join-Path $faultTx 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
        if([string]$faultJournal.State -ne $faultCase.ExpectedState -or
            [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original' -or
            (Test-Path -LiteralPath (Join-Path $install 'nested/new.txt')) -or
            [IO.File]::ReadAllText((Join-Path $install 'unmanaged-sentinel.txt')) -ne 'must-remain-untouched' -or
            -not (Test-Path -LiteralPath $faultStage -PathType Leaf) -or
            -not (Test-Path -LiteralPath $faultBackup -PathType Leaf) -or
            (Get-FileHash -LiteralPath $faultBackup -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $install 'existing.txt') -Algorithm SHA256).Hash -or
            @($faultEvents | Where-Object { $_.Status -eq 'Failed' -and $_.Operation -eq 'Create' }).Count -lt 1) {
            throw "FAIL: $($faultCase.FaultAt) did not preserve the expected journal, durable backup, staged payload, untouched install root and failure log."
        }
        $faultResume=Resume-MBApplicationFileTransaction -TransactionDirectory $faultTx -InstallDirectory $install
        if(-not $faultResume.Success -or $faultResume.State -ne 'Published' -or
            [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or
            [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content' -or
            [IO.File]::ReadAllText((Join-Path $install 'unmanaged-sentinel.txt')) -ne 'must-remain-untouched') {
            throw "FAIL: recovery after $($faultCase.FaultAt) did not publish the verified payload without touching unmanaged files."
        }
        Restore-MBApplicationFileTransaction -TransactionDirectory $faultTx -InstallDirectory $install | Out-Null
        if([IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original' -or
            (Test-Path -LiteralPath (Join-Path $install 'nested/new.txt')) -or
            [IO.File]::ReadAllText((Join-Path $install 'unmanaged-sentinel.txt')) -ne 'must-remain-untouched') {
            throw "FAIL: rollback after recovery from $($faultCase.FaultAt) did not restore only transaction-owned files."
        }
    }
    Remove-Item -LiteralPath (Join-Path $install 'unmanaged-sentinel.txt') -Force

    # Fault after first publish leaves a journal that can be replayed safely; recovery after interrupted publication is verified below.
    $tx2=New-TxPath
    $faulted=$false
    try { New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx2 -Files $files -ProtectedFiles @() -FaultAt AfterPublish | Out-Null } catch {$faulted=$true}
    if(-not $faulted){throw 'FAIL: publication fault injection did not fire.'}
    $faultEvents=@(Get-Content -LiteralPath (Join-Path $tx2 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
    if(@($faultEvents | Where-Object { $_.Status -eq 'Failed' -and $_.Operation -eq 'Create' }).Count -lt 1) {
        throw 'FAIL: injected publication failure was not recorded in events.jsonl.'
    }
    $resumed=Resume-MBApplicationFileTransaction -TransactionDirectory $tx2 -InstallDirectory $install
    if(-not $resumed.Success -or $resumed.State -ne 'Published' -or
        [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or
        [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content') {
        throw 'FAIL: interrupted publication could not be resumed to a complete published state.'
    }
    # Resume is idempotent once all files have been published.
    $resumedAgain=Resume-MBApplicationFileTransaction -TransactionDirectory $tx2 -InstallDirectory $install
    if(-not $resumedAgain.Success -or $resumedAgain.State -ne 'Published') { throw 'FAIL: completed publication resume was not idempotent.' }
    Restore-MBApplicationFileTransaction -TransactionDirectory $tx2 -InstallDirectory $install | Out-Null
    if([IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original' -or (Test-Path (Join-Path $install 'nested/new.txt'))){throw 'FAIL: rollback after resumed publication.'}

    # Foreign edits block the entire rollback preflight.
    $tx3=New-TxPath
    New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx3 -Files $files -ProtectedFiles @() | Out-Null
    [IO.File]::WriteAllText((Join-Path $install 'existing.txt'),'foreign-edit')
    $blocked=$false
    try { Restore-MBApplicationFileTransaction -TransactionDirectory $tx3 -InstallDirectory $install | Out-Null } catch {$blocked=$true}
    if(-not $blocked -or [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'foreign-edit' -or [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content'){throw 'FAIL: foreign edit was overwritten or rollback was partially applied.'}

    # Reset the fixture after the intentional foreign-edit scenario; its state must not leak into the next test.
    [IO.File]::WriteAllText((Join-Path $install 'existing.txt'),'original')
    Remove-Item -LiteralPath (Join-Path $install 'nested/new.txt') -Force

    # A damaged backup must make rollback fail during preflight, before any destination is changed.
    $tx6=New-TxPath
    New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx6 -Files $files -ProtectedFiles @() | Out-Null
    $damagedBackup=Join-Path (Join-Path $tx6 'backup') 'existing.txt'
    [IO.File]::WriteAllText($damagedBackup,'tampered-backup')
    $damagedBackupRejected=$false
    try { Restore-MBApplicationFileTransaction -TransactionDirectory $tx6 -InstallDirectory $install | Out-Null } catch { $damagedBackupRejected=$_.Exception.Message -match 'Backup missing, unsafe or corrupt' }
    $tx6Journal=Get-Content -LiteralPath (Join-Path $tx6 'transaction.json') -Raw | ConvertFrom-Json
    if(-not $damagedBackupRejected -or
        [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or
        [IO.File]::ReadAllText((Join-Path $install 'nested/new.txt')) -ne 'new-content' -or
        [string]$tx6Journal.State -eq 'RolledBack') {
        throw 'FAIL: damaged backup did not block rollback atomically before restoring any destination.'
    }

    # Reset the install fixture after the intentional damaged-backup refusal.
    # That refusal must preserve published files; the next scenario needs a fresh baseline.
    [IO.File]::WriteAllText((Join-Path $install 'existing.txt'),'original')
    Remove-Item -LiteralPath (Join-Path $install 'nested/new.txt') -Force

    # An interruption during rollback must be safely resumable.
    $tx5=New-TxPath
    New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx5 -Files $files -ProtectedFiles @() | Out-Null
    $restoreInterrupted=$false
    try { Restore-MBApplicationFileTransaction -TransactionDirectory $tx5 -InstallDirectory $install -FaultAfterFirstRestoreBeforeJournal | Out-Null } catch {$restoreInterrupted=$_.Exception.Message -match 'before journal update'}
    $interruptedJournal=Get-Content -LiteralPath (Join-Path $tx5 'transaction.json') -Raw | ConvertFrom-Json
    if(-not $restoreInterrupted -or
        (Test-Path -LiteralPath (Join-Path $install 'nested/new.txt')) -or
        [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'replacement' -or
        @($interruptedJournal.Entries | Where-Object { $_.State -eq 'Restored' }).Count -ne 0) {
        throw 'FAIL: pre-journal rollback fault did not leave the expected recoverable mixed state.'
    }
    Restore-MBApplicationFileTransaction -TransactionDirectory $tx5 -InstallDirectory $install | Out-Null
    if([IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original' -or (Test-Path (Join-Path $install 'nested/new.txt'))){$actualExisting=[IO.File]::ReadAllText((Join-Path $install 'existing.txt')); $newStillExists=Test-Path (Join-Path $install 'nested/new.txt'); throw "FAIL: interrupted rollback could not be resumed. existing=[$actualExisting]; newFileExists=[$newStillExists]"}

    # Duplicate paths are rejected after slash normalization and case folding, before transaction creation.
    $duplicateSource=New-Payload 'duplicate-probe.txt' 'duplicate'
    foreach($duplicateName in @('duplicate-probe.txt','DUPLICATE-PROBE.TXT')) {
        $duplicateAlias=$duplicateSource.PSObject.Copy()
        $duplicateAlias.RelativePath=$duplicateName
        $duplicateTx=New-TxPath
        $duplicateRejected=$false
        try {
            New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $duplicateTx -Files @($duplicateSource,$duplicateAlias) -ProtectedFiles @() | Out-Null
        } catch { $duplicateRejected=$_.Exception.Message -match 'Duplicate application payload path' }
        if(-not $duplicateRejected -or (Test-Path -LiteralPath $duplicateTx)) {
            throw "FAIL: duplicate application payload path was not rejected before transaction creation: $duplicateName"
        }
    }
    $slashSource=New-Payload 'nested/slash-probe.txt' 'slash'
    $slashAlias=$slashSource.PSObject.Copy()
    $slashAlias.RelativePath='nested\slash-probe.txt'
    $slashTx=New-TxPath
    $slashRejected=$false
    try {
        New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $slashTx -Files @($slashSource,$slashAlias) -ProtectedFiles @() | Out-Null
    } catch { $slashRejected=$_.Exception.Message -match 'Duplicate application payload path' }
    if(-not $slashRejected -or (Test-Path -LiteralPath $slashTx)) {
        throw 'FAIL: slash/backslash path alias was not rejected before transaction creation.'
    }

    # Omitting the protected-file set must fail parameter binding before transaction state is created.
    $missingProtectedTx=New-TxPath
    $missingProtectedRejected=$false
    try {
        New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $missingProtectedTx -Files $files -ErrorAction Stop | Out-Null
    } catch { $missingProtectedRejected=$true }
    if(-not $missingProtectedRejected -or (Test-Path -LiteralPath $missingProtectedTx)) {
        throw 'FAIL: transaction API accepted an omitted protected-file set or created transaction state before rejecting it.'
    }

    # APO receipt-protected paths must be excluded before any transaction is created.
    $protectedPayload=New-Payload 'existing.txt' 'must-not-replace-protected-file'
    $protectedTx=New-TxPath
    $protectedRejected=$false
    try {
        New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $protectedTx -Files @($protectedPayload) -ProtectedFiles @('EXISTING.TXT') | Out-Null
    } catch { $protectedRejected=$_.Exception.Message -match 'protected by an APO receipt' }
    if(-not $protectedRejected -or (Test-Path -LiteralPath $protectedTx) -or
        [IO.File]::ReadAllText((Join-Path $install 'existing.txt')) -ne 'original') {
        throw 'FAIL: APO receipt-protected application path was not rejected before transaction creation without changing the install file.'
    }
    $unsafeProtectedRejected=$false
    try {
        New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory (New-TxPath) -Files @($protectedPayload) -ProtectedFiles @('nested/../existing.txt') | Out-Null
    } catch { $unsafeProtectedRejected=$_.Exception.Message -match 'Unsafe protected application path' }
    if(-not $unsafeProtectedRejected) {
        throw 'FAIL: unsafe protected path was not rejected.'
    }

    # Ambiguous Windows path segments and reserved device names are rejected before transaction creation.
    foreach($unsafeRelative in @('nested/./alias.txt','nested/../escape.txt','nested/trailing./file.txt','nested/CON.txt')) {
        $unsafePayload=New-Payload 'valid-path-probe.txt' 'probe'
        $unsafePayload.RelativePath=$unsafeRelative
        $unsafeTx=New-TxPath; $unsafeRejected=$false
        try { New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $unsafeTx -Files @($unsafePayload) -ProtectedFiles @() | Out-Null } catch {$unsafeRejected=$true}
        if(-not $unsafeRejected -or (Test-Path $unsafeTx)){throw "FAIL: ambiguous or reserved relative path was accepted: $unsafeRelative"}
    }

    # Source hash tampering is rejected before transaction directory creation.
    $bad=New-Payload 'tampered.txt' 'actual'
    $bad.Sha256=('0'*64)
    $tx4=New-TxPath; $rejected=$false
    try { New-MBApplicationFileTransaction -SourceDirectory $src -InstallDirectory $install -TransactionDirectory $tx4 -Files @($bad) -ProtectedFiles @() | Out-Null } catch {$rejected=$true}
    if(-not $rejected -or (Test-Path $tx4)){throw 'FAIL: invalid source hash was not rejected before changes.'}
    Write-Host 'PASS: staged hashes, durable backups, same-volume atomic publication, journal replay, interrupted rollback resume, foreign-edit preflight, and tamper rejection.'
} finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
