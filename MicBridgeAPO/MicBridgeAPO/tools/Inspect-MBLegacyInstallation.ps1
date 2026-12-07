[CmdletBinding()]
param(
    [string]$InstallDirectory = (Join-Path $env:ProgramFiles 'MicBridgeAPO'),
    [string]$DataDirectory = (Join-Path $env:ProgramData 'MicBridgeAPO'),
    [ValidatePattern('^(HKLM:|HKCU:)\\.*$')]
    [string]$RegistryRoot = 'HKLM:\',
    [guid]$ExpectedDeviceId = [guid]::Empty
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$trustedReleaseThumbprint = '29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
$trustedReleaseCertificateSha256 = 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369'

# Check this entrypoint's Authenticode integrity and pinned publisher before
# importing any module or inspecting system state. The operator must still
# compare this script's fingerprint out-of-band before invoking it.
$scriptSignature = Get-AuthenticodeSignature -FilePath $PSCommandPath
if ($scriptSignature.Status -notin @([System.Management.Automation.SignatureStatus]::Valid,[System.Management.Automation.SignatureStatus]::NotTrusted) -or
    $null -eq $scriptSignature.SignerCertificate -or
    -not $scriptSignature.SignerCertificate.Thumbprint.Equals($trustedReleaseThumbprint,[StringComparison]::OrdinalIgnoreCase) -or
    -not $scriptSignature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256).Equals($trustedReleaseCertificateSha256,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Inventory entrypoint signature or pinned publisher identity is invalid. No system inspection or changes were attempted.'
}
$modulePath = Join-Path $PSScriptRoot 'MicBridge.LegacyInstallAudit.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "Read-only audit module is missing: $modulePath"
}

$moduleSignature = Get-AuthenticodeSignature -FilePath $modulePath
if ($moduleSignature.Status -notin @([System.Management.Automation.SignatureStatus]::Valid,[System.Management.Automation.SignatureStatus]::NotTrusted) -or
    $null -eq $moduleSignature.SignerCertificate -or
    -not $moduleSignature.SignerCertificate.Thumbprint.Equals($trustedReleaseThumbprint,[StringComparison]::OrdinalIgnoreCase) -or
    -not $moduleSignature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256).Equals($trustedReleaseCertificateSha256,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Read-only audit module signature or pinned publisher identity is invalid. No system changes were attempted.'
}

# Verify the complete receipt-reader dependency chain before importing any module.
$receiptModulePath = Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1'
$receiptSignatureModulePath = Join-Path $PSScriptRoot 'MicBridge.InstallReceiptSignature.psm1'
$localSigningModulePath = Join-Path $PSScriptRoot 'MicBridge.LocalTransactionSigning.psm1'
foreach ($dependencyPath in @($receiptModulePath,$receiptSignatureModulePath,$localSigningModulePath)) {
    if (-not (Test-Path -LiteralPath $dependencyPath -PathType Leaf)) {
        throw "Read-only receipt inventory dependency is missing: $dependencyPath"
    }
    $dependencySignature = Get-AuthenticodeSignature -FilePath $dependencyPath
    if ($dependencySignature.Status -notin @([System.Management.Automation.SignatureStatus]::Valid,[System.Management.Automation.SignatureStatus]::NotTrusted) -or
        $null -eq $dependencySignature.SignerCertificate -or
        -not $dependencySignature.SignerCertificate.Thumbprint.Equals($trustedReleaseThumbprint,[StringComparison]::OrdinalIgnoreCase) -or
        -not $dependencySignature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256).Equals($trustedReleaseCertificateSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Read-only receipt inventory dependency signature or pinned publisher identity is invalid: $dependencyPath"
    }
}

