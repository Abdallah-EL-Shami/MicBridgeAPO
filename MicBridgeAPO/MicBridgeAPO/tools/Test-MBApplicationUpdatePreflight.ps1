$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop
$receiptModulePath = Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1'
Import-Module -Name $receiptModulePath -Force -Global -ErrorAction Stop
if (-not (Get-Command -Name 'New-MBInstallTransactionReceipt' -Module 'MicBridge.InstallTransactionReceipt' -ErrorAction SilentlyContinue)) { throw 'Install transaction receipt command was not exported by its module.' }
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

    $apoPayload = Join-Path $installRoot 'MicBridgeAPO.dll'
    [IO.File]::WriteAllBytes($apoPayload,[byte[]](1,3,3,7))
    $apoPayloadHash = (Get-FileHash -LiteralPath $apoPayload -Algorithm SHA256).Hash
    $apoReceiptPath = Join-Path $dataRoot ('install-transaction-' + [guid]::NewGuid().ToString('N') + '.receipt')
    $apoReceipt = MicBridge.InstallTransactionReceipt\New-MBInstallTransactionReceipt -ReceiptPath $apoReceiptPath -InstallRoot $installRoot -ProductVersion '0.0.0-fixture' -ReleaseManifestSha256 ('A'*64) -SignerThumbprint '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -ReleaseManifestTransactionId ([guid]::NewGuid()) -InstalledFiles @(@{ RelativePath='MicBridgeAPO.dll'; Sha256=$apoPayloadHash })
    [IO.File]::WriteAllBytes($apoPayload,[byte[]](9,9,9,9))
    $changedPayloadHash = (Get-FileHash -LiteralPath $apoPayload -Algorithm SHA256).Hash
    $receiptAfterFileChange = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    $receiptEvidence = @($receiptAfterFileChange.Evidence | Where-Object { $_.Kind -eq 'VerifiedApoTransactionReceipt' -and $_.Path -eq $apoReceiptPath })
    if ($receiptAfterFileChange.Status -eq 'Blocked' -or $receiptEvidence.Count -ne 1 -or $receiptEvidence[0].ProtectedFiles.Count -ne 1 -or $receiptEvidence[0].ProtectedFiles[0] -ne 'MicBridgeAPO.dll' -or $receiptEvidence[0].ReceiptSchemaVersion -ne 5 -or (Get-FileHash -LiteralPath $apoPayload -Algorithm SHA256).Hash -ne $changedPayloadHash) {
        throw 'FAIL: a valid machine-bound APO receipt with a changed payload file was rejected instead of retaining its protected-file inventory.'
    }
    if (-not $apoReceipt.Created) { throw 'FAIL: APO receipt fixture was not created.' }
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
