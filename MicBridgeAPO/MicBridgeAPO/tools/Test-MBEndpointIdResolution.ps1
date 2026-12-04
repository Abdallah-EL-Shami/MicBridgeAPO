$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest

$root=Split-Path -Parent $PSScriptRoot
$installPath=Join-Path $root 'install.ps1'
$managerPath=Join-Path $root 'MicBridgeDeviceManager.ps1'
$functionPattern='(?ms)^function ConvertTo-MBMMDeviceCaptureRegistryId \{.*?^\}'
foreach($path in @($installPath,$managerPath)) {
    $source=[IO.File]::ReadAllText($path)
    $match=[regex]::Match($source,$functionPattern)
    if(-not $match.Success) { throw "Endpoint ID resolver is missing from $path" }
    . ([scriptblock]::Create($match.Value))
    $valid='{0.0.1.00000000}.{cf9ccd95-754b-4c27-a433-54265883928a}'
    $expected='{cf9ccd95-754b-4c27-a433-54265883928a}'
    $actual=ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $valid
    if($actual -ne $expected) { throw "Valid capture endpoint did not resolve correctly in MicBridgeAPO/MicBridgeAPO/tools/Test-MBEndpointIdResolution.ps1: $actual" }
    foreach($invalid in @(
        '',
        'not-an-endpoint',
        '{0.0.0.00000000}.{cf9ccd95-754b-4c27-a433-54265883928a}',
        '{0.0.1.00000000}.cf9ccd95-754b-4c27-a433-54265883928a',
        '{0.0.1.00000000}.{not-a-guid}',
        '{0.0.1.00000000}.{cf9ccd95-754b-4c27-a433-54265883928a}#extra'
    )) {
        $rejected=$false
        try { ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $invalid | Out-Null } catch { $rejected=$true }
        if(-not $rejected) { throw "Invalid endpoint ID was accepted in MicBridgeAPO/MicBridgeAPO/tools/Test-MBEndpointIdResolution.ps1: '$invalid'" }
    }
}
Write-Host 'PASS: canonical capture EndpointId parsing and malformed/wrong-flow rejection in installer and Device Manager.'
