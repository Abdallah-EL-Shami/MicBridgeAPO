$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.EndpointDetachPlan.psm1') -Force

$device = [guid]::NewGuid()
$clsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$assocName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0'
$effectName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7'
$compositeName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
$postInstallComparison = [pscustomobject]@{
    IsReadOnly=$true
    EvidenceIntegrityVerified=$true
    EndpointIdentityVerified=$true
    DeviceId=$device.ToString('D')
    PostInstallStateMatches=$true
    OwnershipProven=$false
    IsExecutionAuthorized=$false
}
$baseline = [pscustomobject]@{
    DeviceId=$device.ToString('D'); PrevEndpointEffect=$null; PrevFxAssociation=$null
    DevKeySddl='D:P'; FxKeySddl='D:P'; CreatedFx=$false
}
$compositeBaseline = [pscustomobject]@{ DeviceId=$device.ToString('D'); Exists=$false; Kind='MultiString'; Value=@() }
$path = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\{00000000-0000-0000-0000-000000000001}\FxProperties'
function New-TestSnapshot($association,$entries,$effectExists=$false,$effectValue=$null) {
    return [pscustomobject]@{
        RegistryPath=$path; KeyExists=$true
        Values=@(
            [pscustomobject]@{Name=$effectName;Exists=[bool]$effectExists;Kind='String';Value=$effectValue},
            [pscustomobject]@{Name=$assocName;Exists=$true;Kind='String';Value=$association},
            [pscustomobject]@{Name=$compositeName;Exists=$true;Kind='MultiString';Value=[string[]]$entries}
        )
    }
}
try {
    $thirdA='{11111111-1111-1111-1111-111111111111}'
    $thirdB='{22222222-2222-2222-2222-222222222222}'
    $snapshot=New-TestSnapshot '{00000000-0000-0000-0000-000000000000}' @($thirdA,$clsid,$thirdB)
    $plan=New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $snapshot -PostInstallComparison $postInstallComparison
    if (-not $plan.IsReadOnly -or $plan.DeviceId -ne $device.ToString('D')) { throw 'FAIL: plan identity/read-only marker invalid.' }

    $wrongComparison = $postInstallComparison | Select-Object *
    $wrongComparison.DeviceId = ([guid]::NewGuid()).ToString('D')
    $blocked = $false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $snapshot -PostInstallComparison $wrongComparison | Out-Null } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: post-install comparison bound to another endpoint was accepted.' }
    if ($plan.PreservedCompositeEntries.Count -ne 2 -or $plan.PreservedCompositeEntries[0] -ne $thirdA -or $plan.PreservedCompositeEntries[1] -ne $thirdB) { throw 'FAIL: third-party composite entries/order not preserved.' }
    if ($plan.AssociationRestore.Exists -or $plan.CompositeRestore.Value.Count -ne 2) { throw 'FAIL: baseline restoration plan incorrect.' }

    $invalidPostInstall = $postInstallComparison | Select-Object *
    $invalidPostInstall.PostInstallStateMatches = $false
    $blocked = $false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $snapshot -PostInstallComparison $invalidPostInstall | Out-Null } catch { $blocked = $true }
    if (-not $blocked) { throw 'FAIL: changed post-install state was allowed to create a detach plan.' }

    $blocked=$false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot (New-TestSnapshot '{99999999-9999-9999-9999-999999999999}' @($thirdA,$clsid,$thirdB)) -PostInstallComparison $postInstallComparison | Out-Null } catch { $blocked=$true }
    if (-not $blocked) { throw 'FAIL: association ownership conflict not rejected.' }

    $blocked=$false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot (New-TestSnapshot '{00000000-0000-0000-0000-000000000000}' @($clsid,$clsid)) -PostInstallComparison $postInstallComparison | Out-Null } catch { $blocked=$true }
    if (-not $blocked) { throw 'FAIL: duplicate MicBridge CLSID not rejected.' }

    $wrongBaseline=$baseline | Select-Object *
    $wrongBaseline.DeviceId=([guid]::NewGuid()).ToString('D')
    $blocked=$false
    try { New-MBEndpointDetachPlan -Baseline $wrongBaseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot $snapshot -PostInstallComparison $postInstallComparison | Out-Null } catch { $blocked=$true }
    if (-not $blocked) { throw 'FAIL: mismatched baseline identity not rejected.' }

    $blocked=$false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $compositeBaseline -CurrentFxSnapshot (New-TestSnapshot '{00000000-0000-0000-0000-000000000000}' @($thirdA,$clsid,$thirdB) $true '{99999999-9999-9999-9999-999999999999}') -PostInstallComparison $postInstallComparison | Out-Null } catch { $blocked=$true }
    if (-not $blocked) { throw 'FAIL: legacy effect drift not rejected.' }

    $withOriginal=[pscustomobject]@{DeviceId=$device.ToString('D');Exists=$true;Kind='MultiString';Value=@($thirdA)}
    $blocked=$false
    try { New-MBEndpointDetachPlan -Baseline $baseline -CompositeBaseline $withOriginal -CurrentFxSnapshot (New-TestSnapshot '{00000000-0000-0000-0000-000000000000}' @($clsid,$thirdB)) -PostInstallComparison $postInstallComparison | Out-Null } catch { $blocked=$true }
    if (-not $blocked) { throw 'FAIL: missing original vendor entry not rejected.' }

    Write-Host 'PASS: read-only detach plan, endpoint identity, ownership conflicts, duplicate ownership, legacy drift, and third-party EFX preservation.'
} finally {
    # This preflight test uses synthetic objects only; it performs no registry writes.
}
