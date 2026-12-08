Set-StrictMode -Version Latest

function New-MBComponentManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageRoot,
        [Parameter(Mandatory)][ValidateSet('MicBridgeAPO.Application','MicBridgeAPO.APO')][string]$ComponentId,
        [Parameter(Mandatory)][string[]]$RelativePaths,
        [Parameter(Mandatory)][string]$ProductVersion,
        [Parameter(Mandatory)][string]$ComponentVersion,
        [Parameter(Mandatory)][guid]$ReleaseId,
        [Parameter(Mandatory)][guid]$InstallTransactionId,
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$SigningCertificate,
        [string]$ManifestFileName,
        [string]$SignatureFileName
    )
    if($ReleaseId -eq [guid]::Empty -or $InstallTransactionId -eq [guid]::Empty) { throw 'ReleaseId and InstallTransactionId must be non-empty GUIDs.' }
    if(-not $SigningCertificate.HasPrivateKey) { throw 'Component manifest signing certificate has no private key.' }
    if([string]::IsNullOrWhiteSpace($ProductVersion) -or [string]::IsNullOrWhiteSpace($ComponentVersion)) { throw 'Component version fields are required.' }
    $root=[IO.Path]::GetFullPath($PackageRoot)
    if(-not (Test-Path -LiteralPath $root -PathType Container)) { throw 'Component package root does not exist.' }
    if($RelativePaths.Count -lt 1) { throw 'At least one component file must be declared.' }
    if([string]::IsNullOrWhiteSpace($ManifestFileName)) { $ManifestFileName=if($ComponentId -eq 'MicBridgeAPO.Application') { 'application.component.json' } else { 'apo.component.json' } }
    if([string]::IsNullOrWhiteSpace($SignatureFileName)) { $SignatureFileName=[IO.Path]::GetFileNameWithoutExtension($ManifestFileName)+'.p7s' }
    $manifestPath=[IO.Path]::GetFullPath((Join-Path $root $ManifestFileName))
    $signaturePath=[IO.Path]::GetFullPath((Join-Path $root $SignatureFileName))
    $prefix=$root.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    foreach($path in @($manifestPath,$signaturePath)) { if(-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Component manifest output path escapes package root.' } }
    if($manifestPath -eq $signaturePath) { throw 'Component manifest and signature paths must differ.' }
    $records=@(); $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($relative in $RelativePaths) {
        if([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or $relative.Contains(':') -or $relative -match '(^|[\\/])\.\.?([\\/]|$)') { throw 'Unsafe component relative path.' }
        $normalized=$relative.Replace('\\','/')
        if(-not $seen.Add($normalized)) { throw 'Duplicate component file path.' }
        if($normalized -ceq $ManifestFileName.Replace('\\','/') -or $normalized -ceq $SignatureFileName.Replace('\\','/')) { throw 'Component manifest cannot include its own manifest or signature.' }
        $full=[IO.Path]::GetFullPath((Join-Path $root ($normalized.Replace('/',[IO.Path]::DirectorySeparatorChar))))
        if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Component file path escapes package root.' }
        if(-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw ('Component file is missing: '+$normalized) }
        $item=Get-Item -LiteralPath $full -Force
        if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Reparse-point component file refused: '+$normalized) }
        $records += [pscustomobject]@{ RelativePath=$normalized; Sha256=(Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant() }
    }
    $manifest=[ordered]@{ SchemaVersion=1; ProductId='MicBridgeAPO'; ComponentId=$ComponentId; ProductVersion=$ProductVersion; ComponentVersion=$ComponentVersion; ReleaseId=$ReleaseId.ToString('D'); ComponentTransactionId=[guid]::NewGuid().ToString('D'); InstallTransactionId=$InstallTransactionId.ToString('D'); Files=@($records); ComRegistrations=@() }
    $encoding=[Text.UTF8Encoding]::new($false,$true)
    $bytes=$encoding.GetBytes((ConvertTo-Json -InputObject ([pscustomobject]$manifest) -Compress -Depth 8))
    [IO.File]::WriteAllBytes($manifestPath,$bytes)
    try {
        $cms=[Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($bytes),$false)
        $signer=[Security.Cryptography.Pkcs.CmsSigner]::new([Security.Cryptography.Pkcs.SubjectIdentifierType]::IssuerAndSerialNumber,$SigningCertificate)
        $signer.IncludeOption=[Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
        $cms.ComputeSignature($signer)
        [IO.File]::WriteAllBytes($signaturePath,$cms.Encode())
    } catch {
        Remove-Item -LiteralPath $manifestPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $signaturePath -Force -ErrorAction SilentlyContinue
        throw
    }
    [pscustomobject]@{ ComponentId=$ComponentId; ReleaseId=$ReleaseId.ToString('D'); ComponentTransactionId=$manifest.ComponentTransactionId; InstallTransactionId=$InstallTransactionId.ToString('D'); ManifestPath=$manifestPath; SignaturePath=$signaturePath; ManifestSha256=(Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToUpperInvariant(); SignatureSha256=(Get-FileHash -LiteralPath $signaturePath -Algorithm SHA256).Hash.ToUpperInvariant(); FileCount=$records.Count; SignerThumbprint=$SigningCertificate.Thumbprint; OwnershipProven=$false; IsExecutionAuthorized=$false }
}

Export-ModuleMember -Function New-MBComponentManifest
