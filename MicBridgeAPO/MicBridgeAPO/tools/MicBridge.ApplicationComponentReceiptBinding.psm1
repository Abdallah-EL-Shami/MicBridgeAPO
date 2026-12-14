Set-StrictMode -Version Latest

function ConvertTo-MBApplicationComponentBindingPath {
    param([Parameter(Mandatory)][string]$RelativePath)
    if([string]::IsNullOrWhiteSpace($RelativePath) -or [IO.Path]::IsPathRooted($RelativePath) -or
       $RelativePath.Contains(':') -or $RelativePath -match '(^|[\\/])\.\.?([\\/]|$)') {
        throw 'Application component receipt binding contains an unsafe relative path.'
    }
    $normalized=$RelativePath.Replace('\','/')
    if(@($normalized -split '/' | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw 'Application component receipt binding contains an invalid relative path.'
    }
    return $normalized
}

function Test-MBApplicationComponentReceiptBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][guid]$ExpectedInstallTransactionId,
        [Parameter(Mandatory)][guid]$ExpectedReleaseId,
        [Parameter(Mandatory)][object]$Binding,
        [Parameter(Mandatory)][object[]]$InstalledFiles,
        [Parameter(Mandatory)][string[]]$TrustedSignerThumbprints,
        [string[]]$RevokedSignerThumbprints=@(),
        [switch]$RequireCertificateChain,
        [switch]$PinFiles
    )
    $required=@('ManifestRelativePath','SignatureRelativePath','ComponentId','ReleaseId','ComponentTransactionId','ComponentVersion','ManifestSha256','SignatureSha256','SignerThumbprint','ProductVersion')
    if($ExpectedInstallTransactionId -eq [guid]::Empty) { throw 'Expected application install transaction ID must be a non-empty GUID.' }
    if($ExpectedReleaseId -eq [guid]::Empty) { throw 'Expected application release ID must be a non-empty GUID.' }
    foreach($name in $required) {
        if($null -eq $Binding.PSObject.Properties[$name] -or [string]::IsNullOrWhiteSpace([string]$Binding.$name)) {
            throw ('Application component receipt binding is missing ' + $name + '.')
        }
    }
    if([string]$Binding.ComponentId -cne 'MicBridgeAPO.Application') {
        throw 'Application receipt may bind only to MicBridgeAPO.Application.'
    }
    foreach($field in @('ManifestSha256','SignatureSha256')) {
        if([string]$Binding.$field -notmatch '^[A-Fa-f0-9]{64}$') { throw ('Invalid component binding digest: ' + $field) }
    }
    if([string]$Binding.SignerThumbprint -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Invalid component binding signer thumbprint.' }
    $release=[guid]::Empty; $transaction=[guid]::Empty
    if(-not [guid]::TryParse([string]$Binding.ReleaseId,[ref]$release) -or $release -eq [guid]::Empty) { throw 'Invalid component binding ReleaseId.' }
    if(-not [guid]::TryParse([string]$Binding.ComponentTransactionId,[ref]$transaction) -or $transaction -eq [guid]::Empty) { throw 'Invalid component binding ComponentTransactionId.' }
    if([string]::IsNullOrWhiteSpace([string]$Binding.ComponentVersion)) { throw 'Invalid component binding ComponentVersion.' }
    $manifestRelative=ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$Binding.ManifestRelativePath)
    $signatureRelative=ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$Binding.SignatureRelativePath)
    if([string]::Equals($manifestRelative,$signatureRelative,[StringComparison]::OrdinalIgnoreCase)) { throw 'Component manifest and signature paths must be distinct.' }
    $manifestRecords=@($InstalledFiles | Where-Object { [string]::Equals((ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$_.RelativePath)),$manifestRelative,[StringComparison]::OrdinalIgnoreCase) })
    $signatureRecords=@($InstalledFiles | Where-Object { [string]::Equals((ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$_.RelativePath)),$signatureRelative,[StringComparison]::OrdinalIgnoreCase) })
    if($manifestRecords.Count -ne 1 -or $signatureRecords.Count -ne 1) { throw 'Application receipt must contain exactly one record for the component manifest and signature.' }
    if(-not ([string]$manifestRecords[0].Sha256).Equals([string]$Binding.ManifestSha256,[StringComparison]::OrdinalIgnoreCase) -or
       -not ([string]$signatureRecords[0].Sha256).Equals([string]$Binding.SignatureSha256,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Application component receipt binding digests do not match the receipt file records.'
    }
    $root=[IO.Path]::GetFullPath($InstallRoot)
    $manifestPath=[IO.Path]::GetFullPath((Join-Path $root ($manifestRelative.Replace('/',[IO.Path]::DirectorySeparatorChar))))
    $signaturePath=[IO.Path]::GetFullPath((Join-Path $root ($signatureRelative.Replace('/',[IO.Path]::DirectorySeparatorChar))))
    foreach($path in @($manifestPath,$signaturePath)) {
        $prefix=$root.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
        if(-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Component binding path escapes the application install root.' }
    }
    $modulePath=Join-Path $PSScriptRoot 'MicBridge.ComponentManifest.psm1'
    if(-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { throw 'Component manifest verifier dependency is missing.' }
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $verified=$null
    $verifyArgs=@{
        ManifestPath=$manifestPath; SignaturePath=$signaturePath; InstallDirectory=$root
        TrustedSignerThumbprints=$TrustedSignerThumbprints; RevokedSignerThumbprints=$RevokedSignerThumbprints
        ExpectedComponentId='MicBridgeAPO.Application'
    }
    if($RequireCertificateChain) { $verifyArgs.RequireCertificateChain=$true }
    if($PinFiles) { $verifyArgs.PinFiles=$true }
    $verified=Test-MBComponentManifest @verifyArgs
    try {
        if(-not $verified.ComponentManifestVerified -or -not $verified.ComponentFilesVerified) { throw 'Application component manifest or its files were not verified.' }

        # Every file authenticated by the signed application component must also
        # appear exactly once in the application receipt with the same digest.
        # The component manifest and signature are envelope metadata, not members
        # of their own component file set.
        foreach($componentFile in @($verified.VerifiedFiles)) {
            $componentRelative=ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$componentFile.RelativePath)
            if([string]::Equals($componentRelative,$manifestRelative,[StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($componentRelative,$signatureRelative,[StringComparison]::OrdinalIgnoreCase)) {
                throw 'Application component manifest cannot include its own manifest or detached signature.'
            }
            $receiptRecords=@($InstalledFiles | Where-Object {
                [string]::Equals((ConvertTo-MBApplicationComponentBindingPath -RelativePath ([string]$_.RelativePath)),$componentRelative,[StringComparison]::OrdinalIgnoreCase)
            })
            if($receiptRecords.Count -ne 1) {
                throw ('Application receipt must contain exactly one record for signed component file: ' + $componentRelative)
            }
            if(-not ([string]$receiptRecords[0].Sha256).Equals([string]$componentFile.Sha256,[StringComparison]::OrdinalIgnoreCase)) {
                throw ('Application receipt digest differs from the signed component file digest: ' + $componentRelative)
            }
        }

        if(-not [string]::Equals([string]$verified.InstallTransactionId,$ExpectedInstallTransactionId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Application component manifest InstallTransactionId does not match the signed release transaction.' }
        if(-not [string]::Equals([string]$verified.ReleaseId,$ExpectedReleaseId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Application component manifest ReleaseId does not match the signed release envelope.' }
        $checks=@(
            @([string]$Binding.ReleaseId,[string]$verified.ReleaseId,'ReleaseId'),
            @([string]$Binding.ComponentTransactionId,[string]$verified.ComponentTransactionId,'ComponentTransactionId'),
            @([string]$Binding.ComponentVersion,[string]$verified.ComponentVersion,'ComponentVersion'),
            @([string]$Binding.ManifestSha256,[string]$verified.ManifestSha256,'ManifestSha256'),
            @([string]$Binding.SignatureSha256,[string]$verified.SignatureSha256,'SignatureSha256'),
            @([string]$Binding.SignerThumbprint,[string]$verified.SignerThumbprint,'SignerThumbprint')
        )
        foreach($check in $checks) { if(-not $check[0].Equals($check[1],[StringComparison]::OrdinalIgnoreCase)) { throw ('Application component receipt binding mismatch: ' + $check[2]) } }
        if(-not [string]::Equals([string]$verified.ProductVersion,[string]$Binding.ProductVersion,[StringComparison]::Ordinal)) { throw 'Application component receipt ProductVersion mismatch.' }
        return [pscustomobject]@{
            IsReadOnly=$true; ComponentManifestVerified=$true; ComponentFilesVerified=$true
            ComponentFilesPinned=[bool]$verified.ComponentFilesPinned; ComponentId=$verified.ComponentId
            ReleaseId=$verified.ReleaseId; ComponentTransactionId=$verified.ComponentTransactionId
            InstallTransactionId=$verified.InstallTransactionId
            ComponentVersion=$verified.ComponentVersion; ManifestSha256=$verified.ManifestSha256
            SignatureSha256=$verified.SignatureSha256; SignerThumbprint=$verified.SignerThumbprint
            VerifiedFiles=@($verified.VerifiedFiles); OwnershipProven=$false; ComOwnershipProven=$false; IsExecutionAuthorized=$false
            UnderlyingVerification=$verified
        }
    } catch {
        if($PinFiles -and $null -ne $verified) { Close-MBComponentManifestLeases -Verification $verified }
        throw
    }
}

function Close-MBApplicationComponentReceiptBinding {
    [CmdletBinding()] param([Parameter(Mandatory)][object]$Verification)
    if($null -ne $Verification.UnderlyingVerification) {
        Import-Module (Join-Path $PSScriptRoot 'MicBridge.ComponentManifest.psm1') -Force -ErrorAction Stop
        Close-MBComponentManifestLeases -Verification $Verification.UnderlyingVerification
    }
}

Export-ModuleMember -Function Test-MBApplicationComponentReceiptBinding,Close-MBApplicationComponentReceiptBinding