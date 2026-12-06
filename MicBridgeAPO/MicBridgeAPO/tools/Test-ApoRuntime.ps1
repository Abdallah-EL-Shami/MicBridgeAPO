# Read-only target-machine integration probe for MicBridgeAPO.
[CmdletBinding()]
param(
    [string]$EndpointId = '{cf9ccd95-754b-4c27-a433-54265883928a}',
    [ValidateRange(15,300)][int]$DurationSeconds = 60
)
$ErrorActionPreference = 'Stop'
$clsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$dataDir = Join-Path $env:ProgramData 'MicBridgeAPO'
$logPath = Join-Path $dataDir 'MicBridge.log'
$outPath = Join-Path $dataDir ("RuntimeTest-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
# Accept either the registry endpoint GUID or the canonical IMMDevice endpoint ID.
$requestedEndpointId = $EndpointId
$registryEndpointId = $EndpointId
$canonicalEndpointMatch = [regex]::Match($EndpointId,'^\{0\.0\.1\.[0-9A-Fa-f]{8}\}\.\{(?<guid>[0-9A-Fa-f-]{36})\}
$fxSub = "$capSub\FxProperties"

function Read-RegValue([string]$sub, [string]$name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub)
    if (-not $key) { return '<key missing>' }
    try {
        if ($key.GetValueNames() -notcontains $name) { return '<value absent>' }
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($value -is [array]) { return ($value -join '; ') }
        return [string]$value
    } finally { $key.Close() }
}
function Get-ApoModules {
    $found = @()
    foreach ($p in @(Get-Process -Name audiodg -ErrorAction SilentlyContinue)) {
        try {
            foreach ($m in $p.Modules) {
                if ($m.ModuleName -ieq 'MicBridgeAPO.dll') {
                    $found += [pscustomobject]@{ Pid=$p.Id; Path=$m.FileName }
                }
            }
        } catch {}
    }
    return $found
}
function Read-StatusSnapshot {
    $values = @{}
    try {
        if (-not (Test-Path -LiteralPath (Join-Path $dataDir 'status.txt') -PathType Leaf)) { return $values }
        foreach ($line in (Get-Content -LiteralPath (Join-Path $dataDir 'status.txt') -ErrorAction Stop)) {
            $parts = $line -split '=', 2
            if ($parts.Count -eq 2) { $values[$parts[0].Trim()] = $parts[1].Trim() }
        }
    } catch {}
    return $values
}
function Write-Report([string]$Path, [string[]]$Lines) {
    $Lines | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Get-Udp58710Owners {
    $owners = @()
    try {
        foreach ($endpoint in @(Get-NetUDPEndpoint -LocalPort 58710 -ErrorAction Stop)) {
            $process = Get-Process -Id $endpoint.OwningProcess -ErrorAction SilentlyContinue
            $owners += [pscustomobject]@{
                Address = $endpoint.LocalAddress
                Port = $endpoint.LocalPort
                PID = $endpoint.OwningProcess
                Process = if ($process) { $process.ProcessName } else { '<exited>' }
            }
        }
    } catch {}
    return $owners
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("MicBridgeAPO read-only runtime probe")
$lines.Add("Started: $(Get-Date -Format o)")
$os = Get-CimInstance Win32_OperatingSystem
$lines.Add("OS: $($os.Caption) $($os.Version)")
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$audiodgOwners = @(); $cantabileOwners = @()
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='audiodg.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $audiodgOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='Cantabile.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $cantabileOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
$lines.Add("CurrentUser: $currentUser")
$lines.Add("AudioDG Owners: $($audiodgOwners -join '; ')")
$lines.Add("Cantabile Owners: $($cantabileOwners -join '; ')")
$lines.Add("Requested EndpointId: $requestedEndpointId")
$lines.Add("Registry EndpointId: $registryEndpointId")
$lines.Add("DeviceState: $(Read-RegValue $capSub 'DeviceState')")
$lines.Add("Legacy EFX CLSID: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},7')")
$lines.Add("Composite EFX CLSIDs: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},15')")
$lines.Add("FX Association: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},0')")
$lines.Add("COM DLL: $(Read-RegValue "SOFTWARE\Classes\CLSID\$clsid\InprocServer32" '')")
$lines.Add("AudioEngine FriendlyName: $(Read-RegValue "SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" 'FriendlyName')")
$initialModules = @(Get-ApoModules)
$lines.Add("Initial audiodg modules: $($initialModules.Count)")
$before = if (Test-Path -LiteralPath $logPath) { (Get-Content -LiteralPath $logPath -Tail 400) } else { @() }
$udpOwnersBefore = @(Get-Udp58710Owners)
$lines.Add("UDP/58710 owners before capture: $($udpOwnersBefore.Count)")
foreach ($owner in $udpOwnersBefore) { $lines.Add(("UDP before: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$lines.Add("Log file present before test: $(Test-Path -LiteralPath $logPath)")
Write-Report $outPath $lines.ToArray()

Write-Host "Test log: $outPath"
Write-Host "Press Enter, start a real AT2040USB recording in your audio application, then stop recording before the duration ends."
[void](Read-Host 'Press Enter when ready')
$moduleSamples = New-Object System.Collections.Generic.List[string]
$statusSamples = New-Object System.Collections.Generic.List[object]
$deadline = (Get-Date).AddSeconds($DurationSeconds)
while ((Get-Date) -lt $deadline) {
    foreach ($m in @(Get-ApoModules)) { $moduleSamples.Add("PID=$($m.Pid) PATH=$($m.Path)") }
    $status = Read-StatusSnapshot
    if ($status.Count -gt 0) {
        $statusSamples.Add([pscustomobject]@{
            Ts = [string]$status['ts']; State = [string]$status['state']
            EndpointId = [string]$status['endpointId']; Wet = [string]$status['wet']
            Connected = [string]$status['connected']; RxAgeMs = [string]$status['rxAgeMs']
            Tx = [string]$status['tx']; Rx = [string]$status['rx']
            ProcessFrames = [string]$status['processFrames']
        })
    }
    Start-Sleep -Milliseconds 200
}
$after = if (Test-Path -LiteralPath $logPath) { @(Get-Content -LiteralPath $logPath -Tail 800) } else { @() }
$udpOwnersAfter = @(Get-Udp58710Owners)
$newLog = @()
if ($after.Count -gt 0) {
    $beforeSet = @{}
    foreach ($line in $before) { $beforeSet[$line] = $true }
    foreach ($line in $after) { if (-not $beforeSet.ContainsKey($line)) { $newLog += $line } }
}
$historicalLog = @($before | Where-Object {
    $_ -match 'DllGetClassObject entry|ClassFactory::CreateInstance|NonDelegatingQueryInterface|Initialize (succeeded|rejected)|Is(Input|Output)FormatSupported (accepted|rejected)|LockForProcess (entered|succeeded|rejected)|APOProcess summary|Started: rate=|Stopped: tx='
})
$historicalLog = @($historicalLog | Select-Object -Last 80)
$stoppedLine = @($newLog | Where-Object { $_ -match 'Stopped: tx=\d+ rx=\d+' } | Select-Object -Last 1)
$txPackets = 0; $rxPackets = 0; $sendRingDrops = 0; $recvRingDrops = 0
if ($stoppedLine.Count -gt 0 -and $stoppedLine[0] -match 'Stopped: tx=(\d+) rx=(\d+)') {
    $txPackets = [int]$Matches[1]
    $rxPackets = [int]$Matches[2]
    if ($stoppedLine[0] -match 'sendRingDrops=(\d+) recvRingDrops=(\d+)') {
        $sendRingDrops = [int64]$Matches[1]
        $recvRingDrops = [int64]$Matches[2]
    }
}
$qiResults = @($newLog | Where-Object {
    $_ -match 'MicBridgeAPO::NonDelegatingQueryInterface iid=.* hr=0x[0-9A-Fa-f]{8}'
})
$qiSuccesses = @($qiResults | Where-Object { $_ -match 'hr=0x00000000$' })
$qiFailures = @($qiResults | Where-Object { $_ -match 'hr=0x(?!00000000)[0-9A-Fa-f]{8}$' })
$createInstanceSuccess = [bool]($newLog -match 'ClassFactory::CreateInstance nondelegating QI hr=0x00000000')
$initializeSuccess = [bool]($newLog -match 'Initialize succeeded')
$formatAcceptedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported accepted hr=0x00000000' })
$formatRejectedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported rejected hr=0x[0-9A-Fa-f]{8}' })
$lockSuccess = [bool]($newLog -match 'LockForProcess succeeded')
$processSummary = @($newLog | Where-Object { $_ -match 'APOProcess summary: calls=\d+ frames=\d+' } | Select-Object -Last 1)
$processCalls = 0; $processFrames = 0
if ($processSummary.Count -gt 0 -and $processSummary[0] -match 'calls=(\d+) frames=(\d+)') {
    $processCalls = [int64]$Matches[1]
    $processFrames = [int64]$Matches[2]
}
$latestStatus = if ($statusSamples.Count -gt 0) { $statusSamples[$statusSamples.Count - 1] } else { $null }
$statusProcessingObserved = [bool](@($statusSamples | Where-Object { $_.State -eq 'PROCESSING' -or $_.Wet -eq '1' }).Count -gt 0)
$statusConnectedObserved = [bool](@($statusSamples | Where-Object { $_.Connected -eq '1' }).Count -gt 0)
$statusFreshObserved = [bool](@($statusSamples | Where-Object { $_.Ts -match '^\d+
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("Status samples: $($statusSamples.Count)")
if ($latestStatus) {
    $report.Add("Latest status: state=$($latestStatus.State) endpointId=$($latestStatus.EndpointId) wet=$($latestStatus.Wet) connected=$($latestStatus.Connected) rxAgeMs=$($latestStatus.RxAgeMs) tx=$($latestStatus.Tx) rx=$($latestStatus.Rx) processFrames=$($latestStatus.ProcessFrames)")
}
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host ("Status samples: {0} | Processing observed: {1} | Connected observed: {2} | Endpoint match: {3}" -f $statusSamples.Count,$statusProcessingObserved,$statusConnectedObserved,$statusEndpointMatches)
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
)
if ($canonicalEndpointMatch.Success) { $registryEndpointId = '{' + $canonicalEndpointMatch.Groups['guid'].Value + '}' }
$capSub = "SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$registryEndpointId"
$fxSub = "$capSub\FxProperties"

function Read-RegValue([string]$sub, [string]$name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub)
    if (-not $key) { return '<key missing>' }
    try {
        if ($key.GetValueNames() -notcontains $name) { return '<value absent>' }
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($value -is [array]) { return ($value -join '; ') }
        return [string]$value
    } finally { $key.Close() }
}
function Get-ApoModules {
    $found = @()
    foreach ($p in @(Get-Process -Name audiodg -ErrorAction SilentlyContinue)) {
        try {
            foreach ($m in $p.Modules) {
                if ($m.ModuleName -ieq 'MicBridgeAPO.dll') {
                    $found += [pscustomobject]@{ Pid=$p.Id; Path=$m.FileName }
                }
            }
        } catch {}
    }
    return $found
}
function Write-Report([string]$Path, [string[]]$Lines) {
    $Lines | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Get-Udp58710Owners {
    $owners = @()
    try {
        foreach ($endpoint in @(Get-NetUDPEndpoint -LocalPort 58710 -ErrorAction Stop)) {
            $process = Get-Process -Id $endpoint.OwningProcess -ErrorAction SilentlyContinue
            $owners += [pscustomobject]@{
                Address = $endpoint.LocalAddress
                Port = $endpoint.LocalPort
                PID = $endpoint.OwningProcess
                Process = if ($process) { $process.ProcessName } else { '<exited>' }
            }
        }
    } catch {}
    return $owners
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("MicBridgeAPO read-only runtime probe")
$lines.Add("Started: $(Get-Date -Format o)")
$os = Get-CimInstance Win32_OperatingSystem
$lines.Add("OS: $($os.Caption) $($os.Version)")
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$audiodgOwners = @(); $cantabileOwners = @()
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='audiodg.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $audiodgOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='Cantabile.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $cantabileOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
$lines.Add("CurrentUser: $currentUser")
$lines.Add("AudioDG Owners: $($audiodgOwners -join '; ')")
$lines.Add("Cantabile Owners: $($cantabileOwners -join '; ')")
$lines.Add("EndpointId: $EndpointId")
$lines.Add("DeviceState: $(Read-RegValue $capSub 'DeviceState')")
$lines.Add("Legacy EFX CLSID: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},7')")
$lines.Add("Composite EFX CLSIDs: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},15')")
$lines.Add("FX Association: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},0')")
$lines.Add("COM DLL: $(Read-RegValue "SOFTWARE\Classes\CLSID\$clsid\InprocServer32" '')")
$lines.Add("AudioEngine FriendlyName: $(Read-RegValue "SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" 'FriendlyName')")
$initialModules = @(Get-ApoModules)
$lines.Add("Initial audiodg modules: $($initialModules.Count)")
$before = if (Test-Path -LiteralPath $logPath) { (Get-Content -LiteralPath $logPath -Tail 400) } else { @() }
$udpOwnersBefore = @(Get-Udp58710Owners)
$lines.Add("UDP/58710 owners before capture: $($udpOwnersBefore.Count)")
foreach ($owner in $udpOwnersBefore) { $lines.Add(("UDP before: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$lines.Add("Log file present before test: $(Test-Path -LiteralPath $logPath)")
Write-Report $outPath $lines.ToArray()

Write-Host "Test log: $outPath"
Write-Host "Press Enter, start a real AT2040USB recording in your audio application, then stop recording before the duration ends."
[void](Read-Host 'Press Enter when ready')
$moduleSamples = New-Object System.Collections.Generic.List[string]
$deadline = (Get-Date).AddSeconds($DurationSeconds)
while ((Get-Date) -lt $deadline) {
    foreach ($m in @(Get-ApoModules)) { $moduleSamples.Add("PID=$($m.Pid) PATH=$($m.Path)") }
    Start-Sleep -Seconds 1
}
$after = if (Test-Path -LiteralPath $logPath) { @(Get-Content -LiteralPath $logPath -Tail 800) } else { @() }
$udpOwnersAfter = @(Get-Udp58710Owners)
$newLog = @()
if ($after.Count -gt 0) {
    $beforeSet = @{}
    foreach ($line in $before) { $beforeSet[$line] = $true }
    foreach ($line in $after) { if (-not $beforeSet.ContainsKey($line)) { $newLog += $line } }
}
$historicalLog = @($before | Where-Object {
    $_ -match 'DllGetClassObject entry|ClassFactory::CreateInstance|NonDelegatingQueryInterface|Initialize (succeeded|rejected)|Is(Input|Output)FormatSupported (accepted|rejected)|LockForProcess (entered|succeeded|rejected)|APOProcess summary|Started: rate=|Stopped: tx='
})
$historicalLog = @($historicalLog | Select-Object -Last 80)
$stoppedLine = @($newLog | Where-Object { $_ -match 'Stopped: tx=\d+ rx=\d+' } | Select-Object -Last 1)
$txPackets = 0; $rxPackets = 0; $sendRingDrops = 0; $recvRingDrops = 0
if ($stoppedLine.Count -gt 0 -and $stoppedLine[0] -match 'Stopped: tx=(\d+) rx=(\d+)') {
    $txPackets = [int]$Matches[1]
    $rxPackets = [int]$Matches[2]
    if ($stoppedLine[0] -match 'sendRingDrops=(\d+) recvRingDrops=(\d+)') {
        $sendRingDrops = [int64]$Matches[1]
        $recvRingDrops = [int64]$Matches[2]
    }
}
$qiResults = @($newLog | Where-Object {
    $_ -match 'MicBridgeAPO::NonDelegatingQueryInterface iid=.* hr=0x[0-9A-Fa-f]{8}'
})
$qiSuccesses = @($qiResults | Where-Object { $_ -match 'hr=0x00000000$' })
$qiFailures = @($qiResults | Where-Object { $_ -match 'hr=0x(?!00000000)[0-9A-Fa-f]{8}$' })
$createInstanceSuccess = [bool]($newLog -match 'ClassFactory::CreateInstance nondelegating QI hr=0x00000000')
$initializeSuccess = [bool]($newLog -match 'Initialize succeeded')
$formatAcceptedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported accepted hr=0x00000000' })
$formatRejectedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported rejected hr=0x[0-9A-Fa-f]{8}' })
$lockSuccess = [bool]($newLog -match 'LockForProcess succeeded')
$processSummary = @($newLog | Where-Object { $_ -match 'APOProcess summary: calls=\d+ frames=\d+' } | Select-Object -Last 1)
$processCalls = 0; $processFrames = 0
if ($processSummary.Count -gt 0 -and $processSummary[0] -match 'calls=(\d+) frames=(\d+)') {
    $processCalls = [int64]$Matches[1]
    $processFrames = [int64]$Matches[2]
}
$checks = [ordered]@{
    DllGetClassObject = [bool]($newLog -match 'DllGetClassObject entry')
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
 -and [int64]$_.Ts -gt 0 }).Count -gt 0)
$statusEndpointMatches = $false
if ($latestStatus -and $latestStatus.EndpointId -and $latestStatus.EndpointId -ne 'UNAVAILABLE') {
    $guidMatch = [regex]::Match($registryEndpointId,'\{(?<guid>[0-9A-Fa-f-]{36})\}
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
)
if ($canonicalEndpointMatch.Success) { $registryEndpointId = '{' + $canonicalEndpointMatch.Groups['guid'].Value + '}' }
$capSub = "SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$registryEndpointId"
$fxSub = "$capSub\FxProperties"

function Read-RegValue([string]$sub, [string]$name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub)
    if (-not $key) { return '<key missing>' }
    try {
        if ($key.GetValueNames() -notcontains $name) { return '<value absent>' }
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($value -is [array]) { return ($value -join '; ') }
        return [string]$value
    } finally { $key.Close() }
}
function Get-ApoModules {
    $found = @()
    foreach ($p in @(Get-Process -Name audiodg -ErrorAction SilentlyContinue)) {
        try {
            foreach ($m in $p.Modules) {
                if ($m.ModuleName -ieq 'MicBridgeAPO.dll') {
                    $found += [pscustomobject]@{ Pid=$p.Id; Path=$m.FileName }
                }
            }
        } catch {}
    }
    return $found
}
function Write-Report([string]$Path, [string[]]$Lines) {
    $Lines | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Get-Udp58710Owners {
    $owners = @()
    try {
        foreach ($endpoint in @(Get-NetUDPEndpoint -LocalPort 58710 -ErrorAction Stop)) {
            $process = Get-Process -Id $endpoint.OwningProcess -ErrorAction SilentlyContinue
            $owners += [pscustomobject]@{
                Address = $endpoint.LocalAddress
                Port = $endpoint.LocalPort
                PID = $endpoint.OwningProcess
                Process = if ($process) { $process.ProcessName } else { '<exited>' }
            }
        }
    } catch {}
    return $owners
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("MicBridgeAPO read-only runtime probe")
$lines.Add("Started: $(Get-Date -Format o)")
$os = Get-CimInstance Win32_OperatingSystem
$lines.Add("OS: $($os.Caption) $($os.Version)")
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$audiodgOwners = @(); $cantabileOwners = @()
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='audiodg.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $audiodgOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='Cantabile.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $cantabileOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
$lines.Add("CurrentUser: $currentUser")
$lines.Add("AudioDG Owners: $($audiodgOwners -join '; ')")
$lines.Add("Cantabile Owners: $($cantabileOwners -join '; ')")
$lines.Add("EndpointId: $EndpointId")
$lines.Add("DeviceState: $(Read-RegValue $capSub 'DeviceState')")
$lines.Add("Legacy EFX CLSID: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},7')")
$lines.Add("Composite EFX CLSIDs: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},15')")
$lines.Add("FX Association: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},0')")
$lines.Add("COM DLL: $(Read-RegValue "SOFTWARE\Classes\CLSID\$clsid\InprocServer32" '')")
$lines.Add("AudioEngine FriendlyName: $(Read-RegValue "SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" 'FriendlyName')")
$initialModules = @(Get-ApoModules)
$lines.Add("Initial audiodg modules: $($initialModules.Count)")
$before = if (Test-Path -LiteralPath $logPath) { (Get-Content -LiteralPath $logPath -Tail 400) } else { @() }
$udpOwnersBefore = @(Get-Udp58710Owners)
$lines.Add("UDP/58710 owners before capture: $($udpOwnersBefore.Count)")
foreach ($owner in $udpOwnersBefore) { $lines.Add(("UDP before: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$lines.Add("Log file present before test: $(Test-Path -LiteralPath $logPath)")
Write-Report $outPath $lines.ToArray()

Write-Host "Test log: $outPath"
Write-Host "Press Enter, start a real AT2040USB recording in your audio application, then stop recording before the duration ends."
[void](Read-Host 'Press Enter when ready')
$moduleSamples = New-Object System.Collections.Generic.List[string]
$deadline = (Get-Date).AddSeconds($DurationSeconds)
while ((Get-Date) -lt $deadline) {
    foreach ($m in @(Get-ApoModules)) { $moduleSamples.Add("PID=$($m.Pid) PATH=$($m.Path)") }
    Start-Sleep -Seconds 1
}
$after = if (Test-Path -LiteralPath $logPath) { @(Get-Content -LiteralPath $logPath -Tail 800) } else { @() }
$udpOwnersAfter = @(Get-Udp58710Owners)
$newLog = @()
if ($after.Count -gt 0) {
    $beforeSet = @{}
    foreach ($line in $before) { $beforeSet[$line] = $true }
    foreach ($line in $after) { if (-not $beforeSet.ContainsKey($line)) { $newLog += $line } }
}
$historicalLog = @($before | Where-Object {
    $_ -match 'DllGetClassObject entry|ClassFactory::CreateInstance|NonDelegatingQueryInterface|Initialize (succeeded|rejected)|Is(Input|Output)FormatSupported (accepted|rejected)|LockForProcess (entered|succeeded|rejected)|APOProcess summary|Started: rate=|Stopped: tx='
})
$historicalLog = @($historicalLog | Select-Object -Last 80)
$stoppedLine = @($newLog | Where-Object { $_ -match 'Stopped: tx=\d+ rx=\d+' } | Select-Object -Last 1)
$txPackets = 0; $rxPackets = 0; $sendRingDrops = 0; $recvRingDrops = 0
if ($stoppedLine.Count -gt 0 -and $stoppedLine[0] -match 'Stopped: tx=(\d+) rx=(\d+)') {
    $txPackets = [int]$Matches[1]
    $rxPackets = [int]$Matches[2]
    if ($stoppedLine[0] -match 'sendRingDrops=(\d+) recvRingDrops=(\d+)') {
        $sendRingDrops = [int64]$Matches[1]
        $recvRingDrops = [int64]$Matches[2]
    }
}
$qiResults = @($newLog | Where-Object {
    $_ -match 'MicBridgeAPO::NonDelegatingQueryInterface iid=.* hr=0x[0-9A-Fa-f]{8}'
})
$qiSuccesses = @($qiResults | Where-Object { $_ -match 'hr=0x00000000$' })
$qiFailures = @($qiResults | Where-Object { $_ -match 'hr=0x(?!00000000)[0-9A-Fa-f]{8}$' })
$createInstanceSuccess = [bool]($newLog -match 'ClassFactory::CreateInstance nondelegating QI hr=0x00000000')
$initializeSuccess = [bool]($newLog -match 'Initialize succeeded')
$formatAcceptedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported accepted hr=0x00000000' })
$formatRejectedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported rejected hr=0x[0-9A-Fa-f]{8}' })
$lockSuccess = [bool]($newLog -match 'LockForProcess succeeded')
$processSummary = @($newLog | Where-Object { $_ -match 'APOProcess summary: calls=\d+ frames=\d+' } | Select-Object -Last 1)
$processCalls = 0; $processFrames = 0
if ($processSummary.Count -gt 0 -and $processSummary[0] -match 'calls=(\d+) frames=(\d+)') {
    $processCalls = [int64]$Matches[1]
    $processFrames = [int64]$Matches[2]
}
$checks = [ordered]@{
    DllGetClassObject = [bool]($newLog -match 'DllGetClassObject entry')
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
)
    $statusEndpointMatches = if ($guidMatch.Success) {
        $latestStatus.EndpointId.EndsWith($guidMatch.Groups['guid'].Value + '}',[StringComparison]::OrdinalIgnoreCase)
    } else {
        [string]::Equals($latestStatus.EndpointId,$requestedEndpointId,[StringComparison]::OrdinalIgnoreCase)
    }
}
$checks = [ordered]@{
    StatusSamplesObserved = ($statusSamples.Count -gt 0)
    StatusProcessingObserved = $statusProcessingObserved
    StatusConnectedObserved = $statusConnectedObserved
    StatusEndpointMatchesRequested = $statusEndpointMatches
    StatusHasTimestamp = $statusFreshObserved
    DllGetClassObject = [bool]($newLog -match 'DllGetClassObject entry')
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
)
if ($canonicalEndpointMatch.Success) { $registryEndpointId = '{' + $canonicalEndpointMatch.Groups['guid'].Value + '}' }
$capSub = "SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$registryEndpointId"
$fxSub = "$capSub\FxProperties"

function Read-RegValue([string]$sub, [string]$name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub)
    if (-not $key) { return '<key missing>' }
    try {
        if ($key.GetValueNames() -notcontains $name) { return '<value absent>' }
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($value -is [array]) { return ($value -join '; ') }
        return [string]$value
    } finally { $key.Close() }
}
function Get-ApoModules {
    $found = @()
    foreach ($p in @(Get-Process -Name audiodg -ErrorAction SilentlyContinue)) {
        try {
            foreach ($m in $p.Modules) {
                if ($m.ModuleName -ieq 'MicBridgeAPO.dll') {
                    $found += [pscustomobject]@{ Pid=$p.Id; Path=$m.FileName }
                }
            }
        } catch {}
    }
    return $found
}
function Write-Report([string]$Path, [string[]]$Lines) {
    $Lines | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Get-Udp58710Owners {
    $owners = @()
    try {
        foreach ($endpoint in @(Get-NetUDPEndpoint -LocalPort 58710 -ErrorAction Stop)) {
            $process = Get-Process -Id $endpoint.OwningProcess -ErrorAction SilentlyContinue
            $owners += [pscustomobject]@{
                Address = $endpoint.LocalAddress
                Port = $endpoint.LocalPort
                PID = $endpoint.OwningProcess
                Process = if ($process) { $process.ProcessName } else { '<exited>' }
            }
        }
    } catch {}
    return $owners
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("MicBridgeAPO read-only runtime probe")
$lines.Add("Started: $(Get-Date -Format o)")
$os = Get-CimInstance Win32_OperatingSystem
$lines.Add("OS: $($os.Caption) $($os.Version)")
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$audiodgOwners = @(); $cantabileOwners = @()
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='audiodg.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $audiodgOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='Cantabile.exe'")) {
    try {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) { $cantabileOwners += ("{0}\{1}" -f $owner.Domain, $owner.User) }
    } catch {}
}
$lines.Add("CurrentUser: $currentUser")
$lines.Add("AudioDG Owners: $($audiodgOwners -join '; ')")
$lines.Add("Cantabile Owners: $($cantabileOwners -join '; ')")
$lines.Add("EndpointId: $EndpointId")
$lines.Add("DeviceState: $(Read-RegValue $capSub 'DeviceState')")
$lines.Add("Legacy EFX CLSID: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},7')")
$lines.Add("Composite EFX CLSIDs: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},15')")
$lines.Add("FX Association: $(Read-RegValue $fxSub '{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},0')")
$lines.Add("COM DLL: $(Read-RegValue "SOFTWARE\Classes\CLSID\$clsid\InprocServer32" '')")
$lines.Add("AudioEngine FriendlyName: $(Read-RegValue "SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" 'FriendlyName')")
$initialModules = @(Get-ApoModules)
$lines.Add("Initial audiodg modules: $($initialModules.Count)")
$before = if (Test-Path -LiteralPath $logPath) { (Get-Content -LiteralPath $logPath -Tail 400) } else { @() }
$udpOwnersBefore = @(Get-Udp58710Owners)
$lines.Add("UDP/58710 owners before capture: $($udpOwnersBefore.Count)")
foreach ($owner in $udpOwnersBefore) { $lines.Add(("UDP before: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$lines.Add("Log file present before test: $(Test-Path -LiteralPath $logPath)")
Write-Report $outPath $lines.ToArray()

Write-Host "Test log: $outPath"
Write-Host "Press Enter, start a real AT2040USB recording in your audio application, then stop recording before the duration ends."
[void](Read-Host 'Press Enter when ready')
$moduleSamples = New-Object System.Collections.Generic.List[string]
$deadline = (Get-Date).AddSeconds($DurationSeconds)
while ((Get-Date) -lt $deadline) {
    foreach ($m in @(Get-ApoModules)) { $moduleSamples.Add("PID=$($m.Pid) PATH=$($m.Path)") }
    Start-Sleep -Seconds 1
}
$after = if (Test-Path -LiteralPath $logPath) { @(Get-Content -LiteralPath $logPath -Tail 800) } else { @() }
$udpOwnersAfter = @(Get-Udp58710Owners)
$newLog = @()
if ($after.Count -gt 0) {
    $beforeSet = @{}
    foreach ($line in $before) { $beforeSet[$line] = $true }
    foreach ($line in $after) { if (-not $beforeSet.ContainsKey($line)) { $newLog += $line } }
}
$historicalLog = @($before | Where-Object {
    $_ -match 'DllGetClassObject entry|ClassFactory::CreateInstance|NonDelegatingQueryInterface|Initialize (succeeded|rejected)|Is(Input|Output)FormatSupported (accepted|rejected)|LockForProcess (entered|succeeded|rejected)|APOProcess summary|Started: rate=|Stopped: tx='
})
$historicalLog = @($historicalLog | Select-Object -Last 80)
$stoppedLine = @($newLog | Where-Object { $_ -match 'Stopped: tx=\d+ rx=\d+' } | Select-Object -Last 1)
$txPackets = 0; $rxPackets = 0; $sendRingDrops = 0; $recvRingDrops = 0
if ($stoppedLine.Count -gt 0 -and $stoppedLine[0] -match 'Stopped: tx=(\d+) rx=(\d+)') {
    $txPackets = [int]$Matches[1]
    $rxPackets = [int]$Matches[2]
    if ($stoppedLine[0] -match 'sendRingDrops=(\d+) recvRingDrops=(\d+)') {
        $sendRingDrops = [int64]$Matches[1]
        $recvRingDrops = [int64]$Matches[2]
    }
}
$qiResults = @($newLog | Where-Object {
    $_ -match 'MicBridgeAPO::NonDelegatingQueryInterface iid=.* hr=0x[0-9A-Fa-f]{8}'
})
$qiSuccesses = @($qiResults | Where-Object { $_ -match 'hr=0x00000000$' })
$qiFailures = @($qiResults | Where-Object { $_ -match 'hr=0x(?!00000000)[0-9A-Fa-f]{8}$' })
$createInstanceSuccess = [bool]($newLog -match 'ClassFactory::CreateInstance nondelegating QI hr=0x00000000')
$initializeSuccess = [bool]($newLog -match 'Initialize succeeded')
$formatAcceptedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported accepted hr=0x00000000' })
$formatRejectedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported rejected hr=0x[0-9A-Fa-f]{8}' })
$lockSuccess = [bool]($newLog -match 'LockForProcess succeeded')
$processSummary = @($newLog | Where-Object { $_ -match 'APOProcess summary: calls=\d+ frames=\d+' } | Select-Object -Last 1)
$processCalls = 0; $processFrames = 0
if ($processSummary.Count -gt 0 -and $processSummary[0] -match 'calls=(\d+) frames=(\d+)') {
    $processCalls = [int64]$Matches[1]
    $processFrames = [int64]$Matches[2]
}
$checks = [ordered]@{
    DllGetClassObject = [bool]($newLog -match 'DllGetClassObject entry')
    FactoryCreateInstanceRequested = [bool]($newLog -match 'ClassFactory::CreateInstance requested')
    FactoryCreateInstanceSucceeded = $createInstanceSuccess
    InterfaceQuerySucceeded = ($qiSuccesses.Count -gt 0)
    InterfaceQueryFailures = ($qiFailures.Count -gt 0)
    InitializeSucceeded = $initializeSuccess
    FormatAccepted = ($formatAcceptedLines.Count -gt 0)
    FormatRejected = ($formatRejectedLines.Count -gt 0)
    LockForProcessSucceeded = $lockSuccess
    UdpBridgeStarted = [bool]($newLog -match 'Started: rate=')
    UdpReceiveBindFailed = [bool]($newLog -match 'recv: bind .* failed|recv: SO_REUSEADDR failed')
    ApoProcessSummaryAvailable = ($processSummary.Count -gt 0)
    ApoProcessCallsObserved = ($processCalls -gt 0)
    ApoProcessFramesObserved = ($processFrames -gt 0)
    SentRawPackets = ($txPackets -gt 0)
    ReceivedReaStreamPackets = ($rxPackets -gt 0)
    StoppedSummaryAvailable = ($stoppedLine.Count -gt 0)
    NoRingOverflowDrops = ($stoppedLine.Count -gt 0 -and $sendRingDrops -eq 0 -and $recvRingDrops -eq 0)
    AudiodgSameUser = [bool]($audiodgOwners -contains $currentUser)
    CantabileSameUserAsAudiodg = [bool](@($audiodgOwners | Where-Object { $cantabileOwners -contains $_ }).Count -gt 0)
    SharedUdpPortOwnedByCantabileAndAudioDG = ([bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0))
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
$report.Add("UDP/58710 owners after capture: $($udpOwnersAfter.Count)")
foreach ($owner in $udpOwnersAfter) { $report.Add(("UDP after: {0}:{1} PID={2} Process={3}" -f $owner.Address,$owner.Port,$owner.PID,$owner.Process)) }
$report.Add('Checkpoint scope: Runtime checkpoints below use only log lines newly appended during this capture window; earlier events are reported separately.')
$report.Add("Historical relevant log lines before capture: $($historicalLog.Count) (last 80 maximum)")
$report.Add('--- Historical evidence before test window ---')
foreach ($line in $historicalLog) { $report.Add("HISTORICAL: $line") }
$report.Add('--- Runtime checkpoints (new events during test window only) ---')
foreach ($entry in $checks.GetEnumerator()) { $report.Add(("{0}: {1}" -f $entry.Key, $entry.Value)) }
$report.Add("Interface QI successes: $($qiSuccesses.Count)")
foreach ($line in $qiResults) { $report.Add("QI: $line") }
$report.Add("Accepted format negotiation calls: $($formatAcceptedLines.Count)")
foreach ($line in $formatAcceptedLines) { $report.Add("FORMAT ACCEPT: $line") }
$report.Add("Rejected format negotiation calls: $($formatRejectedLines.Count)")
foreach ($line in $formatRejectedLines) { $report.Add("FORMAT REJECT: $line") }
$report.Add("APOProcess calls: $processCalls")
$report.Add("APOProcess frames: $processFrames")
$report.Add('--- Observed audiodg module samples ---')
foreach ($line in ($moduleSamples | Select-Object -Unique)) { $report.Add($line) }
$report.Add('--- New MicBridge log lines ---')
foreach ($line in $newLog) { $report.Add($line) }
$report | Add-Content -LiteralPath $outPath -Encoding UTF8
$checks.GetEnumerator() | ForEach-Object { Write-Host ("{0,-26} {1}" -f $_.Key, $_.Value) }
Write-Host "Test finished. Report: $outPath"
Write-Host 'This test does not modify the Registry or audio settings. Missing module enumeration alone does not prove the APO was not loaded.'
