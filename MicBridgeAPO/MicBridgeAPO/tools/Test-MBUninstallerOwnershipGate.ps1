$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent $PSScriptRoot
$uninstaller = Join-Path $repoRoot 'uninstall.ps1'
if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) { throw "Uninstaller source missing: $uninstaller" }

$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($uninstaller,[ref]$tokens,[ref]$parseErrors)
if (@($parseErrors).Count -gt 0) {
    throw ("FAIL: uninstall.ps1 has PowerShell parse errors: " + (@($parseErrors | ForEach-Object { $_.Message }) -join '; '))
}

$source = [IO.File]::ReadAllText($uninstaller)
$auditCall = $source.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
$gate = $source.IndexOf('if ($legacyAudit.Outcome -eq ''ReviewRequired'' -or',$auditCall,[StringComparison]::Ordinal)
$journal = $source.IndexOf('New-MBRecoveryJournal -Path $uninstallJournal',$gate,[StringComparison]::Ordinal)
$firstRegistryMutation = $source.IndexOf('Invoke-MBRecoveryStep -Path $uninstallJournal -StepId ''RestoreEndpointValues''',$gate,[StringComparison]::Ordinal)
if ($auditCall -lt 0 -or $gate -le $auditCall -or $journal -le $gate -or $firstRegistryMutation -le $gate) {
    throw 'FAIL: uninstaller ownership gate is missing or is not before recovery journal/mutation work.'
}
$gateText = $source.Substring($gate,[Math]::Max(0,$journal-$gate))
foreach ($required in @('$legacyAudit.OwnershipProven -ne $true','$legacyAudit.OwnershipEvidenceStatus -ne ''Proven''')) {
    if (-not $gateText.Contains($required)) { throw "FAIL: uninstaller does not require independent ownership proof: $required" }
}
if (-not $gateText.Contains('No Registry, COM, ACL, or file changes were made.')) {
    throw 'FAIL: ownership refusal does not guarantee a pre-mutation stop message.'
}
if (-not $source.Contains('Remove-Item -LiteralPath $apoRegistrationPath') -or -not $source.Contains('Remove-Item -LiteralPath $comRegistrationPath')) {
    throw 'FAIL: expected COM cleanup actions changed; review the uninstaller contract test.'
}

$receiptModuleLoad = $source.IndexOf('Import-Module -Name $receiptModule -Force -ErrorAction Stop',[StringComparison]::Ordinal)
$receiptVerify = $source.IndexOf('Test-MBInstallTransactionReceipt -ReceiptPath $candidate.FullName -VerifyInstalledFiles',[StringComparison]::Ordinal)
$receiptFailClosed = $source.IndexOf('No valid machine-bound install receipt verified the current MicBridge files. Uninstall stopped before changes.',[StringComparison]::Ordinal)
$receiptBeforeAudit = $source.IndexOf('$legacyAudit = Test-MBLegacyInstallationState',[StringComparison]::Ordinal)
$receiptBeforeJournal = $source.IndexOf('New-MBRecoveryJournal -Path $uninstallJournal',[StringComparison]::Ordinal)
if ($receiptModuleLoad -lt 0 -or $receiptVerify -le $receiptModuleLoad -or $receiptFailClosed -le $receiptVerify -or
    $receiptBeforeAudit -le $receiptFailClosed -or $receiptBeforeJournal -le $receiptFailClosed) {
    throw 'FAIL: uninstaller must verify the install receipt and fail closed before legacy audit/journal/mutations.'
}
$receiptGateText = $source.Substring($receiptModuleLoad,[Math]::Max(0,$receiptBeforeAudit-$receiptModuleLoad))
foreach ($required in @('$candidateResult.InstalledFilesVerified','$candidateResult.OwnershipProven -or $candidateResult.ComOwnershipProven','$candidateResult.IsExecutionAuthorized','$candidateResult.InstallRoot','$candidateResult.ReceiptSchemaVersion -ge 6','$candidateResult.MutationJournalSha256','Get-MBInstallMutationJournalReport','Install mutation journal digest does not match the machine-bound receipt.')) {
    if (-not $receiptGateText.Contains($required)) { throw "FAIL: receipt gate is missing required verification/safety invariant: $required" }
}

# Package trust must precede elevation, imports, logging, and recovery locks.
$publisherGate = $source.IndexOf('if (-not $PublisherSignatureVerified)',[StringComparison]::Ordinal)
$scriptSignature = $source.IndexOf('Get-AuthenticodeSignature -FilePath $scriptFile.FullName',[StringComparison]::Ordinal)
$manifestImport = $source.IndexOf('Import-Module -Name $provenanceVerifier',[StringComparison]::Ordinal)
$manifestVerify = $source.IndexOf('Test-MBInstallProvenanceManifest',[StringComparison]::Ordinal)
$elevation = $source.IndexOf('Start-Process -FilePath',[StringComparison]::Ordinal)
$logCreation = $source.IndexOf('function Resolve-MBLogPath',[StringComparison]::Ordinal)
$recoveryImport = $source.IndexOf('Import-Module -Name $recoveryModule',[StringComparison]::Ordinal)
$operationLock = $source.IndexOf('Enter-MBRecoveryOperationLock',[StringComparison]::Ordinal)
if ($publisherGate -lt 0 -or $scriptSignature -le $publisherGate -or $manifestImport -le $scriptSignature -or
    $manifestVerify -le $manifestImport -or $elevation -le $manifestVerify -or
    $logCreation -le $manifestVerify -or $recoveryImport -le $manifestVerify -or $operationLock -le $recoveryImport) {
    throw 'FAIL: signed package/publisher verification must precede elevation, log creation, recovery module import, and operation lock acquisition.'
}
$preTrust = $source.Substring(0,$manifestVerify)
if ($preTrust -match '(?im)\b(Start-Process|New-Item|Add-Content|Enter-MBRecoveryOperationLock)\b') {
    throw 'FAIL: uninstaller performs a process launch, file/log creation, or lock acquisition before signed package verification.'
}

Write-Host 'PASS: uninstaller parses and refuses to proceed before journal or system mutation unless independent ownership evidence is explicitly Proven.'
