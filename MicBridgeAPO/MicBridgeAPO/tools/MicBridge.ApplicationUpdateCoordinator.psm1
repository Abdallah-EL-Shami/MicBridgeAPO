Set-StrictMode -Version Latest

function New-MBApplicationUpdateCoordinationPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ExpectedInstallRoot,
        [Parameter(Mandatory)][string]$ProgramDataRoot,
        [Parameter(Mandatory)][object]$ComponentVerification
    )

    $preflightModule=Join-Path $PSScriptRoot 'MicBridge.ApplicationUpdatePreflight.psm1'
    if(-not (Test-Path -LiteralPath $preflightModule -PathType Leaf)) {
        throw 'Application update preflight dependency is missing.'
    }
    Import-Module -Name $preflightModule -Force -ErrorAction Stop

    $preflight=Get-MBApplicationUpdatePreflight -InstallRoot $ExpectedInstallRoot -ProgramDataRoot $ProgramDataRoot
    if(-not $preflight.IsReadOnly -or $preflight.OwnershipProven -or
       $preflight.ComOwnershipProven -or $preflight.IsExecutionAuthorized) {
        throw 'Application update preflight returned unsafe capability evidence.'
    }
    if($preflight.Blocked -or $preflight.Status -notin @('SafeToProceed','Ambiguous')) {
        throw 'Application update preflight is blocked; preserve all existing evidence.'
    }

    # Existing install content and authenticated APO receipts are expected.
    # A validated state.json is only a historical install snapshot; current
    # recovery journals remain authoritative, while .previous is backup evidence.
    $allowedKinds=@('ExistingInstallContent','VerifiedApoTransactionReceipt','LegacyApoBackupSnapshot','TransactionSnapshot','RecoveryJournal','RecoveryJournalPreviousBackup')
    foreach($item in @($preflight.Evidence)) {
        if([string]$item.Kind -notin $allowedKinds) {
            throw ('Application update evidence requires compatibility review and cannot be coordinated: ' + [string]$item.Kind)
        }
        if([string]$item.Kind -eq 'RecoveryJournal' -and -not [bool]$item.AllStepsCompleted) {
            throw 'An unfinished current recovery journal blocks application update coordination.'
        }
    }
    foreach($snapshot in @($preflight.Evidence | Where-Object { $_.Kind -eq 'TransactionSnapshot' -and $_.DllReplacementStarted })) {
        $matchingRollback = @($preflight.Evidence | Where-Object {
            $_.Kind -eq 'RecoveryJournal' -and
            $_.Operation -eq 'InstallRollback' -and
            $_.AllStepsCompleted -and
            [string]::Equals([string]$_.TransactionDirectory,[string]$snapshot.TransactionDirectory,[StringComparison]::OrdinalIgnoreCase)
        })
        if($matchingRollback.Count -ne 1) {
            throw ('A transaction snapshot records DLL replacement as started without exactly one completed current InstallRollback journal: ' + [string]$snapshot.TransactionDirectory)
        }
    }

    $receiptPaths=@($preflight.Evidence |
        Where-Object { $_.Kind -eq 'VerifiedApoTransactionReceipt' } |
        ForEach-Object { [string]$_.Path })
    $planArgs=@{
        ExpectedInstallRoot=$ExpectedInstallRoot
        ComponentVerification=$ComponentVerification
        ApoReceiptPaths=$receiptPaths
    }
    $plan=New-MBApplicationUpdateReadOnlyPlan @planArgs

    if(-not $plan.IsReadOnly -or $plan.UpdateEligible -or
       $plan.OwnershipProven -or $plan.ComOwnershipProven -or
       $plan.IsExecutionAuthorized) {
        throw 'Application update plan returned an unsafe capability or mutation state.'
    }

    return [pscustomobject]@{
        Status=$plan.Status
        PreflightStatus=$preflight.Status
        InstallRoot=$plan.InstallRoot
        ComponentId=$plan.ComponentId
        ComponentVersion=$plan.ComponentVersion
        VerifiedComponentFileCount=$plan.VerifiedComponentFileCount
        VerifiedApoReceiptCount=$receiptPaths.Count
        ProtectedComponentFiles=@($plan.ProtectedComponentFiles)
        CandidateFiles=@($plan.CandidateFiles)
        UpdateEligible=$false
        IsReadOnly=$true
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        PreflightEvidence=@($preflight.Evidence)
        Note='This coordinator only joins read-only preflight, authenticated APO receipt discovery, and the signed application component plan. It does not publish, replace, delete, move, repair, or authorize any application, APO, Registry, ACL, endpoint, or microphone mutation.'
    }
}

