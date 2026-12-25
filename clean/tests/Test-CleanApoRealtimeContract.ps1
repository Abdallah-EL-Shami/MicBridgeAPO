$ErrorActionPreference = 'Stop'

$sourcePath = Join-Path $PSScriptRoot '..\src\apo\micbridge_apo.cpp'
$source = [System.IO.File]::ReadAllText((Resolve-Path $sourcePath))
$signature = 'STDMETHOD_\(void,\s*APOProcess\)\s*\(UINT32\s+nIn'
$match = [regex]::Match($source, $signature)
if (-not $match.Success) { throw 'APOProcess signature was not found.' }
$openBrace = $source.IndexOf('{', $match.Index)
if ($openBrace -lt 0) { throw 'APOProcess opening brace was not found.' }
$depth = 0
$closeBrace = -1
for ($i = $openBrace; $i -lt $source.Length; $i++) {
    if ($source[$i] -eq '{') { $depth++ }
    elseif ($source[$i] -eq '}') {
        $depth--
        if ($depth -eq 0) { $closeBrace = $i; break }
    }
}
if ($closeBrace -lt 0) { throw 'Could not find the matching APOProcess closing brace.' }
$body = $source.Substring($match.Index, $closeBrace - $match.Index + 1)
$forbidden = @(
    @{ Name = 'file/diagnostic logging'; Pattern = '\bLog\s*\(' },
    @{ Name = 'kernel event signaling'; Pattern = '\bSetEvent\s*\(' },
    @{ Name = 'blocking waits'; Pattern = '\bWaitForSingleObject\s*\(' },
    @{ Name = 'sleep'; Pattern = '\bSleep\s*\(' },
    @{ Name = 'thread creation'; Pattern = '\bCreateThread\s*\(' },
    @{ Name = 'event creation'; Pattern = '\bCreateEvent(?:W|A)?\s*\(' },
    @{ Name = 'COM task allocation'; Pattern = '\bCoTaskMemAlloc\s*\(' },
    @{ Name = 'dynamic allocation'; Pattern = '\bnew\s+' },
    @{ Name = 'container growth'; Pattern = '\.(?:assign|resize|push_back|emplace_back)\s*\(' },
    @{ Name = 'critical section'; Pattern = '\b(?:EnterCriticalSection|LeaveCriticalSection)\s*\(' },
    @{ Name = 'standard mutex'; Pattern = '\bstd::(?:mutex|lock_guard|unique_lock)\b' }
)
foreach ($rule in $forbidden) {
    if ([regex]::IsMatch($body, $rule.Pattern)) {
        throw "APOProcess real-time contract violation: $($rule.Name)."
    }
}
if ($source -notmatch 'm_wetProcessCalls\.fetch_add\(1,\s*std::memory_order_relaxed\)' -or
    $source -notmatch 'm_wetProcessCalls\.load\(std::memory_order_relaxed\)' -or
    $source -notmatch 'wetProcessing\s*=\s*wetCalls\s*>\s*m_lastStatusWetProcessCalls') {
    throw 'Runtime processing status must be based on recent wet-frame application, tracked with RT-safe atomic counters.'
}
$startBridgeMatch = [regex]::Match($source, '(?s)void\s+StartBridge\s*\(\)\s*\{(.*?)\n\s*\}\s*\n\s*void\s+StopBridge')
if (-not $startBridgeMatch.Success -or
    $startBridgeMatch.Groups[1].Value -notmatch 'm_wetProcessCalls\.store\(0,\s*std::memory_order_relaxed\)' -or
    $startBridgeMatch.Groups[1].Value -notmatch 'm_lastStatusWetProcessCalls\s*=\s*0\s*;') {
    throw 'Restarting the bridge must reset both the wet-processing counter and its status comparison baseline.'
}
foreach ($required in @('m_processCalls', 'm_sendRing.push', 'm_blender.Process')) {
    if (-not $body.Contains($required)) { throw "Expected APOProcess operation is missing: $required" }
}
$sendLoopSignature = [regex]::Match($source, 'void\s+SendLoop\s*\(\)')
if (-not $sendLoopSignature.Success) { throw 'SendLoop signature was not found for bypass contract validation.' }
$sendLoopOpen = $source.IndexOf('{', $sendLoopSignature.Index)
if ($sendLoopOpen -lt 0) { throw 'SendLoop opening brace was not found.' }
$sendLoopDepth = 0
$sendLoopClose = -1
for ($i = $sendLoopOpen; $i -lt $source.Length; $i++) {
    if ($source[$i] -eq '{') { $sendLoopDepth++ }
    elseif ($source[$i] -eq '}') {
        $sendLoopDepth--
        if ($sendLoopDepth -eq 0) { $sendLoopClose = $i; break }
    }
}
if ($sendLoopClose -lt 0) { throw 'SendLoop closing brace was not found.' }
$sendLoop = $source.Substring($sendLoopOpen, $sendLoopClose - $sendLoopOpen + 1)
$dropPending = $sendLoop.IndexOf('if (!m_userEnabled.load(std::memory_order_acquire) ||', [StringComparison]::Ordinal)
$pendingSkip = $sendLoop.IndexOf('m_sendRing.skip(pending)', [StringComparison]::Ordinal)
$popChunk = $sendLoop.IndexOf('m_sendRing.pop(samples, n)', [StringComparison]::Ordinal)
$raceCheck = $sendLoop.IndexOf('if (!m_userEnabled.load(std::memory_order_acquire) ||', $dropPending + 1, [StringComparison]::Ordinal)
$sendPacket = $sendLoop.IndexOf('sendto(s,', [StringComparison]::Ordinal)
if ($dropPending -lt 0 -or $pendingSkip -le $dropPending -or
    $popChunk -le $pendingSkip -or $raceCheck -le $popChunk -or $sendPacket -le $raceCheck -or
    $sendLoop -notmatch 'm_userEnabled\.load\(std::memory_order_acquire\)\s*\|\|\s*!m_endpointEnabled\.load') {
    throw "Global and per-endpoint bypass send contract order invalid: drop=$dropPending skip=$pendingSkip pop=$popChunk race=$raceCheck send=$sendPacket"
}

