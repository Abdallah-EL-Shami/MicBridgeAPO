$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tools = $PSScriptRoot
Import-Module (Join-Path $tools 'MicBridge.InstallRollbackEvidence.psm1') -Force
Import-Module (Join-Path $tools 'MicBridge.InstallMutationJournal.psm1') -Force
Import-Module (Join-Path $tools 'MicBridge.RegistryAclRollback.psm1') -Force
Import-Module (Join-Path $tools 'MicBridge.EndpointRegistryRollback.psm1') -Force
$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridge-RollbackEvidence-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
$device = [guid]::NewGuid()
$leaf = 'Software\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{' + $device.ToString('D') + '}'
$capturePath = "HKCU\$leaf"
$fxPath = "HKCU\$leaf\FxProperties"
$captureProvider = "Registry::HKEY_CURRENT_USER\$leaf"
$fxProvider = "Registry::HKEY_CURRENT_USER\$leaf\FxProperties"
$names = @(
    '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7',
    '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0',
    '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
)
try {
    New-Item -Path $fxProvider -Force | Out-Null
    Set-ItemProperty -LiteralPath $fxProvider -Name $names[0] -Value '{00000000-0000-0000-0000-000000000001}' -Type String
    Set-ItemProperty -LiteralPath $fxProvider -Name $names[1] -Value '{00000000-0000-0000-0000-000000000002}' -Type String
    Set-ItemProperty -LiteralPath $fxProvider -Name $names[2] -Value ([string[]]@('{00000000-0000-0000-0000-000000000003}')) -Type MultiString
    $snapshot = Get-MBEndpointRegistrySnapshot -RegistryPath $fxPath -ValueNames $names
    $state = [pscustomobject]@{
        DeviceId = $device.ToString('D')
        FxKeyExisted = $true
        FxEffect = $snapshot.Values[0]
        FxAssociation = $snapshot.Values[1]
        FxComposite = $snapshot.Values[2]
        DevSddl = Get-MBRegistryAclSddl -Hive HKCU -SubKeyPath $leaf
        FxSddl = Get-MBRegistryAclSddl -Hive HKCU -SubKeyPath ($leaf + '\FxProperties')
    }
    if ([string]::IsNullOrWhiteSpace($state.DevSddl) -or [string]::IsNullOrWhiteSpace($state.FxSddl)) {
        throw 'Could not capture HKCU fixture ACL evidence.'
    }
    $journal = Join-Path $root 'mutations.jsonl'
    $transaction = [guid]::NewGuid()
    New-MBInstallMutationJournal -Path $journal -TransactionId $transaction -DeviceId $device | Out-Null
    foreach ($operation in @('Registry.EndpointFx.Restore','RegistryAcl.CaptureEndpoint.Restore','RegistryAcl.FxProperties.Restore')) {
        Write-MBInstallMutationEvent -JournalPath $journal -TransactionId $transaction -DeviceId $device -State Intent -Operation $operation | Out-Null
    }
    $report = Get-MBInstallMutationJournalReport -Path $journal -TransactionId $transaction -DeviceId $device
    $assessment = Get-MBInstallRollbackEvidenceAssessment -Report $report -State $state -RegistryHive HKCU
    if (-not $assessment.IsReadOnly -or $assessment.AutomaticResumeAllowed -or $assessment.Items.Count -ne 3) {
        throw 'Rollback evidence assessment did not remain read-only or return all pending endpoint mutations.'
    }
    foreach ($item in $assessment.Items) {
        if ($item.Verification -ne 'Restored' -or $item.Classification -ne 'AppliedButUnconfirmed') {
            throw "Expected exact restored evidence for $($item.Operation), got $($item.Verification)/$($item.Classification)."
        }
    }
    Set-ItemProperty -LiteralPath $fxProvider -Name $names[0] -Value 'external-change' -Type String
    $changed = Get-MBInstallRollbackEvidenceAssessment -Report $report -State $state -RegistryHive HKCU
    $registryResult = @($changed.Items | Where-Object Operation -eq 'Registry.EndpointFx.Restore')
    if ($registryResult.Count -ne 1 -or $registryResult[0].Verification -ne 'NotRestored' -or
        $registryResult[0].Classification -ne 'NotProvenRestored' -or $changed.AutomaticResumeAllowed) {
        throw 'Changed endpoint registry value was not detected as unproven restoration.'
    }
    $badAclState = [pscustomobject]@{
        DeviceId=$state.DeviceId; FxKeyExisted=$state.FxKeyExisted
        FxEffect=$state.FxEffect; FxAssociation=$state.FxAssociation; FxComposite=$state.FxComposite
        DevSddl=($state.DevSddl + 'X'); FxSddl=$state.FxSddl
    }
    $aclAssessment = Get-MBInstallRollbackEvidenceAssessment -Report $report -State $badAclState -RegistryHive HKCU
    $aclResult = @($aclAssessment.Items | Where-Object Operation -eq 'RegistryAcl.CaptureEndpoint.Restore')
    if ($aclResult.Count -ne 1 -or $aclResult[0].Verification -ne 'NotRestored' -or $aclAssessment.AutomaticResumeAllowed) {
        throw 'Mismatched endpoint ACL evidence was not rejected.'
    }
    $wrongDevice = [pscustomobject]@{ DeviceId=([guid]::NewGuid()).ToString('D'); FxKeyExisted=$state.FxKeyExisted; FxEffect=$state.FxEffect; FxAssociation=$state.FxAssociation; FxComposite=$state.FxComposite; DevSddl=$state.DevSddl; FxSddl=$state.FxSddl }
    $identityRejected = $false
    try { Get-MBInstallRollbackEvidenceAssessment -Report $report -State $wrongDevice -RegistryHive HKCU | Out-Null } catch { $identityRejected = $true }
    if (-not $identityRejected) { throw 'Evidence assessment accepted a state snapshot for another endpoint.' }
    # Operations without sufficient snapshot paths must remain Unknown and
    # Indeterminate; absence of a verifier is never evidence of restoration.
    $unknownJournal = Join-Path $root 'unknown-mutations.jsonl'
    $unknownTransaction = [guid]::NewGuid()
    New-MBInstallMutationJournal -Path $unknownJournal -TransactionId $unknownTransaction -DeviceId $device | Out-Null
    Write-MBInstallMutationEvent -JournalPath $unknownJournal -TransactionId $unknownTransaction -DeviceId $device -State Intent -Operation 'Files.Metadata.Restore' | Out-Null
    $unknownReport = Get-MBInstallMutationJournalReport -Path $unknownJournal -TransactionId $unknownTransaction -DeviceId $device
    $unknownAssessment = Get-MBInstallRollbackEvidenceAssessment -Report $unknownReport -State $state -RegistryHive HKCU
    $unknownItem = @($unknownAssessment.Items | Where-Object Operation -eq 'Files.Metadata.Restore')
    if ($unknownItem.Count -ne 1 -or $unknownItem[0].Verification -ne 'Unknown' -or
        $unknownItem[0].Classification -ne 'Indeterminate' -or $unknownAssessment.AutomaticResumeAllowed) {
        throw 'Missing metadata snapshot paths were not classified as indeterminate.'
    }
    Write-Host 'PASS: read-only endpoint Registry/ACL evidence, mismatch detection, identity binding, and fail-closed recovery classification.'
} finally {
    Remove-Item -LiteralPath $captureProvider -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
