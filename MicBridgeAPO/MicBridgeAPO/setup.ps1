# MicBridge application staging only.
param([switch]$PublisherSignatureVerified)
# No microphone discovery, endpoint selection, APO registration, Registry edits,
# or Windows Audio restart occurs in this script.
$ErrorActionPreference = 'Stop'
$trustedReleaseThumbprint = '29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
$trustedReleaseCertificateSha256 = 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369'
$verifiedPackage = $null
$stageVerification = $null
$stagingCreated = $false
$dataDir = Join-Path $env:ProgramData 'MicBridgeAPO'
$setupLog = Join-Path $dataDir 'Setup.log'

if (-not $PublisherSignatureVerified) {
    throw 'Bootstrap trust has not been manually confirmed. Inspect the signed install.ps1 publisher fingerprint independently, then rerun setup with -PublisherSignatureVerified.'
}

function Write-SetupLog([string]$Level,[string]$Message) {
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$Message
    try {
        if (-not (Test-Path -LiteralPath $dataDir -PathType Container)) {
            New-Item -ItemType Directory -Path $dataDir -Force -ErrorAction Stop | Out-Null
        }
        Add-Content -LiteralPath $setupLog -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        try { Add-Content -LiteralPath (Join-Path $env:TEMP 'MicBridgeAPO-Setup.log') -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    }
}

function Test-MBPinnedSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -FilePath $Path
    if ($signature.Status -notin @(
        [Management.Automation.SignatureStatus]::Valid,
        [Management.Automation.SignatureStatus]::NotTrusted
    ) -or $null -eq $signature.SignerCertificate) {
        throw "PowerShell Authenticode signature is absent or damaged: '$Path'; status=$($signature.Status)."
    }
    if ($signature.SignerCertificate.Thumbprint -ne $trustedReleaseThumbprint) {
        throw "PowerShell publisher thumbprint does not match the MicBridge release pin: '$Path'."
    }
    $certificateHash = $signature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
    if ($certificateHash -ne $trustedReleaseCertificateSha256) {
        throw "PowerShell publisher certificate SHA-256 does not match the MicBridge release pin: '$Path'."
    }
}

function Test-MBVerifiedPackage($Verification) {
    if ($null -eq $Verification -or
        -not $Verification.SignatureVerified -or
        -not $Verification.ManifestVerified -or
        -not $Verification.FileProvenanceVerified -or
        $Verification.SignerThumbprint -ne $trustedReleaseThumbprint -or
        -not $Verification.PackageFilesPinnedForUse -or
        $Verification.IsExecutionAuthorized -or
        $Verification.OwnershipProven -or
        $Verification.RaceSafeForExecution) {
        throw 'Signed package verification did not return the required integrity evidence.'
    }
}

