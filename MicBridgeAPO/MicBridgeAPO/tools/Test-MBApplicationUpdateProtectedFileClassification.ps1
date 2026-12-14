$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1') -Force -ErrorAction Stop

$receiptFiles = @(
    [pscustomobject]@{ RelativePath='MicBridgeAPO.dll' },
    [pscustomobject]@{ RelativePath='MicBridge.ini' },
    [pscustomobject]@{ RelativePath='tools/MicBridge.InstallTransactionReceipt.psm1' }
)
$componentFiles = @(
    [pscustomobject]@{ RelativePath='MicBridgeAPO.dll' },
    [pscustomobject]@{ RelativePath='MicBridgeUI.ps1' },
    [pscustomobject]@{ RelativePath='micbridge.ini' },
    [pscustomobject]@{ RelativePath='tools/MicBridge.InstallTransactionReceipt.psm1' }
)

$result = Compare-MBApplicationUpdateFileSets -ApoReceiptFiles $receiptFiles -ApplicationComponentFiles $componentFiles
$byPath = @{}
foreach ($record in $result.ComponentFiles) { $byPath[$record.RelativePath.ToLowerInvariant()] = $record }

if (-not $result.HasProtectedConflicts -or $result.ProtectedConflicts.Count -ne 1 -or
    -not $byPath['micbridgeapo.dll'].ApoReceiptListed -or
    -not $byPath['micbridgeapo.dll'].ApoReceiptProtected -or
    -not $byPath['micbridge.ini'].ApoReceiptListed -or
    $byPath['micbridge.ini'].ApoReceiptProtected -or
    -not $byPath['tools/micbridge.installtransactionreceipt.psm1'].ApoReceiptListed -or
    $byPath['tools/micbridge.installtransactionreceipt.psm1'].ApoReceiptProtected -or
    $byPath['micbridgeui.ps1'].ApoReceiptListed -or
    $byPath['micbridgeui.ps1'].ApoReceiptProtected) {
    throw 'APO receipt history and APO runtime protection were not classified independently using case-insensitive relative paths.'
}
if ($result.OwnershipProven -or $result.IsExecutionAuthorized -or
    @($result.ComponentFiles | Where-Object { $_.UpdateEligible }).Count -ne 0) {
    throw 'File-set classification must never grant ownership, update eligibility, or execution authorization.'
}

$duplicateReceiptRejected = $false
try {
    Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @(
        [pscustomobject]@{ RelativePath='MicBridgeAPO.dll' },
        [pscustomobject]@{ RelativePath='micbridgeapo.dll' }
    ) -ApplicationComponentFiles @([pscustomobject]@{ RelativePath='MicBridgeAPO.dll' }) | Out-Null
} catch { $duplicateReceiptRejected = $true }
if (-not $duplicateReceiptRejected) { throw 'Duplicate APO receipt paths were accepted.' }

$duplicateComponentRejected = $false
try {
    Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @() -ApplicationComponentFiles @(
        [pscustomobject]@{ RelativePath='MicBridgeUI.ps1' },
        [pscustomobject]@{ RelativePath='micbridgeui.ps1' }
    ) | Out-Null
} catch { $duplicateComponentRejected = $true }
if (-not $duplicateComponentRejected) { throw 'Duplicate application component paths were accepted.' }

$traversalRejected = $false
try {
    Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @(
        [pscustomobject]@{ RelativePath='../outside.dll' }
    ) -ApplicationComponentFiles @() | Out-Null
} catch { $traversalRejected = $true }
if (-not $traversalRejected) { throw 'A parent-traversal receipt path was accepted.' }

foreach ($invalidPath in @('CON','NUL.txt','folder\\name.','folder\\name ','folder\\bad?.dll')) {
    $invalidRejected = $false
    try {
        Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @(
            [pscustomobject]@{ RelativePath=$invalidPath }
        ) -ApplicationComponentFiles @() | Out-Null
    } catch { $invalidRejected = $true }
    if (-not $invalidRejected) { throw "Unsafe Windows path was accepted: $invalidPath" }
}

Write-Host 'PASS: receipt overlap is recorded independently from APO runtime protection; only the APO runtime binary is excluded, with duplicate/traversal/Windows-name rejection and no update authorization.'
