Set-StrictMode -Version Latest

function Test-MBComponentManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [Parameter(Mandatory)][string]$SignaturePath,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [Parameter(Mandatory)][string[]]$TrustedSignerThumbprints,
        [Parameter(Mandatory)][ValidateSet('MicBridgeAPO.Application','MicBridgeAPO.APO')][string]$ExpectedComponentId,
        [string[]]$RevokedSignerThumbprints=@(),
        [switch]$RequireCertificateChain,
        [switch]$PinFiles
    )
    $manifestFull=[IO.Path]::GetFullPath($ManifestPath)
    if(-not (Test-Path -LiteralPath $manifestFull -PathType Leaf)) { throw 'Component manifest file is missing.' }
    $manifest=Get-Content -LiteralPath $manifestFull -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if($manifest.SchemaVersion -ne 1 -or $manifest.ProductId -ne 'MicBridgeAPO' -or
       $manifest.ComponentId -cne $ExpectedComponentId) {
        throw 'Component manifest schema, product identity, or component identity is invalid.'
    }
    $releaseId=[guid]::Empty
    if(-not [guid]::TryParse([string]$manifest.ReleaseId,[ref]$releaseId) -or $releaseId -eq [guid]::Empty) {
        throw 'Component manifest ReleaseId must be a non-empty GUID.'
    }
    $componentTransaction=[guid]::Empty
    if(-not [guid]::TryParse([string]$manifest.ComponentTransactionId,[ref]$componentTransaction) -or $componentTransaction -eq [guid]::Empty) {
        throw 'Component manifest ComponentTransactionId must be a non-empty GUID.'
    }
    $installTransaction=[guid]::Empty
    if(-not [guid]::TryParse([string]$manifest.InstallTransactionId,[ref]$installTransaction) -or $installTransaction -eq [guid]::Empty) {
        throw 'Component manifest InstallTransactionId must be a non-empty GUID.'
    }
    if([string]::IsNullOrWhiteSpace([string]$manifest.ComponentVersion) -or
       [string]::IsNullOrWhiteSpace([string]$manifest.ProductVersion)) {
        throw 'Component manifest version fields are required.'
    }
    if($null -eq $manifest.Files -or @($manifest.Files).Count -lt 1) {
        throw 'Component manifest must contain at least one file record.'
    }
    if($null -ne $manifest.ComRegistrations -and @($manifest.ComRegistrations).Count -gt 0) {
        throw 'Component manifest COM registration claims are unsupported.'
    }
    $verifierPath=Join-Path $PSScriptRoot 'MicBridge.InstallProvenanceManifest.psm1'
    if(-not (Test-Path -LiteralPath $verifierPath -PathType Leaf)) { throw 'Base provenance verifier is missing.' }
    Import-Module -Name $verifierPath -Force -ErrorAction Stop
    $verifyArgs=@{
        ManifestPath=$manifestFull;SignaturePath=$SignaturePath;InstallDirectory=$InstallDirectory
        TrustedSignerThumbprints=$TrustedSignerThumbprints;RevokedSignerThumbprints=$RevokedSignerThumbprints
        AllowAdditionalFiles=$true
    }
    if($RequireCertificateChain) { $verifyArgs.RequireCertificateChain=$true }
    if($PinFiles) { $verifyArgs.PinFiles=$true }
    $manifestHashBefore=(Get-FileHash -LiteralPath $manifestFull -Algorithm SHA256 -ErrorAction Stop).Hash
    $signatureFull=[IO.Path]::GetFullPath($SignaturePath)
    $signatureHashBefore=(Get-FileHash -LiteralPath $signatureFull -Algorithm SHA256 -ErrorAction Stop).Hash
    $verified=Test-MBInstallProvenanceManifest @verifyArgs
    $manifestHashAfter=(Get-FileHash -LiteralPath $manifestFull -Algorithm SHA256 -ErrorAction Stop).Hash
    $signatureHashAfter=(Get-FileHash -LiteralPath $signatureFull -Algorithm SHA256 -ErrorAction Stop).Hash
    if(-not $manifestHashBefore.Equals($manifestHashAfter,[StringComparison]::OrdinalIgnoreCase) -or
       -not $signatureHashBefore.Equals($signatureHashAfter,[StringComparison]::OrdinalIgnoreCase)) {
        if($PinFiles) { Close-MBInstallProvenanceLeases -Verification $verified }
        throw 'Component manifest or detached signature changed during verification.'
    }
    [pscustomobject]@{
        IsReadOnly=$true;ComponentManifestVerified=[bool]$verified.ManifestVerified
        ComponentFilesVerified=[bool]$verified.FileProvenanceVerified
        ComponentFilesPinned=[bool]$verified.PackageFilesPinnedForUse
        ComponentId=[string]$manifest.ComponentId;ReleaseId=$releaseId.ToString('D')
        ComponentTransactionId=$componentTransaction.ToString('D')
        InstallTransactionId=$installTransaction.ToString('D')
        ComponentVersion=[string]$manifest.ComponentVersion;ProductVersion=[string]$manifest.ProductVersion
        ManifestPath=$manifestFull;SignaturePath=$signatureFull
        ManifestSha256=$manifestHashAfter.ToUpperInvariant();SignatureSha256=$signatureHashAfter.ToUpperInvariant()
        SignerThumbprint=[string]$verified.SignerThumbprint;VerifiedFiles=@($verified.VerifiedFiles)
        AdditionalFilesAllowed=$true;OwnershipProven=$false;ComOwnershipProven=$false
        IsExecutionAuthorized=$false;UnderlyingVerification=$verified
    }
}

function Close-MBComponentManifestLeases {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Verification)
    if($null -ne $Verification.UnderlyingVerification) {
        $verifierPath=Join-Path $PSScriptRoot 'MicBridge.InstallProvenanceManifest.psm1'
        Import-Module -Name $verifierPath -Force -ErrorAction Stop
        Close-MBInstallProvenanceLeases -Verification $Verification.UnderlyingVerification
    }
}

Export-ModuleMember -Function Test-MBComponentManifest,Close-MBComponentManifestLeases
