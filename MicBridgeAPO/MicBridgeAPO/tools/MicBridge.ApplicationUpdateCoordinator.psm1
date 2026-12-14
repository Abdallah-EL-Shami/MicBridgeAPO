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

    $candidateSet=@{}
    foreach($candidate in @($plan.CandidateFiles)) {
        $key=([string]$candidate).Replace('/','\').ToLowerInvariant()
        if($candidateSet.ContainsKey($key)) { throw ('Duplicate application update candidate path: ' + [string]$candidate) }
        $candidateSet[$key]=$true
    }
    $transactionFiles=@()
    foreach($record in @($ComponentVerification.VerifiedFiles)) {
        $relativePath=[string]$record.RelativePath
        $key=$relativePath.Replace('/','\').ToLowerInvariant()
        if($candidateSet.ContainsKey($key)) {
            $digest=[string]$record.Sha256
            if($digest -notmatch '^[A-Fa-f0-9]{64}        PreflightStatus=$preflight.Status
        InstallRoot=$plan.InstallRoot
        ComponentId=$plan.ComponentId
        ComponentVersion=$plan.ComponentVersion
        VerifiedComponentFileCount=$plan.VerifiedComponentFileCount
        VerifiedApoReceiptCount=$receiptPaths.Count
        ProtectedComponentFiles=@($plan.ProtectedComponentFiles)
        ProtectedFiles=@($plan.ProtectedComponentFiles)
        CandidateFiles=@($plan.CandidateFiles)
        TransactionFiles=@($transactionFiles)
        UpdateEligible=$false
        IsReadOnly=$true
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        PreflightEvidence=@($preflight.Evidence)
        Note='This coordinator only joins read-only preflight, authenticated APO receipt discovery, and the signed application component plan. It does not publish, replace, delete, move, repair, or authorize any application, APO, Registry, ACL, endpoint, or microphone mutation.'
    }
}

Export-ModuleMember -Function New-MBApplicationUpdateCoordinationPlan
) {
                throw ('Verified application candidate has no valid SHA-256 digest: ' + $relativePath)
            }
            $transactionFiles+=,[pscustomobject]@{RelativePath=$relativePath;Sha256=$digest}
            [void]$candidateSet.Remove($key)
        }
    }
    if($candidateSet.Count -gt 0) {
        throw 'An application update candidate could not be mapped to its verified signed component file record.'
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

Export-ModuleMember -Function New-MBApplicationUpdateCoordinationPlan
