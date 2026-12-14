$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop
$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridge-ApplicationUpdatePreflight-' + [guid]::NewGuid().ToString('N'))
$installRoot = Join-Path $root 'ProgramFiles\MicBridgeAPO'
$dataRoot = Join-Path $root 'ProgramData\MicBridgeAPO'
[void](New-Item -ItemType Directory -Path $root -Force)
try {
    $clean = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($clean.Status -ne 'SafeToProceed' -or -not $clean.SafeToProceed -or
        $clean.Blocked -or $clean.Ambiguous -or -not $clean.IsReadOnly -or
        $clean.OwnershipProven -or $clean.ComOwnershipProven -or $clean.IsExecutionAuthorized) {
        throw 'FAIL: a clean machine fixture did not return a read-only SafeToProceed result with all capability flags false.'
    }
    if ((Test-Path -LiteralPath $installRoot) -or (Test-Path -LiteralPath $dataRoot)) {
        throw 'FAIL: read-only preflight created an install or ProgramData directory.'
    }

    [void](New-Item -ItemType Directory -Path $installRoot -Force)
    [IO.File]::WriteAllText((Join-Path $installRoot 'MicBridgeUI.ps1'),'existing application file')
    $existingApp = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($existingApp.Status -ne 'Ambiguous' -or -not $existingApp.ExistingInstallContent -or
        $existingApp.SafeToProceed -or $existingApp.Blocked) {
        throw 'FAIL: existing application files without receipts were incorrectly treated as a fresh install or APO absence.'
    }

    [void](New-Item -ItemType Directory -Path $dataRoot -Force)
    $badApoReceipt = Join-Path $dataRoot 'install-transaction-invalid.receipt'
    [IO.File]::WriteAllText($badApoReceipt,'synthetic invalid receipt; must be preserved')
    $badApoHash = (Get-FileHash -LiteralPath $badApoReceipt -Algorithm SHA256).Hash
    $invalidApo = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($invalidApo.Status -ne 'Blocked' -or $invalidApo.SafeToProceed -or
        (Get-FileHash -LiteralPath $badApoReceipt -Algorithm SHA256).Hash -ne $badApoHash) {
        throw 'FAIL: invalid APO receipt was not blocked and preserved byte-for-byte.'
    }

    Remove-Item -LiteralPath $badApoReceipt -Force
    $transactionDir = Join-Path $dataRoot 'transactions-v2-preflight-fixture'
    [void](New-Item -ItemType Directory -Path $transactionDir -Force)
    $journalPath = Join-Path $transactionDir 'rollback-recovery.json'
    $journal = [ordered]@{
        SchemaVersion=1
        TransactionId=[guid]::NewGuid().ToString('D')
        Operation='InstallRollback'
        DeviceId=[guid]::NewGuid().ToString('D')
        CreatedUtc=[DateTimeOffset]::Now.ToString('o')
        UpdatedUtc=[DateTimeOffset]::Now.ToString('o')
        Steps=@(
            [pscustomobject]@{ Id='RestoreEndpointFxValues'; State='Completed'; Attempts=1; LastError=$null },
            [pscustomobject]@{ Id='RestoreEndpointAcl'; State='Running'; Attempts=1; LastError='fixture' }
        )
    }
    [IO.File]::WriteAllText($journalPath,(ConvertTo-Json -InputObject ([pscustomobject]$journal) -Depth 8 -Compress))
    $journalHash = (Get-FileHash -LiteralPath $journalPath -Algorithm SHA256).Hash
    $pendingJournal = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($pendingJournal.Status -ne 'Blocked' -or $pendingJournal.SafeToProceed -or
        (Get-FileHash -LiteralPath $journalPath -Algorithm SHA256).Hash -ne $journalHash) {
        throw 'FAIL: incomplete recovery journal was not blocked and preserved byte-for-byte.'
    }

    $journal.Steps[1].State='Completed'
    [IO.File]::WriteAllText($journalPath,(ConvertTo-Json -InputObject ([pscustomobject]$journal) -Depth 8 -Compress))
    $completedJournal = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($completedJournal.Status -ne 'Ambiguous' -or $completedJournal.SafeToProceed) {
        throw 'FAIL: a retained completed recovery journal was incorrectly treated as permission to proceed.'
    }

    # Real-layout regression: state.json is a transaction snapshot, not a recovery journal.
    # A completed current journal wins over an older .previous backup that still says Pending/Running.
    $snapshotDir = Join-Path $dataRoot 'transactions-v2-20261128-182751-157'
    [void](New-Item -ItemType Directory -Path $snapshotDir -Force)
    $snapshotPath = Join-Path $snapshotDir 'state.json'
    [IO.File]::WriteAllText($snapshotPath,(ConvertTo-Json -InputObject ([pscustomobject]@{
        DllReplacementStarted=$true
        DllExisted=$true
        InstallDirExisted=$true
    }) -Compress))
    $currentJournalPath = Join-Path $snapshotDir 'rollback-recovery.json'
    $currentJournal = [ordered]@{
        SchemaVersion=1
        TransactionId=[guid]::NewGuid().ToString('D')
        Operation='InstallRollback'
        DeviceId=[guid]::NewGuid().ToString('D')
        CreatedUtc=[DateTimeOffset]::Now.ToString('o')
        UpdatedUtc=[DateTimeOffset]::Now.ToString('o')
        Steps=@(
            [pscustomobject]@{ Id='RestoreEndpointFxValues'; State='Completed'; Attempts=1; LastError=$null },
            [pscustomobject]@{ Id='RestoreEndpointAcl'; State='Completed'; Attempts=1; LastError=$null },
            [pscustomobject]@{ Id='RestorePreviousInstallState'; State='Completed'; Attempts=1; LastError=$null }
        )
    }
    [IO.File]::WriteAllText($currentJournalPath,(ConvertTo-Json -InputObject ([pscustomobject]$currentJournal) -Depth 8 -Compress))
    $previousJournal = [ordered]@{
        SchemaVersion=1
        TransactionId=$currentJournal.TransactionId
        Operation='InstallRollback'
        DeviceId=$currentJournal.DeviceId
        CreatedUtc=$currentJournal.CreatedUtc
        UpdatedUtc=$currentJournal.UpdatedUtc
        Steps=@(
            [pscustomobject]@{ Id='RestoreEndpointFxValues'; State='Completed'; Attempts=1; LastError=$null },
            [pscustomobject]@{ Id='RestoreEndpointAcl'; State='Running'; Attempts=1; LastError='older backup state' },
            [pscustomobject]@{ Id='RestorePreviousInstallState'; State='Pending'; Attempts=0; LastError=$null }
        )
    }
    $previousPath = Join-Path $snapshotDir 'rollback-recovery.json.previous'
    [IO.File]::WriteAllText($previousPath,(ConvertTo-Json -InputObject ([pscustomobject]$previousJournal) -Depth 8 -Compress))
    $realLayout = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    $snapshotEvidence = @($realLayout.Evidence | Where-Object { $_.Kind -eq 'TransactionSnapshot' -and $_.DllReplacementStarted })
    $currentEvidence = @($realLayout.Evidence | Where-Object { $_.Kind -eq 'RecoveryJournal' -and $_.TransactionDirectory -eq $snapshotDir -and $_.AllStepsCompleted })
    $previousEvidence = @($realLayout.Evidence | Where-Object { $_.Kind -eq 'RecoveryJournalPreviousBackup' -and $_.TransactionDirectory -eq $snapshotDir })
    if ($realLayout.Status -eq 'Blocked' -or $snapshotEvidence.Count -ne 1 -or
        $currentEvidence.Count -ne 1 -or $previousEvidence.Count -ne 1) {
        throw 'FAIL: real transaction layout did not distinguish state.json, the current completed rollback journal, and its older .previous backup.'
    }

    # A DLL replacement snapshot without its matching completed current rollback journal must block.
    $orphanStartedDir = Join-Path $dataRoot 'transactions-v2-started-without-rollback'
    [void](New-Item -ItemType Directory -Path $orphanStartedDir -Force)
    [IO.File]::WriteAllText((Join-Path $orphanStartedDir 'state.json'),(ConvertTo-Json -InputObject ([pscustomobject]@{ DllReplacementStarted=$true }) -Compress))
    $orphanStarted = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($orphanStarted.Status -ne 'Blocked') {
        throw 'FAIL: a transaction snapshot with DLL replacement started and no completed current rollback journal was not blocked.'
    }

    # A transaction snapshot with DLL replacement not started may be retained without a recovery journal.
    # Use an isolated ProgramData fixture so the deliberately blocked orphan-started
    # transaction above cannot contaminate this independent classification.
    $notStartedDataRoot = Join-Path $root 'ProgramDataNotStarted'
    [void](New-Item -ItemType Directory -Path $notStartedDataRoot -Force)
    $notStartedDir = Join-Path $notStartedDataRoot 'transactions-v2-not-started'
    [void](New-Item -ItemType Directory -Path $notStartedDir -Force)
    [IO.File]::WriteAllText((Join-Path $notStartedDir 'state.json'),(ConvertTo-Json -InputObject ([pscustomobject]@{ DllReplacementStarted=$false }) -Compress))
    $notStarted = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $notStartedDataRoot
    if ($notStarted.Status -eq 'Blocked' -or
        @($notStarted.Evidence | Where-Object { $_.Kind -eq 'TransactionSnapshot' -and -not $_.DllReplacementStarted -and $_.TransactionDirectory -eq $notStartedDir }).Count -ne 1) {
        throw 'FAIL: a retained pre-replacement transaction snapshot without a recovery journal was incorrectly blocked or not classified.'
    }

    # First-generation main-branch installs used ProgramData\\MicBridgeAPO\\backup.json
    # without modern APO transaction receipts. Detect it as historical evidence only.
    $legacyBackupRoot = Join-Path $root 'ProgramDataLegacyBackup'
    [void](New-Item -ItemType Directory -Path $legacyBackupRoot -Force)
    $legacyBackupPath = Join-Path $legacyBackupRoot 'backup.json'
    [IO.File]::WriteAllText($legacyBackupPath,'synthetic legacy recovery snapshot')
    $legacyBackupHash = (Get-FileHash -LiteralPath $legacyBackupPath -Algorithm SHA256).Hash
    $legacyBackupPlan = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $legacyBackupRoot
    $legacyBackupEvidence = @($legacyBackupPlan.Evidence | Where-Object { $_.Kind -eq 'LegacyApoBackupSnapshot' })
    if ($legacyBackupPlan.Status -ne 'Ambiguous' -or $legacyBackupEvidence.Count -ne 1 -or
        $legacyBackupEvidence[0].Path -ne $legacyBackupPath -or
        $legacyBackupEvidence[0].OwnershipProven -or
        $legacyBackupEvidence[0].ComOwnershipProven -or
        $legacyBackupEvidence[0].IsExecutionAuthorized -or
        (Get-FileHash -LiteralPath $legacyBackupPath -Algorithm SHA256).Hash -ne $legacyBackupHash) {
        throw 'FAIL: legacy APO backup.json must be classified as preserved historical evidence without ownership or execution authority.'
    }

    $sameRootAccepted = Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot $installRoot -ExpectedInstallRoot $installRoot
    $trailingSeparatorAccepted = Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot ($installRoot + [IO.Path]::DirectorySeparatorChar) -ExpectedInstallRoot $installRoot
    $otherInstallRoot = Join-Path $root 'OtherInstall\MicBridgeAPO'
    $differentRootRejected = -not (Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot $otherInstallRoot -ExpectedInstallRoot $installRoot)
    $siblingPrefixRoot = $installRoot + '-Sibling'
    $siblingPrefixRejected = -not (Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot $siblingPrefixRoot -ExpectedInstallRoot $installRoot)
    $caseVariantAccepted = Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot $installRoot.ToUpperInvariant() -ExpectedInstallRoot $installRoot
    if (-not $sameRootAccepted -or -not $trailingSeparatorAccepted -or -not $differentRootRejected -or -not $siblingPrefixRejected -or -not $caseVariantAccepted) {
        throw 'FAIL: receipt install-root matching accepted a different or sibling-prefix root, or rejected a canonical equivalent.'
    }
    $moduleText = [IO.File]::ReadAllText($modulePath)
    # Ignore full-line PowerShell comments so explanatory references are not
    # mistaken for executable calls. The scan still covers every code line.
    $moduleExecutableText = [regex]::Replace($moduleText,'(?m)^\s*#.*(?:\r?\n|$)','')
    if ($moduleExecutableText -match 'Read-MBRecoveryJournal|Restore-MBRecoveryPreviousJournal|Write-MBRecoveryJsonAtomic|Set-Acl|Remove-Item|Move-Item|Copy-Item|New-Item') {
        throw 'FAIL: read-only preflight module contains a recovery writer, ACL mutator, or filesystem mutation command.'
    }

    $apoSet = @(
        [pscustomobject]@{ RelativePath='MicBridgeAPO.dll' },
        [pscustomobject]@{ RelativePath='uninstall.ps1' }
    )
    $applicationSet = @(
        [pscustomobject]@{ RelativePath='micbridgeapo.DLL' },
        [pscustomobject]@{ RelativePath='MicBridgeUI.ps1' },
        [pscustomobject]@{ RelativePath='tools\AudioPanel.ps1' }
    )
    $comparison = Compare-MBApplicationUpdateFileSets -ApoReceiptFiles $apoSet -ApplicationComponentFiles $applicationSet
    if (-not $comparison.HasProtectedConflicts -or
        $comparison.ProtectedConflicts.Count -ne 1 -or
        $comparison.ProtectedConflicts[0] -ne 'micbridgeapo.DLL' -or
        $comparison.ComponentFiles.Count -ne 3 -or
        -not $comparison.ComponentFiles[0].ApoReceiptProtected -or
        $comparison.ComponentFiles[1].ApoReceiptProtected -or
        $comparison.ComponentFiles[2].RelativePath -ne 'tools/AudioPanel.ps1' -or
        $comparison.OwnershipProven -or $comparison.IsExecutionAuthorized) {
        throw 'FAIL: APO runtime DLL must remain outside Application Update while ordinary signed application files are not protected by legacy receipt overlap.'
    }
    $candidatePaths = @($comparison.UnprotectedComponentCandidates)
    if ($candidatePaths.Count -ne 2 -or
        $candidatePaths -notcontains 'MicBridgeUI.ps1' -or
        $candidatePaths -notcontains 'tools/AudioPanel.ps1' -or
        $candidatePaths -contains 'micbridgeapo.DLL' -or
        @($comparison.ComponentFiles | Where-Object { $_.UpdateEligible }).Count -ne 0) {
        throw 'FAIL: ordinary signed application files must remain candidates, while APO runtime DLL is excluded and no update authority is granted.'
    }
    if (-not $comparison.IsReadOnly -or $comparison.OwnershipProven -or $comparison.IsExecutionAuthorized) {
        throw 'FAIL: file-set comparison must remain advisory, read-only, and without ownership or execution authority.'
    }
    $duplicateRejected = $false
    try {
        Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @() -ApplicationComponentFiles @(
            [pscustomobject]@{ RelativePath='MicBridgeUI.ps1' },
            [pscustomobject]@{ RelativePath='micbridgeui.PS1' }
        ) | Out-Null
    } catch { $duplicateRejected = $true }
    if (-not $duplicateRejected) { throw 'FAIL: duplicate application component paths were accepted.' }
    $traversalRejected = $false
    try {
        Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @() -ApplicationComponentFiles @(
            [pscustomobject]@{ RelativePath='../outside.ps1' }
        ) | Out-Null
    } catch { $traversalRejected = $true }
    if (-not $traversalRejected) { throw 'FAIL: a path outside the component root was accepted.' }

    Write-Host 'PASS: read-only preflight clean-state classification, existing-app ambiguity, invalid APO receipt blocking/preservation, recovery-journal inspection without repair, and no mutation capability.'
} finally {
    Remove-Module MicBridge.ApplicationUpdatePreflight -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}
