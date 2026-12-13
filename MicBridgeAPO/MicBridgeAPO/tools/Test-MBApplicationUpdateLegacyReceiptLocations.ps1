$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1') -Force -ErrorAction Stop

$root = Join-Path ([IO.Path]::GetTempPath()) ('MBUpdateLegacyReceiptLocations-' + [guid]::NewGuid().ToString('N'))
$installRoot = Join-Path $root 'ProgramFiles\MicBridgeAPO'
$dataRoot = Join-Path $root 'ProgramData\MicBridgeAPO'
[void](New-Item -ItemType Directory -Path $root -Force)

try {
    [void](New-Item -ItemType Directory -Path $dataRoot -Force)

    $legacyDataReceipt = Join-Path $dataRoot 'application-install.receipt'
    $legacyDataContent = 'legacy-programdata-receipt-fixture'
    [IO.File]::WriteAllText($legacyDataReceipt,$legacyDataContent)
    $dataResult = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($dataResult.Status -ne 'Ambiguous' -or
        -not (@($dataResult.Evidence | Where-Object { $_.Kind -eq 'LegacyProgramDataApplicationReceipt' }).Count -eq 1) -or
        [IO.File]::ReadAllText($legacyDataReceipt) -cne $legacyDataContent) {
        throw 'Legacy ProgramData receipt was not classified and preserved.'
    }
    Remove-Item -LiteralPath $legacyDataReceipt -Force

    $indexRoot = Join-Path $dataRoot 'ApplicationReceipts'
    $orphanDirectory = Join-Path $indexRoot ([guid]::NewGuid().ToString('D'))
    [void](New-Item -ItemType Directory -Path $orphanDirectory -Force)
    $orphanReceipt = Join-Path $orphanDirectory 'receipt.bin'
    $orphanContent = 'orphan-indexed-receipt-fixture'
    [IO.File]::WriteAllText($orphanReceipt,$orphanContent)
    $orphanResult = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($orphanResult.Status -ne 'Ambiguous' -or
        -not (@($orphanResult.Evidence | Where-Object { $_.Kind -eq 'OrphanedIndexedApplicationReceipts' }).Count -eq 1) -or
        [IO.File]::ReadAllText($orphanReceipt) -cne $orphanContent) {
        throw 'Unindexed application receipt was not classified and preserved.'
    }

    [void](New-Item -ItemType Directory -Path $installRoot -Force)
    $legacyInstallReceipt = Join-Path $installRoot 'application-install.receipt'
    $legacyInstallContent = 'legacy-install-root-receipt-fixture'
    [IO.File]::WriteAllText($legacyInstallReceipt,$legacyInstallContent)
    $installResult = Get-MBApplicationUpdatePreflight -InstallRoot $installRoot -ProgramDataRoot $dataRoot
    if ($installResult.Status -ne 'Blocked' -or
        [IO.File]::ReadAllText($legacyInstallReceipt) -cne $legacyInstallContent) {
        throw 'Unverified legacy install-root receipt was not blocked and preserved.'
    }

    Write-Host 'PASS: legacy ProgramData, indexed orphan, and install-root receipt locations are classified without changing fixture contents.'
}
finally {
    Remove-Module MicBridge.ApplicationUpdatePreflight -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
