# Read-only target-machine integration probe for MicBridgeAPO.
[CmdletBinding()]
param(
    [string]$EndpointId = '',
    [ValidateRange(15,300)][int]$DurationSeconds = 60
)
$ErrorActionPreference = 'Stop'
$clsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$dataDir = Join-Path $env:ProgramData 'MicBridgeAPO'
$logPath = Join-Path $dataDir 'MicBridge.log'
$outPath = Join-Path $dataDir ("RuntimeTest-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$captureRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture'
$capSub = $null
$fxSub = $null
$selectedDeviceName = $null

function Resolve-CaptureEndpoint {
    param([string]$RequestedEndpointId)
    $root = "HKLM:\$captureRoot"
    $items = @()
    foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
        $state = (Get-ItemProperty -LiteralPath $key.PSPath -Name DeviceState -ErrorAction SilentlyContinue).DeviceState
        if ($state -ne 1) { continue }
        $friendlyName = $key.PSChildName
        $propsPath = Join-Path $key.PSPath 'Properties'
        $props = Get-ItemProperty -LiteralPath $propsPath -ErrorAction SilentlyContinue
        if ($props) {
            foreach ($property in $props.PSObject.Properties) {
                if ($property.Name -like 'PS*') { continue }
                if ($property.Name -match 'A45C254E-DF1C-4EFD-8020-67D146A850E0.*14' -and $property.Value -is [string]) {
                    $friendlyName = $property.Value
                    break
                }
            }
        }
        $items += [pscustomobject]@{ Id=$key.PSChildName; Name=$friendlyName }
    }
    if ($RequestedEndpointId) {
        $match = @($items | Where-Object { $_.Id -ieq $RequestedEndpointId.Trim('{}') })
        if ($match.Count -ne 1) { throw 'Requested capture endpoint was not found or is not active.' }
        return $match[0]
    }
    if ($items.Count -eq 0) { throw 'No active Windows capture devices were found.' }
    Write-Host 'Active Windows capture devices:'
    for ($i=0; $i -lt $items.Count; $i++) {
        Write-Host ("[{0}] {1}" -f ($i + 1), $items[$i].Name)
    }
    $answer = Read-Host 'Select the microphone number to test'
    $choice = 0
    if (-not [int]::TryParse($answer, [ref]$choice) -or $choice -lt 1 -or $choice -gt $items.Count) {
        throw 'Invalid device selection. No device settings were changed.'
    }
    return $items[$choice - 1]
}
$selectedEndpoint = Resolve-CaptureEndpoint -RequestedEndpointId $EndpointId
$EndpointId = $selectedEndpoint.Id
$selectedDeviceName = $selectedEndpoint.Name
$capSub = "$captureRoot\$EndpointId"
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
    $statusPath = Join-Path $dataDir 'status.txt'
    try {
        if (-not (Test-Path -LiteralPath $statusPath -PathType Leaf)) { return $values }
        foreach ($line in (Get-Content -LiteralPath $statusPath -ErrorAction Stop)) {
            $parts = $line -split '=', 2
            if ($parts.Count -eq 2) { $values[$parts[0].Trim()] = $parts[1].Trim() }
        }
    } catch {}
    return $values
}

function Get-StatusNumber {
    param([hashtable]$Snapshot, [string]$Name)
    $number = 0.0
    if ($Snapshot.ContainsKey($Name)) {
        [void][double]::TryParse([string]$Snapshot[$Name],
            [Globalization.NumberStyles]::Float,
            [Globalization.CultureInfo]::InvariantCulture,
            [ref]$number)
    }
    return $number
}

