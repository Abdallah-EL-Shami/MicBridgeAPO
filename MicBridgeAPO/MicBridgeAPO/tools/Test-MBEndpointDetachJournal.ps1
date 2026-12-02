$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.RecoveryJournal.psm1') -Force

$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeEndpointDetachJournal-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null
try {
    $journalPath = Join-Path $root 'endpoint-detach-recovery.json'
    $device = [guid]::NewGuid()
    $steps = @('RestoreEndpointValues','RestoreEndpointAcl')
    $journal = New-MBRecoveryJournal -Path $journalPath -Operation EndpointDetach -DeviceId $device -StepIds $steps
    if ($journal.Operation -ne 'EndpointDetach' -or $journal.DeviceId -ne $device.ToString('D')) {
        throw 'EndpointDetach journal creation did not preserve operation and endpoint identity.'
    }

    $read = Read-MBRecoveryJournal -Path $journalPath -ExpectedOperation EndpointDetach -ExpectedDeviceId $device -ExpectedStepIds $steps
    if (@($read.Steps).Count -ne 2 -or @($read.Steps | Where-Object { $_.State -ne 'Pending' }).Count -ne 0) {
        throw 'EndpointDetach journal initial step state is invalid.'
    }

    $marker = Join-Path $root 'values-restored.marker'
    $action = { [IO.File]::WriteAllText($marker,'restored') }.GetNewClosure()
    $verify = { (Test-Path -LiteralPath $marker -PathType Leaf) -and ([IO.File]::ReadAllText($marker) -ceq 'restored') }.GetNewClosure()
    Invoke-MBRecoveryStep -Path $journalPath -StepId 'RestoreEndpointValues' -ExpectedOperation EndpointDetach -ExpectedDeviceId $device -ExpectedStepIds $steps -Action $action -Verify $verify
    Invoke-MBRecoveryStep -Path $journalPath -StepId 'RestoreEndpointValues' -ExpectedOperation EndpointDetach -ExpectedDeviceId $device -ExpectedStepIds $steps -Action { throw 'Completed step must not be replayed.' } -Verify $verify

    $completed = Read-MBRecoveryJournal -Path $journalPath -ExpectedOperation EndpointDetach -ExpectedDeviceId $device -ExpectedStepIds $steps
    $valueStep = @($completed.Steps | Where-Object { $_.Id -eq 'RestoreEndpointValues' })[0]
    $aclStep = @($completed.Steps | Where-Object { $_.Id -eq 'RestoreEndpointAcl' })[0]
    if ($valueStep.State -ne 'Completed' -or $valueStep.Attempts -ne 1 -or $aclStep.State -ne 'Pending') {
        throw 'EndpointDetach step state, attempt count, or independent pending state is invalid.'
    }

    $blocked = $false
    try {
        Read-MBRecoveryJournal -Path $journalPath -ExpectedOperation Uninstall -ExpectedDeviceId $device -ExpectedStepIds $steps | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'Journal accepted a mismatched operation identity.' }

    $blocked = $false
    try {
        Read-MBRecoveryJournal -Path $journalPath -ExpectedOperation EndpointDetach -ExpectedDeviceId ([guid]::NewGuid()) -ExpectedStepIds $steps | Out-Null
    } catch { $blocked = $true }
    if (-not $blocked) { throw 'Journal accepted a mismatched endpoint identity.' }

    Write-Host 'PASS: EndpointDetach journal creation, strict operation/device/step validation, durable step completion, and idempotent resume.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
