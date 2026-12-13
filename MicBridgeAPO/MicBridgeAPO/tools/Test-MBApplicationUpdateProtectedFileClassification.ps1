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

if (-not $result.HasProtectedConflicts -or $result.ProtectedConflicts.Count -ne 3 -or
    -not $byPath['micbridgeapo.dll'].ApoReceiptProtected -or
    $byPath['micbridgeui.ps1'].ApoReceiptProtected -or
    -not $byPath['micbridge.ini'].ApoReceiptProtected -or
    -not $byPath['tools/micbridge.installtransactionreceipt.psm1'].ApoReceiptProtected) {
    throw 'APO receipt/component file intersection was not classified using case-insensitive relative paths.'
}
if ($result.OwnershipProven -or $result.IsExecutionAuthorized) {
    throw 'File-set classification must never grant ownership or execution authorization.'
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

Write-Host 'PASS: receipt-protected component paths, case-insensitive matching, duplicate rejection, traversal rejection, and non-authorization invariants.'