Import-Module -Name $modulePath -Force -ErrorAction Stop
Import-Module -Name $receiptModulePath -Force -ErrorAction Stop
$receiptInventory = [Collections.Generic.List[object]]::new()
if (Test-Path -LiteralPath $DataDirectory -PathType Container) {
    $dataRootItem = Get-Item -LiteralPath $DataDirectory -Force -ErrorAction Stop
    if (($dataRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Receipt inventory data root is a reparse point; refusing to traverse it.'
    }
    $receiptFiles = @(Get-ChildItem -LiteralPath $DataDirectory -File -Filter 'install-transaction-*.receipt' -Force -ErrorAction Stop)
    foreach ($receiptFile in $receiptFiles) {
        try {
            if (($receiptFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw 'Receipt is a reparse point.'
            }
            $integrity = Test-MBInstallTransactionReceipt -ReceiptPath $receiptFile.FullName
            $installedFilesVerified = $false
            $installedFilesError = $null
            try {
                $fileCheck = Test-MBInstallTransactionReceipt -ReceiptPath $receiptFile.FullName -VerifyInstalledFiles
                $installedFilesVerified = [bool]$fileCheck.InstalledFilesVerified
            } catch {
                $installedFilesError = $_.Exception.Message
            }
            $receiptInventory.Add([pscustomobject]@{
                FileName = $receiptFile.Name
                Classification = 'DPAPIMachineBoundIntegrityVerified'
                ReceiptIntegrityVerified = [bool]$integrity.ReceiptIntegrityVerified
                MachineBound = [bool]$integrity.MachineBound
                InstalledFilesVerified = $installedFilesVerified
                InstalledFilesVerificationError = $installedFilesError
                SchemaVersion = [int]$integrity.ReceiptSchemaVersion
                TransactionId = [string]$integrity.TransactionId
                ReleaseManifestTransactionId = [string]$integrity.ReleaseManifestTransactionId
                ProductVersion = [string]$integrity.ProductVersion
                SignerThumbprint = [string]$integrity.SignerThumbprint
                InstallRoot = [string]$integrity.InstallRoot
                EndpointDeviceId = [string]$integrity.EndpointDeviceId
                DetachedSignatureRequired = [bool]$integrity.DetachedSignatureRequired
                DetachedSignatureVerified = [bool]$integrity.DetachedSignatureVerified
                InstalledFiles = @($integrity.InstalledFiles)
                OwnershipProven = $false
                ComOwnershipProven = $false
                IsExecutionAuthorized = $false
            })
        } catch {
            $receiptInventory.Add([pscustomobject]@{
                FileName = $receiptFile.Name
                Classification = 'InvalidOrUnverifiable'
                ReceiptIntegrityVerified = $false
                MachineBound = $false
                InstalledFilesVerified = $false
                VerificationError = $_.Exception.Message
                OwnershipProven = $false
                ComOwnershipProven = $false
                IsExecutionAuthorized = $false
            })
        }
    }
}
$audit = Test-MBLegacyInstallationState -InstallDirectory $InstallDirectory -DataDirectory $DataDirectory -RegistryRoot $RegistryRoot -ExpectedDeviceId $ExpectedDeviceId
if (-not $audit.IsReadOnly -or $audit.CleanupAllowed -ne $false -or $audit.OwnershipProven -ne $false -or $audit.OriginalWindowsBaselineProven -ne $false) {
    throw 'Audit module returned an unsafe or inconsistent result. No system changes were attempted.'
}

$report = [pscustomobject]@{
    SchemaVersion = 1
    Product = 'MicBridgeAPO'
    GeneratedUtc = [DateTime]::UtcNow.ToString('o')
    RegistryRoot = $RegistryRoot
    InstallDirectory = [IO.Path]::GetFullPath($InstallDirectory)
    DataDirectory = [IO.Path]::GetFullPath($DataDirectory)
    IsReadOnly = $true
    CleanupAllowed = $false
    OwnershipProven = $false
    OriginalWindowsBaselineProven = $false
    Outcome = $audit.Outcome
    BaselineAssessment = $audit.BaselineAssessment
    Findings = @($audit.Findings)
    ReceiptInventory = @($receiptInventory.ToArray())
    ReceiptInventoryCount = $receiptInventory.Count
    Warnings = @($audit.Warnings)
}
$report | ConvertTo-Json -Depth 8
