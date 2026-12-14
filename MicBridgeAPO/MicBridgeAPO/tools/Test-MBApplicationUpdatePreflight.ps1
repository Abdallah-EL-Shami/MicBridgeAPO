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
        throw 'FAIL: component and APO receipt file-set comparison returned an incorrect classification.'
    }
    $candidatePaths = @($comparison.UnprotectedComponentCandidates)
    if ($candidatePaths.Count -ne 2 -or
        $candidatePaths -notcontains 'MicBridgeUI.ps1' -or
        $candidatePaths -notcontains 'tools/AudioPanel.ps1' -or
        $candidatePaths -contains 'micbridgeapo.DLL' -or
        @($comparison.ComponentFiles | Where-Object { $_.UpdateEligible }).Count -ne 0) {
        throw 'FAIL: receipt-intersection candidates must exclude APO-protected files and must never become update-authorized.'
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