function Get-StatusHealth {
    param([hashtable]$Snapshot, [string]$RequestedEndpointId)
    $ageMs = [double]::PositiveInfinity
    $timestampValid = $false
    $fileTime = 0L
    if ($Snapshot.ContainsKey('ts') -and [long]::TryParse([string]$Snapshot['ts'], [ref]$fileTime)) {
        # The APO publishes Windows FILETIME ticks (100 ns since 1601-01-01 UTC).
        $ageMs = ([DateTime]::UtcNow.ToFileTimeUtc() - [double]$fileTime) / 10000.0
        $timestampValid = ($ageMs -ge -1000 -and $ageMs -le 2500)
    }
    $requestedToken = $RequestedEndpointId.Trim('{}')
    $reportedEndpoint = if ($Snapshot.ContainsKey('endpointId')) { [string]$Snapshot['endpointId'] } else { '' }
    $endpointMatches = -not [string]::IsNullOrWhiteSpace($reportedEndpoint) -and
        $reportedEndpoint -ne 'UNAVAILABLE' -and
        $reportedEndpoint.IndexOf($requestedToken, [StringComparison]::OrdinalIgnoreCase) -ge 0
    return [pscustomobject]@{
        TimestampAgeMs = $ageMs
        TimestampFresh = $timestampValid
        EndpointMatches = $endpointMatches
        ApoReady = ($Snapshot['apoReady'] -eq '1')
        InputReady = ($Snapshot['inputReady'] -eq '1')
        SendReady = ($Snapshot['sendReady'] -eq '1')
        Connected = ($Snapshot['connected'] -eq '1')
        ProcessCalls = Get-StatusNumber $Snapshot 'processCalls'
        ProcessFrames = Get-StatusNumber $Snapshot 'processFrames'
        TxPackets = Get-StatusNumber $Snapshot 'tx'
        RxPackets = Get-StatusNumber $Snapshot 'rx'
        RxAgeMs = Get-StatusNumber $Snapshot 'rxAgeMs'
        SendDrops = Get-StatusNumber $Snapshot 'sendDrops'
        ReceiveDrops = Get-StatusNumber $Snapshot 'receiveDrops'
    }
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
$lines.Add("Selected capture device: $selectedDeviceName")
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
$lines.Add("Log file present before test: $(Test-Path -LiteralPath $logPath)")
$statusBefore = Read-StatusSnapshot
$lines.Add("Status snapshot present before test: $($statusBefore.Count -gt 0)")
Write-Report $outPath $lines.ToArray()

Write-Host "Test log: $outPath"
Write-Host ("Press Enter, record from the selected device ({0}) in your audio application, then stop before the duration ends." -f $selectedDeviceName)
[void](Read-Host 'Press Enter when ready')
$moduleSamples = New-Object System.Collections.Generic.List[string]
$deadline = (Get-Date).AddSeconds($DurationSeconds)
$statusSamples = New-Object System.Collections.Generic.List[object]
$statusBeforeHealth = Get-StatusHealth $statusBefore $EndpointId
while ((Get-Date) -lt $deadline) {
    foreach ($m in @(Get-ApoModules)) { $moduleSamples.Add("PID=$($m.Pid) PATH=$($m.Path)") }
    $snapshot = Read-StatusSnapshot
    if ($snapshot.Count -gt 0) {
        $health = Get-StatusHealth $snapshot $EndpointId
        $statusSamples.Add([pscustomobject]@{ Snapshot=$snapshot; Health=$health })
    }
    Start-Sleep -Seconds 1
}
$statusAfter = Read-StatusSnapshot
$statusAfterHealth = Get-StatusHealth $statusAfter $EndpointId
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
$txPackets = [int64]$statusAfterHealth.TxPackets
$rxPackets = [int64]$statusAfterHealth.RxPackets
$sendRingDrops = [int64]$statusAfterHealth.SendDrops
$recvRingDrops = [int64]$statusAfterHealth.ReceiveDrops
$freshSamples = @($statusSamples | Where-Object { $_.Health.TimestampFresh })
$uniqueFreshTimestamps = @($freshSamples | ForEach-Object { [string]$_.Snapshot['ts'] } | Sort-Object -Unique)
$endpointMatchedSamples = @($freshSamples | Where-Object { $_.Health.EndpointMatches })
$readySamples = @($freshSamples | Where-Object {
    $_.Health.ApoReady -and $_.Health.InputReady -and $_.Health.SendReady -and $_.Health.Connected
})
$processCallsAdvanced = $false
$processFramesAdvanced = $false
$txPacketsAdvanced = $false
$rxPacketsAdvanced = $false
# Compare consecutive fresh samples rather than the pre-test snapshot: counters may reset
# when audiodg creates a new APO instance between the initial read and capture.
for ($sampleIndex = 1; $sampleIndex -lt $freshSamples.Count; $sampleIndex++) {
    $previous = $freshSamples[$sampleIndex - 1].Health
    $current = $freshSamples[$sampleIndex].Health
    if ($current.ProcessCalls -gt $previous.ProcessCalls) { $processCallsAdvanced = $true }
    if ($current.ProcessFrames -gt $previous.ProcessFrames) { $processFramesAdvanced = $true }
    if ($current.TxPackets -gt $previous.TxPackets) { $txPacketsAdvanced = $true }
    if ($current.RxPackets -gt $previous.RxPackets) { $rxPacketsAdvanced = $true }
}
$recentReceiveSamples = @($freshSamples | Where-Object {
    $_.Health.RxAgeMs -ge 0 -and $_.Health.RxAgeMs -lt 1500 -and $_.Health.RxPackets -gt 0
})
$processCalls = [int64]$statusAfterHealth.ProcessCalls
$processFrames = [int64]$statusAfterHealth.ProcessFrames
$qiResults = @($newLog | Where-Object {
    $_ -match 'MicBridgeAPO::NonDelegatingQueryInterface iid=.* hr=0x[0-9A-Fa-f]{8}'
})
$qiSuccesses = @($qiResults | Where-Object { $_ -match 'hr=0x00000000$' })
$qiFailures = @($qiResults | Where-Object { $_ -match 'hr=0x(?!00000000)[0-9A-Fa-f]{8}$' })
$createInstanceSuccess = [bool]($newLog -match 'ClassFactory::CreateInstance nondelegating QI hr=0x00000000')
$initializeSuccess = [bool]($newLog -match 'Initialize succeeded')
$formatAcceptedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported accepted hr=0x00000000' })
$formatRejectedLines = @($newLog | Where-Object { $_ -match 'Is(Input|Output)FormatSupported rejected hr=0x[0-9A-Fa-f]{8}' })
$lockSuccess = [bool]($newLog -match 'LockForProcess (?:ACCEPT|COMPLETE result=S_OK)')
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
    StatusSnapshotObserved = ($statusSamples.Count -gt 0)
    StatusTimestampFresh = ($freshSamples.Count -gt 0)
    StatusEndpointMatchesRequested = ($endpointMatchedSamples.Count -gt 0)
    ApoReadyInputReadySendReadyConnected = ($readySamples.Count -gt 0)
    ApoProcessCallsAdvanced = $processCallsAdvanced
    ApoProcessFramesAdvanced = $processFramesAdvanced
    SendPacketsAdvanced = $txPacketsAdvanced
    ReceivePacketsAdvanced = $rxPacketsAdvanced
    ReaStreamReceiveRecent = ($recentReceiveSamples.Count -gt 0)
    NoRingOverflowDrops = (
        $statusAfter.ContainsKey('sendDrops') -and $statusAfter.ContainsKey('receiveDrops') -and
        $sendRingDrops -eq 0 -and $recvRingDrops -eq 0
    )
    StatusTimestampAdvanced = ($uniqueFreshTimestamps.Count -ge 2)
    SharedUdpPortOwnedByCantabileAndAudioDG = (
        [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'Cantabile' }).Count -gt 0) -and
        [bool](@($udpOwnersAfter | Where-Object { $_.Process -ieq 'audiodg' }).Count -gt 0)
    )
    DllObservedInAudiodg = ($moduleSamples.Count -gt 0)
}
$report = New-Object System.Collections.Generic.List[string]
$report.Add('')
$report.Add("Finished: $(Get-Date -Format o)")
$report.Add("DurationSeconds: $DurationSeconds")
$report.Add("Status samples observed: $($statusSamples.Count)")
$report.Add("Fresh status samples: $($freshSamples.Count)")
$report.Add("Unique fresh timestamps: $($uniqueFreshTimestamps.Count)")
$report.Add("Endpoint-matching fresh samples: $($endpointMatchedSamples.Count)")
$report.Add("Ready fresh samples: $($readySamples.Count)")
$report.Add("Process counters advanced: calls=$processCallsAdvanced frames=$processFramesAdvanced")
$report.Add("Bridge counters advanced: tx=$txPacketsAdvanced rx=$rxPacketsAdvanced")
$report.Add("Recent receive samples (<1500 ms): $($recentReceiveSamples.Count)")
if ($statusAfter.Count -gt 0) {
    foreach ($key in @('endpointId','state','bridgeStartCode','apoReady','inputReady','sendReady','connected','tx','rx','processCalls','processFrames','rxAgeMs','sendDrops','receiveDrops','invalidCalls','processRejectCode','rejectConnection','rejectBufferInvalid','rejectBufferFlags','rejectNullBuffer','rejectFrameCapacity','rejectDecode','rejectEncode','ts')) {
        if ($statusAfter.ContainsKey($key)) { $report.Add(("Status {0}: {1}" -f $key,$statusAfter[$key])) }
    }
}
$report.Add("TX packets: $txPackets")
$report.Add("RX packets: $rxPackets")
$report.Add("Send ring drops: $sendRingDrops")
$report.Add("Receive ring drops: $recvRingDrops")
if ($statusAfter.Count -gt 0) {
    foreach ($key in @('invalidCalls','processRejectCode','rejectConnection','rejectBufferInvalid','rejectBufferFlags','rejectNullBuffer','rejectFrameCapacity','rejectDecode','rejectEncode')) {
        if ($statusAfter.ContainsKey($key)) { $report.Add(("Diagnostic {0}: {1}" -f $key,$statusAfter[$key])) }
    }
}
$udpProcessNames = @($udpOwnersAfter | ForEach-Object { $_.Process } | Sort-Object -Unique)
$report.Add("UDP/58710 process names: $($udpProcessNames -join ', ')")
$report.Add('Checkpoint scope: COM checkpoints use newly appended log lines; live processing and bridge checkpoints use fresh status.txt samples captured during this test window.')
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
Write-Host 'This test does not modify the Registry or audio settings. Wet percentage is intentionally not evaluated in this phase. Missing module enumeration alone does not prove the APO was not loaded.'
