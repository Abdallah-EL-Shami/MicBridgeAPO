# MicBridge status UI compatibility entry point.
# The unified Device Manager now hosts both the live status and device-selection tabs.
# Keep one version assignment here for the legacy UI version/encoding checks.
$appVersion = '0.1.1-dev'
$manager = Join-Path $PSScriptRoot 'MicBridgeDeviceManager.ps1'
if (-not (Test-Path -LiteralPath $manager -PathType Leaf)) {
    throw "MicBridge unified UI entry point is missing: $manager"
}
& $manager