function Invoke-MBApplicationUpdateTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceDirectory,
        [Parameter(Mandatory)][string]$SourceManifestPath,
        [Parameter(Mandatory)][string]$SourceSignaturePath,
        [Parameter(Mandatory)][string[]]$TrustedSignerThumbprints,
        [Parameter(Mandatory)][guid]$ExpectedReleaseId,
        [Parameter(Mandatory)][string]$ExpectedInstallRoot,
        [Parameter(Mandatory)][string]$ProgramDataRoot,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [string[]]$RevokedSignerThumbprints=@(),
        [switch]$RequireCertificateChain
    )

    # Verify and pin the update source itself. Never trust a caller-created verification object.
    $manifestModule=Join-Path $PSScriptRoot 'MicBridge.ComponentManifest.psm1'
    if (-not (Test-Path -LiteralPath $manifestModule -PathType Leaf)) { throw 'Signed component manifest verifier dependency is missing.' }
    Import-Module -Name $manifestModule -Force -ErrorAction Stop
    $sourceRoot=[IO.Path]::GetFullPath($SourceDirectory)
    $manifestFull=[IO.Path]::GetFullPath($SourceManifestPath)
    $signatureFull=[IO.Path]::GetFullPath($SourceSignaturePath)
    $sourcePrefix=$sourceRoot.TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    foreach ($path in @($manifestFull,$signatureFull)) {
        if (-not $path.StartsWith($sourcePrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Signed component manifest and signature must remain inside the update source directory.' }
    }
    $verification=$null
    try {
        $verifyArgs=@{ManifestPath=$manifestFull;SignaturePath=$signatureFull;InstallDirectory=$sourceRoot;TrustedSignerThumbprints=$TrustedSignerThumbprints;RevokedSignerThumbprints=$RevokedSignerThumbprints;ExpectedComponentId='MicBridgeAPO.Application';PinFiles=$true}
        if ($RequireCertificateChain) { $verifyArgs.RequireCertificateChain=$true }
        $verification=Test-MBComponentManifest @verifyArgs
        if (-not $verification.ComponentManifestVerified -or -not $verification.ComponentFilesVerified -or
            -not $verification.ComponentFilesPinned -or $verification.OwnershipProven -or
            $verification.IsExecutionAuthorized -or
            -not ([string]$verification.ReleaseId).Equals($ExpectedReleaseId.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Update source component manifest verification, pinning, or release identity failed.'
        }

        $plan=New-MBApplicationUpdateCoordinationPlan -ExpectedInstallRoot $ExpectedInstallRoot -ProgramDataRoot $ProgramDataRoot -ComponentVerification $verification
        if (-not $plan.IsReadOnly -or $plan.UpdateEligible -or
            $plan.Status -notin @('CandidatePlanOnly','ProtectedFileConflict') -or
            $plan.OwnershipProven -or $plan.ComOwnershipProven -or $plan.IsExecutionAuthorized) {
            throw 'Application update plan is blocked; no transaction was created.'
        }

        $candidateSet=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($candidate in @($plan.CandidateFiles)) {
            if (-not $candidateSet.Add([string]$candidate)) { throw "Application update plan contains a duplicate candidate: $candidate" }
        }
        if ($candidateSet.Count -eq 0) { throw 'Application update has no unprotected component files to publish.' }

        $verifiedByPath=@{}
        foreach ($verified in @($verification.VerifiedFiles)) {
            $key=([string]$verified.RelativePath).Replace('/','\').ToLowerInvariant()
            if ($verifiedByPath.ContainsKey($key)) { throw "Signed source component contains a duplicate path: $($verified.RelativePath)" }
            $verifiedByPath[$key]=[string]$verified.Sha256
        }
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($file in @($Files)) {
            $relative=[string]$file.RelativePath
            $key=$relative.Replace('/','\')
            if (-not $seen.Add($key)) { throw "Application update payload contains a duplicate path: $relative" }
            if (-not $candidateSet.Contains($relative)) { throw "Application update payload includes a file outside the signed unprotected candidate set: $relative" }
            $verifiedKey=$key.ToLowerInvariant()
            if (-not $verifiedByPath.ContainsKey($verifiedKey) -or -not ([string]$file.Sha256).Equals($verifiedByPath[$verifiedKey],[StringComparison]::OrdinalIgnoreCase)) {
                throw "Application update payload does not match the signed source component digest: $relative"
            }
        }
        if ($seen.Count -ne $candidateSet.Count) { throw 'Application update payload does not contain every signed unprotected candidate.' }

        # Use the protected-file intersection produced by the read-only plan,
        # which re-authenticates the on-disk APO receipts. Do not reuse the
        # earlier preflight evidence snapshot as transaction protection input.
        $protectedFiles=@($plan.ProtectedComponentFiles | ForEach-Object { [string]$_ })
        $transactionModule=Join-Path $PSScriptRoot 'MicBridge.ApplicationFileTransaction.psm1'
        if (-not (Test-Path -LiteralPath $transactionModule -PathType Leaf)) { throw 'Application file transaction dependency is missing.' }
        Import-Module -Name $transactionModule -Force -ErrorAction Stop
        return New-MBApplicationFileTransaction -SourceDirectory $sourceRoot -InstallDirectory $plan.InstallRoot -TransactionDirectory $TransactionDirectory -Files $Files -ProtectedFiles $protectedFiles
    } finally {
        if ($null -ne $verification) { Close-MBComponentManifestLeases -Verification $verification }
    }
}

Export-ModuleMember -Function Invoke-MBApplicationUpdateTransaction
