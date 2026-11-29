$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot 'MicBridge.InstallerFileLifecycle.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { throw 'Installer file lifecycle module is missing.' }
Import-Module -Name $modulePath -Force

$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeLifecycle-' + [guid]::NewGuid().ToString('N'))
$data = Join-Path $root 'data'
$install = Join-Path $root 'install'
New-Item -ItemType Directory -Path $data,$install -Force | Out-Null
$queue = Join-Path $data 'pending-file-cleanup.json'
try {
    # Normal cleanup: only the exact installer-generated namespace and expected hash are eligible.
    $normal = Join-Path $install ('.MicBridgeAPO.publish.' + [guid]::NewGuid().ToString('N') + '.bak')
    [IO.File]::WriteAllText($normal,'previous-dll')
    $normalHash = (Get-FileHash -LiteralPath $normal -Algorithm SHA256).Hash
    $normalResult = Register-MBInstallerPendingFileCleanup -Path $normal -AllowedRoot $install -ExpectedSha256 $normalHash -QueuePath $queue -TransactionId ([guid]::NewGuid().ToString('D'))
    if ($normalResult.Status -ne 'Deleted' -or (Test-Path -LiteralPath $normal)) { throw 'Normal transient publish backup cleanup did not complete.' }

    # A live handle that denies delete sharing simulates an external blocker. Cleanup must defer, not fail the install.
    $blocked = Join-Path $install ('.MicBridgeAPO.publish.' + [guid]::NewGuid().ToString('N') + '.bak')
    [IO.File]::WriteAllText($blocked,'blocked-dll')
    $blockedHash = (Get-FileHash -LiteralPath $blocked -Algorithm SHA256).Hash
    $handle = [IO.File]::Open($blocked,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $blockedResult = Register-MBInstallerPendingFileCleanup -Path $blocked -AllowedRoot $install -ExpectedSha256 $blockedHash -QueuePath $queue -TransactionId ([guid]::NewGuid().ToString('D'))
        if ($blockedResult.Status -ne 'Deferred' -or -not (Test-Path -LiteralPath $blocked)) { throw 'Blocked cleanup was not deferred safely.' }
    } finally { $handle.Dispose() }
    $retry = @(Invoke-MBInstallerPendingFileCleanup -QueuePath $queue -AllowedRoot $install)
    if (@($retry | Where-Object { $_.Path -eq $blocked -and $_.Status -eq 'Deleted' }).Count -ne 1 -or (Test-Path -LiteralPath $blocked)) {
        throw 'Deferred cleanup did not complete after the external handle was released.'
    }

    # A mismatched hash must preserve the file and keep a warning-worthy queue entry.
    $mismatch = Join-Path $install ('.MicBridgeAPO.publish.' + [guid]::NewGuid().ToString('N') + '.bak')
    [IO.File]::WriteAllText($mismatch,'do-not-delete')
    $actualHash = (Get-FileHash -LiteralPath $mismatch -Algorithm SHA256).Hash
    $wrongHash = ('0' * 64)
    if ($wrongHash -eq $actualHash) { $wrongHash = ('1' * 64) }
    $mismatchRejected = $false
    try { Register-MBInstallerPendingFileCleanup -Path $mismatch -AllowedRoot $install -ExpectedSha256 $wrongHash -QueuePath $queue -TransactionId ([guid]::NewGuid().ToString('D')) | Out-Null }
    catch { $mismatchRejected = $true }
    if (-not $mismatchRejected -or -not (Test-Path -LiteralPath $mismatch)) { throw 'Hash mismatch was not rejected while preserving the candidate.' }

    # Path traversal and foreign names must fail closed.
    $outside = Join-Path $data 'outside.bak'
    [IO.File]::WriteAllText($outside,'outside')
    $outsideHash = (Get-FileHash -LiteralPath $outside -Algorithm SHA256).Hash
    $rejected = $false
    try { Register-MBInstallerPendingFileCleanup -Path $outside -AllowedRoot $install -ExpectedSha256 $outsideHash -QueuePath $queue -TransactionId ([guid]::NewGuid().ToString('D')) | Out-Null }
    catch { $rejected = $true }
    if (-not $rejected -or -not (Test-Path -LiteralPath $outside)) { throw 'Out-of-root cleanup candidate was not rejected.' }

    Write-Host 'PASS: installer-owned transient cleanup, deferred retry, hash preservation, and root confinement.'
}
finally {
    Remove-Module MicBridge.InstallerFileLifecycle -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
