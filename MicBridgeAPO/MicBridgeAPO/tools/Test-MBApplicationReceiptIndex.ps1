$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($env:OS -ne 'Windows_NT') { throw 'Receipt index integration test requires Windows DPAPI.' }
$modulePath = Join-Path $PSScriptRoot 'MicBridge.ApplicationReceiptIndex.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop
$testBase = Join-Path ([IO.Path]::GetTempPath()) ('MicBridge-ReceiptIndex-' + [guid]::NewGuid().ToString('N'))
$legacyRoot = Join-Path $testBase 'MicBridgeAPO'
$root = Join-Path $legacyRoot 'ApplicationReceipts'
[void](New-Item -ItemType Directory -Path $legacyRoot -Force)
# Synthetic legacy APO/application artifacts model the pre-existing layout. The new
# ApplicationReceipts store must coexist without rewriting or re-acl'ing these files.
$legacyInstallRoot = Join-Path $testBase 'ProgramFiles-MicBridgeAPO'
$legacyTransactions = Join-Path $legacyRoot 'transactions-v2-legacy-fixture'
[void](New-Item -ItemType Directory -Path $legacyInstallRoot -Force)
[void](New-Item -ItemType Directory -Path $legacyTransactions -Force)
$legacyArtifacts = @(
    (Join-Path $legacyRoot 'install-transaction-legacy-fixture.receipt'),
    (Join-Path $legacyRoot 'application-install.receipt'),
    (Join-Path $legacyTransactions 'journal.json'),
    (Join-Path $legacyInstallRoot 'application-install.receipt')
)
$legacyPayloads = @('legacy-apo-receipt-preserve','legacy-root-app-receipt-preserve','legacy-transaction-journal-preserve','legacy-install-root-receipt-preserve')
for ($i = 0; $i -lt $legacyArtifacts.Count; $i++) {
    [IO.File]::WriteAllText($legacyArtifacts[$i],$legacyPayloads[$i],[Text.UTF8Encoding]::new($false))
}
$legacyArtifactHashes = @{}
foreach ($path in $legacyArtifacts) { $legacyArtifactHashes[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
$legacyAclBefore = Get-Acl -LiteralPath $legacyRoot
$legacyInstallAclBefore = Get-Acl -LiteralPath $legacyInstallRoot
# The legacy APO receipt root must never be accepted as the new application receipt store.
$legacyStoreRejected = $false
try { Publish-MBApplicationReceiptIndexReceipt -StoreRoot $legacyRoot -ApplicationTransactionId ([guid]::NewGuid()) -ReceiptBytes ([Text.Encoding]::UTF8.GetBytes('must-not-publish')) | Out-Null }
catch { $legacyStoreRejected = $_.Exception.Message -match 'dedicated MicBridgeAPO' }
if (-not $legacyStoreRejected) { throw 'FAIL: the legacy ProgramData MicBridgeAPO APO receipt root was accepted as the application receipt store.' }
$legacyAclAfter = Get-Acl -LiteralPath $legacyRoot
if ($legacyAclBefore.AreAccessRulesProtected -ne $legacyAclAfter.AreAccessRulesProtected -or $legacyAclBefore.Access.Count -ne $legacyAclAfter.Access.Count) { throw 'FAIL: rejecting the legacy APO receipt root changed its ACL.' }
try {
    $initialized = Initialize-MBApplicationReceiptIndexStore -StoreRoot $root
    if (-not $initialized.Initialized -or -not $initialized.LegacyApoDataPreserved) { throw 'FAIL: dedicated application receipt store initialization did not report a safe initialized state.' }
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $root -Directory)
    $noPointerRejected = $false
    try { Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $root | Out-Null }
    catch { $noPointerRejected = $_.Exception.Message -match 'No authenticated active application receipt pointer' }
    if (-not $noPointerRejected) { throw 'FAIL: receipt resolver selected an implicit receipt when no active pointer existed.' }

    # Exercise the slot API end-to-end without disturbing the main pointer fixtures below.
    $slotBase = Join-Path $testBase 'SlotFixture'
    $slotProgramData = Join-Path $slotBase 'ProgramData'
    $slotApoRoot = Join-Path $slotProgramData 'MicBridgeAPO'
    $slotStore = Join-Path $slotApoRoot 'ApplicationReceipts'
    [void](New-Item -ItemType Directory -Path $slotApoRoot -Force)
    $slotInit = Initialize-MBApplicationReceiptIndexStore -StoreRoot $slotStore
    if (-not $slotInit.Initialized) { throw 'FAIL: isolated receipt slot store did not initialize.' }
    $slotId = [guid]::NewGuid()
    $slot = New-MBApplicationReceiptIndexSlot -StoreRoot $slotStore -ApplicationTransactionId $slotId
    if (-not $slot.Created -or $slot.ApplicationTransactionId -ne $slotId.ToString('D') -or
        $slot.ReceiptRelativePath -ne ($slotId.ToString('D') + '/receipt.bin') -or
        (Test-Path -LiteralPath $slot.ReceiptPath)) {
        throw 'FAIL: receipt slot did not provide a unique final path without pre-creating or replacing the receipt.'
    }
    $slotDuplicateRejected = $false
    try { New-MBApplicationReceiptIndexSlot -StoreRoot $slotStore -ApplicationTransactionId $slotId | Out-Null }
    catch { $slotDuplicateRejected = $_.Exception.Message -match 'already exists' }
    if (-not $slotDuplicateRejected) { throw 'FAIL: receipt slot API reused an existing transaction directory.' }
    $slotBytes = [Text.Encoding]::UTF8.GetBytes('slot-receipt-payload')
    $slotStream = [IO.FileStream]::new($slot.ReceiptPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $slotStream.Write($slotBytes,0,$slotBytes.Length); $slotStream.Flush($true) } finally { $slotStream.Dispose() }
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $slot.ReceiptPath)
    $slotHash = (Get-FileHash -LiteralPath $slot.ReceiptPath -Algorithm SHA256).Hash
    $slotPayload = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath $slot.ReceiptRelativePath -ReceiptSha256 $slotHash -ApplicationTransactionId $slotId -ReleaseId ([guid]::NewGuid()) -Generation 1
    [void](Write-MBApplicationReceiptIndexPointer -StoreRoot $slotStore -Payload $slotPayload)
    $slotActive = Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $slotStore
    if (-not $slotActive.Found -or $slotActive.ReceiptPath -ne $slot.ReceiptPath -or
        [Text.Encoding]::UTF8.GetString($slotActive.ReceiptBytes) -ne 'slot-receipt-payload') {
        throw 'FAIL: receipt created in its reserved final slot could not be selected by the authenticated pointer.'
    }
    [Array]::Clear($slotActive.ReceiptBytes,0,$slotActive.ReceiptBytes.Length)
    [Array]::Clear($slotBytes,0,$slotBytes.Length)
    $storeAcl = Get-Acl -LiteralPath $root
    if (-not $storeAcl.AreAccessRulesProtected) { throw 'FAIL: receipt store root ACL inheritance remains enabled.' }
    $storeAllowedSids = @('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    foreach ($rule in $storeAcl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or $storeAllowedSids -notcontains $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value) {
            throw 'FAIL: receipt store root ACL contains an unexpected principal or access rule.'
        }
    }
    $transaction = [guid]::NewGuid()
    $release = [guid]::NewGuid()
    $receiptDirectory = Join-Path $root $transaction.ToString('D')
    [void](New-Item -ItemType Directory -Path $receiptDirectory -Force)
    $receiptPath = Join-Path $receiptDirectory 'receipt.bin'
    $receiptBytes = [Text.Encoding]::UTF8.GetBytes('synthetic-verified-receipt-v1')
    [IO.File]::WriteAllBytes($receiptPath,$receiptBytes)
    $hash = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
    [void](Set-MBApplicationReceiptIndexPrivateAcl -Path $receiptDirectory -Directory)
    $directoryAcl = Get-Acl -LiteralPath $receiptDirectory
    if (-not $directoryAcl.AreAccessRulesProtected) { throw 'FAIL: receipt directory ACL inheritance remains enabled.' }
    $immutableBytes = [Text.Encoding]::UTF8.GetBytes('immutable-receipt-payload')
    $immutableId = [guid]::NewGuid()
    $publishedReceipt = Publish-MBApplicationReceiptIndexReceipt -StoreRoot $root -ApplicationTransactionId $immutableId -ReceiptBytes $immutableBytes
    if (-not $publishedReceipt.Published -or -not (Test-Path -LiteralPath $publishedReceipt.ReceiptPath)) { throw 'FAIL: immutable receipt publication failed.' }
    $publishedAcl = Get-Acl -LiteralPath $publishedReceipt.ReceiptPath
    if (-not $publishedAcl.AreAccessRulesProtected) { throw 'FAIL: published receipt ACL inheritance remains enabled.' }
    $allowedSids = @('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    foreach ($rule in $publishedAcl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or $allowedSids -notcontains $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value) {
            throw 'FAIL: published receipt ACL contains an unexpected principal or access rule.'
        }
    }
    $immutableDuplicateRejected = $false
    try { Publish-MBApplicationReceiptIndexReceipt -StoreRoot $root -ApplicationTransactionId $immutableId -ReceiptBytes $immutableBytes | Out-Null }
    catch { $immutableDuplicateRejected = $_.Exception.Message -match 'already exists' }
    if (-not $immutableDuplicateRejected) { throw 'FAIL: duplicate receipt transaction was overwritten.' }
    [Array]::Clear($immutableBytes,0,$immutableBytes.Length)
    $payload = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath ($transaction.ToString('D') + '/receipt.bin') -ReceiptSha256 $hash -ApplicationTransactionId $transaction -ReleaseId $release -Generation 1
    $first = Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $payload
    if (-not $first.Published -or $first.Generation -ne 1 -or
        $first.RecoveryCleanupPending -ne $false -or
        $first.ActiveReceiptSelectionBlocked -ne $false -or
        $first.RequiresRecoveryBeforeNextUpdate -ne $false -or
        $null -ne $first.RecoveryArtifactPath) {
        throw 'FAIL: clean initial pointer publication did not report a fully completed, selectable state.'
    }
    $pointerPath = Join-Path $root 'active.pointer'
    $pointerBytes = [IO.File]::ReadAllBytes($pointerPath)
    try { $decoded = Unprotect-MBApplicationReceiptIndexPointer -ProtectedBytes $pointerBytes -PointerPath $pointerPath }
    finally { [Array]::Clear($pointerBytes,0,$pointerBytes.Length) }
    if ($decoded.ApplicationTransactionId -ne $transaction.ToString('D') -or $decoded.Generation -ne 1 -or $decoded.ReceiptSha256 -ne $hash.ToUpperInvariant()) {
        throw 'FAIL: active pointer round-trip did not preserve its authenticated identity.'
    }

    $staleRejected = $false
    try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $payload | Out-Null }
    catch { $staleRejected = $_.Exception.Message -match 'advance monotonically' }
    if (-not $staleRejected) { throw 'FAIL: stale pointer generation was accepted.' }

    $next = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath ($transaction.ToString('D') + '/receipt.bin') -ReceiptSha256 $hash -ApplicationTransactionId $transaction -ReleaseId $release -Generation 2
    $lockPath = Join-Path $root '.active.pointer.lock'
    $readyPath = Join-Path $root 'child-lock-ready.marker'
    $lockB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($lockPath))
    $readyB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($readyPath))
    $childCommand = @'
$lockPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__LOCK_B64__'))
$readyPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__READY_B64__'))
$held = [IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
[IO.File]::WriteAllText($readyPath,'ready')
Start-Sleep -Seconds 5
$held.Dispose()
'@
    $childCommand = $childCommand.Replace('__LOCK_B64__',$lockB64).Replace('__READY_B64__',$readyB64)
    $encodedChild = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($childCommand))
    $childExeName = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    $childExe = Join-Path $PSHOME $childExeName
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $childExe
    $startInfo.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + $encodedChild
    $startInfo.UseShellExecute = $false
    $child = [Diagnostics.Process]::Start($startInfo)
    try {
        $readyDeadline = [DateTime]::UtcNow.AddSeconds(8)
        while (-not (Test-Path -LiteralPath $readyPath) -and [DateTime]::UtcNow -lt $readyDeadline) {
            if ($child.HasExited) { throw 'FAIL: child process exited before acquiring the receipt index writer lock.' }
            Start-Sleep -Milliseconds 50
        }
        if (-not (Test-Path -LiteralPath $readyPath)) { throw 'FAIL: child process did not signal writer lock acquisition.' }
        $lockTimeoutRejected = $false
        try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $next -LockTimeoutSeconds 1 | Out-Null }
        catch { $lockTimeoutRejected = $_.Exception.Message -match 'Timed out waiting' }
        if (-not $lockTimeoutRejected) { throw 'FAIL: writer in a separate process did not respect the exclusive lock.' }
    } finally {
        if (-not $child.HasExited) { $child.Kill(); [void]$child.WaitForExit(5000) }
        $child.Dispose()
    }

    # A pre-existing symbolic link at the lock path must never be followed.
    Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
    $lockTarget = Join-Path $root 'lock-target.bin'
    [IO.File]::WriteAllText($lockTarget,'lock-target')
    $linkRejected = $false
    try {
        New-Item -ItemType SymbolicLink -Path $lockPath -Target $lockTarget -ErrorAction Stop | Out-Null
        try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $next -LockTimeoutSeconds 1 | Out-Null }
        catch { $linkRejected = $_.Exception.Message -match 'reparse point' }
    } catch {
        throw "FAIL: could not create the symbolic-link fixture required for the lock-path safety test: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $lockPath) { Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue }
    }
    if (-not $linkRejected) { throw 'FAIL: symbolic link at the writer lock path was not rejected.' }

    $orphanTemp = Join-Path $root '.active.pointer.crash-recovery.tmp'
    $orphanBackup = Join-Path $root '.active.pointer.crash-recovery.bak'
    [IO.File]::WriteAllText($orphanTemp,'staged-but-uncommitted')
    [IO.File]::WriteAllText($orphanBackup,'previous-pointer-recovery-copy')
    $orphanRejected = $false
    try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $next | Out-Null }
    catch { $orphanRejected = $_.Exception.Message -match 'orphaned pointer recovery artifacts' }
    if (-not $orphanRejected -or -not (Test-Path -LiteralPath $orphanTemp) -or -not (Test-Path -LiteralPath $orphanBackup)) {
        throw 'FAIL: orphaned pointer recovery evidence was not preserved and treated as a write blocker.'
    }
    Remove-Item -LiteralPath $orphanTemp,$orphanBackup -Force
    # The successful write after the rejected attempt also proves the writer lock was released on exception.
    $second = Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $next
    if (-not $second.Published -or $second.Generation -ne 2 -or
        $second.RecoveryCleanupPending -ne $false -or
        $second.ActiveReceiptSelectionBlocked -ne $false -or
        $second.RequiresRecoveryBeforeNextUpdate -ne $false -or
        $null -ne $second.RecoveryArtifactPath) {
        throw 'FAIL: pointer advancement after recovery-artifact cleanup did not report a fully completed, selectable state.'
    }

    $active = Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $root
    if (-not $active.Found -or $active.ApplicationTransactionId -ne $transaction.ToString('D') -or
        $active.Generation -ne 2 -or -not $active.ReceiptSemanticVerificationRequired -or
        $active.OwnershipProven -or $active.IsExecutionAuthorized -or
        [Text.Encoding]::UTF8.GetString($active.ReceiptBytes) -ne 'synthetic-verified-receipt-v1') {
        throw 'FAIL: active receipt resolver did not return the authenticated receipt with semantic verification still required.'
    }
    [Array]::Clear($active.ReceiptBytes,0,$active.ReceiptBytes.Length)

    $selectedReceiptBytes = [IO.File]::ReadAllBytes($receiptPath)
    try {
        $selectedReceiptBytes[0] = [byte]($selectedReceiptBytes[0] -bxor 0x01)
        [IO.File]::WriteAllBytes($receiptPath,$selectedReceiptBytes)
    } finally { [Array]::Clear($selectedReceiptBytes,0,$selectedReceiptBytes.Length) }
    $receiptTamperRejected = $false
    try { Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $root | Out-Null }
    catch { $receiptTamperRejected = $_.Exception.Message -match 'digest does not match' }
    if (-not $receiptTamperRejected) { throw 'FAIL: active receipt resolver accepted receipt bytes that differ from the authenticated digest.' }
    [IO.File]::WriteAllBytes($receiptPath,[Text.Encoding]::UTF8.GetBytes('synthetic-verified-receipt-v1'))
    $restoredHash = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
    if ($restoredHash -ne $hash) { throw 'FAIL: active receipt test fixture could not be restored exactly.' }

    $tampered = [IO.File]::ReadAllBytes($pointerPath)
    $tampered[0] = [byte]($tampered[0] -bxor 0xFF)
    [IO.File]::WriteAllBytes($pointerPath,$tampered)
    [Array]::Clear($tampered,0,$tampered.Length)
    $tamperBefore = [IO.File]::ReadAllBytes($pointerPath)
    $tamperRejected = $false
    try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $next | Out-Null }
    catch { $tamperRejected = $true }
    $tamperAfter = [IO.File]::ReadAllBytes($pointerPath)
    try {
        if (-not $tamperRejected) { throw 'FAIL: tampered active pointer was accepted.' }
        if ([Convert]::ToBase64String($tamperBefore) -cne [Convert]::ToBase64String($tamperAfter)) {
            throw 'FAIL: rejected tampered pointer was modified by the writer.'
        }
    } finally {
        [Array]::Clear($tamperBefore,0,$tamperBefore.Length)
        [Array]::Clear($tamperAfter,0,$tamperAfter.Length)
    }

    $identityMismatchRejected = $false
    $mismatchedPayload = [pscustomobject]@{
        SchemaVersion=1
        ReceiptRelativePath=$transaction.ToString('D') + '/receipt.bin'
        ReceiptSha256=$hash
        ApplicationTransactionId=([guid]::NewGuid()).ToString('D')
        ReleaseId=$release.ToString('D')
        Generation=3
    }
    try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $mismatchedPayload | Out-Null }
    catch { $identityMismatchRejected = $_.Exception.Message -match 'identity or schema is invalid' }
    if (-not $identityMismatchRejected) { throw 'FAIL: pointer transaction identity mismatch was accepted.' }

    $traversalRejected = $false
    try { New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath '../receipt.bin' -ReceiptSha256 $hash -ApplicationTransactionId $transaction -ReleaseId $release -Generation 3 | Out-Null }
    catch { $traversalRejected = $true }
    if (-not $traversalRejected) { throw 'FAIL: path traversal was accepted.' }

    $digestRejected = $false
    $bad = New-MBApplicationReceiptIndexPointerPayload -ReceiptRelativePath ($transaction.ToString('D') + '/receipt.bin') -ReceiptSha256 ('0' * 64) -ApplicationTransactionId $transaction -ReleaseId $release -Generation 3
    try { Write-MBApplicationReceiptIndexPointer -StoreRoot $root -Payload $bad | Out-Null }
    catch { $digestRejected = $_.Exception.Message -match 'digest does not match' }
    if (-not $digestRejected) { throw 'FAIL: receipt digest mismatch was accepted.' }

    if (-not $active.ReceiptPath.StartsWith((Get-MBApplicationReceiptIndexCanonicalPath -Path $root) + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'FAIL: active receipt resolver returned a path outside the dedicated ApplicationReceipts store.'
    }
    foreach ($path in $legacyArtifacts) {
        $afterHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($afterHash -ne $legacyArtifactHashes[$path]) { throw "FAIL: legacy receipt or transaction artifact was modified: $path" }
    }
    $legacyAclAfter = Get-Acl -LiteralPath $legacyRoot
    $legacyInstallAclAfter = Get-Acl -LiteralPath $legacyInstallRoot
    if ($legacyAclBefore.AreAccessRulesProtected -ne $legacyAclAfter.AreAccessRulesProtected -or
        $legacyAclBefore.Access.Count -ne $legacyAclAfter.Access.Count -or
        $legacyInstallAclBefore.AreAccessRulesProtected -ne $legacyInstallAclAfter.AreAccessRulesProtected -or
        $legacyInstallAclBefore.Access.Count -ne $legacyInstallAclAfter.Access.Count) {
        throw 'FAIL: coexistence operations changed a legacy receipt directory ACL.'
    }

    Write-Host 'PASS: authenticated active selection, no implicit selection, legacy APO/application receipt and transaction preservation, dedicated-store isolation, DPAPI, digest binding, monotonic generation, atomic replacement, writer serialization, tamper rejection, and traversal rejection.'
} finally {
    if (Test-Path -LiteralPath $testBase) { Remove-Item -LiteralPath $testBase -Recurse -Force -ErrorAction SilentlyContinue }
}
