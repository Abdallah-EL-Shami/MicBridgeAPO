# تثبيت MicBridge APO على المايك المحدد بالاسم.
param(
    [string]$DeviceName = 'AT2040USB',
    [string]$EndpointId = '',
    [string]$DllSource  = (Join-Path $PSScriptRoot 'MicBridgeAPO.dll'),
    [switch]$PublisherSignatureVerified,
    [switch]$ApplicationSetupOnly
)
$ErrorActionPreference = 'Stop'

# Manual bootstrap trust: the operator must first inspect this entrypoint's
# Authenticode signer and compare its thumbprint with the independently published pin.
# The explicit switch records that out-of-band human check; it is not a substitute for it.
# Before importing ANY package module, verify the Authenticode integrity and pinned
# signer of every PowerShell script/module in the staged package.
$trustedReleaseThumbprint = '29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
$trustedReleaseCertificateSha256 = 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369'
if (-not $PublisherSignatureVerified) {
    Write-Host ''
    Write-Host 'Independent publisher verification is required before continuing.' -ForegroundColor Yellow
    Write-Host ('Expected signer SHA-1:   ' + $trustedReleaseThumbprint)
    Write-Host ('Expected signer SHA-256: ' + $trustedReleaseCertificateSha256)
    Write-Host 'First compare BOTH values with the independently published INSTALL-TRUST-AR.md instructions.'
    Write-Host 'Do not confirm if the signature is missing, invalid, or either fingerprint differs.'
    $publisherConfirmation = Read-Host 'After completing that independent comparison, type VERIFIED to continue'
    if ($publisherConfirmation -cne 'VERIFIED') {
        throw 'Bootstrap trust was not manually confirmed. No elevation or installation was attempted.'
    }
    $PublisherSignatureVerified = $true
}
$packageScripts = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Recurse -Force -ErrorAction Stop |
    Where-Object { $_.Extension -in @('.ps1','.psm1') })
if ($packageScripts.Count -lt 1) { throw 'No signed PowerShell package files were found.' }
foreach ($scriptFile in $packageScripts) {
    if (($scriptFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "PowerShell package file is a reparse point: $($scriptFile.FullName)"
    }
    $scriptSignature = Get-AuthenticodeSignature -FilePath $scriptFile.FullName
    if ($scriptSignature.Status -notin @(
        [Management.Automation.SignatureStatus]::Valid,
        [Management.Automation.SignatureStatus]::NotTrusted
    ) -or $null -eq $scriptSignature.SignerCertificate -or
        $scriptSignature.SignerCertificate.Thumbprint -ne $trustedReleaseThumbprint -or
        $scriptSignature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256) -ne $trustedReleaseCertificateSha256) {
        throw "PowerShell package signature or pinned publisher verification failed: $($scriptFile.FullName); status=$($scriptSignature.Status)."
    }
}
$manualBootstrapTrustEstablished = $true
$manifestPath = Join-Path $PSScriptRoot 'install-manifest.json'
$manifestSignaturePath = Join-Path $PSScriptRoot 'install-manifest.p7s'
$provenanceVerifier = Join-Path $PSScriptRoot 'tools\\MicBridge.InstallProvenanceManifest.psm1'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $manifestSignaturePath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $provenanceVerifier -PathType Leaf)) {
    throw 'A signed MicBridge release package is required. Manifest, signature, or verifier is missing; no elevation or installation was attempted.'
}
Import-Module -Name $provenanceVerifier -Force -ErrorAction Stop
$verifiedPackage = Test-MBInstallProvenanceManifest -ManifestPath $manifestPath -SignaturePath $manifestSignaturePath -InstallDirectory $PSScriptRoot -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
if (-not $verifiedPackage.SignatureVerified -or -not $verifiedPackage.ManifestVerified -or
    -not $verifiedPackage.FileProvenanceVerified -or
    $verifiedPackage.SignerThumbprint -ne $trustedReleaseThumbprint -or
    $verifiedPackage.IsExecutionAuthorized -or $verifiedPackage.OwnershipProven -or
    -not $verifiedPackage.PackageFilesPinnedForUse -or $verifiedPackage.RaceSafeForExecution -or -not $manualBootstrapTrustEstablished) {
    try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage } catch {}
    throw 'Signed package verification did not return the required integrity evidence; installation was blocked.'
}
$expectedPackageDll = @($verifiedPackage.VerifiedFiles | Where-Object {
    [string]::Equals([string]$_.RelativePath,'MicBridgeAPO.dll',[StringComparison]::OrdinalIgnoreCase)
})
if ($expectedPackageDll.Count -ne 1 -or
    -not [string]::Equals([IO.Path]::GetFullPath($DllSource),[IO.Path]::GetFullPath([string]$expectedPackageDll[0].Path),[StringComparison]::OrdinalIgnoreCase)) {
    Close-MBInstallProvenanceLeases -Verification $verifiedPackage
    throw 'DllSource must resolve to the exact MicBridgeAPO.dll covered by the signed release manifest.'
}

