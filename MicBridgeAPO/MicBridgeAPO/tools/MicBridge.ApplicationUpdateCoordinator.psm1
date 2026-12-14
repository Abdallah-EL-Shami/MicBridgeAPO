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

    # Only ordinary existing install content and independently verified APO
    # transaction receipts are understood by this coordinator version.
    # Legacy/indexed receipts and recovery evidence remain fail-closed.
    $allowedKinds=@('ExistingInstallContent','VerifiedApoTransactionReceipt')
    foreach($item in @($preflight.Evidence)) {
        if([string]$item.Kind -notin $allowedKinds) {
            throw ('Application update evidence requires compatibility review and cannot be coordinated: ' + [string]$item.Kind)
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
        [Parameter(Mandatory)][string]$ExpectedInstallRoot,
        [Parameter(Mandatory)][string]$ProgramDataRoot,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [Parameter(Mandatory)][object]$ComponentVerification
    )

    # Keep the pinned component verification/leases alive until this synchronous operation returns.
    if (-not $ComponentVerification.ComponentManifestVerified -or
        -not $ComponentVerification.ComponentFilesVerified -or
        -not $ComponentVerification.ComponentFilesPinned -or
        $ComponentVerification.OwnershipProven -or
        $ComponentVerification.IsExecutionAuthorized) {
        throw 'Application update requires a pinned, independently verified component receipt binding.'
    }

    $plan = New-MBApplicationUpdateCoordinationPlan -ExpectedInstallRoot $ExpectedInstallRoot -ProgramDataRoot $ProgramDataRoot -ComponentVerification $ComponentVerification
    if (-not $plan.IsReadOnly -or $plan.UpdateEligible -or
        $plan.Status -notin @('CandidatePlanOnly','ProtectedFileConflict') -or
        $plan.OwnershipProven -or $plan.ComOwnershipProven -or $plan.IsExecutionAuthorized) {
        throw 'Application update plan is blocked or contains a protected-file conflict; no transaction was created.'
    }

    $candidateSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($candidate in @($plan.CandidateFiles)) {
        if (-not $candidateSet.Add([string]$candidate)) { throw "Application update plan contains a duplicate candidate: $candidate" }
    }
    if ($candidateSet.Count -eq 0) { throw 'Application update has no unprotected component files to publish.' }

    $verifiedByPath = @{}
    foreach ($verified in @($ComponentVerification.VerifiedFiles)) {
        $key = ([string]$verified.RelativePath).Replace('/','\').ToLowerInvariant()
        if ($verifiedByPath.ContainsKey($key)) { throw "Verified application component contains a duplicate path: $($verified.RelativePath)" }
        $verifiedByPath[$key] = [string]$verified.Sha256
    }

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in @($Files)) {
        $relative = [string]$file.RelativePath
        $key = $relative.Replace('/','\')
        if (-not $seen.Add($key)) { throw "Application update payload contains a duplicate path: $relative" }
        if (-not $candidateSet.Contains($relative)) { throw "Application update payload includes a file outside the verified unprotected candidate set: $relative" }
        $verifiedKey = $key.ToLowerInvariant()
        if (-not $verifiedByPath.ContainsKey($verifiedKey) -or -not ([string]$file.Sha256).Equals($verifiedByPath[$verifiedKey],[StringComparison]::OrdinalIgnoreCase)) {
            throw "Application update payload does not match the pinned component digest: $relative"
        }
    }
    if ($seen.Count -ne $candidateSet.Count) { throw 'Application update payload does not contain every verified unprotected candidate.' }

    $protectedFiles = [Collections.Generic.List[string]]::new()
    foreach ($evidence in @($plan.PreflightEvidence)) {
        if ([string]$evidence.Kind -eq 'VerifiedApoTransactionReceipt') {
            foreach ($relative in @($evidence.ProtectedFiles)) { $protectedFiles.Add([string]$relative) }
        }
    }

    $transactionModule = Join-Path $PSScriptRoot 'MicBridge.ApplicationFileTransaction.psm1'
    if (-not (Test-Path -LiteralPath $transactionModule -PathType Leaf)) { throw 'Application file transaction dependency is missing.' }
    Import-Module -Name $transactionModule -Force -ErrorAction Stop
    return New-MBApplicationFileTransaction -SourceDirectory $SourceDirectory -InstallDirectory $plan.InstallRoot -TransactionDirectory $TransactionDirectory -Files $Files -ProtectedFiles @($protectedFiles.ToArray())
}

Export-ModuleMember -Function New-MBApplicationUpdateCoordinationPlan,Invoke-MBApplicationUpdateTransaction