# Global Bypass must be one shared control path from the UI through every APO instance.
$bridgeReadyMatch = [regex]::Match($body, '(?s)const bool bridgeReady\s*=\s*(.*?);')
if (-not $bridgeReadyMatch.Success -or
    $bridgeReadyMatch.Groups[1].Value -notmatch 'm_active\.load' -or
    $bridgeReadyMatch.Groups[1].Value -notmatch 'm_userEnabled\.load' -or
    $bridgeReadyMatch.Groups[1].Value -notmatch 'm_endpointEnabled\.load') {
    throw 'APOProcess must gate bridge processing on runtime availability, global enablement, and the endpoint preference.'
}
$sendGateIndex = $body.IndexOf('if (bridgeReady)', [StringComparison]::Ordinal)
$sendPushIndex = $body.IndexOf('m_sendRing.push', [StringComparison]::Ordinal)
$wetProcessIndex = $body.IndexOf('m_blender.Process', [StringComparison]::Ordinal)
$wetCall = [regex]::Match($body, 'm_blender\.Process\(outb,\s*frames,\s*ch,\s*m_recvRing,\s*bridgeReady,\s*inb\)')
if ($body.Contains('if (!bridgeReady)') -or $sendGateIndex -lt 0 -or
    $sendPushIndex -le $sendGateIndex -or $wetProcessIndex -le $sendPushIndex -or
    -not $wetCall.Success) {
    throw 'APOProcess must gate only microphone transmission while always calling Blender with the combined global/endpoint wet permission.'
}

$startBridge = [regex]::Match($source, '(?s)void\s+StartBridge\s*\(\)\s*\{(.*?)\n\s*\}\s*\n\s*void\s+StopBridge')
if (-not $startBridge.Success -or
    $startBridge.Groups[1].Value -notmatch 'DataPath\(controlPath,\s*MAX_PATH,\s*L"control\.ini"\)' -or
    $startBridge.Groups[1].Value -notmatch 'GetPrivateProfileIntW\(L"Control",\s*L"Enabled",\s*1,\s*controlPath\)') {
    throw 'Each APO instance must initialize its global bypass state from ProgramData\MicBridgeAPO\control.ini.'
}
$recvLoopSignature = [regex]::Match($source, 'void\s+RecvLoop\s*\(\)')
if (-not $recvLoopSignature.Success) { throw 'RecvLoop signature was not found.' }
$recvLoopOpen = $source.IndexOf('{', $recvLoopSignature.Index)
if ($recvLoopOpen -lt 0) { throw 'RecvLoop opening brace was not found.' }
$recvLoopDepth = 0
$recvLoopClose = -1
for ($i = $recvLoopOpen; $i -lt $source.Length; $i++) {
    if ($source[$i] -eq '{') { $recvLoopDepth++ }
    elseif ($source[$i] -eq '}') {
        $recvLoopDepth--
        if ($recvLoopDepth -eq 0) { $recvLoopClose = $i; break }
    }
}
if ($recvLoopClose -lt 0) { throw 'RecvLoop closing brace was not found.' }
$recvLoopBody = $source.Substring($recvLoopOpen, $recvLoopClose - $recvLoopOpen + 1)
if ($recvLoopBody -notmatch 'nextControlPoll' -or
    $recvLoopBody -notmatch 'now\s*\+\s*250' -or
    $recvLoopBody -notmatch 'm_userEnabled\.exchange\(requestedEnabled' -or
    $recvLoopBody -notmatch 'ReadEndpointProcessingEnabled' -or
    $recvLoopBody -notmatch 'm_endpointEnabled\.exchange' -or
    $recvLoopBody -notmatch 'm_resetRecvRequested\.store\(true' -or
    $recvLoopBody -notmatch 'm_endpointEnabled\.load\(std::memory_order_acquire\)\)\s*continue') {
    throw 'Every APO instance must poll both independent switches and refresh processing state without detach/restart.'
}
$controlChange = [regex]::Match($recvLoopBody, '(?s)if\s*\(previousEnabled\s*!=\s*requestedEnabled.*?\)\s*\{(.*?)\n\s*\}')
if (-not $controlChange.Success -or
    $controlChange.Groups[1].Value -match 'm_resetProcessRequested\.store') {
    throw 'A user bypass toggle must not reset Blender gain; it must allow the realtime crossfade to complete.'
}
if ($source -notmatch 'globalEnabled=%d' -or $source -notmatch 'endpointEnabled=%d' -or
    $source -notmatch '(?s)const char\* state\s*=.*?!userEnabled\s*\|\|\s*!endpointEnabled.*?"BYPASS"') {
    throw 'Runtime status must publish both independent switches and BYPASS when either one is disabled.'
}

Write-Host 'APOProcess real-time static contract: PASS (no known blocking, logging, event, or allocation calls).'
