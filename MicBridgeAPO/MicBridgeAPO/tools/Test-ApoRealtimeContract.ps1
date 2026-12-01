$ErrorActionPreference = 'Stop'

$sourcePath = Join-Path $PSScriptRoot '..\src\MicBridgeAPO.cpp'
$source = [System.IO.File]::ReadAllText((Resolve-Path $sourcePath))
$signature = 'STDMETHOD_\(void,\s*APOProcess\)\s*\(UINT32\s+nIn'
$match = [regex]::Match($source, $signature)
if (-not $match.Success) { throw 'APOProcess signature was not found.' }
$tail = $source.Substring($match.Index)
$endMatch = [regex]::Match($tail, '\\r?\\n[ \\t]*}[ \\t]*\\r?\\n[ \\t]*private\\s*:')
if (-not $endMatch.Success) { throw 'Could not isolate the APOProcess body safely.' }
$body = $tail.Substring(0, $endMatch.Index + $endMatch.Length)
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
foreach ($required in @('m_processCalls', 'm_sendRing.push', 'm_blender.Process')) {
    if (-not $body.Contains($required)) { throw "Expected APOProcess operation is missing: $required" }
}
Write-Host 'APOProcess real-time static contract: PASS (no known blocking, logging, event, or allocation calls).'
