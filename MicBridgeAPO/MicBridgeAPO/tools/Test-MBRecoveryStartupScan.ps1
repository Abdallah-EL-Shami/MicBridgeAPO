$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourceRoot = Split-Path -Parent $PSScriptRoot
$installPath = Join-Path $sourceRoot 'install.ps1'
$uninstallPath = Join-Path $sourceRoot 'uninstall.ps1'
foreach ($path in @($installPath,$uninstallPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "FAIL: startup recovery scanner source is missing: $path" }
}
$install = [IO.File]::ReadAllText($installPath)
$uninstall = [IO.File]::ReadAllText($uninstallPath)

# Compatibility contract: both startup scanners continue to discover the
# established transactions-v2-* layout directly under ProgramData. Do not
# silently relocate legacy transaction directories during recovery hardening.
foreach ($entry in @(
    [pscustomobject]@{ Name='installer'; Source=$install },
    [pscustomobject]@{ Name='uninstaller'; Source=$uninstall }
)) {
    $legacyScanPattern = 'Get-ChildItem\s+-LiteralPath\s+' + [regex]::Escape('$dataDir') + '\s+-Directory\s+-Filter\s+''transactions-v2-\*'''
    if ($entry.Source -notmatch $legacyScanPattern) {
        throw "FAIL: $($entry.Name) no longer scans the established transactions-v2-* directory layout."
    }
    if ($entry.Source -notmatch "rollback-recovery\.json" -or
        $entry.Source -notmatch "state\.json" -or
        $entry.Source -notmatch "Test-MBInstallRollbackTransaction") {
        throw "FAIL: $($entry.Name) scanner no longer validates both rollback journal and immutable snapshot."
    }
}

# The installer may replay exactly one fully preflighted pending rollback;
# multiple pending transactions have ambiguous order and must remain untouched.
if ($install -notmatch '\$pendingRollbackJournals\.Count\s+-gt\s+1' -or
    $install -notmatch 'Multiple interrupted MicBridge rollback transactions were found' -or
    $install -notmatch '\$pendingRollbackJournals\.Count\s+-eq\s+1' -or
    $install -notmatch 'Invoke-MBInstallFullRollback') {
    throw 'FAIL: installer no longer enforces the single-pending-transaction replay boundary.'
}

# Uninstall must never guess the order or replay an incomplete install rollback.
# It must stop before beginning its own recovery plan or mutating system state.
if ($uninstall -notmatch '\$pendingRollbackJournals\.Count\s+-gt\s+0' -or
    $uninstall -notmatch 'must be resolved before uninstall' -or
    $uninstall -notmatch 'No Registry, COM, ACL, or file changes were made') {
    throw 'FAIL: uninstaller no longer fails closed when an install rollback is pending.'
}
if ($uninstall -match 'Invoke-MBInstallFullRollback') {
    throw 'FAIL: uninstaller must not independently replay an interrupted install rollback.'
}


# New cross-process operation locks must be created only after the dedicated
# Recovery root has been ACL-protected in both entry points.
foreach ($entry in @(
    [pscustomobject]@{ Name='installer'; Source=$install },
    [pscustomobject]@{ Name='uninstaller'; Source=$uninstall }
)) {
    $protectAt = $entry.Source.IndexOf('Protect-MBRecoveryDirectory -Path $recoveryDir',[StringComparison]::Ordinal)
    $lockAt = $entry.Source.IndexOf('Enter-MBRecoveryOperationLock -Path $operationLockPath',[StringComparison]::Ordinal)
    if ($protectAt -lt 0 -or $lockAt -lt 0 -or $protectAt -ge $lockAt) {
        throw "FAIL: $($entry.Name) must protect the Recovery root before acquiring the operation lock."
    }
    if (-not $entry.Source.Contains('$recoveryDir = Join-Path $dataDir ''Recovery''')) {
        throw "FAIL: $($entry.Name) does not use the dedicated ProgramData Recovery root."
    }
}
# New uninstall journals are stored under Recovery, but existing legacy journals
# take precedence so an interrupted old transaction is resumed at its original path.
if (-not $uninstall.Contains('$protectedUninstallJournal = Join-Path $recoveryDir ''uninstall-recovery.json''') -or
    -not $uninstall.Contains('$legacyUninstallJournal = Join-Path $dataDir ''uninstall-recovery.json''') -or
    -not $uninstall.Contains('$protectedCleanupJournal = Join-Path $recoveryDir ''uninstall-cleanup-recovery.json''') -or
    -not $uninstall.Contains('$legacyCleanupJournal = Join-Path $dataDir ''uninstall-cleanup-recovery.json''')) {
    throw 'FAIL: protected uninstall journals or legacy compatibility paths are missing.'
}

Write-Host 'PASS: installer and uninstaller retain legacy transaction discovery and fail-closed ambiguity rules.'
