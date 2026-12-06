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

Write-Host 'PASS: installer and uninstaller retain legacy transaction discovery and fail-closed ambiguity rules.'