# رفع الصلاحيات تلقائيًا
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $a = "-NoProfile -ExecutionPolicy AllSigned -File `"$PSCommandPath`" -DeviceName `"$DeviceName`" -EndpointId `"$EndpointId`" -DllSource `"$DllSource`" -PublisherSignatureVerified"
    if ($ApplicationSetupOnly) { $a += ' -ApplicationSetupOnly' }
    $elevatedProcess = $null
    try {
        $elevatedProcess = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -ArgumentList $a -Wait -PassThru -ErrorAction Stop
    }
    finally { Close-MBInstallProvenanceLeases -Verification $verifiedPackage }
    if ($null -eq $elevatedProcess) { exit 1 }
    exit ([int]$elevatedProcess.ExitCode)
}

# ApplicationSetupOnly has its own synchronous diagnostic stream because it exits
# before the full APO installer diagnostics are initialized.
$script:mbApplicationSetupLogSequence = [long]0
$script:mbApplicationSetupLogPrimary = Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'Install.log'
$script:mbApplicationSetupLogFallback = Join-Path $env:TEMP 'MicBridgeAPO-Install.log'
$script:mbApplicationSetupLogPath = $null
$script:mbApplicationSetupCurrentStage = 'ApplicationSetup.Initialize'
function Write-MBApplicationSetupLog {
    param([Parameter(Mandatory=$true)][string]$Stage,[Parameter(Mandatory=$true)][string]$Outcome,[string]$Detail='')
    if ([string]::IsNullOrWhiteSpace($script:mbApplicationSetupLogPath)) { throw 'ApplicationSetup log path has not been initialized.' }
    $safeDetail = (($Detail -replace '[\r\n\t]+',' ').Trim() -replace '"','\"')
    $candidatePaths = if ($script:mbApplicationSetupLogPath -eq $script:mbApplicationSetupLogPrimary) {
        @($script:mbApplicationSetupLogPrimary,$script:mbApplicationSetupLogFallback)
    } else { @($script:mbApplicationSetupLogFallback) }
    $primaryWriteError = $null
    foreach ($candidatePath in $candidatePaths) {
        $stream = $null
        $writer = $null
        try {
            $parent = Split-Path -Parent $candidatePath
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) { [void](New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop) }
            $stream = New-Object IO.FileStream($candidatePath,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
            $writer = New-Object IO.StreamWriter($stream,(New-Object Text.UTF8Encoding($false)))
            if ($primaryWriteError) {
                $fallbackSequence = [System.Threading.Interlocked]::Increment([ref]$script:mbApplicationSetupLogSequence)
                $fallbackLine = '{0} seq={1} [PID={2}] stage="Logging.Failover" outcome="FALLBACK" detail="Primary log write failed; switched to TEMP. Error: {3}"' -f [DateTimeOffset]::Now.ToString('o'),$fallbackSequence,$PID,($primaryWriteError -replace '[\r\n\t]+',' ' -replace '"','\"')
                $writer.WriteLine($fallbackLine)
                $script:mbApplicationSetupLogPath = $candidatePath
            }
            $sequence = [System.Threading.Interlocked]::Increment([ref]$script:mbApplicationSetupLogSequence)
            $line = '{0} seq={1} [PID={2}] stage="{3}" outcome="{4}" detail="{5}"' -f [DateTimeOffset]::Now.ToString('o'),$sequence,$PID,($Stage -replace '"','\"'),($Outcome -replace '"','\"'),$safeDetail
            $writer.WriteLine($line)
            $writer.Flush()
            $script:mbApplicationSetupLogPath = $candidatePath
            return
        } catch {
            $writeError = $_.Exception.ToString()
            if ($null -ne $writer) { $writer.Dispose(); $writer = $null; $stream = $null }
            elseif ($null -ne $stream) { $stream.Dispose(); $stream = $null }
            if ($candidatePath -eq $script:mbApplicationSetupLogPrimary -and $script:mbApplicationSetupLogPath -eq $script:mbApplicationSetupLogPrimary) {
                $primaryWriteError = $writeError
                continue
            }
            throw "ApplicationSetup log write failed at '$candidatePath'. $writeError"
        } finally {
            if ($null -ne $writer) { $writer.Dispose() }
            elseif ($null -ne $stream) { $stream.Dispose() }
        }
    }
    throw "ApplicationSetup log write failed at both destinations. PrimaryError='$primaryWriteError'."
}
function Initialize-MBApplicationSetupLog {
    $primaryError = $null
    foreach ($candidate in @(
        [pscustomobject]@{ Path=$script:mbApplicationSetupLogPrimary; IsFallback=$false },
        [pscustomobject]@{ Path=$script:mbApplicationSetupLogFallback; IsFallback=$true }
    )) {
        try {
            $parent = Split-Path -Parent $candidate.Path
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) { [void](New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop) }
            $stream = New-Object IO.FileStream($candidate.Path,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
            $stream.Dispose()
            $script:mbApplicationSetupLogPath = $candidate.Path
            break
        } catch {
            if (-not $candidate.IsFallback) { $primaryError = $_.Exception.ToString() }
            else { throw "ApplicationSetup logging is unavailable at both destinations. ProgramData='$($script:mbApplicationSetupLogPrimary)' error='$primaryError'; TEMP='$($script:mbApplicationSetupLogFallback)' error='$($_.Exception.ToString())'. No application setup changes were started." }
        }
    }
    if ([string]::IsNullOrWhiteSpace($script:mbApplicationSetupLogPath)) { throw 'ApplicationSetup logging could not select a writable destination. No application setup changes were started.' }
    Write-MBApplicationSetupLog -Stage 'Logging.PathSelected' -Outcome 'INFO' -Detail ("path='{0}'; destination='{1}'; primary='{2}'; fallback='{3}'" -f $script:mbApplicationSetupLogPath,$(if ($script:mbApplicationSetupLogPath -eq $script:mbApplicationSetupLogFallback) {'TEMP'} else {'ProgramData'}),$script:mbApplicationSetupLogPrimary,$script:mbApplicationSetupLogFallback)
    if ($script:mbApplicationSetupLogPath -eq $script:mbApplicationSetupLogFallback) {
        Write-MBApplicationSetupLog -Stage 'Logging.Failover' -Outcome 'FALLBACK' -Detail ("ProgramData log could not be opened; TEMP selected. PrimaryError='{0}'" -f ($primaryError -replace '[\r\n\t]+',' '))
    }
}
function Set-MBApplicationSetupStage {
    param([Parameter(Mandatory=$true)][string]$Stage,[string]$Detail='')
    $script:mbApplicationSetupCurrentStage = $Stage
    Write-MBApplicationSetupLog -Stage $Stage -Outcome 'START' -Detail $Detail
}

# Application package setup is deliberately completed before installer diagnostics,
# recovery locks, endpoint discovery, or any APO/Registry transaction is entered.
# The complete signed package lives in a versioned directory under Program Files; one desktop shortcut opens the unified UI.
if ($ApplicationSetupOnly) {
    Initialize-MBApplicationSetupLog
    Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Start' -Outcome 'START' -Detail ("version='{0}'; transactionId='{1}'; source='{2}'" -f $verifiedPackage.ProductVersion,$verifiedPackage.InstallTransactionId,$PSScriptRoot)
    Write-Host "Application setup log: $script:mbApplicationSetupLogPath"
    $installDir = Join-Path $env:ProgramFiles 'MicBridgeAPO'
    $packageRoot = Join-Path $installDir 'packages' # Legacy migration source only; never a destination.
    $packageInstallDir = $installDir
    $legacyPackageRootMoved = $false
    $legacyPackageBackup = Join-Path $backupRoot 'legacy-packages'
    $desktop = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonDesktopDirectory)
    $createdShortcuts = New-Object 'System.Collections.Generic.List[string]'
    $temporaryShortcuts = New-Object 'System.Collections.Generic.List[string]'
    $replacedFiles = New-Object 'System.Collections.Generic.List[object]'
    $backupRoot = Join-Path $env:TEMP ('MicBridgeAPO-setup-' + [guid]::NewGuid().ToString('N'))
    $shell = $null
    try {
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.Preflight' -Detail ("installRoot='{0}'; legacyPackageRoot='{1}'; destination='{0}'" -f $installDir,$packageRoot)
        $uiFiles = @(
            @{ RelativePath='MicBridgeUI.ps1'; ShortcutName=('MicBridge ' + [string]$verifiedPackage.ProductVersion + '.lnk'); Description=('MicBridge ' + [string]$verifiedPackage.ProductVersion + ' unified audio control') }
        )
        if ([string]::IsNullOrWhiteSpace($desktop) -or -not (Test-Path -LiteralPath $desktop -PathType Container)) {
            throw 'The common desktop directory is unavailable; UI shortcuts were not created.'
        }
        foreach ($uiFile in $uiFiles) {
            $record = @($verifiedPackage.VerifiedFiles | Where-Object {
                [string]::Equals([string]$_.RelativePath,[string]$uiFile.RelativePath,[StringComparison]::OrdinalIgnoreCase)
            })
            if ($record.Count -ne 1) { throw "The signed manifest does not contain exactly one $($uiFile.RelativePath) entry." }
        }
        # The device manager launches this adjacent installer when the user later
        # selects and verifies a microphone. Preserve the full signed package here.
        function Test-MBManagedDesktopShortcut {
            param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][object]$Shell,[Parameter(Mandatory=$true)][string]$InstallRoot)
            if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
            try {
                $entry = $Shell.CreateShortcut($Path)
                $expectedPowerShell = [IO.Path]::GetFullPath((Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'))
                $actualTarget = [IO.Path]::GetFullPath([string]$entry.TargetPath)
                if (-not $actualTarget.Equals($expectedPowerShell,[StringComparison]::OrdinalIgnoreCase)) { return $false }
                $argumentMatch = [regex]::Match([string]$entry.Arguments,'(?i)-File\s+"([^"]+\.ps1)"')
                if (-not $argumentMatch.Success) { return $false }
                $scriptTarget = [IO.Path]::GetFullPath($argumentMatch.Groups[1].Value)
                $rootFull = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
                if (-not $scriptTarget.StartsWith($rootFull + '\',[StringComparison]::OrdinalIgnoreCase)) { return $false }
                $relativeTarget = $scriptTarget.Substring($rootFull.Length + 1).Replace('/','\')
                return ($relativeTarget -match '^(?:packages\[^\]+\)?(?:MicBridgeUI|MicBridgeDeviceManager)\.ps1
            } catch { return $false }
        }
        $requiredApplyFiles = @('install.ps1','MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeDeviceManager.ps1','install-manifest.json','install-manifest.p7s','tools/MicBridge.InstallProvenanceManifest.psm1')
        foreach ($requiredPath in $requiredApplyFiles) {
            if ($requiredPath -in @('install-manifest.json','install-manifest.p7s')) { continue }
            $requiredRecord = @($verifiedPackage.VerifiedFiles | Where-Object {
                [string]::Equals([string]$_.RelativePath,$requiredPath,[StringComparison]::OrdinalIgnoreCase)
            })
            if ($requiredRecord.Count -ne 1) { throw "The verified package is missing required application dependency: $requiredPath" }
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.InstallRoot' -Detail $installDir
        if (Test-Path -LiteralPath $installDir) {
            $installRootItem = Get-Item -LiteralPath $installDir -Force -ErrorAction Stop
            if (-not $installRootItem.PSIsContainer -or (($installRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw 'Application install root is not a regular directory; preserving it.'
            }
        } else {
            [void](New-Item -ItemType Directory -Path $installDir -Force:$false -ErrorAction Stop)
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.InstallRoot' -Outcome 'SUCCESS' -Detail $installDir
        # Validate every existing versioned package before migration. A package with
        # an invalid signature, an unlisted file, or a reparse point is preserved and
        # blocks migration; no broad delete/ignore rule is used.
        $legacyPackageDirectories = @()
        if (Test-Path -LiteralPath $packageRoot) {
            $packageRootItem = Get-Item -LiteralPath $packageRoot -Force -ErrorAction Stop
            if (-not $packageRootItem.PSIsContainer -or (($packageRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw 'Legacy packages path is not a regular directory; preserving it.'
            }
            foreach ($legacyEntry in @(Get-ChildItem -LiteralPath $packageRoot -Force -ErrorAction Stop)) {
                if (-not $legacyEntry.PSIsContainer -or (($legacyEntry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    throw "Legacy packages directory contains an unclassified top-level entry; preserving it: $($legacyEntry.FullName)"
                }
                $legacyManifest = Join-Path $legacyEntry.FullName 'install-manifest.json'
                $legacySignature = Join-Path $legacyEntry.FullName 'install-manifest.p7s'
                if (-not (Test-Path -LiteralPath $legacyManifest -PathType Leaf) -or -not (Test-Path -LiteralPath $legacySignature -PathType Leaf)) {
                    throw "Legacy package lacks signed manifest metadata; preserving it: $($legacyEntry.FullName)"
                }
                $legacyVerification = $null
                try {
                    $legacyVerification = Test-MBInstallProvenanceManifest -ManifestPath $legacyManifest -SignaturePath $legacySignature -InstallDirectory $legacyEntry.FullName -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
                    if (-not $legacyVerification.SignatureVerified -or -not $legacyVerification.ManifestVerified -or -not $legacyVerification.FileProvenanceVerified -or -not $legacyVerification.PackageFilesPinnedForUse -or $legacyVerification.SignerThumbprint -ne $trustedReleaseThumbprint) {
                        throw "Legacy package provenance verification failed: $($legacyEntry.FullName)"
                    }
                    $legacyPackageDirectories += $legacyEntry.FullName
                } finally {
                    if ($null -ne $legacyVerification) { Close-MBInstallProvenanceLeases -Verification $legacyVerification }
                }
            }
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CreateBackupDirectory' -Detail $backupRoot
        [void](New-Item -ItemType Directory -Path $backupRoot -Force:$false -ErrorAction Stop)
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CreateBackupDirectory' -Outcome 'SUCCESS' -Detail $backupRoot
        foreach ($record in @($verifiedPackage.VerifiedFiles)) {
            Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CopyFile' -Detail ("relativePath='{0}'; expectedSha256='{1}'" -f $record.RelativePath,$record.Sha256)
            $relativePath = ([string]$record.RelativePath).Replace('/',[IO.Path]::DirectorySeparatorChar)
            $destination = Join-Path $installDir $relativePath
            $destinationDirectory = Split-Path -Parent $destination
            if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
                [void](New-Item -ItemType Directory -Path $destinationDirectory -Force -ErrorAction Stop)
            }
            if (Test-Path -LiteralPath $destination) {
                if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
                    throw "Application destination is not a regular file; preserving it: $destination"
                }
                $backupPath = Join-Path $backupRoot $relativePath
                $backupDirectory = Split-Path -Parent $backupPath
                if (-not (Test-Path -LiteralPath $backupDirectory -PathType Container)) {
                    [void](New-Item -ItemType Directory -Path $backupDirectory -Force -ErrorAction Stop)
                }
                Copy-Item -LiteralPath $destination -Destination $backupPath -ErrorAction Stop
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destination; Backup=$backupPath; Existed=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destination; Backup=$null; Existed=$false })
            }
            Copy-Item -LiteralPath ([string]$record.Path) -Destination $destination -Force -ErrorAction Stop
            $actualHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256 -ErrorAction Stop).Hash
            if (-not [string]::Equals($actualHash,[string]$record.Sha256,[StringComparison]::OrdinalIgnoreCase)) {
                throw "Installed signed-package file failed SHA-256 verification: $relativePath"
            }
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CopyFile' -Outcome 'SUCCESS' -Detail ("relativePath='{0}'; sha256='{1}'" -f $relativePath,$actualHash)
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CopyManifestMetadata' -Detail 'install-manifest.json; install-manifest.p7s'
        foreach ($metadataName in @('install-manifest.json','install-manifest.p7s')) {
            $sourceMetadata = Join-Path $PSScriptRoot $metadataName
            if (-not (Test-Path -LiteralPath $sourceMetadata -PathType Leaf)) { throw "Required signed package metadata is missing: $metadataName" }
            $destinationMetadata = Join-Path $packageInstallDir $metadataName
            if (Test-Path -LiteralPath $destinationMetadata -PathType Leaf) {
                $backupMetadata = Join-Path $backupRoot $metadataName
                Copy-Item -LiteralPath $destinationMetadata -Destination $backupMetadata -Force -ErrorAction Stop
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destinationMetadata; Backup=$backupMetadata; Existed=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destinationMetadata; Backup=$null; Existed=$false })
            }
            Copy-Item -LiteralPath $sourceMetadata -Destination $destinationMetadata -Force -ErrorAction Stop
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CopyManifestMetadata' -Outcome 'SUCCESS' -Detail 'Both manifest metadata files copied.'
        # Verify the installed package in its final, shared application directory.
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.VerifyCopiedPackage' -Detail $installDir
        $copiedPackageVerification = $null
        try {
            $copiedPackageVerification = Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $packageInstallDir 'install-manifest.json') -SignaturePath (Join-Path $packageInstallDir 'install-manifest.p7s') -InstallDirectory $installDir -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
            if (-not $copiedPackageVerification.SignatureVerified -or -not $copiedPackageVerification.ManifestVerified -or
                -not $copiedPackageVerification.FileProvenanceVerified -or
                $copiedPackageVerification.SignerThumbprint -ne $trustedReleaseThumbprint -or
                -not $copiedPackageVerification.PackageFilesPinnedForUse) {
                throw 'The installed application package did not pass complete signed-manifest verification.'
            }
        }
        finally {
            if ($null -ne $copiedPackageVerification) {
                Close-MBInstallProvenanceLeases -Verification $copiedPackageVerification
            }
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.VerifyCopiedPackage' -Outcome 'SUCCESS' -Detail ("version='{0}'; installRoot='{1}'" -f $copiedPackageVerification.ProductVersion,$installDir)
        # Only after the new root has passed signed-manifest verification may the
        # previously verified package archive be moved out of Program Files.
        if ($legacyPackageDirectories.Count -gt 0) {
            Set-MBApplicationSetupStage -Stage 'ApplicationSetup.MigrateLegacyPackages' -Detail ("count={0}; destination='{1}'" -f $legacyPackageDirectories.Count,$legacyPackageBackup)
            [IO.Directory]::Move($packageRoot,$legacyPackageBackup)
            $legacyPackageRootMoved = $true
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.MigrateLegacyPackages' -Outcome 'SUCCESS' -Detail ("verifiedDirectories={0}; movedToTemporaryBackup=True" -f $legacyPackageDirectories.Count)
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.UpdateShortcuts' -Detail ("desktop='{0}'; count={1}" -f $desktop,$uiFiles.Count)
        $shell = New-Object -ComObject WScript.Shell
        foreach ($uiFile in $uiFiles) {
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Shortcut' -Outcome 'START' -Detail ("name='{0}'; target='{1}'" -f $uiFile.ShortcutName,(Join-Path $packageInstallDir $uiFile.RelativePath))
            $destination = Join-Path $installDir $uiFile.RelativePath
            $shortcutPath = Join-Path $desktop $uiFile.ShortcutName
            if ((Test-Path -LiteralPath $shortcutPath -PathType Leaf) -and -not (Test-MBManagedDesktopShortcut -Path $shortcutPath -Shell $shell -InstallRoot $installDir)) {
                throw "A non-MicBridge desktop shortcut already uses the versioned application name; preserving it: $shortcutPath"
            }
            $temporaryPath = Join-Path $desktop ('.MicBridge-' + [guid]::NewGuid().ToString('N') + '.lnk')
            [void]$temporaryShortcuts.Add($temporaryPath)
            $shortcut = $shell.CreateShortcut($temporaryPath)
            $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $shortcut.Arguments = '-NoProfile -ExecutionPolicy AllSigned -WindowStyle Hidden -File "' + $destination + '"'
            $shortcut.WorkingDirectory = $installDir
            $shortcut.Description = $uiFile.Description
            $shortcut.Save()
            $existingShortcutBackup = $null
            if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existingShortcutBackup = Join-Path $backupRoot ([IO.Path]::GetFileName($shortcutPath))
                Copy-Item -LiteralPath $shortcutPath -Destination $existingShortcutBackup -Force -ErrorAction Stop
            }
            # Persist rollback intent before removing or replacing the user's current shortcut.
            if ($existingShortcutBackup) {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$shortcutPath; Backup=$existingShortcutBackup; Existed=$true; IsShortcut=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$shortcutPath; Backup=$null; Existed=$false; IsShortcut=$true })
            }
            if (Test-Path -LiteralPath $shortcutPath) { Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction Stop }
            [IO.File]::Move($temporaryPath,$shortcutPath)
            [void]$createdShortcuts.Add($shortcutPath)
            [void]$temporaryShortcuts.Remove($temporaryPath)
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Shortcut' -Outcome 'SUCCESS' -Detail ("name='{0}'; path='{1}'; target='{2}'" -f $uiFile.ShortcutName,$shortcutPath,(Join-Path $packageInstallDir $uiFile.RelativePath))
        }
        # Retire only recognized MicBridge-managed desktop entry points. Unknown
        # shortcuts with these legacy names are preserved and reported.
        foreach ($legacyName in @('MicBridge - الحالة.lnk','MicBridge - اختيار الأجهزة.lnk','MicBridge.lnk')) {
            $legacyPath = Join-Path $desktop $legacyName
            if (-not (Test-Path -LiteralPath $legacyPath -PathType Leaf)) { continue }
            if (-not (Test-MBManagedDesktopShortcut -Path $legacyPath -Shell $shell -InstallRoot $installDir)) {
                Write-MBApplicationSetupLog -Stage 'ApplicationSetup.LegacyShortcut' -Outcome 'PRESERVED' -Detail ("unrecognized shortcut left untouched: {0}" -f $legacyPath)
                continue
            }
            $legacyBackup = Join-Path $backupRoot ('legacy-shortcut-' + [guid]::NewGuid().ToString('N') + '.lnk')
            Copy-Item -LiteralPath $legacyPath -Destination $legacyBackup -ErrorAction Stop
            [void]$replacedFiles.Add([pscustomobject]@{ Destination=$legacyPath; Backup=$legacyBackup; Existed=$true; IsShortcut=$true })
            Remove-Item -LiteralPath $legacyPath -Force -ErrorAction Stop
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.LegacyShortcut' -Outcome 'REMOVED' -Detail ("replaced by unified versioned shortcut: {0}" -f $legacyPath)
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.UpdateShortcuts' -Outcome 'SUCCESS' -Detail ("created={0}; unifiedShortcut='{1}'" -f $createdShortcuts.Count,$shortcutPath)
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Complete' -Outcome 'SUCCESS' -Detail ("installRoot='{0}'; unifiedShortcut='{1}'; no APO/Registry changes" -f $installDir,$shortcutPath)
        Write-Host "MicBridge unified application installed in: $installDir"
        Write-Host "Desktop shortcut: $shortcutPath"
        Write-Host 'All active application files are stored directly in the single MicBridgeAPO install directory.'
        Write-Host 'No microphone discovery, APO binding, endpoint Registry modification, or Audio service restart was performed.'
        exit 0
    }
    catch {
        $applicationSetupFailure = $_
        try { Write-MBApplicationSetupLog -Stage $script:mbApplicationSetupCurrentStage -Outcome 'FAILED' -Detail $applicationSetupFailure.Exception.ToString() } catch { Write-Warning "ApplicationSetup log write failed: $($_.Exception.Message)" }
        try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Rollback' -Outcome 'START' -Detail ("replacedEntries={0}; packageDirectoryCreated={1}" -f $replacedFiles.Count,$packageDirectoryCreated) } catch {}
        foreach ($temporaryPath in $temporaryShortcuts) {
            if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue }
        }
        for ($i = $replacedFiles.Count - 1; $i -ge 0; $i--) {
            $item = $replacedFiles[$i]
            if (Test-Path -LiteralPath $item.Destination) { Remove-Item -LiteralPath $item.Destination -Force -ErrorAction SilentlyContinue }
            if ($item.Existed -and $item.Backup -and (Test-Path -LiteralPath $item.Backup -PathType Leaf)) {
                $parent = Split-Path -Parent $item.Destination
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) { [void](New-Item -ItemType Directory -Path $parent -Force -ErrorAction SilentlyContinue) }
                Copy-Item -LiteralPath $item.Backup -Destination $item.Destination -Force -ErrorAction SilentlyContinue
            }
        }
        if ($legacyPackageRootMoved -and (Test-Path -LiteralPath $legacyPackageBackup -PathType Container) -and -not (Test-Path -LiteralPath $packageRoot)) {
            try { [IO.Directory]::Move($legacyPackageBackup,$packageRoot) } catch { Write-Warning "Could not restore legacy package archive; preserved at '$legacyPackageBackup'. $($_.Exception.Message)" }
        }
        try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Rollback' -Outcome 'FINISHED' -Detail 'Rollback cleanup attempted; inspect preceding failure and file state.' } catch {}
        throw
    }
    finally {
        if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
        if (Test-Path -LiteralPath $backupRoot -PathType Container) {
            try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CleanupTemporaryBackup' -Outcome 'START' -Detail $backupRoot } catch {}
            Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
            try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CleanupTemporaryBackup' -Outcome 'FINISHED' -Detail $backupRoot } catch {}
        }
        try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage; Write-MBApplicationSetupLog -Stage 'ApplicationSetup.ReleaseSourceLeases' -Outcome 'SUCCESS' -Detail 'Source package handles released.' } catch { try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.ReleaseSourceLeases' -Outcome 'FAILED' -Detail $_.Exception.ToString() } catch {}; throw }
    }
}

# Establish operation-specific diagnostics before acquiring locks or running preflight.
$installDir = Join-Path $env:ProgramFiles 'MicBridgeAPO'
$dataDir = Join-Path $env:ProgramData 'MicBridgeAPO'
$installLog = Join-Path $dataDir 'Install.log'
$recoveryLog = Join-Path $dataDir 'Recovery.log'
$upgradeLog = Join-Path $dataDir 'Upgrade.log'
function Resolve-MBLogPath([string]$PrimaryPath, [string]$FallbackPath) {
    try {
        $parent = Split-Path -Parent $PrimaryPath
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Force -Path $parent -ErrorAction Stop | Out-Null }
        $stream = New-Object IO.FileStream($PrimaryPath, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        $stream.Dispose()
        return $PrimaryPath
    } catch {
        try {
            $fallbackParent = Split-Path -Parent $FallbackPath
            if (-not (Test-Path -LiteralPath $fallbackParent -PathType Container)) { New-Item -ItemType Directory -Force -Path $fallbackParent -ErrorAction Stop | Out-Null }
            $stream = New-Object IO.FileStream($FallbackPath, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            $stream.Dispose()
            return $FallbackPath
        } catch {
            throw "Cannot create MicBridge install/recovery/upgrade log at either '$PrimaryPath' or '$FallbackPath'. $($_.Exception.Message)"
        }
    }
}
$installLog = Resolve-MBLogPath $installLog (Join-Path $env:TEMP 'MicBridgeAPO-Install.log')
$recoveryLog = Resolve-MBLogPath $recoveryLog (Join-Path $env:TEMP 'MicBridgeAPO-Recovery.log')
$upgradeLog = Resolve-MBLogPath $upgradeLog (Join-Path $env:TEMP 'MicBridgeAPO-Upgrade.log')
function Write-RecoveryLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $recoveryLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Recovery.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
function Write-EarlyInstallLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $installLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Install.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
Write-Host "سجل التثبيت: $installLog"
Write-Host "سجل الاستعادة: $recoveryLog"
Write-Host "سجل فحص الترقية: $upgradeLog"
Write-EarlyInstallLog 'INFO' "Installer process started. DeviceName='$DeviceName'; EndpointId='$EndpointId'; DllSource='$DllSource'."
$clsid      = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$iidApo     = '{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}'
$fxValue    = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'   # PKEY_FX_EndpointEffectClsid
$fxCompositeValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15' # PKEY_CompositeFX_EndpointEffectClsid (REG_MULTI_SZ)
$fxAssociationValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0' # PKEY_FX_Association
$ksNodeTypeAny = '{00000000-0000-0000-0000-000000000000}'
$recoveryModule = Join-Path $PSScriptRoot 'tools\MicBridge.RecoveryJournal.psm1'
try {
    Import-Module -Name $recoveryModule -Force -ErrorAction Stop
    $operationLockPath = Join-Path $dataDir 'operation'
    $operationLock = Enter-MBRecoveryOperationLock -Path $operationLockPath -TimeoutSeconds 0
    $fileLifecycleModule = Join-Path $PSScriptRoot 'tools\MicBridge.InstallerFileLifecycle.psm1'
    if (-not (Test-Path -LiteralPath $fileLifecycleModule -PathType Leaf)) {
        throw "Installer file lifecycle manager is missing: $fileLifecycleModule"
    }
    Import-Module -Name $fileLifecycleModule -Force -ErrorAction Stop
    $pendingCleanupQueue = Join-Path $dataDir 'pending-file-cleanup.json'
    if (Test-Path -LiteralPath $pendingCleanupQueue -PathType Leaf) {
        try {
            foreach ($cleanupResult in @(Invoke-MBInstallerPendingFileCleanup -QueuePath $pendingCleanupQueue -AllowedRoot $installDir)) {
                $cleanupLevel = if ($cleanupResult.Status -eq 'Deleted' -or $cleanupResult.Status -eq 'AlreadyAbsent') { 'INFO' } else { 'WARN' }
                Write-EarlyInstallLog $cleanupLevel "Deferred transient-file cleanup: Path='$($cleanupResult.Path)'; Status='$($cleanupResult.Status)'; Detail='$($cleanupResult.Message)'"
            }
        } catch {
            Write-EarlyInstallLog 'WARN' "Deferred transient-file cleanup queue was preserved; no install files were deleted by this failed queue pass. $($_.Exception.Message)"
        }
    }
} catch {
    Write-EarlyInstallLog 'ERROR' "Installer could not initialize its recovery lock/module; installation did not start. $($_.Exception.ToString())"
    Write-RecoveryLog 'ERROR' "Installer initialization failed before any installation changes. $($_.Exception.ToString())"
    throw
}
try {
# Fail closed when a prior install rollback was interrupted. Until the full
# replay handler is available, never start a new transaction over uncertain state.
if (Test-Path -LiteralPath $dataDir -PathType Container) {
    $pendingRollbackJournals = @()
    $completedRollbackTransactionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($transactionFolder in @(Get-ChildItem -LiteralPath $dataDir -Directory -Filter 'transactions-v2-*' -ErrorAction Stop)) {
        $candidateJournal = Join-Path $transactionFolder.FullName 'rollback-recovery.json'
        if (-not (Test-Path -LiteralPath $candidateJournal -PathType Leaf)) { continue }
        $candidateStepIds = @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        $candidateState = Read-MBRecoveryJournal -Path $candidateJournal -ExpectedOperation InstallRollback -ExpectedStepIds $candidateStepIds
        $candidateSnapshotPath = Join-Path $transactionFolder.FullName 'state.json'
        if (-not (Test-Path -LiteralPath $candidateSnapshotPath -PathType Leaf)) {
            throw "Interrupted install rollback has no transaction snapshot: $candidateSnapshotPath"
        }
        $candidateDeviceId = [guid]::Empty
        if (-not [guid]::TryParse([string]$candidateState.DeviceId,[ref]$candidateDeviceId)) {
            throw "Interrupted install rollback journal has an invalid endpoint identity: $candidateJournal"
        }
        # Strict read-only preflight before classifying a transaction as pending.
        # This does not replay or mutate Registry, ACLs, COM, DLLs, or files.
        $rollbackValidationModule = Join-Path $PSScriptRoot 'tools\MicBridge.InstallRollbackValidation.psm1'
        if (-not (Test-Path -LiteralPath $rollbackValidationModule -PathType Leaf)) {
            throw "Rollback validation module is missing; refusing to inspect pending transaction: $rollbackValidationModule"
        }
        Import-Module -Name $rollbackValidationModule -Force -ErrorAction Stop
        $candidateValidation = Test-MBInstallRollbackTransaction -JournalPath $candidateJournal -StatePath $candidateSnapshotPath -TransactionDirectory $transactionFolder.FullName -DataDirectory $dataDir -ExpectedDeviceId $candidateDeviceId -ExpectedStepIds $candidateStepIds
        if (-not $candidateValidation.IsValid -or -not $candidateValidation.ReplaySafe) {
            throw "Interrupted install rollback transaction failed read-only preflight; preserve it for manual recovery. $candidateJournal :: $($candidateValidation.Errors -join '; ')"
        }
        $unfinished = @($candidateValidation.Journal.Steps | Where-Object { $_.State -ne 'Completed' })
        if ($unfinished.Count -gt 0) {
            $pendingRollbackJournals += $candidateJournal
        } else {
            # A fully validated, fully completed rollback invalidates only the
            # receipt carrying this exact transaction identity. Keep the receipt
            # file itself as immutable history; never infer rollback from timestamps.
            $completedRollbackId = [guid]::Empty
            if (-not [guid]::TryParse([string]$candidateValidation.Journal.TransactionId,[ref]$completedRollbackId) -or
                $completedRollbackId -eq [guid]::Empty) {
                throw "Completed rollback journal has an invalid transaction identity: $candidateJournal"
            }
            [void]$completedRollbackTransactionIds.Add($completedRollbackId.ToString('D'))
        }
    }
    if ($pendingRollbackJournals.Count -gt 1) {
        $paths = $pendingRollbackJournals -join '; '
        if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
        throw "Multiple interrupted MicBridge rollback transactions were found. Their order is ambiguous; no automatic replay was attempted. Preserve: $paths"
    }
    if ($pendingRollbackJournals.Count -eq 1) {
        $pendingJournalPath = [string]$pendingRollbackJournals[0]
        Write-RecoveryLog 'WARN' "Interrupted rollback found. Journal='$pendingJournalPath'. Automatic replay is starting after strict read-only preflight."
        $pendingTransactionDirectory = Split-Path -Parent $pendingJournalPath
        $pendingJournal = Read-MBRecoveryJournal -Path $pendingJournalPath -ExpectedOperation InstallRollback -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        $pendingDeviceId = [guid]::Parse([string]$pendingJournal.DeviceId)
        $fullRollbackModule = Join-Path $PSScriptRoot 'tools\MicBridge.FullInstallRollbackExecutor.psm1'
        if (-not (Test-Path -LiteralPath $fullRollbackModule -PathType Leaf)) {
            if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
            throw "Full rollback executor is missing; preserve the pending transaction: $fullRollbackModule"
        }
        Import-Module -Name $fullRollbackModule -Force -ErrorAction Stop
        # Release the installer's outer lock; the full executor acquires the
        # same lock while replaying and verifying the entire durable transaction.
        if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
        $recoveryResult = Invoke-MBInstallFullRollback -TransactionDirectory $pendingTransactionDirectory -DataDirectory $dataDir -InstallDirectory $installDir -ExpectedDeviceId $pendingDeviceId
        if (-not $recoveryResult.Success) {
            throw "Interrupted MicBridge rollback did not complete. Preserve the transaction directory: $pendingTransactionDirectory"
        }
        Import-Module -Name $recoveryModule -Force -Global -ErrorAction Stop
        $verifiedJournal = Read-MBRecoveryJournal -Path $pendingJournalPath -ExpectedOperation InstallRollback -ExpectedDeviceId $pendingDeviceId -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        if (@($verifiedJournal.Steps | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
            throw "Full rollback executor returned without completing every main step. Preserve: $pendingTransactionDirectory"
        }
        # Re-acquire the installer lock before starting a new transaction.
        $operationLock = Enter-MBRecoveryOperationLock -Path $operationLockPath -TimeoutSeconds 0
        Write-RecoveryLog 'INFO' "Interrupted rollback completed and verified. Journal='$pendingJournalPath'."
        Write-Host "Recovered the interrupted MicBridge installation transaction before starting a new installation."
    }
}
} catch {
    if ($verifiedPackage) { try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage } catch {} }
    if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
    Write-EarlyInstallLog 'ERROR' "Install preflight stopped before a new install transaction began. $($_.Exception.ToString())"
    Write-RecoveryLog 'ERROR' "Pre-install recovery/rollback preflight failed; new installation did not start. $($_.Exception.ToString())"
    throw
}
# Read-only legacy audit gate: never install over unidentified or legacy MicBridge state.
$legacyAuditModule = Join-Path $PSScriptRoot 'tools\MicBridge.LegacyInstallAudit.psm1'
if (-not (Test-Path -LiteralPath $legacyAuditModule -PathType Leaf)) {
    Close-MBInstallProvenanceLeases -Verification $verifiedPackage
    throw "Legacy installation audit module is missing; refusing to start a new install transaction: $legacyAuditModule"
}
try {
    Import-Module -Name $legacyAuditModule -Force -ErrorAction Stop
    # The package verifier has already validated and pinned these files.
    # Convert its package-relative inventory to paths relative to the audit root.
    $verifiedPackageInstallRoot = [IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
    $verifiedInstallRootFull = [IO.Path]::GetFullPath($installDir).TrimEnd('\')
    if (-not $verifiedPackageInstallRoot.Equals($verifiedInstallRootFull,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The verified signed application must execute directly from the MicBridge installation root.'
    }
    $verifiedAuditPaths = @($verifiedPackage.VerifiedFiles | ForEach-Object { [string]$_.RelativePath }) + @('install-manifest.json','install-manifest.p7s')
    $legacyAudit = Test-MBLegacyInstallationState -InstallDirectory $installDir -DataDirectory $dataDir -RegistryRoot 'HKLM:\' -VerifiedPackageRelativePaths $verifiedAuditPaths -IgnoreLegacyRecoveryBackups
    Write-EarlyInstallLog 'INFO' "Read-only legacy audit outcome='$($legacyAudit.Outcome)'; findings=$(@($legacyAudit.Findings).Count)."
    # Product-looking live state is deferred until device discovery: a valid receipt may
    # authorize the managed-upgrade path, while receipt-free product state is blocked
    # by the later partial-baseline gate. Unknown/foreign state remains blocked here.
    # Recovery evidence from the retired installer is preserved and ignored:
    # it is neither restored nor used as the new install baseline. Only live
    # registrations, old binaries/support files, unknown install files, foreign
    # COM servers, unreadable state, and reparse points block a clean install.
    $blockingLegacyClasses = @(
        'Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath',
        'ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved',
        'InvalidOrInsufficient','MissingPermanentBackup'
    )
    $blockingLegacy = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingLegacyClasses })
    if (-not $legacyAudit.IsReadOnly -or $legacyAudit.CleanupAllowed -ne $false -or
        $legacyAudit.OriginalWindowsBaselineProven -ne $false -or
        $legacyAudit.OwnershipProven -ne $false -or
        $legacyAudit.OwnershipEvidenceStatus -ne 'NotEstablished' -or
        $blockingLegacy.Count -gt 0) {
        $details = @($blockingLegacy | ForEach-Object { "$($_.Name): $($_.Classification) [$($_.Path)]" }) -join '; '
        throw "Clean install blocked by live/ambiguous legacy state. Old recovery files were not restored or changed. No installation was attempted. Review findings: $details"
    }
    Write-EarlyInstallLog 'INFO' 'Clean-install gate accepted preserved legacy recovery evidence only; it will not be restored or reused.'
} catch {
    Close-MBInstallProvenanceLeases -Verification $verifiedPackage
    Write-EarlyInstallLog 'ERROR' "Read-only legacy audit gate blocked installation. $($_.Exception.ToString())"
    throw
}

$compositeBackupFile = Join-Path $dataDir 'install-composite-baseline-v2.json'
$backupFile = Join-Path $dataDir 'install-baseline-v2.json'
$dllBackupPath = $null
$dllBackupHash = $null
$dllReplacementStarted = $false
function Write-JsonAtomic([object]$Value, [string]$Path, [int]$Depth = 8) {
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
    $temp = Join-Path $directory (([IO.Path]::GetFileName($Path)) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    $replacementBackup = $null
    try {
        $json = ConvertTo-Json -InputObject $Value -Depth $Depth
        [IO.File]::WriteAllText($temp, $json, (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path) {
            # File.Replace requires a real backup path on supported .NET runtimes.
            # Keep it beside the target so replacement remains on the same volume.
            $replacementBackup = Join-Path $directory (([IO.Path]::GetFileName($Path)) + '.replace.' + [guid]::NewGuid().ToString('N') + '.bak')
            [IO.File]::Replace($temp, $Path, $replacementBackup, $true)
        }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
        if ($replacementBackup -and (Test-Path -LiteralPath $replacementBackup)) {
            Remove-Item -LiteralPath $replacementBackup -Force -ErrorAction SilentlyContinue
        }
    }
}
function Write-UpgradeLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $upgradeLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Upgrade.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
function Write-InstallLog([string]$Level, [string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $installLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Install.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
Write-InstallLog 'INFO' "Installer started with administrative privileges. DeviceName='$DeviceName'; EndpointId='$EndpointId'; DllSource='$DllSource'."
$capSub     = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture'
$capRoot    = "HKLM:\$capSub"

Add-Type @'
using System; using System.Runtime.InteropServices;
public class TokenPriv {
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, int acc, ref IntPtr tok);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();  [DllImport("advapi32.dll", SetLastError=true)] static extern bool LookupPrivilegeValue(string host, string name, ref long luid);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TokPriv1Luid n, int len, IntPtr prev, IntPtr rlen);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TokPriv1Luid { public int Count; public long Luid; public int Attr; }
  public static bool Enable(string priv) {
    TokPriv1Luid tp; IntPtr tok = IntPtr.Zero;
    tp.Count = 1; tp.Luid = 0; tp.Attr = 2;
    if (!OpenProcessToken(GetCurrentProcess(), 0x28, ref tok)) return false;
    if (!LookupPrivilegeValue(null, priv, ref tp.Luid)) return false;
    return AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
  }
}
'@

$secAll = [System.Security.AccessControl.AccessControlSections]'Owner,Group,Access'
$hklm   = [Microsoft.Win32.Registry]::LocalMachine

$registryAclModule = Join-Path $PSScriptRoot 'tools\MicBridge.RegistryAclRollback.psm1'
Import-Module -Name $registryAclModule -Force -ErrorAction Stop
function Get-Sddl([string]$sub) {
    Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $sub
}
function Restore-Sddl([string]$sub, [string]$sddl) {
    [TokenPriv]::Enable('SeTakeOwnershipPrivilege') | Out-Null
    [TokenPriv]::Enable('SeRestorePrivilege') | Out-Null
    Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $sub -Sddl $sddl
}

function Get-RegistryValueSnapshot([string]$sub, [string]$name) {
    $key = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree, [System.Security.AccessControl.RegistryRights]::ReadKey)
    if (-not $key) { return [pscustomobject]@{ KeyExists=$false; Exists=$false; Kind='String'; Value=$null } }
    try {
        if ($key.GetValueNames() -notcontains $name) { return [pscustomobject]@{ KeyExists=$true; Exists=$false; Kind='String'; Value=$null } }
        $kind = $key.GetValueKind($name)
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        return [pscustomobject]@{ KeyExists=$true; Exists=$true; Kind=[string]$kind; Value=$value }
    } finally { $key.Close() }
}
function Restore-RegistryValueSnapshot([string]$sub, [string]$name, $snapshot) {
    if ($snapshot.Exists) {
        $key = $hklm.CreateSubKey($sub)
        if (-not $key) { throw "تعذر إنشاء/فتح مفتاح Registry: $sub" }
        try {
            $kind = [System.Enum]::Parse([Microsoft.Win32.RegistryValueKind], [string]$snapshot.Kind)
            $value = $snapshot.Value
            if ($kind -eq [Microsoft.Win32.RegistryValueKind]::MultiString) { $value = [string[]]@($value) }
            $key.SetValue($name, $value, $kind)
        } finally { $key.Close() }
    } elseif ($snapshot.KeyExists) {
        $key = $hklm.OpenSubKey($sub, $true)
        if ($key) { try { $key.DeleteValue($name, $false) } finally { $key.Close() } }
    }
}

function Test-RegistryValueSnapshot([string]$sub, [string]$name, $snapshot) {
    $actual = Get-RegistryValueSnapshot $sub $name
    if ([bool]$actual.KeyExists -ne [bool]$snapshot.KeyExists -or [bool]$actual.Exists -ne [bool]$snapshot.Exists) { return $false }
    if (-not $snapshot.Exists) { return $true }
    if ([string]$actual.Kind -ne [string]$snapshot.Kind) { return $false }
    $left = ConvertTo-Json -InputObject $actual.Value -Depth 8 -Compress
    $right = ConvertTo-Json -InputObject $snapshot.Value -Depth 8 -Compress
    return [string]::Equals($left,$right,[StringComparison]::Ordinal)
}

function Get-MBTransactionFxRegistrySnapshot($tx) {
    return [pscustomobject]@{
        RegistryPath = "HKLM\$capSub\$($tx.DeviceId)\FxProperties"
        KeyExists = [bool]$tx.FxKeyExisted
        Values = @(
            [pscustomobject]@{ Name=$fxValue; Exists=[bool]$tx.FxEffect.Exists; Kind=[string]$tx.FxEffect.Kind; Value=$tx.FxEffect.Value }
            [pscustomobject]@{ Name=$fxAssociationValue; Exists=[bool]$tx.FxAssociation.Exists; Kind=[string]$tx.FxAssociation.Kind; Value=$tx.FxAssociation.Value }
            [pscustomobject]@{ Name=$fxCompositeValue; Exists=[bool]$tx.FxComposite.Exists; Kind=[string]$tx.FxComposite.Kind; Value=$tx.FxComposite.Value }
        )
    }
}

function ConvertTo-MBMMDeviceCaptureRegistryId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId)
    # Canonical Windows MMDevice capture endpoint: {0.0.1.XXXXXXXX}.{GUID}
    $pattern = '^\{0\.0\.1\.[0-9A-Fa-f]{8}\}\.\{(?<guid>[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\}$'
    $match = [regex]::Match($EndpointId,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) { throw "EndpointId is not a canonical Windows MMDevice capture endpoint identifier: '$EndpointId'." }
    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($match.Groups['guid'].Value,[ref]$parsedGuid)) { throw "EndpointId contains an invalid capture endpoint GUID: '$EndpointId'." }
    return $parsedGuid.ToString('B')
}

try {
if (-not (Test-Path $DllSource)) { throw "لم أجد $DllSource . ضع MicBridgeAPO.dll بجانب هذا السكربت." }

# ---- 1) Resolve the selected capture endpoint. EndpointId takes precedence over names.
$found = @()
$registryEndpointId = $null
if (-not [string]::IsNullOrWhiteSpace($EndpointId)) {
    try {
        $registryEndpointId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
    } catch {
        Write-InstallLog 'ERROR' "Endpoint identity validation failed before mutation. EndpointId='$EndpointId'; Detail='$($_.Exception.Message)'"
        throw "The selected EndpointId is invalid. No installation changes were started. $($_.Exception.Message)"
    }
    Write-InstallLog 'INFO' "Resolving exact capture EndpointId='$EndpointId' to MMDevices registry identity '$registryEndpointId'."
    foreach ($k in Get-ChildItem -LiteralPath $capRoot -ErrorAction Stop) {
        if (-not [string]::Equals([string]$k.PSChildName,$registryEndpointId,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $state = (Get-ItemProperty -LiteralPath $k.PSPath -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
        if ($state -ne 1) { continue }
        $props = Get-ItemProperty -LiteralPath "$($k.PSPath)\Properties" -ErrorAction SilentlyContinue
        $names = @()
        if ($props) { $names = @($props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and $_.Value -is [string] } | Select-Object -First 3 | ForEach-Object Value) }
        $found += [pscustomobject]@{ Id = $k.PSChildName; Names = ($names -join ' | ') }
    }
    if ($found.Count -ne 1) {
        Write-InstallLog 'ERROR' "Exact endpoint resolution failed before mutation. EndpointId='$EndpointId'; registryIdentity='$registryEndpointId'; matches=$($found.Count)."
        throw "The selected EndpointId did not resolve to exactly one active MMDevices capture registry key. No installation changes were started."
    }
} else {
    foreach ($k in Get-ChildItem -LiteralPath $capRoot -ErrorAction Stop) {
        $state = (Get-ItemProperty -LiteralPath $k.PSPath -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
        if ($state -ne 1) { continue }
        $props = Get-ItemProperty -LiteralPath "$($k.PSPath)\Properties" -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        $names = $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and $_.Value -is [string] }
        if ($names | Where-Object { $_.Value -like "*$DeviceName*" }) {
            $found += [pscustomobject]@{ Id = $k.PSChildName; Names = (($names | Select-Object -First 3 | ForEach-Object Value) -join ' | ') }
        }
    }
    if ($found.Count -eq 0) {
        Write-InstallLog 'WARN' "Device discovery stopped before installation changes. RequestedDevice='$DeviceName'."
        Write-Host "لم يتم العثور على الميكروفون المطلوب: $DeviceName" -ForegroundColor Yellow
        Write-Host "لم تبدأ تغييرات التثبيت؛ سجل التشخيص: $installLog"
        exit 3
    }
    if ($found.Count -gt 1) { $found | Format-Table | Out-String | Write-Host; throw "أكثر من جهاز يطابق الاسم. اكتب اسمًا أدق عبر -DeviceName" }
}
$dev = $found[0]
Write-InstallLog 'INFO' "Selected capture endpoint resolved. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; Name='$($dev.Names)'."

# A baseline file alone is not proof of a completed install. It is classified
# only after the read-only live-state audit and receipt inventory below.
$baselinePresent = Test-Path -LiteralPath $backupFile
$isManagedUpgrade = $false
$partialBaselineDetected = $false
$existingBackup = $null
if ($baselinePresent) {
    $baselineItem = Get-Item -LiteralPath $backupFile -Force -ErrorAction Stop
    if ($baselineItem.PSIsContainer -or (($baselineItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'The MicBridge baseline path is not a regular file; preserving it and blocking installation.'
    }
}
Write-Host "تم العثور على: $($dev.Names)  ($($dev.Id))"
$devSub = "$capSub\$($dev.Id)"
$fxSub  = "$devSub\FxProperties"

# Read-only legacy-install audit before restore points, snapshots, COM changes,
# DLL replacement, ACL changes, or endpoint Registry writes.
$legacyAuditModule = Join-Path $PSScriptRoot 'tools\MicBridge.LegacyInstallAudit.psm1'
if (-not (Test-Path -LiteralPath $legacyAuditModule -PathType Leaf)) {
    throw "Legacy installation audit module is missing; refusing to upgrade an existing installation: $legacyAuditModule"
}
Import-Module -Name $legacyAuditModule -Force -ErrorAction Stop
$legacyAudit = Test-MBLegacyInstallationState -InstallDirectory $installDir -DataDirectory $dataDir -RegistryRoot 'HKLM:\' -ExpectedDeviceId ([guid]$dev.Id) -VerifiedPackageRelativePaths $verifiedAuditPaths -IgnoreLegacyRecoveryBackups
Write-UpgradeLog 'INFO' "Read-only legacy audit completed. Outcome=$($legacyAudit.Outcome); BaselineAssessment=$($legacyAudit.BaselineAssessment)."
foreach ($finding in @($legacyAudit.Findings)) { Write-UpgradeLog 'INFO' "Finding: Kind=$($finding.Kind); Name=$($finding.Name); Classification=$($finding.Classification); Path=$($finding.Path); Detail=$($finding.Detail)" }
$receiptFiles = @()
if (Test-Path -LiteralPath $dataDir -PathType Container) {
    $receiptFiles = @(Get-ChildItem -LiteralPath $dataDir -File -Filter 'install-transaction-*.receipt' -ErrorAction Stop |
        Sort-Object LastWriteTimeUtc -Descending)
}
$activeReceipt = $null
if ($receiptFiles.Count -gt 0) {
    $receiptModule = Join-Path $PSScriptRoot 'tools\\MicBridge.InstallTransactionReceipt.psm1'
    if (-not (Test-Path -LiteralPath $receiptModule -PathType Leaf)) { throw 'Install receipt verifier is missing; upgrade is blocked.' }
    Import-Module -Name $receiptModule -Force -ErrorAction Stop
    $receiptSelection = Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receiptFiles | ForEach-Object { $_.FullName }) -CompletedRollbackTransactionIds @($completedRollbackTransactionIds)
    foreach ($skippedReceipt in @($receiptSelection.SkippedRolledBackReceipts)) {
        Write-UpgradeLog 'INFO' "Preserving rolled-back receipt as history; excluded from active-install selection by completed TransactionId='$($skippedReceipt.TransactionId)'. Receipt='$($skippedReceipt.ReceiptPath)'."
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$receiptSelection.ActiveReceiptPath)) {
        $activeReceipt = Get-Item -LiteralPath $receiptSelection.ActiveReceiptPath -Force -ErrorAction Stop
        $receiptFiles = @($activeReceipt)
    } else {
        $receiptFiles = @()
    }
}

if ($receiptFiles.Count -gt 0) {
    # A receipt is the discriminator for a managed install. Never downgrade an
    # invalid, stale, or tampered receipt into the partial-baseline clean path.
    if (-not $baselinePresent) {
        throw 'An install transaction receipt exists without its bound baseline; upgrade is blocked for manual review.'
    }
    $existingBackup = Get-Content -LiteralPath $backupFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($existingBackup.PSObject.Properties.Name -notcontains 'ComRegistrationSnapshotVersion' -or [int]$existingBackup.ComRegistrationSnapshotVersion -ne 1) {
        throw 'A receipt exists but its bound baseline schema is incomplete; upgrade is blocked.'
    }
    if ([string]$existingBackup.DeviceId -ne [string]$dev.Id) {
        throw 'The receipt-bound baseline belongs to another capture endpoint; upgrade is blocked.'
    }
    if ($existingBackup.PSObject.Properties.Name -notcontains 'PrevFxAssociation') {
        throw 'The receipt-bound baseline is missing required endpoint association state; upgrade is blocked.'
    }

    $activeReceiptCheck = Test-MBInstallTransactionReceipt -ReceiptPath $activeReceipt.FullName -VerifyInstalledFiles
    if (-not $activeReceiptCheck.ReceiptIntegrityVerified -or -not $activeReceiptCheck.MachineBound -or
        -not $activeReceiptCheck.InstalledFilesVerified -or
        $activeReceiptCheck.SignerThumbprint -ne $trustedReleaseThumbprint -or
        -not [string]::Equals([string]$activeReceiptCheck.BaselineEvidenceSha256,(Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([IO.Path]::GetFullPath($activeReceiptCheck.InstallRoot),[IO.Path]::GetFullPath($installDir),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The active install receipt is invalid, belongs to another install root, or was not created by the pinned release signer. Upgrade blocked.'
    }
    if ($activeReceiptCheck.ReceiptSchemaVersion -ge 3 -and -not [string]::IsNullOrWhiteSpace([string]$activeReceiptCheck.CompositeBaselineEvidenceSha256)) {
        $currentCompositeDigest = (Get-FileHash -LiteralPath $compositeBackupFile -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not [string]::Equals([string]$activeReceiptCheck.CompositeBaselineEvidenceSha256,$currentCompositeDigest,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'The active install receipt does not authenticate the current composite EFX baseline; upgrade is blocked.'
        }
    }
    $receiptNames = @($activeReceiptCheck.InstalledFiles | ForEach-Object { [string]$_.RelativePath })
    foreach ($requiredInstalledFile in @('MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
        if ($receiptNames -notcontains $requiredInstalledFile) { throw "Active receipt does not cover required installed file: $requiredInstalledFile" }
    }
    $blockingUpgradeClasses = @('Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath','ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved','InvalidOrInsufficient','MissingPermanentBackup')
    $reviewItems = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingUpgradeClasses })
    $clsidFinding = @($legacyAudit.Findings | Where-Object { $_.Kind -eq 'Registration' -and $_.Name -eq 'COM CLSID' })
    $apoFinding = @($legacyAudit.Findings | Where-Object { $_.Kind -eq 'Registration' -and $_.Name -eq 'AudioEngine APO' })
    $expectedInstalledDll = Join-Path $installDir 'MicBridgeAPO.dll'
    if ($clsidFinding.Count -ne 1 -or $clsidFinding[0].Classification -ne 'MicBridgeCandidate' -or
        -not [string]::Equals([IO.Path]::GetFullPath([string]$clsidFinding[0].ServerPath),[IO.Path]::GetFullPath($expectedInstalledDll),[StringComparison]::OrdinalIgnoreCase) -or
        $apoFinding.Count -ne 1 -or $apoFinding[0].Classification -ne 'MicBridgeCandidate' -or
        $reviewItems.Count -gt 0) {
        $reviewSummary = ($reviewItems | ForEach-Object { "$($_.Kind):$($_.Name) [$($_.Classification)]" }) -join '; '
        throw "Current-install receipt does not match a clean MicBridge registration state, or ambiguous/foreign state exists. Upgrade blocked without cleanup. $reviewSummary"
    }
    $backup = $existingBackup
    $isManagedUpgrade = $true
    Write-UpgradeLog 'INFO' "Current installer receipt verified. TransactionId='$($activeReceiptCheck.TransactionId)'; Version='$($activeReceiptCheck.ProductVersion)'."
    Write-UpgradeLog 'INFO' 'Upgrade gate accepted only receipt-backed installed files and MicBridge CLSID registration; legacy backups remain preserved and unused.'
} else {
    # A baseline without any receipt can be an interrupted pre-transaction
    # attempt (the v0.1.8 failure mode). It is not a managed upgrade. Accept it
    # only when no transaction snapshot or live MicBridge state exists.
    $orphanTransactions = @(Get-ChildItem -LiteralPath $dataDir -Directory -Filter 'transactions-v2-*' -ErrorAction Stop)
    if ($orphanTransactions.Count -gt 0) {
        throw 'A baseline without a valid install receipt is accompanied by transaction state. Preserve it for recovery; clean install is blocked.'
    }
    $blockingPartialClasses = @('Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath','ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved','InvalidOrInsufficient','MissingPermanentBackup','MicBridgeCandidate','MicBridgeBinaryCandidate','MicBridgeSupportFileCandidate')
    $partialReview = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingPartialClasses })
    if ($partialReview.Count -gt 0) {
        $partialSummary = ($partialReview | ForEach-Object { "$($_.Kind):$($_.Name) [$($_.Classification)]" }) -join '; '
        throw "Baseline-only state cannot be classified as an incomplete pre-transaction attempt because live or ambiguous MicBridge state exists. Preserve all evidence. $partialSummary"
    }
    $partialFxSnapshot = Get-RegistryValueSnapshot "$capSub\$($dev.Id)\FxProperties" $fxValue
    $partialCompositeSnapshot = Get-RegistryValueSnapshot "$capSub\$($dev.Id)\FxProperties" $fxCompositeValue
    $partialFxReferencesProduct = $false
    if ($partialFxSnapshot.Exists -and [string]$partialFxSnapshot.Value -ieq $clsid) { $partialFxReferencesProduct = $true }
    if ($partialCompositeSnapshot.Exists -and @($partialCompositeSnapshot.Value | ForEach-Object { [string]$_ }) -contains $clsid) { $partialFxReferencesProduct = $true }
    if ($partialFxReferencesProduct) {
        throw 'Endpoint FX properties still reference MicBridge but no valid install receipt exists; refusing to treat this as a clean partial baseline.'
    }
    if ($baselinePresent) {
        $partialBaselineDetected = $true
        Write-UpgradeLog 'WARN' 'Baseline exists without any install receipt, transaction directory, or live MicBridge state. Classified as an incomplete pre-transaction baseline; it will be preserved before a fresh baseline is captured.'
    } else {
        Write-InstallLog 'INFO' 'No MicBridge baseline or install receipt exists; proceeding as a clean install after the independent live-state audit.'
    }
}
# ---- 2) نقطة استعادة (قد تفشل، لا بأس)
try { Checkpoint-Computer -Description 'قبل MicBridge APO' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Write-Host 'تم إنشاء نقطة استعادة' }
catch { Write-Warning "لم تُنشأ نقطة استعادة: $($_.Exception.Message)" }

# ---- 3) النسخ الاحتياطي، بما فيه الصلاحيات الأصلية SDDL. لا نكتب فوق نسخة قديمة حتى لا نفقد الأصل.
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
if ($partialBaselineDetected) {
    $partialBaselineHash = (Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash
    $partialArchivePath = Join-Path $dataDir ("install-baseline-v2.incomplete-" + $partialBaselineHash.Substring(0,12) + "-" + [guid]::NewGuid().ToString('N') + ".json")
    # Same-directory rename preserves the original bytes, timestamps, and ACL;
    # verify the archived file after the atomic move before creating a new baseline.
    [IO.File]::Move($backupFile,$partialArchivePath)
    $partialArchiveHash = (Get-FileHash -LiteralPath $partialArchivePath -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not $partialArchiveHash.Equals($partialBaselineHash,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Incomplete baseline evidence archive failed SHA-256 verification; the archived file was retained and installation stopped.'
    }
    Write-UpgradeLog 'INFO' "Preserved incomplete baseline evidence at '$partialArchivePath'; SHA256=$partialArchiveHash."
}
if (-not (Test-Path $backupFile)) {
    $fxExists = Test-Path "$capRoot\$($dev.Id)\FxProperties"
    $prevFx = $null
    if ($fxExists) { $prevFx = (Get-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxValue -ErrorAction SilentlyContinue).$fxValue }
    $devSddl = Get-Sddl $devSub
    $fxSddl  = if ($fxExists) { Get-Sddl $fxSub } else { $null }
    if (-not $devSddl) { throw 'تعذر قراءة صلاحيات مفتاح المايك، ألغيت التثبيت قبل أي تغيير.' }
    # Persist the pre-MicBridge COM registrations outside the temporary transaction directory.
    # These files survive successful installation and are consumed by the uninstaller.
    $comBackupDir = Join-Path $dataDir 'install-com-registration-baseline-v2'
    New-Item -ItemType Directory -Force -Path $comBackupDir | Out-Null
    $comClsidPath = "HKLM\SOFTWARE\Classes\CLSID\$clsid"
    $comApoPath = "HKLM\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
    $prevClsidRegistrationExists = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$clsid"
    $prevApoRegistrationExists = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
    $prevClsidRegistrationFile = Join-Path $comBackupDir 'previous-clsid.reg'
    $prevApoRegistrationFile = Join-Path $comBackupDir 'previous-audioengine-apo.reg'
    if ($prevClsidRegistrationExists) { & reg.exe export $comClsidPath $prevClsidRegistrationFile /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not persist the original COM CLSID registration.' } }
    if ($prevApoRegistrationExists) { & reg.exe export $comApoPath $prevApoRegistrationFile /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not persist the original AudioEngine APO registration.' } }
    $backup = [pscustomobject]@{
        ComRegistrationSnapshotVersion = 1
        PrevClsidRegistrationExists = $prevClsidRegistrationExists
        PrevApoRegistrationExists = $prevApoRegistrationExists
        PrevClsidRegistrationFile = $prevClsidRegistrationFile
        PrevApoRegistrationFile = $prevApoRegistrationFile
        PrevClsidRegistrationSha256 = if ($prevClsidRegistrationExists) { (Get-FileHash -LiteralPath $prevClsidRegistrationFile -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
        PrevApoRegistrationSha256 = if ($prevApoRegistrationExists) { (Get-FileHash -LiteralPath $prevApoRegistrationFile -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
        DeviceId = $dev.Id; PrevEndpointEffect = $prevFx
        PrevFxAssociation = if ($fxExists) { (Get-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxAssociationValue -ErrorAction SilentlyContinue).$fxAssociationValue } else { $null }
        DevKeySddl = $devSddl; FxKeySddl = $fxSddl; CreatedFx = (-not $fxExists)
    }
    Write-JsonAtomic -Value $backup -Path $backupFile -Depth 8
    Write-Host "حُفظت القيم والصلاحيات الأصلية في $backupFile"
} else {
    Write-InstallLog 'INFO' 'Existing backup validated and retained; registry state was not used to guess historical values.'
}

# Preserve the composite EFX list separately from the immutable first-install backup.
# This value is REG_MULTI_SZ on Windows 10 1803+ and allows coexisting endpoint APOs.
if (-not (Test-Path -LiteralPath $compositeBackupFile)) {
    $fxKey = $hklm.OpenSubKey($fxSub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree, [System.Security.AccessControl.RegistryRights]::ReadKey)
    $compositeExists = $false; $compositeKind = 'MultiString'; $compositeValue = @()
    if ($fxKey) {
        try {
            if ($fxKey.GetValueNames() -contains $fxCompositeValue) {
                $compositeExists = $true
                $compositeKind = [string]$fxKey.GetValueKind($fxCompositeValue)
                if ($compositeKind -ne 'MultiString') { throw "Composite EFX registry value has unexpected type '$compositeKind'; refusing to overwrite it." }
                $compositeValue = @($fxKey.GetValue($fxCompositeValue, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames))
            }
        } finally { $fxKey.Close() }
    }
    if (-not $compositeExists -and $backup.PrevEndpointEffect -and [string]$backup.PrevEndpointEffect -ne $clsid) {
        $compositeValue = @([string]$backup.PrevEndpointEffect)
    }
    Write-JsonAtomic -Value ([pscustomobject]@{ DeviceId=$dev.Id; Exists=$compositeExists; Kind=$compositeKind; Value=$compositeValue }) -Path $compositeBackupFile -Depth 5
    Write-InstallLog 'INFO' 'Captured original composite EFX state in a separate recovery record.'
} else {
    $compositeState = Get-Content -LiteralPath $compositeBackupFile -Raw | ConvertFrom-Json
    if ([string]$compositeState.DeviceId -ne [string]$dev.Id) { throw 'Composite EFX recovery record belongs to a different endpoint; refusing installation.' }
}

# Verify the package DLL before creating any transaction state.
if (-not (Test-Path -LiteralPath $DllSource -PathType Leaf)) { throw "DLL source is missing or is not a regular file: $DllSource" }
$dllSourceHash = (Get-FileHash -LiteralPath $DllSource -Algorithm SHA256 -ErrorAction Stop).Hash
$installedDllCandidate = Join-Path $installDir 'MicBridgeAPO.dll'
if ((Test-Path -LiteralPath $installedDllCandidate) -and -not (Test-Path -LiteralPath $installedDllCandidate -PathType Leaf)) {
    throw 'Installed DLL destination exists but is not a regular file; refusing to replace it.'
}

# Snapshot the currently installed state for transaction rollback. This is separate
# from backup.json, which remains the immutable pre-first-install recovery record.
$transactionId = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$transactionDir = Join-Path $dataDir ("transactions-v2-" + $transactionId)
New-Item -ItemType Directory -Force -Path $transactionDir | Out-Null
$transactionStateFile = Join-Path $transactionDir 'state.json'
$clsidRegBackup = Join-Path $transactionDir 'clsid.reg'
$apoRegBackup = Join-Path $transactionDir 'audioengine-apo.reg'
$clsidRegExisted = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$clsid"
$apoRegExisted = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
if ($clsidRegExisted) { & reg.exe export "HKLM\SOFTWARE\Classes\CLSID\$clsid" $clsidRegBackup /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not snapshot the existing COM CLSID registration.' } }
if ($apoRegExisted) { & reg.exe export "HKLM\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" $apoRegBackup /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not snapshot the existing AudioEngine APO registration.' } }
$fxNowSub = "$capSub\$($dev.Id)\FxProperties"
$installFilesBackup = @()
$installFilesDir = Join-Path $transactionDir 'install-files'
New-Item -ItemType Directory -Force -Path $installFilesDir | Out-Null
foreach ($name in @('MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
    $target = Join-Path $installDir $name
    $packageSource = Join-Path $PSScriptRoot $name
    if (-not (Test-Path -LiteralPath $packageSource -PathType Leaf)) { throw "Required installer support file is missing from package: $packageSource" }
    $installedPackageHash = (Get-FileHash -LiteralPath $packageSource -Algorithm SHA256 -ErrorAction Stop).Hash
    $backupPath = Join-Path $installFilesDir $name
    $existed = Test-Path -LiteralPath $target
    $backupHash = $null
    if ($existed) {
        Copy-Item -LiteralPath $target -Destination $backupPath -Force -ErrorAction Stop
        $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash
    }
    $installFilesBackup += [pscustomobject]@{ Name=$name; Existed=$existed; Backup=$backupPath; Sha256=$backupHash; InstalledSha256=$installedPackageHash }
}
$shortcutPath = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'MicBridge.lnk'
$shortcutBackup = Join-Path $transactionDir 'MicBridge.lnk'
$shortcutExisted = Test-Path -LiteralPath $shortcutPath
$shortcutBackupSha256 = $null
if ($shortcutExisted) {
    Copy-Item -LiteralPath $shortcutPath -Destination $shortcutBackup -Force -ErrorAction Stop
    $shortcutBackupSha256 = (Get-FileHash -LiteralPath $shortcutBackup -Algorithm SHA256 -ErrorAction Stop).Hash
}
$controlPath = Join-Path $dataDir 'control.ini'
$controlExisted = Test-Path -LiteralPath $controlPath
$controlBackup = Join-Path $transactionDir 'control.ini'
$controlBackupSha256 = $null
$controlSddl = $null
$controlEnabled = 1
if ($controlExisted) {
    $controlItem = Get-Item -LiteralPath $controlPath -Force -ErrorAction Stop
    if ($controlItem.PSIsContainer -or (($controlItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Existing control.ini is not a regular file; refusing to replace it.'
    }
    $controlSddl = (Get-Acl -LiteralPath $controlPath -ErrorAction Stop).Sddl
    Copy-Item -LiteralPath $controlPath -Destination $controlBackup -ErrorAction Stop
    $controlBackupSha256 = (Get-FileHash -LiteralPath $controlBackup -Algorithm SHA256 -ErrorAction Stop).Hash
    $existingControlText = [IO.File]::ReadAllText($controlPath)
    # Preserve an explicit disabled state; normalize malformed syntax without silently enabling it.
    if ([regex]::IsMatch($existingControlText,'(?im)^\s*Enabled\s*=\s*0\\*\s*$')) { $controlEnabled = 0 }
}
$iniPackageSource = Join-Path $PSScriptRoot 'MicBridge.ini'
if (-not (Test-Path -LiteralPath $iniPackageSource -PathType Leaf)) { throw "Required MicBridge.ini package file is missing: $iniPackageSource" }
$iniNewSha256 = (Get-FileHash -LiteralPath $iniPackageSource -Algorithm SHA256 -ErrorAction Stop).Hash
$controlTemplate = '[Control]' + [char]13 + [char]10 + "Enabled=$controlEnabled" + [char]13 + [char]10
$controlTemplateBytes = [Text.Encoding]::ASCII.GetBytes($controlTemplate)
$sha256Provider = [Security.Cryptography.SHA256]::Create()
try { $controlNewSha256 = [BitConverter]::ToString($sha256Provider.ComputeHash($controlTemplateBytes)).Replace('-','') } finally { $sha256Provider.Dispose() }
$iniOriginalSha256 = if (Test-Path -LiteralPath (Join-Path $dataDir 'MicBridge.ini') -PathType Leaf) { (Get-FileHash -LiteralPath (Join-Path $dataDir 'MicBridge.ini') -Algorithm SHA256).Hash } else { $null }
$controlOriginalSha256 = if ($controlExisted) { $controlBackupSha256 } else { $null }
$dataDirSddl = (Get-Acl -LiteralPath $dataDir).Sddl
$installTransactionId = [guid]::NewGuid()
$transactionState = [pscustomobject]@{
    TransactionId = $installTransactionId.ToString('D')
    DeviceId = $dev.Id
    FxEffect = (Get-RegistryValueSnapshot $fxNowSub $fxValue)
    FxAssociation = (Get-RegistryValueSnapshot $fxNowSub $fxAssociationValue)
    FxComposite = (Get-RegistryValueSnapshot $fxNowSub $fxCompositeValue)
    DevSddl = (Get-Sddl $devSub)
    FxSddl = (Get-Sddl $fxSub)
    FxKeyExisted = (Test-Path -LiteralPath "$capRoot\$($dev.Id)\FxProperties")
    ClsidRegExisted = $clsidRegExisted
    ClsidRegBackup = if ($clsidRegExisted) { $clsidRegBackup } else { $null }
    ClsidRegSha256 = if ($clsidRegExisted) { (Get-FileHash -LiteralPath $clsidRegBackup -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    ApoRegExisted = $apoRegExisted
    ApoRegBackup = if ($apoRegExisted) { $apoRegBackup } else { $null }
    ApoRegSha256 = if ($apoRegExisted) { (Get-FileHash -LiteralPath $apoRegBackup -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    DllExisted = (Test-Path -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll'))
    DllOriginalSha256 = if (Test-Path -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll') -PathType Leaf) { (Get-FileHash -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll') -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    DllNewSha256 = $dllSourceHash
    DllBackupPath = $null
    DllBackupSha256 = $null
    DllPublishBackupPath = $null
    DllPublishBackupSha256 = $null
    DllReplacementStarted = $false
    IniExisted = (Test-Path -LiteralPath (Join-Path $dataDir 'MicBridge.ini'))
    IniOriginalSha256 = $iniOriginalSha256
    IniNewSha256 = $iniNewSha256
    ControlExisted = $controlExisted
    ControlOriginalSha256 = $controlOriginalSha256
    ControlNewSha256 = $controlNewSha256
    ControlBackupPath = if ($controlExisted) { $controlBackup } else { $null }
    ControlBackupSha256 = $controlBackupSha256
    DataDirSddl = $dataDirSddl
    ControlSddl = $controlSddl
    InstallFiles = $installFilesBackup
    ShortcutExisted = $shortcutExisted
    ShortcutBackup = $shortcutBackup
    ShortcutBackupSha256 = $shortcutBackupSha256
    ShortcutNewSha256 = $null
    InstallDirExisted = (Test-Path -LiteralPath $installDir)
}
if ($transactionState.FxComposite.Exists -and [string]$transactionState.FxComposite.Kind -ne 'MultiString') {
    throw "Current composite EFX value has unexpected type '$($transactionState.FxComposite.Kind)'; refusing to overwrite it."
}
Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10

# Durable rollback journal is created from the verified pre-install snapshot.
$rollbackJournalPath = Join-Path $transactionDir 'rollback-recovery.json'
$rollbackDeviceId = [guid]$dev.Id
$rollbackStepIds = @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
$rollbackJournal = New-MBRecoveryJournal -Path $rollbackJournalPath -Operation InstallRollback -DeviceId $rollbackDeviceId -StepIds $rollbackStepIds -TransactionId $installTransactionId
if (-not [string]::Equals([string]$rollbackJournal.TransactionId,$transactionState.TransactionId,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Durable rollback journal transaction identity does not match the pre-persisted transaction snapshot.'
}


# ---- 4) الملفات
New-Item -ItemType Directory -Force -Path $installDir | Out-Null
$installedDll = Join-Path $installDir 'MicBridgeAPO.dll'
if (Test-Path -LiteralPath $installedDll) {
    $dllBackupDir = Join-Path $dataDir 'dll-backups'
    New-Item -ItemType Directory -Force -Path $dllBackupDir | Out-Null
    $dllBackupPath = Join-Path $dllBackupDir ("MicBridgeAPO-{0}.dll" -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    Copy-Item -LiteralPath $installedDll -Destination $dllBackupPath -ErrorAction Stop
    $dllBackupHash = (Get-FileHash -LiteralPath $dllBackupPath -Algorithm SHA256).Hash
    # Persist rollback-critical DLL provenance before replacing the installed binary.
    $transactionState.DllBackupPath = $dllBackupPath
    $transactionState.DllBackupSha256 = $dllBackupHash
    $transactionState.DllReplacementStarted = $false
    Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
    Write-InstallLog 'INFO' "Previous DLL backed up to '$dllBackupPath'. SHA256=$dllBackupHash"
}
# Stage on the same volume, verify bytes, then atomically publish the new DLL.
# File.Replace fails closed if Windows has the current image mapped/locked.
$stagedDll = Join-Path $installDir ('.MicBridgeAPO.install.' + [guid]::NewGuid().ToString('N') + '.tmp')
$publishBackup = $null
try {
    Copy-Item -LiteralPath $DllSource -Destination $stagedDll -ErrorAction Stop
    $stageStream = [IO.File]::Open($stagedDll,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
    try { $stageStream.Flush($true) } finally { $stageStream.Dispose() }
    $stagedDllHash = (Get-FileHash -LiteralPath $stagedDll -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not [string]::Equals($stagedDllHash,$dllSourceHash,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Staged DLL hash differs from the verified package source.'
    }
    # Persist the intent and exact new-file identity before the atomic publish.
    $transactionState.DllReplacementStarted = $true
    Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
    if ([bool]$transactionState.DllExisted) {
        if (-not (Test-Path -LiteralPath $installedDll -PathType Leaf)) {
            throw 'Previously installed DLL disappeared before publish; refusing to change an unexpected destination state.'
        }
        $currentInstalledHash = (Get-FileHash -LiteralPath $installedDll -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not [string]::Equals($currentInstalledHash,[string]$transactionState.DllOriginalSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Installed DLL changed after transaction snapshot; refusing to overwrite an unowned file.'
        }
    } elseif (Test-Path -LiteralPath $installedDll) {
        throw 'A DLL appeared at the installation destination after transaction snapshot; refusing to overwrite it.'
    }
    if (Test-Path -LiteralPath $installedDll -PathType Leaf) {
        # Preserve the replaced image until the published DLL hash is verified.
        $publishBackup = Join-Path $installDir ('.MicBridgeAPO.publish.' + [guid]::NewGuid().ToString('N') + '.bak')
        # Persist the exact publish-backup path and expected old-image hash before File.Replace.
        # If the process exits immediately after the atomic replacement, the audit can
        # still match this specific .bak to its transaction without broad hash matching.
        $transactionState.DllPublishBackupPath = $publishBackup
        $transactionState.DllPublishBackupSha256 = [string]$transactionState.DllOriginalSha256
        Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
        [IO.File]::Replace($stagedDll,$installedDll,$publishBackup,$false)
    } elseif (Test-Path -LiteralPath $installedDll) {
        throw 'Installed DLL destination changed to a non-file before publish.'
    } else {
        [IO.File]::Move($stagedDll,$installedDll)
    }} finally {
    if (Test-Path -LiteralPath $stagedDll) { Remove-Item -LiteralPath $stagedDll -Force -ErrorAction SilentlyContinue }
}
$publishedDllHash = (Get-FileHash -LiteralPath $installedDll -Algorithm SHA256 -ErrorAction Stop).Hash
if (-not [string]::Equals($publishedDllHash,$dllSourceHash,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Published DLL hash differs from the verified package source.'
}
if ($publishBackup -and (Test-Path -LiteralPath $publishBackup -PathType Leaf)) {
    try {
        if ([string]::IsNullOrWhiteSpace([string]$transactionState.DllOriginalSha256)) {
            throw 'Transaction snapshot has no original DLL hash; preserving the transient publish backup.'
        }
        $cleanupResult = Register-MBInstallerPendingFileCleanup -Path $publishBackup -AllowedRoot $installDir -ExpectedSha256 ([string]$transactionState.DllOriginalSha256) -QueuePath $pendingCleanupQueue -TransactionId ([string]$transactionState.TransactionId)
        $cleanupLevel = if ($cleanupResult.Status -eq 'Deleted' -or $cleanupResult.Status -eq 'AlreadyAbsent') { 'INFO' } else { 'WARN' }
        Write-InstallLog $cleanupLevel "Transient publish-backup lifecycle: Path='$($cleanupResult.Path)'; Status='$($cleanupResult.Status)'; Detail='$($cleanupResult.Message)'"
    } catch {
        $publishBackupState = if (Test-Path -LiteralPath $publishBackup -PathType Leaf) { 'retained' } else { 'already absent' }
        Write-InstallLog 'WARN' "Published DLL passed SHA-256 verification; transient publish-backup cleanup was non-fatal. FileState='$publishBackupState'; Path='$publishBackup'; Detail='$($_.Exception.Message)'"
    }
}
Write-InstallLog 'INFO' "New DLL atomically published. SHA256=$publishedDllHash"
foreach ($f in 'MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat') { if (Test-Path (Join-Path $PSScriptRoot $f)) { Copy-Item (Join-Path $PSScriptRoot $f) $installDir -Force } }
$ini = Join-Path $dataDir 'MicBridge.ini'
if (-not (Test-Path -LiteralPath $ini)) {
    Copy-Item -LiteralPath $iniPackageSource -Destination $ini -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $ini -Algorithm SHA256).Hash -ne [string]$transactionState.IniNewSha256) { throw 'Installed MicBridge.ini does not match the transaction package hash.' }
}
$ctrl = Join-Path $dataDir 'control.ini'
$controlStage = Join-Path $dataDir ('.control.ini.' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    $controlCurrentExists = Test-Path -LiteralPath $ctrl
    $currentControlHash = $null
    if ($controlCurrentExists) {
        $currentControlItem = Get-Item -LiteralPath $ctrl -Force -ErrorAction Stop
        if ($currentControlItem.PSIsContainer -or (($currentControlItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'control.ini destination is not a regular file; refusing replacement.'
        }
        $currentControlHash = (Get-FileHash -LiteralPath $ctrl -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($currentControlHash -ne [string]$transactionState.ControlOriginalSha256 -and
            $currentControlHash -ne [string]$transactionState.ControlNewSha256) {
            throw 'control.ini changed after the transaction snapshot; refusing to overwrite an external modification.'
        }
    } elseif ($transactionState.ControlExisted) {
        throw 'Pre-existing control.ini disappeared after the transaction snapshot; refusing to recreate it over an unknown state.'
    }

    if (-not $controlCurrentExists -or $currentControlHash -ne [string]$transactionState.ControlNewSha256) {
        [IO.File]::WriteAllBytes($controlStage,$controlTemplateBytes)
        $stagedControlHash = (Get-FileHash -LiteralPath $controlStage -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($stagedControlHash -ne [string]$transactionState.ControlNewSha256) {
            throw 'Staged control.ini does not match the transaction template hash.'
        }
        if ($controlCurrentExists) {
            $controlSwapBackup = Join-Path $dataDir ('.control.ini.replace-backup.' + [guid]::NewGuid().ToString('N') + '.bak')
            [IO.File]::Replace($controlStage,$ctrl,$controlSwapBackup,$false)
            $swapBackupHash = (Get-FileHash -LiteralPath $controlSwapBackup -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($swapBackupHash -ne [string]$transactionState.ControlOriginalSha256) {
                throw 'Atomic control.ini replacement backup does not match the pre-install snapshot.'
            }
            Remove-Item -LiteralPath $controlSwapBackup -Force -ErrorAction Stop
            $controlSwapBackup = $null
        } else {
            [IO.File]::Move($controlStage,$ctrl)
        }
    }
    $actualControlHash = (Get-FileHash -LiteralPath $ctrl -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($actualControlHash -ne [string]$transactionState.ControlNewSha256) {
        throw 'Installed control.ini does not match the canonical transaction template.'
    }
    Write-InstallLog 'INFO' "control.ini canonicalized and verified. Existing=$($transactionState.ControlExisted); Enabled=$controlEnabled; SHA256=$actualControlHash."
}
finally {
    if ($controlSwapBackup -and (Test-Path -LiteralPath $controlSwapBackup -PathType Leaf)) {
        Remove-Item -LiteralPath $controlSwapBackup -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $controlStage -PathType Leaf) {
        Remove-Item -LiteralPath $controlStage -Force -ErrorAction SilentlyContinue
    }
}
& icacls.exe $dataDir /grant '*S-1-5-19:(OI)(CI)M' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed for $dataDir with exit code $LASTEXITCODE" }
& icacls.exe $ctrl /grant '*S-1-5-32-545:M' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed for $ctrl with exit code $LASTEXITCODE" }

# ---- 5) تسجيل COM و APO
$dllPath = Join-Path $installDir 'MicBridgeAPO.dll'
New-Item -Force "HKLM:\SOFTWARE\Classes\CLSID\$clsid" -Value 'MicBridge APO' | Out-Null
New-Item -Force "HKLM:\SOFTWARE\Classes\CLSID\$clsid\InprocServer32" -Value $dllPath | Out-Null
Set-ItemProperty "HKLM:\SOFTWARE\Classes\CLSID\$clsid\InprocServer32" -Name ThreadingModel -Value 'Both'
$apo = "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
New-Item -Force $apo | Out-Null
Set-ItemProperty $apo FriendlyName 'MicBridge APO'
Set-ItemProperty $apo Copyright 'MicBridge APO'
foreach ($n in 'MajorVersion','MinInputConnections','MaxInputConnections','MinOutputConnections','MaxOutputConnections','NumAPOInterfaces') { Set-ItemProperty $apo $n 1 -Type DWord }
Set-ItemProperty $apo MinorVersion 0 -Type DWord
Set-ItemProperty $apo Flags 15 -Type DWord
Set-ItemProperty $apo MaxInstances 0xFFFFFFFF -Type DWord
Set-ItemProperty $apo APOInterface0 $iidApo

# ---- 6) إعداد حماية Windows AudioDG
# MicBridge never changes DisableProtectedAudioDG. Older releases captured it from an incorrect path.
Write-InstallLog 'INFO' 'Windows AudioDG protection setting left unchanged.'

# ---- 7) Revalidate the exact endpoint immediately before the first endpoint Registry mutation.
$preWriteKey = Join-Path $capRoot $dev.Id
$preWriteState = (Get-ItemProperty -LiteralPath $preWriteKey -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
if ($preWriteState -ne 1) {
    Write-InstallLog 'ERROR' "Endpoint pre-write revalidation failed: endpoint is no longer active. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; state='$preWriteState'."
    throw 'The selected microphone is no longer active. Endpoint Registry was not modified.'
}
if (-not [string]::IsNullOrWhiteSpace($EndpointId)) {
    $expectedRegistryId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
    if (-not [string]::Equals([string]$dev.Id,$expectedRegistryId,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Endpoint identity changed before EFX binding. Endpoint Registry was not modified.'
    }
}
Write-InstallLog 'INFO' "Endpoint pre-write revalidation succeeded. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; DeviceState=$preWriteState."
# ---- 7) Bind APO to the selected microphone (transaction and rollback remain active).
[TokenPriv]::Enable('SeTakeOwnershipPrivilege') | Out-Null
[TokenPriv]::Enable('SeRestorePrivilege') | Out-Null
function Grant-Key([string]$sub) {
    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $k = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::TakeOwnership)
    $acl = New-Object System.Security.AccessControl.RegistrySecurity
    $acl.SetOwner($admins); $k.SetAccessControl($acl); $k.Close()
    $k = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::ChangePermissions)
    $acl = $k.GetAccessControl()
    $acl.SetAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule($admins, 'FullControl', 'ContainerInherit', 'None', 'Allow')))
    $k.SetAccessControl($acl); $k.Close()
}
Grant-Key $devSub
if (-not (Test-Path "$capRoot\$($dev.Id)\FxProperties")) { New-Item "$capRoot\$($dev.Id)\FxProperties" | Out-Null }
Grant-Key $fxSub
$associationToUse = if ($transactionState.FxAssociation.Exists) { [string]$transactionState.FxAssociation.Value } else { $ksNodeTypeAny }
Write-InstallLog 'INFO' ("Endpoint EFX pre-state: DeviceId='{0}'; FxAssociation={1}; FxComposite={2}; FxEffect={3}" -f $dev.Id,(ConvertTo-Json -InputObject $transactionState.FxAssociation -Compress -Depth 6),(ConvertTo-Json -InputObject $transactionState.FxComposite -Compress -Depth 6),(ConvertTo-Json -InputObject $transactionState.FxEffect -Compress -Depth 6))
Set-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxAssociationValue -Value $associationToUse -Type String
$associationAfterWrite = Get-RegistryValueSnapshot $fxSub $fxAssociationValue
if (-not $associationAfterWrite.Exists -or [string]$associationAfterWrite.Kind -ne 'String' -or
    -not [string]::Equals([string]$associationAfterWrite.Value,$associationToUse,[StringComparison]::OrdinalIgnoreCase)) {
    Write-InstallLog 'ERROR' ("EFX association read-back verification failed. DeviceId='{0}'; Expected='{1}'; Actual={2}" -f $dev.Id,$associationToUse,(ConvertTo-Json -InputObject $associationAfterWrite -Compress -Depth 6))
    throw 'EFX association registry write did not pass read-back verification.'
}
Write-InstallLog 'INFO' ("EFX association write/read-back verified. DeviceId='{0}'; Value='{1}'" -f $dev.Id,$associationToUse)

# Build the live EFX chain from the endpoint's CURRENT driver state, never from
# backup.json. On a clean endpoint with no vendor EFX this naturally starts empty.
# Keep the legacy single-CLSID property untouched; CompositeFX is the multi-APO
# registration used on Windows 10 version 1803 and later.
$efxList = @()
if ($transactionState.FxComposite.Exists) {
    $efxList = @($transactionState.FxComposite.Value | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
} elseif ($transactionState.FxEffect.Exists -and [string]$transactionState.FxEffect.Value -ne $clsid) {
    $efxList = @([string]$transactionState.FxEffect.Value)
}
# Replace only our own CLSID and retain the current vendor list, including later driver updates.
$efxList = @($efxList | Where-Object { [string]$_ -ne $clsid })
$efxList += $clsid
Set-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxCompositeValue -Value ([string[]]$efxList) -Type MultiString
$compositeAfterWrite = Get-RegistryValueSnapshot $fxSub $fxCompositeValue
$actualEfxList = @($compositeAfterWrite.Value | ForEach-Object { [string]$_ })
$expectedEfxList = @($efxList | ForEach-Object { [string]$_ })
$efxReadBackMatches = $compositeAfterWrite.Exists -and [string]$compositeAfterWrite.Kind -eq 'MultiString' -and
    $actualEfxList.Count -eq $expectedEfxList.Count
if ($efxReadBackMatches) {
    for ($efxIndex = 0; $efxIndex -lt $expectedEfxList.Count; $efxIndex++) {
        if (-not [string]::Equals($actualEfxList[$efxIndex],$expectedEfxList[$efxIndex],[StringComparison]::OrdinalIgnoreCase)) {
            $efxReadBackMatches = $false
            break
        }
    }
}
if (-not $efxReadBackMatches) {
    Write-InstallLog 'ERROR' ("Composite EFX write/read-back verification failed. DeviceId='{0}'; Expected='{1}'; Actual='{2}'" -f $dev.Id,($expectedEfxList -join '; '),($actualEfxList -join '; '))
    throw 'Composite EFX registry write did not pass read-back verification.'
}
Write-InstallLog 'INFO' ("Composite EFX write/read-back verified. DeviceId='{0}'; EFX list: {1}" -f $dev.Id,($efxList -join '; '))

# ---- 8) No additional generic MicBridge shortcut is created.
# Application setup provides one versioned desktop shortcut to the unified status/device-selection window.

# ---- 9) إعادة تشغيل خدمة الصوت
Write-InstallLog 'INFO' 'Restarting Audiosrv.'
Restart-Service -Name Audiosrv -Force
Write-InstallLog 'INFO' 'Audio service restart completed.'

# Persist a machine-bound receipt only after all installed files and registrations
# have reached their successful post-install state. Use a unique path per transaction.
$receiptModule = Join-Path $PSScriptRoot 'tools\\MicBridge.InstallTransactionReceipt.psm1'
if (-not (Test-Path -LiteralPath $receiptModule -PathType Leaf)) {
    throw "Transaction provenance receipt module is missing: $receiptModule"
}
Import-Module -Name $receiptModule -Force -ErrorAction Stop
$receiptFiles = [Collections.Generic.List[object]]::new()
foreach ($name in @('MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
    $installedPath = Join-Path $installDir $name
    if (-not (Test-Path -LiteralPath $installedPath -PathType Leaf)) {
        throw "Cannot issue install provenance receipt; installed file is missing: $installedPath"
    }
    $receiptFiles.Add([pscustomobject]@{
        RelativePath=$name
        Sha256=(Get-FileHash -LiteralPath $installedPath -Algorithm SHA256 -ErrorAction Stop).Hash
    })
}
$receiptPath = Join-Path $dataDir ('install-transaction-' + [guid]::NewGuid().ToString('N') + '.receipt')
$manifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256 -ErrorAction Stop).Hash
$baselineSha256 = (Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash
$compositeBaselineSha256 = (Get-FileHash -LiteralPath $compositeBackupFile -Algorithm SHA256 -ErrorAction Stop).Hash
$receiptResult = New-MBInstallTransactionReceipt -ReceiptPath $receiptPath -InstallRoot $installDir -ProductVersion $verifiedPackage.ProductVersion -ReleaseManifestSha256 $manifestSha256 -BaselineEvidenceSha256 $baselineSha256 -CompositeBaselineEvidenceSha256 $compositeBaselineSha256 -SignerThumbprint $verifiedPackage.SignerThumbprint -TransactionId ([guid]::Parse([string]$rollbackJournal.TransactionId)) -ReleaseManifestTransactionId ([guid]::Parse([string]$verifiedPackage.InstallTransactionId)) -InstalledFiles @($receiptFiles.ToArray())
$receiptCheck = Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath -VerifyInstalledFiles
if (-not $receiptResult.Created -or -not $receiptCheck.ReceiptIntegrityVerified -or
    -not $receiptCheck.InstalledFilesVerified -or $receiptCheck.OwnershipProven -or
    $receiptCheck.ComOwnershipProven -or $receiptCheck.IsExecutionAuthorized) {
    throw 'Post-install provenance receipt could not be independently verified; installation is not considered complete.'
}
Write-InstallLog 'INFO' "Installation provenance receipt created and verified. TransactionId='$($receiptCheck.TransactionId)'; Receipt='$receiptPath'."
Write-InstallLog 'INFO' 'Installation completed successfully.'
$preserveTransactionSnapshot = $false
if ($publishBackup -and (Test-Path -LiteralPath $publishBackup -PathType Leaf)) {
    # A retained publish .bak depends on this exact transaction record for safe
    # classification. Keep the evidence until the transient backup is actually gone.
    $preserveTransactionSnapshot = $true
    Write-InstallLog 'WARN' "Retaining completed transaction evidence because its publish backup still exists: '$publishBackup'."
}
if (-not $preserveTransactionSnapshot) {
    try { Remove-Item -LiteralPath $transactionDir -Recurse -Force -ErrorAction Stop }
    catch { Write-InstallLog 'WARN' "Could not remove completed transaction snapshot: $($_.Exception.Message)" }
}
Write-Host ""
Write-Host "تم التثبيت. أغلق Chrome وأي برنامج يستخدم المايك ثم افتحه من جديد."
Write-Host "واجهة MicBridge الموحدة متاحة من اختصار سطح المكتب ذي رقم الإصدار."
Write-Host "الإعدادات: $ini   |   سجل الصوت: $(Join-Path $dataDir 'MicBridge.log')"
Write-Host "سجل التثبيت: $installLog"
Write-Host "إن لم يعمل فأعد تشغيل الجهاز مرة واحدة."
} catch {
    $failure = $_
    Write-InstallLog 'ERROR' "Installation failed: $($failure.Exception.ToString())"
    Write-InstallLog 'ERROR' "Error position: $($failure.InvocationInfo.PositionMessage)"
    $catchJournalPath = if ($transactionStateFile) { Join-Path (Split-Path -Parent $transactionStateFile) 'rollback-recovery.json' } else { $null }
    if ($transactionStateFile -and (Test-Path -LiteralPath $transactionStateFile -PathType Leaf) -and $catchJournalPath -and (Test-Path -LiteralPath $catchJournalPath -PathType Leaf)) {
        try {
            $rollbackSnapshot = Get-Content -LiteralPath $transactionStateFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $rollbackDeviceId = [guid]::Parse([string]$rollbackSnapshot.DeviceId)
            $fullRollbackModule = Join-Path $PSScriptRoot 'tools\MicBridge.FullInstallRollbackExecutor.psm1'
            if (-not (Test-Path -LiteralPath $fullRollbackModule -PathType Leaf)) {
                throw "Full rollback executor is missing: $fullRollbackModule"
            }
            Import-Module -Name $fullRollbackModule -Force -ErrorAction Stop
            # The installer already owns this lock; release it before the
            # full executor acquires the same operation lock for replay.
            if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
            $rollbackResult = Invoke-MBInstallFullRollback -TransactionDirectory (Split-Path -Parent $transactionStateFile) -DataDirectory $dataDir -InstallDirectory $installDir -ExpectedDeviceId $rollbackDeviceId
            if (-not $rollbackResult.Success) { throw 'Full rollback executor did not report success.' }
            Import-Module -Name $recoveryModule -Force -Global -ErrorAction Stop
            $verifiedRollbackJournal = Read-MBRecoveryJournal -Path $catchJournalPath -ExpectedOperation InstallRollback -ExpectedDeviceId $rollbackDeviceId -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
            if (@($verifiedRollbackJournal.Steps | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Full rollback executor returned before every durable main step reached Completed.'
            }
            Write-InstallLog 'INFO' 'Full transaction rollback completed and all durable endpoint, ACL, COM, DLL, file, configuration and shortcut postconditions were verified.'
            Write-RecoveryLog 'INFO' "Install-failure rollback completed and verified. Transaction='$transactionStateFile'."
        } catch {
            Write-InstallLog 'CRITICAL' "Transaction rollback was incomplete: $($_.Exception.ToString())"
            Write-RecoveryLog 'CRITICAL' "Install-failure rollback incomplete. Transaction='$transactionStateFile'. Error='$($_.Exception.ToString())'"
            Write-Warning "تعذر إكمال التراجع التلقائي: $($_.Exception.Message). احتفظ بمجلد المعاملة وbackup.json."
        }
    } else {
        Write-InstallLog 'WARN' 'No complete durable rollback journal and transaction snapshot were available; no automatic rollback was attempted.'
    }
    Write-InstallLog 'WARN' 'If transaction rollback reported CRITICAL, retain the transaction snapshot and backup.json for manual recovery.'
    Write-Host ""
    Write-Host "فشل التثبيت: $($failure.Exception.Message)" -ForegroundColor Red
    Write-Host "سجل التثبيت: $installLog" -ForegroundColor Yellow
    Write-Warning "قد تكون بعض تغييرات Registry قد نُفذت. لا تشغّل uninstall.bat ولا تحذف backup.json؛ أرسل Install.log للمراجعة."
    exit 1
} finally {
    # Release all verified package handles on success and every rollback/error path.
    # The elevated child re-verifies and acquires its own leases after UAC.
    if ($verifiedPackage) {
        try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage }
        catch { Write-Warning "Could not release one or more package provenance leases cleanly: $($_.Exception.Message)" }
    }
    if ($operationLock) { $operationLock.Dispose() }

}
)
            } catch { return $false }
        }
        $requiredApplyFiles = @('install.ps1','MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeDeviceManager.ps1','install-manifest.json','install-manifest.p7s','tools/MicBridge.InstallProvenanceManifest.psm1')
        foreach ($requiredPath in $requiredApplyFiles) {
            if ($requiredPath -in @('install-manifest.json','install-manifest.p7s')) { continue }
            $requiredRecord = @($verifiedPackage.VerifiedFiles | Where-Object {
                [string]::Equals([string]$_.RelativePath,$requiredPath,[StringComparison]::OrdinalIgnoreCase)
            })
            if ($requiredRecord.Count -ne 1) { throw "The verified package is missing required application dependency: $requiredPath" }
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.InstallRoot' -Detail $installDir
        if (Test-Path -LiteralPath $installDir) {
            $installRootItem = Get-Item -LiteralPath $installDir -Force -ErrorAction Stop
            if (-not $installRootItem.PSIsContainer -or (($installRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw 'Application install root is not a regular directory; preserving it.'
            }
        } else {
            [void](New-Item -ItemType Directory -Path $installDir -Force:$false -ErrorAction Stop)
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.InstallRoot' -Outcome 'SUCCESS' -Detail $installDir
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.PackageRoot' -Detail $packageRoot
        if (Test-Path -LiteralPath $packageRoot) {
            $packageRootItem = Get-Item -LiteralPath $packageRoot -Force -ErrorAction Stop
            if (-not $packageRootItem.PSIsContainer -or (($packageRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw 'Versioned package root is not a regular directory; preserving it.'
            }
        } else {
            [void](New-Item -ItemType Directory -Path $packageRoot -Force:$false -ErrorAction Stop)
            $packageRootCreated = $true
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.PackageRoot' -Outcome 'SUCCESS' -Detail ("path='{0}'; created={1}" -f $packageRoot,$packageRootCreated)
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CreatePackageDirectory' -Detail $packageInstallDir
        [void](New-Item -ItemType Directory -Path $packageInstallDir -Force:$false -ErrorAction Stop)
        $packageDirectoryCreated = $true
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CreatePackageDirectory' -Outcome 'SUCCESS' -Detail $packageInstallDir
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CreateBackupDirectory' -Detail $backupRoot
        [void](New-Item -ItemType Directory -Path $backupRoot -Force:$false -ErrorAction Stop)
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CreateBackupDirectory' -Outcome 'SUCCESS' -Detail $backupRoot
        foreach ($record in @($verifiedPackage.VerifiedFiles)) {
            Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CopyFile' -Detail ("relativePath='{0}'; expectedSha256='{1}'" -f $record.RelativePath,$record.Sha256)
            $relativePath = ([string]$record.RelativePath).Replace('/',[IO.Path]::DirectorySeparatorChar)
            $destination = Join-Path $packageInstallDir $relativePath
            $destinationDirectory = Split-Path -Parent $destination
            if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
                [void](New-Item -ItemType Directory -Path $destinationDirectory -Force -ErrorAction Stop)
            }
            if (Test-Path -LiteralPath $destination) {
                if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
                    throw "Application destination is not a regular file; preserving it: $destination"
                }
                $backupPath = Join-Path $backupRoot $relativePath
                $backupDirectory = Split-Path -Parent $backupPath
                if (-not (Test-Path -LiteralPath $backupDirectory -PathType Container)) {
                    [void](New-Item -ItemType Directory -Path $backupDirectory -Force -ErrorAction Stop)
                }
                Copy-Item -LiteralPath $destination -Destination $backupPath -ErrorAction Stop
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destination; Backup=$backupPath; Existed=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destination; Backup=$null; Existed=$false })
            }
            Copy-Item -LiteralPath ([string]$record.Path) -Destination $destination -Force -ErrorAction Stop
            $actualHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256 -ErrorAction Stop).Hash
            if (-not [string]::Equals($actualHash,[string]$record.Sha256,[StringComparison]::OrdinalIgnoreCase)) {
                throw "Installed signed-package file failed SHA-256 verification: $relativePath"
            }
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CopyFile' -Outcome 'SUCCESS' -Detail ("relativePath='{0}'; sha256='{1}'" -f $relativePath,$actualHash)
        }
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.CopyManifestMetadata' -Detail 'install-manifest.json; install-manifest.p7s'
        foreach ($metadataName in @('install-manifest.json','install-manifest.p7s')) {
            $sourceMetadata = Join-Path $PSScriptRoot $metadataName
            if (-not (Test-Path -LiteralPath $sourceMetadata -PathType Leaf)) { throw "Required signed package metadata is missing: $metadataName" }
            $destinationMetadata = Join-Path $packageInstallDir $metadataName
            if (Test-Path -LiteralPath $destinationMetadata -PathType Leaf) {
                $backupMetadata = Join-Path $backupRoot $metadataName
                Copy-Item -LiteralPath $destinationMetadata -Destination $backupMetadata -Force -ErrorAction Stop
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destinationMetadata; Backup=$backupMetadata; Existed=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$destinationMetadata; Backup=$null; Existed=$false })
            }
            Copy-Item -LiteralPath $sourceMetadata -Destination $destinationMetadata -Force -ErrorAction Stop
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CopyManifestMetadata' -Outcome 'SUCCESS' -Detail 'Both manifest metadata files copied.'
        # Verify the installed package in its final, shared application directory.
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.VerifyCopiedPackage' -Detail $packageInstallDir
        $copiedPackageVerification = $null
        try {
            $copiedPackageVerification = Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $packageInstallDir 'install-manifest.json') -SignaturePath (Join-Path $packageInstallDir 'install-manifest.p7s') -InstallDirectory $packageInstallDir -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
            if (-not $copiedPackageVerification.SignatureVerified -or -not $copiedPackageVerification.ManifestVerified -or
                -not $copiedPackageVerification.FileProvenanceVerified -or
                $copiedPackageVerification.SignerThumbprint -ne $trustedReleaseThumbprint -or
                -not $copiedPackageVerification.PackageFilesPinnedForUse) {
                throw 'The installed application package did not pass complete signed-manifest verification.'
            }
        }
        finally {
            if ($null -ne $copiedPackageVerification) {
                Close-MBInstallProvenanceLeases -Verification $copiedPackageVerification
            }
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.VerifyCopiedPackage' -Outcome 'SUCCESS' -Detail ("version='{0}'; package='{1}'" -f $copiedPackageVerification.ProductVersion,$packageInstallDir)
        Set-MBApplicationSetupStage -Stage 'ApplicationSetup.UpdateShortcuts' -Detail ("desktop='{0}'; count={1}" -f $desktop,$uiFiles.Count)
        $shell = New-Object -ComObject WScript.Shell
        foreach ($uiFile in $uiFiles) {
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Shortcut' -Outcome 'START' -Detail ("name='{0}'; target='{1}'" -f $uiFile.ShortcutName,(Join-Path $packageInstallDir $uiFile.RelativePath))
            $destination = Join-Path $packageInstallDir $uiFile.RelativePath
            $shortcutPath = Join-Path $desktop $uiFile.ShortcutName
            if ((Test-Path -LiteralPath $shortcutPath -PathType Leaf) -and -not (Test-MBManagedDesktopShortcut -Path $shortcutPath -Shell $shell -InstallRoot $installDir)) {
                throw "A non-MicBridge desktop shortcut already uses the versioned application name; preserving it: $shortcutPath"
            }
            $temporaryPath = Join-Path $desktop ('.MicBridge-' + [guid]::NewGuid().ToString('N') + '.lnk')
            [void]$temporaryShortcuts.Add($temporaryPath)
            $shortcut = $shell.CreateShortcut($temporaryPath)
            $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $shortcut.Arguments = '-NoProfile -ExecutionPolicy AllSigned -WindowStyle Hidden -File "' + $destination + '"'
            $shortcut.WorkingDirectory = $packageInstallDir
            $shortcut.Description = $uiFile.Description
            $shortcut.Save()
            $existingShortcutBackup = $null
            if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existingShortcutBackup = Join-Path $backupRoot ([IO.Path]::GetFileName($shortcutPath))
                Copy-Item -LiteralPath $shortcutPath -Destination $existingShortcutBackup -Force -ErrorAction Stop
            }
            # Persist rollback intent before removing or replacing the user's current shortcut.
            if ($existingShortcutBackup) {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$shortcutPath; Backup=$existingShortcutBackup; Existed=$true; IsShortcut=$true })
            } else {
                [void]$replacedFiles.Add([pscustomobject]@{ Destination=$shortcutPath; Backup=$null; Existed=$false; IsShortcut=$true })
            }
            if (Test-Path -LiteralPath $shortcutPath) { Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction Stop }
            [IO.File]::Move($temporaryPath,$shortcutPath)
            [void]$createdShortcuts.Add($shortcutPath)
            [void]$temporaryShortcuts.Remove($temporaryPath)
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Shortcut' -Outcome 'SUCCESS' -Detail ("name='{0}'; path='{1}'; target='{2}'" -f $uiFile.ShortcutName,$shortcutPath,(Join-Path $packageInstallDir $uiFile.RelativePath))
        }
        # Retire only recognized MicBridge-managed desktop entry points. Unknown
        # shortcuts with these legacy names are preserved and reported.
        foreach ($legacyName in @('MicBridge - الحالة.lnk','MicBridge - اختيار الأجهزة.lnk','MicBridge.lnk')) {
            $legacyPath = Join-Path $desktop $legacyName
            if (-not (Test-Path -LiteralPath $legacyPath -PathType Leaf)) { continue }
            if (-not (Test-MBManagedDesktopShortcut -Path $legacyPath -Shell $shell -InstallRoot $installDir)) {
                Write-MBApplicationSetupLog -Stage 'ApplicationSetup.LegacyShortcut' -Outcome 'PRESERVED' -Detail ("unrecognized shortcut left untouched: {0}" -f $legacyPath)
                continue
            }
            $legacyBackup = Join-Path $backupRoot ('legacy-shortcut-' + [guid]::NewGuid().ToString('N') + '.lnk')
            Copy-Item -LiteralPath $legacyPath -Destination $legacyBackup -ErrorAction Stop
            [void]$replacedFiles.Add([pscustomobject]@{ Destination=$legacyPath; Backup=$legacyBackup; Existed=$true; IsShortcut=$true })
            Remove-Item -LiteralPath $legacyPath -Force -ErrorAction Stop
            Write-MBApplicationSetupLog -Stage 'ApplicationSetup.LegacyShortcut' -Outcome 'REMOVED' -Detail ("replaced by unified versioned shortcut: {0}" -f $legacyPath)
        }
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.UpdateShortcuts' -Outcome 'SUCCESS' -Detail ("created={0}; unifiedShortcut='{1}'" -f $createdShortcuts.Count,$shortcutPath)
        Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Complete' -Outcome 'SUCCESS' -Detail ("package='{0}'; unifiedShortcut='{1}'; no APO/Registry changes" -f $packageInstallDir,$shortcutPath)
        Write-Host "MicBridge unified application installed in: $packageInstallDir"
        Write-Host "Desktop shortcut: $shortcutPath"
        Write-Host "Versioned signed package retained at: $packageInstallDir"
        Write-Host 'The active APO install root and its transaction-receipt-covered files were not overwritten by application setup.'
        Write-Host 'No microphone discovery, APO binding, endpoint Registry modification, or Audio service restart was performed.'
        exit 0
    }
    catch {
        $applicationSetupFailure = $_
        try { Write-MBApplicationSetupLog -Stage $script:mbApplicationSetupCurrentStage -Outcome 'FAILED' -Detail $applicationSetupFailure.Exception.ToString() } catch { Write-Warning "ApplicationSetup log write failed: $($_.Exception.Message)" }
        try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Rollback' -Outcome 'START' -Detail ("replacedEntries={0}; packageDirectoryCreated={1}" -f $replacedFiles.Count,$packageDirectoryCreated) } catch {}
        foreach ($temporaryPath in $temporaryShortcuts) {
            if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue }
        }
        for ($i = $replacedFiles.Count - 1; $i -ge 0; $i--) {
            $item = $replacedFiles[$i]
            if (Test-Path -LiteralPath $item.Destination) { Remove-Item -LiteralPath $item.Destination -Force -ErrorAction SilentlyContinue }
            if ($item.Existed -and $item.Backup -and (Test-Path -LiteralPath $item.Backup -PathType Leaf)) {
                $parent = Split-Path -Parent $item.Destination
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) { [void](New-Item -ItemType Directory -Path $parent -Force -ErrorAction SilentlyContinue) }
                Copy-Item -LiteralPath $item.Backup -Destination $item.Destination -Force -ErrorAction SilentlyContinue
            }
        }
        if ($packageDirectoryCreated -and (Test-Path -LiteralPath $packageInstallDir -PathType Container)) {
            Remove-Item -LiteralPath $packageInstallDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($packageRootCreated -and (Test-Path -LiteralPath $packageRoot -PathType Container)) {
            $remaining = @(Get-ChildItem -LiteralPath $packageRoot -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) { Remove-Item -LiteralPath $packageRoot -Force -ErrorAction SilentlyContinue }
        }
        try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.Rollback' -Outcome 'FINISHED' -Detail 'Rollback cleanup attempted; inspect preceding failure and file state.' } catch {}
        throw
    }
    finally {
        if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
        if (Test-Path -LiteralPath $backupRoot -PathType Container) {
            try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CleanupTemporaryBackup' -Outcome 'START' -Detail $backupRoot } catch {}
            Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
            try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.CleanupTemporaryBackup' -Outcome 'FINISHED' -Detail $backupRoot } catch {}
        }
        try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage; Write-MBApplicationSetupLog -Stage 'ApplicationSetup.ReleaseSourceLeases' -Outcome 'SUCCESS' -Detail 'Source package handles released.' } catch { try { Write-MBApplicationSetupLog -Stage 'ApplicationSetup.ReleaseSourceLeases' -Outcome 'FAILED' -Detail $_.Exception.ToString() } catch {}; throw }
    }
}

# Establish operation-specific diagnostics before acquiring locks or running preflight.
$installDir = Join-Path $env:ProgramFiles 'MicBridgeAPO'
$dataDir = Join-Path $env:ProgramData 'MicBridgeAPO'
$installLog = Join-Path $dataDir 'Install.log'
$recoveryLog = Join-Path $dataDir 'Recovery.log'
$upgradeLog = Join-Path $dataDir 'Upgrade.log'
function Resolve-MBLogPath([string]$PrimaryPath, [string]$FallbackPath) {
    try {
        $parent = Split-Path -Parent $PrimaryPath
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Force -Path $parent -ErrorAction Stop | Out-Null }
        $stream = New-Object IO.FileStream($PrimaryPath, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        $stream.Dispose()
        return $PrimaryPath
    } catch {
        try {
            $fallbackParent = Split-Path -Parent $FallbackPath
            if (-not (Test-Path -LiteralPath $fallbackParent -PathType Container)) { New-Item -ItemType Directory -Force -Path $fallbackParent -ErrorAction Stop | Out-Null }
            $stream = New-Object IO.FileStream($FallbackPath, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            $stream.Dispose()
            return $FallbackPath
        } catch {
            throw "Cannot create MicBridge install/recovery/upgrade log at either '$PrimaryPath' or '$FallbackPath'. $($_.Exception.Message)"
        }
    }
}
$installLog = Resolve-MBLogPath $installLog (Join-Path $env:TEMP 'MicBridgeAPO-Install.log')
$recoveryLog = Resolve-MBLogPath $recoveryLog (Join-Path $env:TEMP 'MicBridgeAPO-Recovery.log')
$upgradeLog = Resolve-MBLogPath $upgradeLog (Join-Path $env:TEMP 'MicBridgeAPO-Upgrade.log')
function Write-RecoveryLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $recoveryLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Recovery.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
function Write-EarlyInstallLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $installLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Install.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
Write-Host "سجل التثبيت: $installLog"
Write-Host "سجل الاستعادة: $recoveryLog"
Write-Host "سجل فحص الترقية: $upgradeLog"
Write-EarlyInstallLog 'INFO' "Installer process started. DeviceName='$DeviceName'; EndpointId='$EndpointId'; DllSource='$DllSource'."
$clsid      = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$iidApo     = '{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}'
$fxValue    = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'   # PKEY_FX_EndpointEffectClsid
$fxCompositeValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15' # PKEY_CompositeFX_EndpointEffectClsid (REG_MULTI_SZ)
$fxAssociationValue = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0' # PKEY_FX_Association
$ksNodeTypeAny = '{00000000-0000-0000-0000-000000000000}'
$recoveryModule = Join-Path $PSScriptRoot 'tools\MicBridge.RecoveryJournal.psm1'
try {
    Import-Module -Name $recoveryModule -Force -ErrorAction Stop
    $operationLockPath = Join-Path $dataDir 'operation'
    $operationLock = Enter-MBRecoveryOperationLock -Path $operationLockPath -TimeoutSeconds 0
    $fileLifecycleModule = Join-Path $PSScriptRoot 'tools\MicBridge.InstallerFileLifecycle.psm1'
    if (-not (Test-Path -LiteralPath $fileLifecycleModule -PathType Leaf)) {
        throw "Installer file lifecycle manager is missing: $fileLifecycleModule"
    }
    Import-Module -Name $fileLifecycleModule -Force -ErrorAction Stop
    $pendingCleanupQueue = Join-Path $dataDir 'pending-file-cleanup.json'
    if (Test-Path -LiteralPath $pendingCleanupQueue -PathType Leaf) {
        try {
            foreach ($cleanupResult in @(Invoke-MBInstallerPendingFileCleanup -QueuePath $pendingCleanupQueue -AllowedRoot $installDir)) {
                $cleanupLevel = if ($cleanupResult.Status -eq 'Deleted' -or $cleanupResult.Status -eq 'AlreadyAbsent') { 'INFO' } else { 'WARN' }
                Write-EarlyInstallLog $cleanupLevel "Deferred transient-file cleanup: Path='$($cleanupResult.Path)'; Status='$($cleanupResult.Status)'; Detail='$($cleanupResult.Message)'"
            }
        } catch {
            Write-EarlyInstallLog 'WARN' "Deferred transient-file cleanup queue was preserved; no install files were deleted by this failed queue pass. $($_.Exception.Message)"
        }
    }
} catch {
    Write-EarlyInstallLog 'ERROR' "Installer could not initialize its recovery lock/module; installation did not start. $($_.Exception.ToString())"
    Write-RecoveryLog 'ERROR' "Installer initialization failed before any installation changes. $($_.Exception.ToString())"
    throw
}
try {
# Fail closed when a prior install rollback was interrupted. Until the full
# replay handler is available, never start a new transaction over uncertain state.
if (Test-Path -LiteralPath $dataDir -PathType Container) {
    $pendingRollbackJournals = @()
    $completedRollbackTransactionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($transactionFolder in @(Get-ChildItem -LiteralPath $dataDir -Directory -Filter 'transactions-v2-*' -ErrorAction Stop)) {
        $candidateJournal = Join-Path $transactionFolder.FullName 'rollback-recovery.json'
        if (-not (Test-Path -LiteralPath $candidateJournal -PathType Leaf)) { continue }
        $candidateStepIds = @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        $candidateState = Read-MBRecoveryJournal -Path $candidateJournal -ExpectedOperation InstallRollback -ExpectedStepIds $candidateStepIds
        $candidateSnapshotPath = Join-Path $transactionFolder.FullName 'state.json'
        if (-not (Test-Path -LiteralPath $candidateSnapshotPath -PathType Leaf)) {
            throw "Interrupted install rollback has no transaction snapshot: $candidateSnapshotPath"
        }
        $candidateDeviceId = [guid]::Empty
        if (-not [guid]::TryParse([string]$candidateState.DeviceId,[ref]$candidateDeviceId)) {
            throw "Interrupted install rollback journal has an invalid endpoint identity: $candidateJournal"
        }
        # Strict read-only preflight before classifying a transaction as pending.
        # This does not replay or mutate Registry, ACLs, COM, DLLs, or files.
        $rollbackValidationModule = Join-Path $PSScriptRoot 'tools\MicBridge.InstallRollbackValidation.psm1'
        if (-not (Test-Path -LiteralPath $rollbackValidationModule -PathType Leaf)) {
            throw "Rollback validation module is missing; refusing to inspect pending transaction: $rollbackValidationModule"
        }
        Import-Module -Name $rollbackValidationModule -Force -ErrorAction Stop
        $candidateValidation = Test-MBInstallRollbackTransaction -JournalPath $candidateJournal -StatePath $candidateSnapshotPath -TransactionDirectory $transactionFolder.FullName -DataDirectory $dataDir -ExpectedDeviceId $candidateDeviceId -ExpectedStepIds $candidateStepIds
        if (-not $candidateValidation.IsValid -or -not $candidateValidation.ReplaySafe) {
            throw "Interrupted install rollback transaction failed read-only preflight; preserve it for manual recovery. $candidateJournal :: $($candidateValidation.Errors -join '; ')"
        }
        $unfinished = @($candidateValidation.Journal.Steps | Where-Object { $_.State -ne 'Completed' })
        if ($unfinished.Count -gt 0) {
            $pendingRollbackJournals += $candidateJournal
        } else {
            # A fully validated, fully completed rollback invalidates only the
            # receipt carrying this exact transaction identity. Keep the receipt
            # file itself as immutable history; never infer rollback from timestamps.
            $completedRollbackId = [guid]::Empty
            if (-not [guid]::TryParse([string]$candidateValidation.Journal.TransactionId,[ref]$completedRollbackId) -or
                $completedRollbackId -eq [guid]::Empty) {
                throw "Completed rollback journal has an invalid transaction identity: $candidateJournal"
            }
            [void]$completedRollbackTransactionIds.Add($completedRollbackId.ToString('D'))
        }
    }
    if ($pendingRollbackJournals.Count -gt 1) {
        $paths = $pendingRollbackJournals -join '; '
        if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
        throw "Multiple interrupted MicBridge rollback transactions were found. Their order is ambiguous; no automatic replay was attempted. Preserve: $paths"
    }
    if ($pendingRollbackJournals.Count -eq 1) {
        $pendingJournalPath = [string]$pendingRollbackJournals[0]
        Write-RecoveryLog 'WARN' "Interrupted rollback found. Journal='$pendingJournalPath'. Automatic replay is starting after strict read-only preflight."
        $pendingTransactionDirectory = Split-Path -Parent $pendingJournalPath
        $pendingJournal = Read-MBRecoveryJournal -Path $pendingJournalPath -ExpectedOperation InstallRollback -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        $pendingDeviceId = [guid]::Parse([string]$pendingJournal.DeviceId)
        $fullRollbackModule = Join-Path $PSScriptRoot 'tools\MicBridge.FullInstallRollbackExecutor.psm1'
        if (-not (Test-Path -LiteralPath $fullRollbackModule -PathType Leaf)) {
            if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
            throw "Full rollback executor is missing; preserve the pending transaction: $fullRollbackModule"
        }
        Import-Module -Name $fullRollbackModule -Force -ErrorAction Stop
        # Release the installer's outer lock; the full executor acquires the
        # same lock while replaying and verifying the entire durable transaction.
        if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
        $recoveryResult = Invoke-MBInstallFullRollback -TransactionDirectory $pendingTransactionDirectory -DataDirectory $dataDir -InstallDirectory $installDir -ExpectedDeviceId $pendingDeviceId
        if (-not $recoveryResult.Success) {
            throw "Interrupted MicBridge rollback did not complete. Preserve the transaction directory: $pendingTransactionDirectory"
        }
        Import-Module -Name $recoveryModule -Force -Global -ErrorAction Stop
        $verifiedJournal = Read-MBRecoveryJournal -Path $pendingJournalPath -ExpectedOperation InstallRollback -ExpectedDeviceId $pendingDeviceId -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
        if (@($verifiedJournal.Steps | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
            throw "Full rollback executor returned without completing every main step. Preserve: $pendingTransactionDirectory"
        }
        # Re-acquire the installer lock before starting a new transaction.
        $operationLock = Enter-MBRecoveryOperationLock -Path $operationLockPath -TimeoutSeconds 0
        Write-RecoveryLog 'INFO' "Interrupted rollback completed and verified. Journal='$pendingJournalPath'."
        Write-Host "Recovered the interrupted MicBridge installation transaction before starting a new installation."
    }
}
} catch {
    if ($verifiedPackage) { try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage } catch {} }
    if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
    Write-EarlyInstallLog 'ERROR' "Install preflight stopped before a new install transaction began. $($_.Exception.ToString())"
    Write-RecoveryLog 'ERROR' "Pre-install recovery/rollback preflight failed; new installation did not start. $($_.Exception.ToString())"
    throw
}
# Read-only legacy audit gate: never install over unidentified or legacy MicBridge state.
$legacyAuditModule = Join-Path $PSScriptRoot 'tools\MicBridge.LegacyInstallAudit.psm1'
if (-not (Test-Path -LiteralPath $legacyAuditModule -PathType Leaf)) {
    Close-MBInstallProvenanceLeases -Verification $verifiedPackage
    throw "Legacy installation audit module is missing; refusing to start a new install transaction: $legacyAuditModule"
}
try {
    Import-Module -Name $legacyAuditModule -Force -ErrorAction Stop
    # The package verifier has already validated and pinned these files.
    # Convert its package-relative inventory to paths relative to the audit root.
    $verifiedPackageInstallRoot = [IO.Path]::GetFullPath($PSScriptRoot)
    $verifiedInstallRootFull = [IO.Path]::GetFullPath($installDir).TrimEnd('\')
    if (-not $verifiedPackageInstallRoot.StartsWith(($verifiedInstallRootFull + '\'),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The verified signed package directory is not contained by the MicBridge installation root.'
    }
    $verifiedPackageInstallRelativeRoot = $verifiedPackageInstallRoot.Substring($verifiedInstallRootFull.Length + 1).Replace('\','/')
    if ($verifiedPackageInstallRelativeRoot -notmatch '^packages/[^/]+$') {
        throw 'The verified signed package is not located in its dedicated versioned packages directory.'
    }
    $verifiedAuditPaths = @($verifiedPackage.VerifiedFiles | ForEach-Object {
        $verifiedPackageInstallRelativeRoot + '/' + [string]$_.RelativePath
    }) + @(
        $verifiedPackageInstallRelativeRoot + '/install-manifest.json',
        $verifiedPackageInstallRelativeRoot + '/install-manifest.p7s'
    )
    $legacyAudit = Test-MBLegacyInstallationState -InstallDirectory $installDir -DataDirectory $dataDir -RegistryRoot 'HKLM:\' -VerifiedPackageRelativePaths $verifiedAuditPaths -IgnoreLegacyRecoveryBackups
    Write-EarlyInstallLog 'INFO' "Read-only legacy audit outcome='$($legacyAudit.Outcome)'; findings=$(@($legacyAudit.Findings).Count)."
    # Product-looking live state is deferred until device discovery: a valid receipt may
    # authorize the managed-upgrade path, while receipt-free product state is blocked
    # by the later partial-baseline gate. Unknown/foreign state remains blocked here.
    # Recovery evidence from the retired installer is preserved and ignored:
    # it is neither restored nor used as the new install baseline. Only live
    # registrations, old binaries/support files, unknown install files, foreign
    # COM servers, unreadable state, and reparse points block a clean install.
    $blockingLegacyClasses = @(
        'Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath',
        'ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved',
        'InvalidOrInsufficient','MissingPermanentBackup'
    )
    $blockingLegacy = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingLegacyClasses })
    if (-not $legacyAudit.IsReadOnly -or $legacyAudit.CleanupAllowed -ne $false -or
        $legacyAudit.OriginalWindowsBaselineProven -ne $false -or
        $legacyAudit.OwnershipProven -ne $false -or
        $legacyAudit.OwnershipEvidenceStatus -ne 'NotEstablished' -or
        $blockingLegacy.Count -gt 0) {
        $details = @($blockingLegacy | ForEach-Object { "$($_.Name): $($_.Classification) [$($_.Path)]" }) -join '; '
        throw "Clean install blocked by live/ambiguous legacy state. Old recovery files were not restored or changed. No installation was attempted. Review findings: $details"
    }
    Write-EarlyInstallLog 'INFO' 'Clean-install gate accepted preserved legacy recovery evidence only; it will not be restored or reused.'
} catch {
    Close-MBInstallProvenanceLeases -Verification $verifiedPackage
    Write-EarlyInstallLog 'ERROR' "Read-only legacy audit gate blocked installation. $($_.Exception.ToString())"
    throw
}

$compositeBackupFile = Join-Path $dataDir 'install-composite-baseline-v2.json'
$backupFile = Join-Path $dataDir 'install-baseline-v2.json'
$dllBackupPath = $null
$dllBackupHash = $null
$dllReplacementStarted = $false
function Write-JsonAtomic([object]$Value, [string]$Path, [int]$Depth = 8) {
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
    $temp = Join-Path $directory (([IO.Path]::GetFileName($Path)) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    $replacementBackup = $null
    try {
        $json = ConvertTo-Json -InputObject $Value -Depth $Depth
        [IO.File]::WriteAllText($temp, $json, (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path) {
            # File.Replace requires a real backup path on supported .NET runtimes.
            # Keep it beside the target so replacement remains on the same volume.
            $replacementBackup = Join-Path $directory (([IO.Path]::GetFileName($Path)) + '.replace.' + [guid]::NewGuid().ToString('N') + '.bak')
            [IO.File]::Replace($temp, $Path, $replacementBackup, $true)
        }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
        if ($replacementBackup -and (Test-Path -LiteralPath $replacementBackup)) {
            Remove-Item -LiteralPath $replacementBackup -Force -ErrorAction SilentlyContinue
        }
    }
}
function Write-UpgradeLog([string]$Level,[string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $upgradeLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Upgrade.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
function Write-InstallLog([string]$Level, [string]$Message) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
        Add-Content -LiteralPath $installLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Install.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}
Write-InstallLog 'INFO' "Installer started with administrative privileges. DeviceName='$DeviceName'; EndpointId='$EndpointId'; DllSource='$DllSource'."
$capSub     = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture'
$capRoot    = "HKLM:\$capSub"

Add-Type @'
using System; using System.Runtime.InteropServices;
public class TokenPriv {
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr h, int acc, ref IntPtr tok);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();  [DllImport("advapi32.dll", SetLastError=true)] static extern bool LookupPrivilegeValue(string host, string name, ref long luid);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TokPriv1Luid n, int len, IntPtr prev, IntPtr rlen);
  [StructLayout(LayoutKind.Sequential, Pack=1)] struct TokPriv1Luid { public int Count; public long Luid; public int Attr; }
  public static bool Enable(string priv) {
    TokPriv1Luid tp; IntPtr tok = IntPtr.Zero;
    tp.Count = 1; tp.Luid = 0; tp.Attr = 2;
    if (!OpenProcessToken(GetCurrentProcess(), 0x28, ref tok)) return false;
    if (!LookupPrivilegeValue(null, priv, ref tp.Luid)) return false;
    return AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
  }
}
'@

$secAll = [System.Security.AccessControl.AccessControlSections]'Owner,Group,Access'
$hklm   = [Microsoft.Win32.Registry]::LocalMachine

$registryAclModule = Join-Path $PSScriptRoot 'tools\MicBridge.RegistryAclRollback.psm1'
Import-Module -Name $registryAclModule -Force -ErrorAction Stop
function Get-Sddl([string]$sub) {
    Get-MBRegistryAclSddl -Hive HKLM -SubKeyPath $sub
}
function Restore-Sddl([string]$sub, [string]$sddl) {
    [TokenPriv]::Enable('SeTakeOwnershipPrivilege') | Out-Null
    [TokenPriv]::Enable('SeRestorePrivilege') | Out-Null
    Restore-MBRegistryAclSddl -Hive HKLM -SubKeyPath $sub -Sddl $sddl
}

function Get-RegistryValueSnapshot([string]$sub, [string]$name) {
    $key = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree, [System.Security.AccessControl.RegistryRights]::ReadKey)
    if (-not $key) { return [pscustomobject]@{ KeyExists=$false; Exists=$false; Kind='String'; Value=$null } }
    try {
        if ($key.GetValueNames() -notcontains $name) { return [pscustomobject]@{ KeyExists=$true; Exists=$false; Kind='String'; Value=$null } }
        $kind = $key.GetValueKind($name)
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        return [pscustomobject]@{ KeyExists=$true; Exists=$true; Kind=[string]$kind; Value=$value }
    } finally { $key.Close() }
}
function Restore-RegistryValueSnapshot([string]$sub, [string]$name, $snapshot) {
    if ($snapshot.Exists) {
        $key = $hklm.CreateSubKey($sub)
        if (-not $key) { throw "تعذر إنشاء/فتح مفتاح Registry: $sub" }
        try {
            $kind = [System.Enum]::Parse([Microsoft.Win32.RegistryValueKind], [string]$snapshot.Kind)
            $value = $snapshot.Value
            if ($kind -eq [Microsoft.Win32.RegistryValueKind]::MultiString) { $value = [string[]]@($value) }
            $key.SetValue($name, $value, $kind)
        } finally { $key.Close() }
    } elseif ($snapshot.KeyExists) {
        $key = $hklm.OpenSubKey($sub, $true)
        if ($key) { try { $key.DeleteValue($name, $false) } finally { $key.Close() } }
    }
}

function Test-RegistryValueSnapshot([string]$sub, [string]$name, $snapshot) {
    $actual = Get-RegistryValueSnapshot $sub $name
    if ([bool]$actual.KeyExists -ne [bool]$snapshot.KeyExists -or [bool]$actual.Exists -ne [bool]$snapshot.Exists) { return $false }
    if (-not $snapshot.Exists) { return $true }
    if ([string]$actual.Kind -ne [string]$snapshot.Kind) { return $false }
    $left = ConvertTo-Json -InputObject $actual.Value -Depth 8 -Compress
    $right = ConvertTo-Json -InputObject $snapshot.Value -Depth 8 -Compress
    return [string]::Equals($left,$right,[StringComparison]::Ordinal)
}

function Get-MBTransactionFxRegistrySnapshot($tx) {
    return [pscustomobject]@{
        RegistryPath = "HKLM\$capSub\$($tx.DeviceId)\FxProperties"
        KeyExists = [bool]$tx.FxKeyExisted
        Values = @(
            [pscustomobject]@{ Name=$fxValue; Exists=[bool]$tx.FxEffect.Exists; Kind=[string]$tx.FxEffect.Kind; Value=$tx.FxEffect.Value }
            [pscustomobject]@{ Name=$fxAssociationValue; Exists=[bool]$tx.FxAssociation.Exists; Kind=[string]$tx.FxAssociation.Kind; Value=$tx.FxAssociation.Value }
            [pscustomobject]@{ Name=$fxCompositeValue; Exists=[bool]$tx.FxComposite.Exists; Kind=[string]$tx.FxComposite.Kind; Value=$tx.FxComposite.Value }
        )
    }
}

function ConvertTo-MBMMDeviceCaptureRegistryId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId)
    # Canonical Windows MMDevice capture endpoint: {0.0.1.XXXXXXXX}.{GUID}
    $pattern = '^\{0\.0\.1\.[0-9A-Fa-f]{8}\}\.\{(?<guid>[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\}$'
    $match = [regex]::Match($EndpointId,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) { throw "EndpointId is not a canonical Windows MMDevice capture endpoint identifier: '$EndpointId'." }
    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($match.Groups['guid'].Value,[ref]$parsedGuid)) { throw "EndpointId contains an invalid capture endpoint GUID: '$EndpointId'." }
    return $parsedGuid.ToString('B')
}

try {
if (-not (Test-Path $DllSource)) { throw "لم أجد $DllSource . ضع MicBridgeAPO.dll بجانب هذا السكربت." }

# ---- 1) Resolve the selected capture endpoint. EndpointId takes precedence over names.
$found = @()
$registryEndpointId = $null
if (-not [string]::IsNullOrWhiteSpace($EndpointId)) {
    try {
        $registryEndpointId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
    } catch {
        Write-InstallLog 'ERROR' "Endpoint identity validation failed before mutation. EndpointId='$EndpointId'; Detail='$($_.Exception.Message)'"
        throw "The selected EndpointId is invalid. No installation changes were started. $($_.Exception.Message)"
    }
    Write-InstallLog 'INFO' "Resolving exact capture EndpointId='$EndpointId' to MMDevices registry identity '$registryEndpointId'."
    foreach ($k in Get-ChildItem -LiteralPath $capRoot -ErrorAction Stop) {
        if (-not [string]::Equals([string]$k.PSChildName,$registryEndpointId,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $state = (Get-ItemProperty -LiteralPath $k.PSPath -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
        if ($state -ne 1) { continue }
        $props = Get-ItemProperty -LiteralPath "$($k.PSPath)\Properties" -ErrorAction SilentlyContinue
        $names = @()
        if ($props) { $names = @($props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and $_.Value -is [string] } | Select-Object -First 3 | ForEach-Object Value) }
        $found += [pscustomobject]@{ Id = $k.PSChildName; Names = ($names -join ' | ') }
    }
    if ($found.Count -ne 1) {
        Write-InstallLog 'ERROR' "Exact endpoint resolution failed before mutation. EndpointId='$EndpointId'; registryIdentity='$registryEndpointId'; matches=$($found.Count)."
        throw "The selected EndpointId did not resolve to exactly one active MMDevices capture registry key. No installation changes were started."
    }
} else {
    foreach ($k in Get-ChildItem -LiteralPath $capRoot -ErrorAction Stop) {
        $state = (Get-ItemProperty -LiteralPath $k.PSPath -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
        if ($state -ne 1) { continue }
        $props = Get-ItemProperty -LiteralPath "$($k.PSPath)\Properties" -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        $names = $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and $_.Value -is [string] }
        if ($names | Where-Object { $_.Value -like "*$DeviceName*" }) {
            $found += [pscustomobject]@{ Id = $k.PSChildName; Names = (($names | Select-Object -First 3 | ForEach-Object Value) -join ' | ') }
        }
    }
    if ($found.Count -eq 0) {
        Write-InstallLog 'WARN' "Device discovery stopped before installation changes. RequestedDevice='$DeviceName'."
        Write-Host "لم يتم العثور على الميكروفون المطلوب: $DeviceName" -ForegroundColor Yellow
        Write-Host "لم تبدأ تغييرات التثبيت؛ سجل التشخيص: $installLog"
        exit 3
    }
    if ($found.Count -gt 1) { $found | Format-Table | Out-String | Write-Host; throw "أكثر من جهاز يطابق الاسم. اكتب اسمًا أدق عبر -DeviceName" }
}
$dev = $found[0]
Write-InstallLog 'INFO' "Selected capture endpoint resolved. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; Name='$($dev.Names)'."

# A baseline file alone is not proof of a completed install. It is classified
# only after the read-only live-state audit and receipt inventory below.
$baselinePresent = Test-Path -LiteralPath $backupFile
$isManagedUpgrade = $false
$partialBaselineDetected = $false
$existingBackup = $null
if ($baselinePresent) {
    $baselineItem = Get-Item -LiteralPath $backupFile -Force -ErrorAction Stop
    if ($baselineItem.PSIsContainer -or (($baselineItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'The MicBridge baseline path is not a regular file; preserving it and blocking installation.'
    }
}
Write-Host "تم العثور على: $($dev.Names)  ($($dev.Id))"
$devSub = "$capSub\$($dev.Id)"
$fxSub  = "$devSub\FxProperties"

# Read-only legacy-install audit before restore points, snapshots, COM changes,
# DLL replacement, ACL changes, or endpoint Registry writes.
$legacyAuditModule = Join-Path $PSScriptRoot 'tools\MicBridge.LegacyInstallAudit.psm1'
if (-not (Test-Path -LiteralPath $legacyAuditModule -PathType Leaf)) {
    throw "Legacy installation audit module is missing; refusing to upgrade an existing installation: $legacyAuditModule"
}
Import-Module -Name $legacyAuditModule -Force -ErrorAction Stop
$legacyAudit = Test-MBLegacyInstallationState -InstallDirectory $installDir -DataDirectory $dataDir -RegistryRoot 'HKLM:\' -ExpectedDeviceId ([guid]$dev.Id) -VerifiedPackageRelativePaths $verifiedAuditPaths -IgnoreLegacyRecoveryBackups
Write-UpgradeLog 'INFO' "Read-only legacy audit completed. Outcome=$($legacyAudit.Outcome); BaselineAssessment=$($legacyAudit.BaselineAssessment)."
foreach ($finding in @($legacyAudit.Findings)) { Write-UpgradeLog 'INFO' "Finding: Kind=$($finding.Kind); Name=$($finding.Name); Classification=$($finding.Classification); Path=$($finding.Path); Detail=$($finding.Detail)" }
$receiptFiles = @()
if (Test-Path -LiteralPath $dataDir -PathType Container) {
    $receiptFiles = @(Get-ChildItem -LiteralPath $dataDir -File -Filter 'install-transaction-*.receipt' -ErrorAction Stop |
        Sort-Object LastWriteTimeUtc -Descending)
}
$activeReceipt = $null
if ($receiptFiles.Count -gt 0) {
    $receiptModule = Join-Path $PSScriptRoot 'tools\\MicBridge.InstallTransactionReceipt.psm1'
    if (-not (Test-Path -LiteralPath $receiptModule -PathType Leaf)) { throw 'Install receipt verifier is missing; upgrade is blocked.' }
    Import-Module -Name $receiptModule -Force -ErrorAction Stop
    $receiptSelection = Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receiptFiles | ForEach-Object { $_.FullName }) -CompletedRollbackTransactionIds @($completedRollbackTransactionIds)
    foreach ($skippedReceipt in @($receiptSelection.SkippedRolledBackReceipts)) {
        Write-UpgradeLog 'INFO' "Preserving rolled-back receipt as history; excluded from active-install selection by completed TransactionId='$($skippedReceipt.TransactionId)'. Receipt='$($skippedReceipt.ReceiptPath)'."
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$receiptSelection.ActiveReceiptPath)) {
        $activeReceipt = Get-Item -LiteralPath $receiptSelection.ActiveReceiptPath -Force -ErrorAction Stop
        $receiptFiles = @($activeReceipt)
    } else {
        $receiptFiles = @()
    }
}

if ($receiptFiles.Count -gt 0) {
    # A receipt is the discriminator for a managed install. Never downgrade an
    # invalid, stale, or tampered receipt into the partial-baseline clean path.
    if (-not $baselinePresent) {
        throw 'An install transaction receipt exists without its bound baseline; upgrade is blocked for manual review.'
    }
    $existingBackup = Get-Content -LiteralPath $backupFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($existingBackup.PSObject.Properties.Name -notcontains 'ComRegistrationSnapshotVersion' -or [int]$existingBackup.ComRegistrationSnapshotVersion -ne 1) {
        throw 'A receipt exists but its bound baseline schema is incomplete; upgrade is blocked.'
    }
    if ([string]$existingBackup.DeviceId -ne [string]$dev.Id) {
        throw 'The receipt-bound baseline belongs to another capture endpoint; upgrade is blocked.'
    }
    if ($existingBackup.PSObject.Properties.Name -notcontains 'PrevFxAssociation') {
        throw 'The receipt-bound baseline is missing required endpoint association state; upgrade is blocked.'
    }

    $activeReceiptCheck = Test-MBInstallTransactionReceipt -ReceiptPath $activeReceipt.FullName -VerifyInstalledFiles
    if (-not $activeReceiptCheck.ReceiptIntegrityVerified -or -not $activeReceiptCheck.MachineBound -or
        -not $activeReceiptCheck.InstalledFilesVerified -or
        $activeReceiptCheck.SignerThumbprint -ne $trustedReleaseThumbprint -or
        -not [string]::Equals([string]$activeReceiptCheck.BaselineEvidenceSha256,(Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([IO.Path]::GetFullPath($activeReceiptCheck.InstallRoot),[IO.Path]::GetFullPath($installDir),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The active install receipt is invalid, belongs to another install root, or was not created by the pinned release signer. Upgrade blocked.'
    }
    if ($activeReceiptCheck.ReceiptSchemaVersion -ge 3 -and -not [string]::IsNullOrWhiteSpace([string]$activeReceiptCheck.CompositeBaselineEvidenceSha256)) {
        $currentCompositeDigest = (Get-FileHash -LiteralPath $compositeBackupFile -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not [string]::Equals([string]$activeReceiptCheck.CompositeBaselineEvidenceSha256,$currentCompositeDigest,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'The active install receipt does not authenticate the current composite EFX baseline; upgrade is blocked.'
        }
    }
    $receiptNames = @($activeReceiptCheck.InstalledFiles | ForEach-Object { [string]$_.RelativePath })
    foreach ($requiredInstalledFile in @('MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
        if ($receiptNames -notcontains $requiredInstalledFile) { throw "Active receipt does not cover required installed file: $requiredInstalledFile" }
    }
    $blockingUpgradeClasses = @('Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath','ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved','InvalidOrInsufficient','MissingPermanentBackup')
    $reviewItems = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingUpgradeClasses })
    $clsidFinding = @($legacyAudit.Findings | Where-Object { $_.Kind -eq 'Registration' -and $_.Name -eq 'COM CLSID' })
    $apoFinding = @($legacyAudit.Findings | Where-Object { $_.Kind -eq 'Registration' -and $_.Name -eq 'AudioEngine APO' })
    $expectedInstalledDll = Join-Path $installDir 'MicBridgeAPO.dll'
    if ($clsidFinding.Count -ne 1 -or $clsidFinding[0].Classification -ne 'MicBridgeCandidate' -or
        -not [string]::Equals([IO.Path]::GetFullPath([string]$clsidFinding[0].ServerPath),[IO.Path]::GetFullPath($expectedInstalledDll),[StringComparison]::OrdinalIgnoreCase) -or
        $apoFinding.Count -ne 1 -or $apoFinding[0].Classification -ne 'MicBridgeCandidate' -or
        $reviewItems.Count -gt 0) {
        $reviewSummary = ($reviewItems | ForEach-Object { "$($_.Kind):$($_.Name) [$($_.Classification)]" }) -join '; '
        throw "Current-install receipt does not match a clean MicBridge registration state, or ambiguous/foreign state exists. Upgrade blocked without cleanup. $reviewSummary"
    }
    $backup = $existingBackup
    $isManagedUpgrade = $true
    Write-UpgradeLog 'INFO' "Current installer receipt verified. TransactionId='$($activeReceiptCheck.TransactionId)'; Version='$($activeReceiptCheck.ProductVersion)'."
    Write-UpgradeLog 'INFO' 'Upgrade gate accepted only receipt-backed installed files and MicBridge CLSID registration; legacy backups remain preserved and unused.'
} else {
    # A baseline without any receipt can be an interrupted pre-transaction
    # attempt (the v0.1.8 failure mode). It is not a managed upgrade. Accept it
    # only when no transaction snapshot or live MicBridge state exists.
    $orphanTransactions = @(Get-ChildItem -LiteralPath $dataDir -Directory -Filter 'transactions-v2-*' -ErrorAction Stop)
    if ($orphanTransactions.Count -gt 0) {
        throw 'A baseline without a valid install receipt is accompanied by transaction state. Preserve it for recovery; clean install is blocked.'
    }
    $blockingPartialClasses = @('Ambiguous','Unreadable','MissingOrUnresolvedServer','InvalidServerPath','ForeignOrSharedServer','UnclassifiedFile','ReparsePointPreserved','InvalidOrInsufficient','MissingPermanentBackup','MicBridgeCandidate','MicBridgeBinaryCandidate','MicBridgeSupportFileCandidate')
    $partialReview = @($legacyAudit.Findings | Where-Object { $_.Classification -in $blockingPartialClasses })
    if ($partialReview.Count -gt 0) {
        $partialSummary = ($partialReview | ForEach-Object { "$($_.Kind):$($_.Name) [$($_.Classification)]" }) -join '; '
        throw "Baseline-only state cannot be classified as an incomplete pre-transaction attempt because live or ambiguous MicBridge state exists. Preserve all evidence. $partialSummary"
    }
    $partialFxSnapshot = Get-RegistryValueSnapshot "$capSub\$($dev.Id)\FxProperties" $fxValue
    $partialCompositeSnapshot = Get-RegistryValueSnapshot "$capSub\$($dev.Id)\FxProperties" $fxCompositeValue
    $partialFxReferencesProduct = $false
    if ($partialFxSnapshot.Exists -and [string]$partialFxSnapshot.Value -ieq $clsid) { $partialFxReferencesProduct = $true }
    if ($partialCompositeSnapshot.Exists -and @($partialCompositeSnapshot.Value | ForEach-Object { [string]$_ }) -contains $clsid) { $partialFxReferencesProduct = $true }
    if ($partialFxReferencesProduct) {
        throw 'Endpoint FX properties still reference MicBridge but no valid install receipt exists; refusing to treat this as a clean partial baseline.'
    }
    if ($baselinePresent) {
        $partialBaselineDetected = $true
        Write-UpgradeLog 'WARN' 'Baseline exists without any install receipt, transaction directory, or live MicBridge state. Classified as an incomplete pre-transaction baseline; it will be preserved before a fresh baseline is captured.'
    } else {
        Write-InstallLog 'INFO' 'No MicBridge baseline or install receipt exists; proceeding as a clean install after the independent live-state audit.'
    }
}
# ---- 2) نقطة استعادة (قد تفشل، لا بأس)
try { Checkpoint-Computer -Description 'قبل MicBridge APO' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Write-Host 'تم إنشاء نقطة استعادة' }
catch { Write-Warning "لم تُنشأ نقطة استعادة: $($_.Exception.Message)" }

# ---- 3) النسخ الاحتياطي، بما فيه الصلاحيات الأصلية SDDL. لا نكتب فوق نسخة قديمة حتى لا نفقد الأصل.
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
if ($partialBaselineDetected) {
    $partialBaselineHash = (Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash
    $partialArchivePath = Join-Path $dataDir ("install-baseline-v2.incomplete-" + $partialBaselineHash.Substring(0,12) + "-" + [guid]::NewGuid().ToString('N') + ".json")
    # Same-directory rename preserves the original bytes, timestamps, and ACL;
    # verify the archived file after the atomic move before creating a new baseline.
    [IO.File]::Move($backupFile,$partialArchivePath)
    $partialArchiveHash = (Get-FileHash -LiteralPath $partialArchivePath -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not $partialArchiveHash.Equals($partialBaselineHash,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Incomplete baseline evidence archive failed SHA-256 verification; the archived file was retained and installation stopped.'
    }
    Write-UpgradeLog 'INFO' "Preserved incomplete baseline evidence at '$partialArchivePath'; SHA256=$partialArchiveHash."
}
if (-not (Test-Path $backupFile)) {
    $fxExists = Test-Path "$capRoot\$($dev.Id)\FxProperties"
    $prevFx = $null
    if ($fxExists) { $prevFx = (Get-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxValue -ErrorAction SilentlyContinue).$fxValue }
    $devSddl = Get-Sddl $devSub
    $fxSddl  = if ($fxExists) { Get-Sddl $fxSub } else { $null }
    if (-not $devSddl) { throw 'تعذر قراءة صلاحيات مفتاح المايك، ألغيت التثبيت قبل أي تغيير.' }
    # Persist the pre-MicBridge COM registrations outside the temporary transaction directory.
    # These files survive successful installation and are consumed by the uninstaller.
    $comBackupDir = Join-Path $dataDir 'install-com-registration-baseline-v2'
    New-Item -ItemType Directory -Force -Path $comBackupDir | Out-Null
    $comClsidPath = "HKLM\SOFTWARE\Classes\CLSID\$clsid"
    $comApoPath = "HKLM\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
    $prevClsidRegistrationExists = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$clsid"
    $prevApoRegistrationExists = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
    $prevClsidRegistrationFile = Join-Path $comBackupDir 'previous-clsid.reg'
    $prevApoRegistrationFile = Join-Path $comBackupDir 'previous-audioengine-apo.reg'
    if ($prevClsidRegistrationExists) { & reg.exe export $comClsidPath $prevClsidRegistrationFile /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not persist the original COM CLSID registration.' } }
    if ($prevApoRegistrationExists) { & reg.exe export $comApoPath $prevApoRegistrationFile /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not persist the original AudioEngine APO registration.' } }
    $backup = [pscustomobject]@{
        ComRegistrationSnapshotVersion = 1
        PrevClsidRegistrationExists = $prevClsidRegistrationExists
        PrevApoRegistrationExists = $prevApoRegistrationExists
        PrevClsidRegistrationFile = $prevClsidRegistrationFile
        PrevApoRegistrationFile = $prevApoRegistrationFile
        PrevClsidRegistrationSha256 = if ($prevClsidRegistrationExists) { (Get-FileHash -LiteralPath $prevClsidRegistrationFile -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
        PrevApoRegistrationSha256 = if ($prevApoRegistrationExists) { (Get-FileHash -LiteralPath $prevApoRegistrationFile -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
        DeviceId = $dev.Id; PrevEndpointEffect = $prevFx
        PrevFxAssociation = if ($fxExists) { (Get-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxAssociationValue -ErrorAction SilentlyContinue).$fxAssociationValue } else { $null }
        DevKeySddl = $devSddl; FxKeySddl = $fxSddl; CreatedFx = (-not $fxExists)
    }
    Write-JsonAtomic -Value $backup -Path $backupFile -Depth 8
    Write-Host "حُفظت القيم والصلاحيات الأصلية في $backupFile"
} else {
    Write-InstallLog 'INFO' 'Existing backup validated and retained; registry state was not used to guess historical values.'
}

# Preserve the composite EFX list separately from the immutable first-install backup.
# This value is REG_MULTI_SZ on Windows 10 1803+ and allows coexisting endpoint APOs.
if (-not (Test-Path -LiteralPath $compositeBackupFile)) {
    $fxKey = $hklm.OpenSubKey($fxSub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadSubTree, [System.Security.AccessControl.RegistryRights]::ReadKey)
    $compositeExists = $false; $compositeKind = 'MultiString'; $compositeValue = @()
    if ($fxKey) {
        try {
            if ($fxKey.GetValueNames() -contains $fxCompositeValue) {
                $compositeExists = $true
                $compositeKind = [string]$fxKey.GetValueKind($fxCompositeValue)
                if ($compositeKind -ne 'MultiString') { throw "Composite EFX registry value has unexpected type '$compositeKind'; refusing to overwrite it." }
                $compositeValue = @($fxKey.GetValue($fxCompositeValue, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames))
            }
        } finally { $fxKey.Close() }
    }
    if (-not $compositeExists -and $backup.PrevEndpointEffect -and [string]$backup.PrevEndpointEffect -ne $clsid) {
        $compositeValue = @([string]$backup.PrevEndpointEffect)
    }
    Write-JsonAtomic -Value ([pscustomobject]@{ DeviceId=$dev.Id; Exists=$compositeExists; Kind=$compositeKind; Value=$compositeValue }) -Path $compositeBackupFile -Depth 5
    Write-InstallLog 'INFO' 'Captured original composite EFX state in a separate recovery record.'
} else {
    $compositeState = Get-Content -LiteralPath $compositeBackupFile -Raw | ConvertFrom-Json
    if ([string]$compositeState.DeviceId -ne [string]$dev.Id) { throw 'Composite EFX recovery record belongs to a different endpoint; refusing installation.' }
}

# Verify the package DLL before creating any transaction state.
if (-not (Test-Path -LiteralPath $DllSource -PathType Leaf)) { throw "DLL source is missing or is not a regular file: $DllSource" }
$dllSourceHash = (Get-FileHash -LiteralPath $DllSource -Algorithm SHA256 -ErrorAction Stop).Hash
$installedDllCandidate = Join-Path $installDir 'MicBridgeAPO.dll'
if ((Test-Path -LiteralPath $installedDllCandidate) -and -not (Test-Path -LiteralPath $installedDllCandidate -PathType Leaf)) {
    throw 'Installed DLL destination exists but is not a regular file; refusing to replace it.'
}

# Snapshot the currently installed state for transaction rollback. This is separate
# from backup.json, which remains the immutable pre-first-install recovery record.
$transactionId = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$transactionDir = Join-Path $dataDir ("transactions-v2-" + $transactionId)
New-Item -ItemType Directory -Force -Path $transactionDir | Out-Null
$transactionStateFile = Join-Path $transactionDir 'state.json'
$clsidRegBackup = Join-Path $transactionDir 'clsid.reg'
$apoRegBackup = Join-Path $transactionDir 'audioengine-apo.reg'
$clsidRegExisted = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$clsid"
$apoRegExisted = Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
if ($clsidRegExisted) { & reg.exe export "HKLM\SOFTWARE\Classes\CLSID\$clsid" $clsidRegBackup /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not snapshot the existing COM CLSID registration.' } }
if ($apoRegExisted) { & reg.exe export "HKLM\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" $apoRegBackup /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Could not snapshot the existing AudioEngine APO registration.' } }
$fxNowSub = "$capSub\$($dev.Id)\FxProperties"
$installFilesBackup = @()
$installFilesDir = Join-Path $transactionDir 'install-files'
New-Item -ItemType Directory -Force -Path $installFilesDir | Out-Null
foreach ($name in @('MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
    $target = Join-Path $installDir $name
    $packageSource = Join-Path $PSScriptRoot $name
    if (-not (Test-Path -LiteralPath $packageSource -PathType Leaf)) { throw "Required installer support file is missing from package: $packageSource" }
    $installedPackageHash = (Get-FileHash -LiteralPath $packageSource -Algorithm SHA256 -ErrorAction Stop).Hash
    $backupPath = Join-Path $installFilesDir $name
    $existed = Test-Path -LiteralPath $target
    $backupHash = $null
    if ($existed) {
        Copy-Item -LiteralPath $target -Destination $backupPath -Force -ErrorAction Stop
        $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash
    }
    $installFilesBackup += [pscustomobject]@{ Name=$name; Existed=$existed; Backup=$backupPath; Sha256=$backupHash; InstalledSha256=$installedPackageHash }
}
$shortcutPath = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'MicBridge.lnk'
$shortcutBackup = Join-Path $transactionDir 'MicBridge.lnk'
$shortcutExisted = Test-Path -LiteralPath $shortcutPath
$shortcutBackupSha256 = $null
if ($shortcutExisted) {
    Copy-Item -LiteralPath $shortcutPath -Destination $shortcutBackup -Force -ErrorAction Stop
    $shortcutBackupSha256 = (Get-FileHash -LiteralPath $shortcutBackup -Algorithm SHA256 -ErrorAction Stop).Hash
}
$controlPath = Join-Path $dataDir 'control.ini'
$controlExisted = Test-Path -LiteralPath $controlPath
$controlBackup = Join-Path $transactionDir 'control.ini'
$controlBackupSha256 = $null
$controlSddl = $null
$controlEnabled = 1
if ($controlExisted) {
    $controlItem = Get-Item -LiteralPath $controlPath -Force -ErrorAction Stop
    if ($controlItem.PSIsContainer -or (($controlItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Existing control.ini is not a regular file; refusing to replace it.'
    }
    $controlSddl = (Get-Acl -LiteralPath $controlPath -ErrorAction Stop).Sddl
    Copy-Item -LiteralPath $controlPath -Destination $controlBackup -ErrorAction Stop
    $controlBackupSha256 = (Get-FileHash -LiteralPath $controlBackup -Algorithm SHA256 -ErrorAction Stop).Hash
    $existingControlText = [IO.File]::ReadAllText($controlPath)
    # Preserve an explicit disabled state; normalize malformed syntax without silently enabling it.
    if ([regex]::IsMatch($existingControlText,'(?im)^\s*Enabled\s*=\s*0\\*\s*$')) { $controlEnabled = 0 }
}
$iniPackageSource = Join-Path $PSScriptRoot 'MicBridge.ini'
if (-not (Test-Path -LiteralPath $iniPackageSource -PathType Leaf)) { throw "Required MicBridge.ini package file is missing: $iniPackageSource" }
$iniNewSha256 = (Get-FileHash -LiteralPath $iniPackageSource -Algorithm SHA256 -ErrorAction Stop).Hash
$controlTemplate = '[Control]' + [char]13 + [char]10 + "Enabled=$controlEnabled" + [char]13 + [char]10
$controlTemplateBytes = [Text.Encoding]::ASCII.GetBytes($controlTemplate)
$sha256Provider = [Security.Cryptography.SHA256]::Create()
try { $controlNewSha256 = [BitConverter]::ToString($sha256Provider.ComputeHash($controlTemplateBytes)).Replace('-','') } finally { $sha256Provider.Dispose() }
$iniOriginalSha256 = if (Test-Path -LiteralPath (Join-Path $dataDir 'MicBridge.ini') -PathType Leaf) { (Get-FileHash -LiteralPath (Join-Path $dataDir 'MicBridge.ini') -Algorithm SHA256).Hash } else { $null }
$controlOriginalSha256 = if ($controlExisted) { $controlBackupSha256 } else { $null }
$dataDirSddl = (Get-Acl -LiteralPath $dataDir).Sddl
$installTransactionId = [guid]::NewGuid()
$transactionState = [pscustomobject]@{
    TransactionId = $installTransactionId.ToString('D')
    DeviceId = $dev.Id
    FxEffect = (Get-RegistryValueSnapshot $fxNowSub $fxValue)
    FxAssociation = (Get-RegistryValueSnapshot $fxNowSub $fxAssociationValue)
    FxComposite = (Get-RegistryValueSnapshot $fxNowSub $fxCompositeValue)
    DevSddl = (Get-Sddl $devSub)
    FxSddl = (Get-Sddl $fxSub)
    FxKeyExisted = (Test-Path -LiteralPath "$capRoot\$($dev.Id)\FxProperties")
    ClsidRegExisted = $clsidRegExisted
    ClsidRegBackup = if ($clsidRegExisted) { $clsidRegBackup } else { $null }
    ClsidRegSha256 = if ($clsidRegExisted) { (Get-FileHash -LiteralPath $clsidRegBackup -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    ApoRegExisted = $apoRegExisted
    ApoRegBackup = if ($apoRegExisted) { $apoRegBackup } else { $null }
    ApoRegSha256 = if ($apoRegExisted) { (Get-FileHash -LiteralPath $apoRegBackup -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    DllExisted = (Test-Path -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll'))
    DllOriginalSha256 = if (Test-Path -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll') -PathType Leaf) { (Get-FileHash -LiteralPath (Join-Path $installDir 'MicBridgeAPO.dll') -Algorithm SHA256 -ErrorAction Stop).Hash } else { $null }
    DllNewSha256 = $dllSourceHash
    DllBackupPath = $null
    DllBackupSha256 = $null
    DllPublishBackupPath = $null
    DllPublishBackupSha256 = $null
    DllReplacementStarted = $false
    IniExisted = (Test-Path -LiteralPath (Join-Path $dataDir 'MicBridge.ini'))
    IniOriginalSha256 = $iniOriginalSha256
    IniNewSha256 = $iniNewSha256
    ControlExisted = $controlExisted
    ControlOriginalSha256 = $controlOriginalSha256
    ControlNewSha256 = $controlNewSha256
    ControlBackupPath = if ($controlExisted) { $controlBackup } else { $null }
    ControlBackupSha256 = $controlBackupSha256
    DataDirSddl = $dataDirSddl
    ControlSddl = $controlSddl
    InstallFiles = $installFilesBackup
    ShortcutExisted = $shortcutExisted
    ShortcutBackup = $shortcutBackup
    ShortcutBackupSha256 = $shortcutBackupSha256
    ShortcutNewSha256 = $null
    InstallDirExisted = (Test-Path -LiteralPath $installDir)
}
if ($transactionState.FxComposite.Exists -and [string]$transactionState.FxComposite.Kind -ne 'MultiString') {
    throw "Current composite EFX value has unexpected type '$($transactionState.FxComposite.Kind)'; refusing to overwrite it."
}
Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10

# Durable rollback journal is created from the verified pre-install snapshot.
$rollbackJournalPath = Join-Path $transactionDir 'rollback-recovery.json'
$rollbackDeviceId = [guid]$dev.Id
$rollbackStepIds = @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
$rollbackJournal = New-MBRecoveryJournal -Path $rollbackJournalPath -Operation InstallRollback -DeviceId $rollbackDeviceId -StepIds $rollbackStepIds -TransactionId $installTransactionId
if (-not [string]::Equals([string]$rollbackJournal.TransactionId,$transactionState.TransactionId,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Durable rollback journal transaction identity does not match the pre-persisted transaction snapshot.'
}


# ---- 4) الملفات
New-Item -ItemType Directory -Force -Path $installDir | Out-Null
$installedDll = Join-Path $installDir 'MicBridgeAPO.dll'
if (Test-Path -LiteralPath $installedDll) {
    $dllBackupDir = Join-Path $dataDir 'dll-backups'
    New-Item -ItemType Directory -Force -Path $dllBackupDir | Out-Null
    $dllBackupPath = Join-Path $dllBackupDir ("MicBridgeAPO-{0}.dll" -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    Copy-Item -LiteralPath $installedDll -Destination $dllBackupPath -ErrorAction Stop
    $dllBackupHash = (Get-FileHash -LiteralPath $dllBackupPath -Algorithm SHA256).Hash
    # Persist rollback-critical DLL provenance before replacing the installed binary.
    $transactionState.DllBackupPath = $dllBackupPath
    $transactionState.DllBackupSha256 = $dllBackupHash
    $transactionState.DllReplacementStarted = $false
    Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
    Write-InstallLog 'INFO' "Previous DLL backed up to '$dllBackupPath'. SHA256=$dllBackupHash"
}
# Stage on the same volume, verify bytes, then atomically publish the new DLL.
# File.Replace fails closed if Windows has the current image mapped/locked.
$stagedDll = Join-Path $installDir ('.MicBridgeAPO.install.' + [guid]::NewGuid().ToString('N') + '.tmp')
$publishBackup = $null
try {
    Copy-Item -LiteralPath $DllSource -Destination $stagedDll -ErrorAction Stop
    $stageStream = [IO.File]::Open($stagedDll,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
    try { $stageStream.Flush($true) } finally { $stageStream.Dispose() }
    $stagedDllHash = (Get-FileHash -LiteralPath $stagedDll -Algorithm SHA256 -ErrorAction Stop).Hash
    if (-not [string]::Equals($stagedDllHash,$dllSourceHash,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Staged DLL hash differs from the verified package source.'
    }
    # Persist the intent and exact new-file identity before the atomic publish.
    $transactionState.DllReplacementStarted = $true
    Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
    if ([bool]$transactionState.DllExisted) {
        if (-not (Test-Path -LiteralPath $installedDll -PathType Leaf)) {
            throw 'Previously installed DLL disappeared before publish; refusing to change an unexpected destination state.'
        }
        $currentInstalledHash = (Get-FileHash -LiteralPath $installedDll -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not [string]::Equals($currentInstalledHash,[string]$transactionState.DllOriginalSha256,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Installed DLL changed after transaction snapshot; refusing to overwrite an unowned file.'
        }
    } elseif (Test-Path -LiteralPath $installedDll) {
        throw 'A DLL appeared at the installation destination after transaction snapshot; refusing to overwrite it.'
    }
    if (Test-Path -LiteralPath $installedDll -PathType Leaf) {
        # Preserve the replaced image until the published DLL hash is verified.
        $publishBackup = Join-Path $installDir ('.MicBridgeAPO.publish.' + [guid]::NewGuid().ToString('N') + '.bak')
        # Persist the exact publish-backup path and expected old-image hash before File.Replace.
        # If the process exits immediately after the atomic replacement, the audit can
        # still match this specific .bak to its transaction without broad hash matching.
        $transactionState.DllPublishBackupPath = $publishBackup
        $transactionState.DllPublishBackupSha256 = [string]$transactionState.DllOriginalSha256
        Write-JsonAtomic -Value $transactionState -Path $transactionStateFile -Depth 10
        [IO.File]::Replace($stagedDll,$installedDll,$publishBackup,$false)
    } elseif (Test-Path -LiteralPath $installedDll) {
        throw 'Installed DLL destination changed to a non-file before publish.'
    } else {
        [IO.File]::Move($stagedDll,$installedDll)
    }} finally {
    if (Test-Path -LiteralPath $stagedDll) { Remove-Item -LiteralPath $stagedDll -Force -ErrorAction SilentlyContinue }
}
$publishedDllHash = (Get-FileHash -LiteralPath $installedDll -Algorithm SHA256 -ErrorAction Stop).Hash
if (-not [string]::Equals($publishedDllHash,$dllSourceHash,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Published DLL hash differs from the verified package source.'
}
if ($publishBackup -and (Test-Path -LiteralPath $publishBackup -PathType Leaf)) {
    try {
        if ([string]::IsNullOrWhiteSpace([string]$transactionState.DllOriginalSha256)) {
            throw 'Transaction snapshot has no original DLL hash; preserving the transient publish backup.'
        }
        $cleanupResult = Register-MBInstallerPendingFileCleanup -Path $publishBackup -AllowedRoot $installDir -ExpectedSha256 ([string]$transactionState.DllOriginalSha256) -QueuePath $pendingCleanupQueue -TransactionId ([string]$transactionState.TransactionId)
        $cleanupLevel = if ($cleanupResult.Status -eq 'Deleted' -or $cleanupResult.Status -eq 'AlreadyAbsent') { 'INFO' } else { 'WARN' }
        Write-InstallLog $cleanupLevel "Transient publish-backup lifecycle: Path='$($cleanupResult.Path)'; Status='$($cleanupResult.Status)'; Detail='$($cleanupResult.Message)'"
    } catch {
        $publishBackupState = if (Test-Path -LiteralPath $publishBackup -PathType Leaf) { 'retained' } else { 'already absent' }
        Write-InstallLog 'WARN' "Published DLL passed SHA-256 verification; transient publish-backup cleanup was non-fatal. FileState='$publishBackupState'; Path='$publishBackup'; Detail='$($_.Exception.Message)'"
    }
}
Write-InstallLog 'INFO' "New DLL atomically published. SHA256=$publishedDllHash"
foreach ($f in 'MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat') { if (Test-Path (Join-Path $PSScriptRoot $f)) { Copy-Item (Join-Path $PSScriptRoot $f) $installDir -Force } }
$ini = Join-Path $dataDir 'MicBridge.ini'
if (-not (Test-Path -LiteralPath $ini)) {
    Copy-Item -LiteralPath $iniPackageSource -Destination $ini -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $ini -Algorithm SHA256).Hash -ne [string]$transactionState.IniNewSha256) { throw 'Installed MicBridge.ini does not match the transaction package hash.' }
}
$ctrl = Join-Path $dataDir 'control.ini'
$controlStage = Join-Path $dataDir ('.control.ini.' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    $controlCurrentExists = Test-Path -LiteralPath $ctrl
    $currentControlHash = $null
    if ($controlCurrentExists) {
        $currentControlItem = Get-Item -LiteralPath $ctrl -Force -ErrorAction Stop
        if ($currentControlItem.PSIsContainer -or (($currentControlItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'control.ini destination is not a regular file; refusing replacement.'
        }
        $currentControlHash = (Get-FileHash -LiteralPath $ctrl -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($currentControlHash -ne [string]$transactionState.ControlOriginalSha256 -and
            $currentControlHash -ne [string]$transactionState.ControlNewSha256) {
            throw 'control.ini changed after the transaction snapshot; refusing to overwrite an external modification.'
        }
    } elseif ($transactionState.ControlExisted) {
        throw 'Pre-existing control.ini disappeared after the transaction snapshot; refusing to recreate it over an unknown state.'
    }

    if (-not $controlCurrentExists -or $currentControlHash -ne [string]$transactionState.ControlNewSha256) {
        [IO.File]::WriteAllBytes($controlStage,$controlTemplateBytes)
        $stagedControlHash = (Get-FileHash -LiteralPath $controlStage -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($stagedControlHash -ne [string]$transactionState.ControlNewSha256) {
            throw 'Staged control.ini does not match the transaction template hash.'
        }
        if ($controlCurrentExists) {
            $controlSwapBackup = Join-Path $dataDir ('.control.ini.replace-backup.' + [guid]::NewGuid().ToString('N') + '.bak')
            [IO.File]::Replace($controlStage,$ctrl,$controlSwapBackup,$false)
            $swapBackupHash = (Get-FileHash -LiteralPath $controlSwapBackup -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($swapBackupHash -ne [string]$transactionState.ControlOriginalSha256) {
                throw 'Atomic control.ini replacement backup does not match the pre-install snapshot.'
            }
            Remove-Item -LiteralPath $controlSwapBackup -Force -ErrorAction Stop
            $controlSwapBackup = $null
        } else {
            [IO.File]::Move($controlStage,$ctrl)
        }
    }
    $actualControlHash = (Get-FileHash -LiteralPath $ctrl -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($actualControlHash -ne [string]$transactionState.ControlNewSha256) {
        throw 'Installed control.ini does not match the canonical transaction template.'
    }
    Write-InstallLog 'INFO' "control.ini canonicalized and verified. Existing=$($transactionState.ControlExisted); Enabled=$controlEnabled; SHA256=$actualControlHash."
}
finally {
    if ($controlSwapBackup -and (Test-Path -LiteralPath $controlSwapBackup -PathType Leaf)) {
        Remove-Item -LiteralPath $controlSwapBackup -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $controlStage -PathType Leaf) {
        Remove-Item -LiteralPath $controlStage -Force -ErrorAction SilentlyContinue
    }
}
& icacls.exe $dataDir /grant '*S-1-5-19:(OI)(CI)M' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed for $dataDir with exit code $LASTEXITCODE" }
& icacls.exe $ctrl /grant '*S-1-5-32-545:M' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed for $ctrl with exit code $LASTEXITCODE" }

# ---- 5) تسجيل COM و APO
$dllPath = Join-Path $installDir 'MicBridgeAPO.dll'
New-Item -Force "HKLM:\SOFTWARE\Classes\CLSID\$clsid" -Value 'MicBridge APO' | Out-Null
New-Item -Force "HKLM:\SOFTWARE\Classes\CLSID\$clsid\InprocServer32" -Value $dllPath | Out-Null
Set-ItemProperty "HKLM:\SOFTWARE\Classes\CLSID\$clsid\InprocServer32" -Name ThreadingModel -Value 'Both'
$apo = "HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid"
New-Item -Force $apo | Out-Null
Set-ItemProperty $apo FriendlyName 'MicBridge APO'
Set-ItemProperty $apo Copyright 'MicBridge APO'
foreach ($n in 'MajorVersion','MinInputConnections','MaxInputConnections','MinOutputConnections','MaxOutputConnections','NumAPOInterfaces') { Set-ItemProperty $apo $n 1 -Type DWord }
Set-ItemProperty $apo MinorVersion 0 -Type DWord
Set-ItemProperty $apo Flags 15 -Type DWord
Set-ItemProperty $apo MaxInstances 0xFFFFFFFF -Type DWord
Set-ItemProperty $apo APOInterface0 $iidApo

# ---- 6) إعداد حماية Windows AudioDG
# MicBridge never changes DisableProtectedAudioDG. Older releases captured it from an incorrect path.
Write-InstallLog 'INFO' 'Windows AudioDG protection setting left unchanged.'

# ---- 7) Revalidate the exact endpoint immediately before the first endpoint Registry mutation.
$preWriteKey = Join-Path $capRoot $dev.Id
$preWriteState = (Get-ItemProperty -LiteralPath $preWriteKey -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
if ($preWriteState -ne 1) {
    Write-InstallLog 'ERROR' "Endpoint pre-write revalidation failed: endpoint is no longer active. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; state='$preWriteState'."
    throw 'The selected microphone is no longer active. Endpoint Registry was not modified.'
}
if (-not [string]::IsNullOrWhiteSpace($EndpointId)) {
    $expectedRegistryId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
    if (-not [string]::Equals([string]$dev.Id,$expectedRegistryId,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Endpoint identity changed before EFX binding. Endpoint Registry was not modified.'
    }
}
Write-InstallLog 'INFO' "Endpoint pre-write revalidation succeeded. RegistryDeviceId='$($dev.Id)'; EndpointId='$EndpointId'; DeviceState=$preWriteState."
# ---- 7) Bind APO to the selected microphone (transaction and rollback remain active).
[TokenPriv]::Enable('SeTakeOwnershipPrivilege') | Out-Null
[TokenPriv]::Enable('SeRestorePrivilege') | Out-Null
function Grant-Key([string]$sub) {
    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $k = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::TakeOwnership)
    $acl = New-Object System.Security.AccessControl.RegistrySecurity
    $acl.SetOwner($admins); $k.SetAccessControl($acl); $k.Close()
    $k = $hklm.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::ChangePermissions)
    $acl = $k.GetAccessControl()
    $acl.SetAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule($admins, 'FullControl', 'ContainerInherit', 'None', 'Allow')))
    $k.SetAccessControl($acl); $k.Close()
}
Grant-Key $devSub
if (-not (Test-Path "$capRoot\$($dev.Id)\FxProperties")) { New-Item "$capRoot\$($dev.Id)\FxProperties" | Out-Null }
Grant-Key $fxSub
$associationToUse = if ($transactionState.FxAssociation.Exists) { [string]$transactionState.FxAssociation.Value } else { $ksNodeTypeAny }
Write-InstallLog 'INFO' ("Endpoint EFX pre-state: DeviceId='{0}'; FxAssociation={1}; FxComposite={2}; FxEffect={3}" -f $dev.Id,(ConvertTo-Json -InputObject $transactionState.FxAssociation -Compress -Depth 6),(ConvertTo-Json -InputObject $transactionState.FxComposite -Compress -Depth 6),(ConvertTo-Json -InputObject $transactionState.FxEffect -Compress -Depth 6))
Set-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxAssociationValue -Value $associationToUse -Type String
$associationAfterWrite = Get-RegistryValueSnapshot $fxSub $fxAssociationValue
if (-not $associationAfterWrite.Exists -or [string]$associationAfterWrite.Kind -ne 'String' -or
    -not [string]::Equals([string]$associationAfterWrite.Value,$associationToUse,[StringComparison]::OrdinalIgnoreCase)) {
    Write-InstallLog 'ERROR' ("EFX association read-back verification failed. DeviceId='{0}'; Expected='{1}'; Actual={2}" -f $dev.Id,$associationToUse,(ConvertTo-Json -InputObject $associationAfterWrite -Compress -Depth 6))
    throw 'EFX association registry write did not pass read-back verification.'
}
Write-InstallLog 'INFO' ("EFX association write/read-back verified. DeviceId='{0}'; Value='{1}'" -f $dev.Id,$associationToUse)

# Build the live EFX chain from the endpoint's CURRENT driver state, never from
# backup.json. On a clean endpoint with no vendor EFX this naturally starts empty.
# Keep the legacy single-CLSID property untouched; CompositeFX is the multi-APO
# registration used on Windows 10 version 1803 and later.
$efxList = @()
if ($transactionState.FxComposite.Exists) {
    $efxList = @($transactionState.FxComposite.Value | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
} elseif ($transactionState.FxEffect.Exists -and [string]$transactionState.FxEffect.Value -ne $clsid) {
    $efxList = @([string]$transactionState.FxEffect.Value)
}
# Replace only our own CLSID and retain the current vendor list, including later driver updates.
$efxList = @($efxList | Where-Object { [string]$_ -ne $clsid })
$efxList += $clsid
Set-ItemProperty -LiteralPath "$capRoot\$($dev.Id)\FxProperties" -Name $fxCompositeValue -Value ([string[]]$efxList) -Type MultiString
$compositeAfterWrite = Get-RegistryValueSnapshot $fxSub $fxCompositeValue
$actualEfxList = @($compositeAfterWrite.Value | ForEach-Object { [string]$_ })
$expectedEfxList = @($efxList | ForEach-Object { [string]$_ })
$efxReadBackMatches = $compositeAfterWrite.Exists -and [string]$compositeAfterWrite.Kind -eq 'MultiString' -and
    $actualEfxList.Count -eq $expectedEfxList.Count
if ($efxReadBackMatches) {
    for ($efxIndex = 0; $efxIndex -lt $expectedEfxList.Count; $efxIndex++) {
        if (-not [string]::Equals($actualEfxList[$efxIndex],$expectedEfxList[$efxIndex],[StringComparison]::OrdinalIgnoreCase)) {
            $efxReadBackMatches = $false
            break
        }
    }
}
if (-not $efxReadBackMatches) {
    Write-InstallLog 'ERROR' ("Composite EFX write/read-back verification failed. DeviceId='{0}'; Expected='{1}'; Actual='{2}'" -f $dev.Id,($expectedEfxList -join '; '),($actualEfxList -join '; '))
    throw 'Composite EFX registry write did not pass read-back verification.'
}
Write-InstallLog 'INFO' ("Composite EFX write/read-back verified. DeviceId='{0}'; EFX list: {1}" -f $dev.Id,($efxList -join '; '))

# ---- 8) No additional generic MicBridge shortcut is created.
# Application setup provides one versioned desktop shortcut to the unified status/device-selection window.

# ---- 9) إعادة تشغيل خدمة الصوت
Write-InstallLog 'INFO' 'Restarting Audiosrv.'
Restart-Service -Name Audiosrv -Force
Write-InstallLog 'INFO' 'Audio service restart completed.'

# Persist a machine-bound receipt only after all installed files and registrations
# have reached their successful post-install state. Use a unique path per transaction.
$receiptModule = Join-Path $PSScriptRoot 'tools\\MicBridge.InstallTransactionReceipt.psm1'
if (-not (Test-Path -LiteralPath $receiptModule -PathType Leaf)) {
    throw "Transaction provenance receipt module is missing: $receiptModule"
}
Import-Module -Name $receiptModule -Force -ErrorAction Stop
$receiptFiles = [Collections.Generic.List[object]]::new()
foreach ($name in @('MicBridgeAPO.dll','MicBridgeUI.ps1','MicBridgeUI.bat','uninstall.ps1','uninstall.bat')) {
    $installedPath = Join-Path $installDir $name
    if (-not (Test-Path -LiteralPath $installedPath -PathType Leaf)) {
        throw "Cannot issue install provenance receipt; installed file is missing: $installedPath"
    }
    $receiptFiles.Add([pscustomobject]@{
        RelativePath=$name
        Sha256=(Get-FileHash -LiteralPath $installedPath -Algorithm SHA256 -ErrorAction Stop).Hash
    })
}
$receiptPath = Join-Path $dataDir ('install-transaction-' + [guid]::NewGuid().ToString('N') + '.receipt')
$manifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256 -ErrorAction Stop).Hash
$baselineSha256 = (Get-FileHash -LiteralPath $backupFile -Algorithm SHA256 -ErrorAction Stop).Hash
$compositeBaselineSha256 = (Get-FileHash -LiteralPath $compositeBackupFile -Algorithm SHA256 -ErrorAction Stop).Hash
$receiptResult = New-MBInstallTransactionReceipt -ReceiptPath $receiptPath -InstallRoot $installDir -ProductVersion $verifiedPackage.ProductVersion -ReleaseManifestSha256 $manifestSha256 -BaselineEvidenceSha256 $baselineSha256 -CompositeBaselineEvidenceSha256 $compositeBaselineSha256 -SignerThumbprint $verifiedPackage.SignerThumbprint -TransactionId ([guid]::Parse([string]$rollbackJournal.TransactionId)) -ReleaseManifestTransactionId ([guid]::Parse([string]$verifiedPackage.InstallTransactionId)) -InstalledFiles @($receiptFiles.ToArray())
$receiptCheck = Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath -VerifyInstalledFiles
if (-not $receiptResult.Created -or -not $receiptCheck.ReceiptIntegrityVerified -or
    -not $receiptCheck.InstalledFilesVerified -or $receiptCheck.OwnershipProven -or
    $receiptCheck.ComOwnershipProven -or $receiptCheck.IsExecutionAuthorized) {
    throw 'Post-install provenance receipt could not be independently verified; installation is not considered complete.'
}
Write-InstallLog 'INFO' "Installation provenance receipt created and verified. TransactionId='$($receiptCheck.TransactionId)'; Receipt='$receiptPath'."
Write-InstallLog 'INFO' 'Installation completed successfully.'
$preserveTransactionSnapshot = $false
if ($publishBackup -and (Test-Path -LiteralPath $publishBackup -PathType Leaf)) {
    # A retained publish .bak depends on this exact transaction record for safe
    # classification. Keep the evidence until the transient backup is actually gone.
    $preserveTransactionSnapshot = $true
    Write-InstallLog 'WARN' "Retaining completed transaction evidence because its publish backup still exists: '$publishBackup'."
}
if (-not $preserveTransactionSnapshot) {
    try { Remove-Item -LiteralPath $transactionDir -Recurse -Force -ErrorAction Stop }
    catch { Write-InstallLog 'WARN' "Could not remove completed transaction snapshot: $($_.Exception.Message)" }
}
Write-Host ""
Write-Host "تم التثبيت. أغلق Chrome وأي برنامج يستخدم المايك ثم افتحه من جديد."
Write-Host "واجهة MicBridge الموحدة متاحة من اختصار سطح المكتب ذي رقم الإصدار."
Write-Host "الإعدادات: $ini   |   سجل الصوت: $(Join-Path $dataDir 'MicBridge.log')"
Write-Host "سجل التثبيت: $installLog"
Write-Host "إن لم يعمل فأعد تشغيل الجهاز مرة واحدة."
} catch {
    $failure = $_
    Write-InstallLog 'ERROR' "Installation failed: $($failure.Exception.ToString())"
    Write-InstallLog 'ERROR' "Error position: $($failure.InvocationInfo.PositionMessage)"
    $catchJournalPath = if ($transactionStateFile) { Join-Path (Split-Path -Parent $transactionStateFile) 'rollback-recovery.json' } else { $null }
    if ($transactionStateFile -and (Test-Path -LiteralPath $transactionStateFile -PathType Leaf) -and $catchJournalPath -and (Test-Path -LiteralPath $catchJournalPath -PathType Leaf)) {
        try {
            $rollbackSnapshot = Get-Content -LiteralPath $transactionStateFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $rollbackDeviceId = [guid]::Parse([string]$rollbackSnapshot.DeviceId)
            $fullRollbackModule = Join-Path $PSScriptRoot 'tools\MicBridge.FullInstallRollbackExecutor.psm1'
            if (-not (Test-Path -LiteralPath $fullRollbackModule -PathType Leaf)) {
                throw "Full rollback executor is missing: $fullRollbackModule"
            }
            Import-Module -Name $fullRollbackModule -Force -ErrorAction Stop
            # The installer already owns this lock; release it before the
            # full executor acquires the same operation lock for replay.
            if ($operationLock) { $operationLock.Dispose(); $operationLock = $null }
            $rollbackResult = Invoke-MBInstallFullRollback -TransactionDirectory (Split-Path -Parent $transactionStateFile) -DataDirectory $dataDir -InstallDirectory $installDir -ExpectedDeviceId $rollbackDeviceId
            if (-not $rollbackResult.Success) { throw 'Full rollback executor did not report success.' }
            Import-Module -Name $recoveryModule -Force -Global -ErrorAction Stop
            $verifiedRollbackJournal = Read-MBRecoveryJournal -Path $catchJournalPath -ExpectedOperation InstallRollback -ExpectedDeviceId $rollbackDeviceId -ExpectedStepIds @('RestoreEndpointFxValues','RestoreEndpointAcl','RestorePreviousInstallState')
            if (@($verifiedRollbackJournal.Steps | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Full rollback executor returned before every durable main step reached Completed.'
            }
            Write-InstallLog 'INFO' 'Full transaction rollback completed and all durable endpoint, ACL, COM, DLL, file, configuration and shortcut postconditions were verified.'
            Write-RecoveryLog 'INFO' "Install-failure rollback completed and verified. Transaction='$transactionStateFile'."
        } catch {
            Write-InstallLog 'CRITICAL' "Transaction rollback was incomplete: $($_.Exception.ToString())"
            Write-RecoveryLog 'CRITICAL' "Install-failure rollback incomplete. Transaction='$transactionStateFile'. Error='$($_.Exception.ToString())'"
            Write-Warning "تعذر إكمال التراجع التلقائي: $($_.Exception.Message). احتفظ بمجلد المعاملة وbackup.json."
        }
    } else {
        Write-InstallLog 'WARN' 'No complete durable rollback journal and transaction snapshot were available; no automatic rollback was attempted.'
    }
    Write-InstallLog 'WARN' 'If transaction rollback reported CRITICAL, retain the transaction snapshot and backup.json for manual recovery.'
    Write-Host ""
    Write-Host "فشل التثبيت: $($failure.Exception.Message)" -ForegroundColor Red
    Write-Host "سجل التثبيت: $installLog" -ForegroundColor Yellow
    Write-Warning "قد تكون بعض تغييرات Registry قد نُفذت. لا تشغّل uninstall.bat ولا تحذف backup.json؛ أرسل Install.log للمراجعة."
    exit 1
} finally {
    # Release all verified package handles on success and every rollback/error path.
    # The elevated child re-verifies and acquires its own leases after UAC.
    if ($verifiedPackage) {
        try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage }
        catch { Write-Warning "Could not release one or more package provenance leases cleanly: $($_.Exception.Message)" }
    }
    if ($operationLock) { $operationLock.Dispose() }

}