try {
    # Verify every packaged PowerShell entry point/module before importing any package code.
    $packageScripts = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Recurse -Force -ErrorAction Stop |
        Where-Object { $_.Extension -in @('.ps1','.psm1') })
    if ($packageScripts.Count -lt 1) { throw 'No PowerShell files were found in the release package.' }
    foreach ($scriptFile in $packageScripts) {
        if (($scriptFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "PowerShell package file is a reparse point: '$($scriptFile.FullName)'."
        }
        Test-MBPinnedSignature -Path $scriptFile.FullName
    }

    $manifestPath = Join-Path $PSScriptRoot 'install-manifest.json'
    $manifestSignaturePath = Join-Path $PSScriptRoot 'install-manifest.p7s'
    $provenanceVerifier = Join-Path $PSScriptRoot 'tools\MicBridge.InstallProvenanceManifest.psm1'
    foreach ($requiredPath in @($manifestPath,$manifestSignaturePath,$provenanceVerifier)) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw "Signed release package component is missing: '$requiredPath'."
        }
    }
    Import-Module -Name $provenanceVerifier -Force -ErrorAction Stop
    $verifiedPackage = Test-MBInstallProvenanceManifest -ManifestPath $manifestPath -SignaturePath $manifestSignaturePath -InstallDirectory $PSScriptRoot -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
    Test-MBVerifiedPackage -Verification $verifiedPackage

    $version = [string]$verifiedPackage.ProductVersion
    if ($version -notmatch '^[0-9A-Za-z][0-9A-Za-z.+-]{0,63}$') {
        throw "Package version is not safe for a versioned application directory: '$version'."
    }

    # Stage under a separate directory so the APO installer can later perform its
    # own endpoint-specific transaction without being coupled to this UI setup.
    $applicationRoot = Join-Path $env:ProgramFiles 'MicBridgeAPO-Launcher'
    $destination = Join-Path $applicationRoot ('v' + $version)
    $staging = Join-Path $applicationRoot ('.staging-' + [guid]::NewGuid().ToString('N'))
    if (Test-Path -LiteralPath $applicationRoot) {
        if (([IO.File]::GetAttributes($applicationRoot) -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Application staging root is a reparse point; preserving it: '$applicationRoot'."
        }
    } else {
        New-Item -ItemType Directory -Path $applicationRoot -Force -ErrorAction Stop | Out-Null
    }

    $manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if (Test-Path -LiteralPath $destination) {
        if (([IO.File]::GetAttributes($destination) -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Versioned application directory is a reparse point; preserving it: '$destination'."
        }
        $existingManifest = Join-Path $destination 'install-manifest.json'
        if (-not (Test-Path -LiteralPath $existingManifest -PathType Leaf) -or
            (Get-FileHash -LiteralPath $existingManifest -Algorithm SHA256 -ErrorAction Stop).Hash -ne $manifestHash) {
            throw "Versioned application directory already exists with different contents; preserving it: '$destination'."
        }
        $stageVerification = Test-MBInstallProvenanceManifest -ManifestPath $existingManifest -SignaturePath (Join-Path $destination 'install-manifest.p7s') -InstallDirectory $destination -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
        Test-MBVerifiedPackage -Verification $stageVerification
        Write-SetupLog 'INFO' "Existing verified application package reused. Version='$version'; Path='$destination'."
    } else {
        New-Item -ItemType Directory -Path $staging -ErrorAction Stop | Out-Null
        $stagingCreated = $true
        foreach ($record in @($verifiedPackage.VerifiedFiles)) {
            $relative = [string]$record.RelativePath
            if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative)) {
                throw "Unsafe relative path in signed package manifest: '$relative'."
            }
            $normalized = $relative.Replace('/','\')
            $segments = @($normalized.Split('\'))
            if ($segments.Count -lt 1 -or @($segments | Where-Object { $_ -in @('','.', '..') -or $_ -match '[:*?"<>|]' }).Count -gt 0) {
                throw "Unsafe relative path in signed package manifest: '$relative'."
            }
            $targetFile = [IO.Path]::GetFullPath((Join-Path $staging $normalized))
            $stagingPrefix = [IO.Path]::GetFullPath($staging).TrimEnd('\') + '\'
            if (-not $targetFile.StartsWith($stagingPrefix,[StringComparison]::OrdinalIgnoreCase)) {
                throw "Package path escaped the staging directory: '$relative'."
            }
            $sourceFile = [string]$record.Path
            if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf) -or
                (([IO.File]::GetAttributes($sourceFile) -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw "Verified package source is missing or a reparse point: '$relative'."
            }
            $targetParent = Split-Path -Parent $targetFile
            if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
                New-Item -ItemType Directory -Path $targetParent -Force -ErrorAction Stop | Out-Null
            }
            Copy-Item -LiteralPath $sourceFile -Destination $targetFile -ErrorAction Stop
            $copiedHash = (Get-FileHash -LiteralPath $targetFile -Algorithm SHA256 -ErrorAction Stop).Hash
            if (-not [string]::Equals($copiedHash,[string]$record.Sha256,[StringComparison]::OrdinalIgnoreCase)) {
                throw "Staged package file failed SHA-256 verification: '$relative'."
            }
        }

        Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $staging 'install-manifest.json') -ErrorAction Stop
        Copy-Item -LiteralPath $manifestSignaturePath -Destination (Join-Path $staging 'install-manifest.p7s') -ErrorAction Stop
        $stageVerification = Test-MBInstallProvenanceManifest -ManifestPath (Join-Path $staging 'install-manifest.json') -SignaturePath (Join-Path $staging 'install-manifest.p7s') -InstallDirectory $staging -TrustedSignerThumbprints @($trustedReleaseThumbprint) -PinFiles
        Test-MBVerifiedPackage -Verification $stageVerification
        Close-MBInstallProvenanceLeases -Verification $stageVerification
        $stageVerification = $null
        [IO.Directory]::Move($staging,$destination)
        $stagingCreated = $false
        Write-SetupLog 'INFO' "Verified application package staged. Version='$version'; Path='$destination'. APO binding was not attempted."
    }

    # The UI setup phase is elevated only for Program Files and the shared desktop.
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        $powerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arguments = '-NoProfile -ExecutionPolicy AllSigned -File "{0}"' -f $PSCommandPath
        $elevated = Start-Process -FilePath $powerShellExe -Verb RunAs -ArgumentList $arguments -Wait -PassThru -ErrorAction Stop
        if ($null -eq $elevated) { throw 'Elevated setup did not return a process result.' }
        if ($elevated.ExitCode -ne 0) { throw "Elevated application setup failed with exit code $($elevated.ExitCode)." }
        exit 0
    }

    $desktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
    if ([string]::IsNullOrWhiteSpace($desktop) -or -not (Test-Path -LiteralPath $desktop -PathType Container)) {
        $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    }
    if ([string]::IsNullOrWhiteSpace($desktop) -or -not (Test-Path -LiteralPath $desktop -PathType Container)) {
        throw 'Could not resolve a Windows desktop directory for MicBridge shortcuts.'
    }

    $powerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shortcutSpecs = @(
        [pscustomobject]@{ Name='MicBridge - الحالة.lnk'; Script='MicBridgeUI.ps1' },
        [pscustomobject]@{ Name='MicBridge - اختيار الأجهزة.lnk'; Script='MicBridgeDeviceManager.ps1' }
    )
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($spec in $shortcutSpecs) {
        $targetScript = Join-Path $destination $spec.Script
        if (-not (Test-Path -LiteralPath $targetScript -PathType Leaf)) {
            throw "Required MicBridge launcher is missing from the verified package: '$targetScript'."
        }
        Test-MBPinnedSignature -Path $targetScript
        $shortcutPath = Join-Path $desktop $spec.Name
        if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($shortcutPath)
            if ([string]::Equals([string]$existing.TargetPath,$powerShellExe,[StringComparison]::OrdinalIgnoreCase) -and
                [string]$existing.Arguments.Contains($targetScript)) {
                Write-SetupLog 'INFO' "Desktop shortcut already points to the verified launcher. Name='$($spec.Name)'."
                continue
            }
            $base = [IO.Path]::GetFileNameWithoutExtension($spec.Name)
            $shortcutPath = Join-Path $desktop ($base + ' (' + $version + ').lnk')
            if (Test-Path -LiteralPath $shortcutPath) {
                $existingVersioned = $wsh.CreateShortcut($shortcutPath)
                if ([string]::Equals([string]$existingVersioned.TargetPath,$powerShellExe,[StringComparison]::OrdinalIgnoreCase) -and
                    [string]$existingVersioned.Arguments.Contains($targetScript)) { continue }
                throw "A different desktop shortcut occupies the versioned MicBridge name; it was preserved: '$shortcutPath'."
            }
        }
        $tempShortcut = Join-Path $desktop ('.MicBridge-' + [guid]::NewGuid().ToString('N') + '.tmp.lnk')
        try {
            $link = $wsh.CreateShortcut($tempShortcut)
            $link.TargetPath = $powerShellExe
            $link.Arguments = '-NoProfile -ExecutionPolicy AllSigned -WindowStyle Hidden -File "{0}"' -f $targetScript
            $link.WorkingDirectory = $destination
            $link.IconLocation = $powerShellExe + ',0'
            $link.Save()
            [IO.File]::Move($tempShortcut,$shortcutPath)
            Write-SetupLog 'INFO' "Desktop shortcut created. Name='$([IO.Path]::GetFileName($shortcutPath))'; Target='$targetScript'."
        } finally {
            if (Test-Path -LiteralPath $tempShortcut) { Remove-Item -LiteralPath $tempShortcut -Force -ErrorAction SilentlyContinue }
        }
    }

    Write-SetupLog 'INFO' "Application setup completed. Version='$version'; StatusWindow='ready'; DeviceManager='ready'; MicrophoneRequired='false'; APOBinding='not attempted'."
    Write-Host ''
    Write-Host 'اكتمل تجهيز واجهتي MicBridge وإنشاء اختصاري سطح المكتب.' -ForegroundColor Green
    Write-Host 'لا يلزم توصيل الميكروفون لإكمال هذه المرحلة.'
    Write-Host 'اختصار الحالة: MicBridge - الحالة'
    Write-Host 'اختصار اختيار الأجهزة: MicBridge - اختيار الأجهزة'
    Write-Host 'لم يتم تطبيق APO أو تعديل إعدادات أجهزة الصوت.'
    Write-Host "سجل التجهيز: $setupLog"
} catch {
    Write-SetupLog 'ERROR' "Application setup failed. $($_.Exception.ToString())"
    if ($stagingCreated -and (Test-Path -LiteralPath $staging -PathType Container)) {
        try { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction Stop } catch {
            Write-SetupLog 'WARN' "Incomplete staging directory preserved for inspection: '$staging'. $($_.Exception.Message)"
        }
    }
    throw
} finally {
    if ($stageVerification) { try { Close-MBInstallProvenanceLeases -Verification $stageVerification } catch {} }
    if ($verifiedPackage) { try { Close-MBInstallProvenanceLeases -Verification $verifiedPackage } catch {} }
}
