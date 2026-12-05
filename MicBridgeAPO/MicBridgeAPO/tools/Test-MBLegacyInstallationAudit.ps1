$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'MicBridge.LegacyInstallAudit.psm1') -Force

$root = Join-Path ([IO.Path]::GetTempPath()) ('MicBridgeLegacyAudit-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'ProgramFiles\MicBridgeAPO'
$data = Join-Path $root 'ProgramData\MicBridgeAPO'
$registrySub = 'Software\MicBridgeLegacyAudit-' + [guid]::NewGuid().ToString('N')
$clsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
$clsidKey = $null
$apoKey = $null
New-Item -ItemType Directory -Force -Path $install,$data | Out-Null
try {
    $dll = Join-Path $install 'MicBridgeAPO.dll'
    [IO.File]::WriteAllBytes($dll,[byte[]](1,2,3,4,5))
    [IO.File]::WriteAllText((Join-Path $data 'Install.log'),'legacy test evidence')

    $clsidKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$registrySub\SOFTWARE\Classes\CLSID\$clsid")
    $inproc = $clsidKey.CreateSubKey('InprocServer32')
    try { $inproc.SetValue('', $dll, [Microsoft.Win32.RegistryValueKind]::String) } finally { $inproc.Dispose() }
    $apoKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$registrySub\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid")
    $apoKey.SetValue('FriendlyName','MicBridge test',[Microsoft.Win32.RegistryValueKind]::String)
    $clsidKey.Dispose(); $clsidKey=$null
    $apoKey.Dispose(); $apoKey=$null

    $beforeDll = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
    $beforeLog = (Get-FileHash -LiteralPath (Join-Path $data 'Install.log') -Algorithm SHA256).Hash
    $beforeClsid = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$registrySub\SOFTWARE\Classes\CLSID\$clsid")
    $beforeApo = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$registrySub\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid")
    try {
        if (-not $beforeClsid -or -not $beforeApo) { throw 'FAIL: HKCU audit fixture was not created' }
        $beforeFriendly = [string]$beforeApo.GetValue('FriendlyName')
        $beforeServer = [string]$beforeClsid.OpenSubKey('InprocServer32').GetValue('')
    } finally { if ($beforeClsid) {$beforeClsid.Dispose()}; if ($beforeApo) {$beforeApo.Dispose()} }

    $expectedDevice=[guid]::NewGuid()
    $registryRoot='HKCU:\'+$registrySub
    $missingBaseline=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    if($missingBaseline.Outcome -ne 'ReviewRequired' -or $missingBaseline.BaselineAssessment -ne 'Missing') {
        throw 'FAIL: an existing MicBridge installation without a permanent backup was not marked for review'
    }

    $comBackupDir=Join-Path $data 'com-registration-backup'
    New-Item -ItemType Directory -Force -Path $comBackupDir | Out-Null
    $clsidExport=Join-Path $comBackupDir 'previous-clsid.reg'
    $apoExport=Join-Path $comBackupDir 'previous-audioengine-apo.reg'
    $regExe=Join-Path $env:SystemRoot 'System32\reg.exe'
    & $regExe export "HKCU\$registrySub\SOFTWARE\Classes\CLSID\$clsid" $clsidExport /y | Out-Null
    if($LASTEXITCODE -ne 0) { throw 'FAIL: could not export isolated permanent CLSID backup' }
    & $regExe export "HKCU\$registrySub\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid" $apoExport /y | Out-Null
    if($LASTEXITCODE -ne 0) { throw 'FAIL: could not export isolated permanent APO backup' }
    $permanentBackup=[pscustomobject]@{
        ComRegistrationSnapshotVersion=1
        DeviceId=$expectedDevice.ToString('D')
        PrevClsidRegistrationExists=$true
        PrevApoRegistrationExists=$true
        PrevClsidRegistrationFile=$clsidExport
        PrevApoRegistrationFile=$apoExport
        PrevClsidRegistrationSha256=(Get-FileHash $clsidExport -Algorithm SHA256).Hash
        PrevApoRegistrationSha256=(Get-FileHash $apoExport -Algorithm SHA256).Hash
        DevKeySddl='O:SYG:SYD:PAI(A;;FA;;;SY)'
        FxKeySddl='O:SYG:SYD:PAI(A;;FA;;;SY)'
        CreatedFx=$false
        PrevEndpointEffect=$null
    }
    $backupJson=Join-Path $data 'backup.json'
    [IO.File]::WriteAllText($backupJson,(ConvertTo-Json -InputObject $permanentBackup -Depth 8),(New-Object Text.UTF8Encoding($false)))
    $backupHashBefore=(Get-FileHash $backupJson -Algorithm SHA256).Hash
    $result = Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    if($result.BaselineAssessment -ne 'StructurallyValidCandidate' -or $result.Outcome -ne 'InventoryOnly') {
        throw 'FAIL: structurally valid permanent backup candidate was not distinguished from an unproven Windows baseline'
    }
    if((Get-FileHash $backupJson -Algorithm SHA256).Hash -ne $backupHashBefore) { throw 'FAIL: read-only audit modified permanent backup.json' }
    if (-not $result.IsReadOnly -or $result.CleanupAllowed -or $result.OriginalWindowsBaselineProven) {
        throw 'FAIL: audit claimed mutation permission or a proven original Windows baseline'
    }
    if ($result.OwnershipProven -ne $false -or $result.OwnershipEvidenceStatus -ne 'NotEstablished') {
        throw 'FAIL: audit overstated historical MicBridge ownership without independent provenance.'
    }
    if ($result.CleanupAllowed -ne $false -or $result.Outcome -notin @('NoLegacyResidueDetected','InventoryOnly','ReviewRequired')) {
        throw 'FAIL: audit returned an invalid cleanup authorization or outcome.'
    }
    if ($result.Outcome -eq 'NoLegacyResidueDetected') { throw 'FAIL: product-owned test candidates were not inventoried' }

    # A publish .bak is only a content-matched candidate when a completed
    # transaction record and its independently stored DLL backup both agree.
    $dllBackupRoot=Join-Path $data 'dll-backups'
    $transactionRoot=Join-Path $data ('transactions-v2-20261129-120000-001')
    New-Item -ItemType Directory -Force -Path $dllBackupRoot,$transactionRoot | Out-Null
    $backupBytes=[byte[]](11,22,33,44,55,66)
    $backupDll=Join-Path $dllBackupRoot 'MicBridgeAPO-20261129-120000-002.dll'
    $publishBak=Join-Path $install ('.MicBridgeAPO.publish.'+([guid]::NewGuid().ToString('N'))+'.bak')
    [IO.File]::WriteAllBytes($backupDll,$backupBytes)
    [IO.File]::WriteAllBytes($publishBak,$backupBytes)
    $backupDllHash=(Get-FileHash -LiteralPath $backupDll -Algorithm SHA256).Hash
    $transactionState=[pscustomobject]@{
        TransactionId=[guid]::NewGuid().ToString('D')
        DllExisted=$true
        DllOriginalSha256=$backupDllHash
        DllNewSha256=('A' * 64)
        DllBackupPath=$backupDll
        DllBackupSha256=$backupDllHash
        DllPublishBackupPath=$publishBak
        DllPublishBackupSha256=$backupDllHash
        DllReplacementStarted=$true
    }
    [IO.File]::WriteAllText((Join-Path $transactionRoot 'state.json'),(ConvertTo-Json -InputObject $transactionState -Depth 5),(New-Object Text.UTF8Encoding($false)))
    $publishHashBefore=(Get-FileHash -LiteralPath $publishBak -Algorithm SHA256).Hash
    $verifiedPublish=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    $publishFinding=@($verifiedPublish.Findings | Where-Object { $_.Path -eq $publishBak })
    if($publishFinding.Count -ne 1 -or $publishFinding[0].Classification -ne 'MicBridgeContentVerifiedPublishBackupCandidate') {
        throw 'FAIL: matching publish backup was not classified as a content-verified candidate.'
    }
    if($verifiedPublish.Outcome -ne 'InventoryOnly' -or $verifiedPublish.CleanupAllowed -or $verifiedPublish.OwnershipProven) {
        throw 'FAIL: content-verified publish backup changed the read-only or non-ownership guarantees.'
    }
    if((Get-FileHash -LiteralPath $publishBak -Algorithm SHA256).Hash -ne $publishHashBefore) {
        throw 'FAIL: read-only publish-backup audit modified the backup.'
    }

    # An identical-content .bak at a different pathname must not inherit the
    # transaction's classification: evidence is bound to the exact recorded path.
    $unboundSameHashBak=Join-Path $install ('.MicBridgeAPO.publish.'+([guid]::NewGuid().ToString('N'))+'.bak')
    [IO.File]::WriteAllBytes($unboundSameHashBak,$backupBytes)
    $unboundSameHashAudit=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    $unboundSameHashFinding=@($unboundSameHashAudit.Findings | Where-Object { $_.Path -eq $unboundSameHashBak })
    if($unboundSameHashFinding.Count -ne 1 -or $unboundSameHashFinding[0].Classification -ne 'UnclassifiedFile') {
        throw 'FAIL: same-content publish backup at an unrecorded path inherited transaction evidence.'
    }
    Remove-Item -LiteralPath $unboundSameHashBak -Force

    # Legacy transaction snapshots have no publish-backup pathname. Preserve
    # their unique content match as a non-authorizing candidate for compatibility.
    $legacyBytes=[byte[]](71,72,73,74,75,76)
    $legacyBackupDll=Join-Path $dllBackupRoot 'MicBridgeAPO-20261129-120000-003.dll'
    $legacyPublishBak=Join-Path $install ('.MicBridgeAPO.publish.'+([guid]::NewGuid().ToString('N'))+'.bak')
    $legacyTransactionRoot=Join-Path $data 'transactions-v2-20261129-120000-004'
    New-Item -ItemType Directory -Force -Path $legacyTransactionRoot | Out-Null
    [IO.File]::WriteAllBytes($legacyBackupDll,$legacyBytes)
    [IO.File]::WriteAllBytes($legacyPublishBak,$legacyBytes)
    $legacyHash=(Get-FileHash -LiteralPath $legacyBackupDll -Algorithm SHA256).Hash
    $legacyState=[pscustomobject]@{
        TransactionId=[guid]::NewGuid().ToString('D')
        DllExisted=$true
        DllOriginalSha256=$legacyHash
        DllNewSha256=('B' * 64)
        DllBackupPath=$legacyBackupDll
        DllBackupSha256=$legacyHash
        DllReplacementStarted=$true
    }
    [IO.File]::WriteAllText((Join-Path $legacyTransactionRoot 'state.json'),(ConvertTo-Json -InputObject $legacyState -Depth 5),(New-Object Text.UTF8Encoding($false)))
    $legacyAudit=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    $legacyFinding=@($legacyAudit.Findings | Where-Object { $_.Path -eq $legacyPublishBak })
    if($legacyFinding.Count -ne 1 -or $legacyFinding[0].Classification -ne 'MicBridgeContentVerifiedPublishBackupCandidate' -or
        $legacyAudit.CleanupAllowed -or $legacyAudit.OwnershipProven) {
        throw 'FAIL: legacy content-matched publish backup was not preserved as a non-authorizing candidate.'
    }

    # A second unknown .bak remains a hard blocker even beside a valid candidate.
    $unknownPublishBak=Join-Path $install ('.MicBridgeAPO.publish.'+([guid]::NewGuid().ToString('N'))+'.bak')
    [IO.File]::WriteAllBytes($unknownPublishBak,[byte[]](99,98,97))
    $unknownPublish=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    $unknownFinding=@($unknownPublish.Findings | Where-Object { $_.Path -eq $unknownPublishBak })
    if($unknownFinding.Count -ne 1 -or $unknownFinding[0].Classification -ne 'UnclassifiedFile' -or $unknownPublish.Outcome -ne 'ReviewRequired') {
        throw 'FAIL: unverified publish backup did not remain an UnclassifiedFile blocker.'
    }
    Remove-Item -LiteralPath $unknownPublishBak -Force

    # Tampering or endpoint mismatch invalidates the baseline candidate without changing the live state.
    $clsidExportBytes=[IO.File]::ReadAllBytes($clsidExport)
    [IO.File]::AppendAllText($clsidExport,'tampered')
    $tampered=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    if($tampered.Outcome -ne 'ReviewRequired' -or $tampered.BaselineAssessment -ne 'InvalidOrInsufficient') { throw 'FAIL: tampered permanent COM backup was accepted' }
    $legacyEvidenceHash=(Get-FileHash $backupJson -Algorithm SHA256).Hash
    $ignoredLegacy=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice -IgnoreLegacyRecoveryBackups
    if($ignoredLegacy.BaselineAssessment -ne 'IgnoredLegacyEvidence' -or @($ignoredLegacy.Findings | Where-Object { $_.Classification -eq 'InvalidOrInsufficient' }).Count -gt 0) {
        throw 'FAIL: clean-install audit did not ignore malformed legacy recovery backup content.'
    }
    if((Get-FileHash $backupJson -Algorithm SHA256).Hash -ne $legacyEvidenceHash) { throw 'FAIL: ignoring legacy recovery evidence modified backup.json.' }
    [IO.File]::WriteAllBytes($clsidExport,$clsidExportBytes)
    $permanentBackup.DeviceId=[guid]::NewGuid().ToString('D')
    [IO.File]::WriteAllText($backupJson,(ConvertTo-Json -InputObject $permanentBackup -Depth 8),(New-Object Text.UTF8Encoding($false)))
    $mismatch=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    if($mismatch.Outcome -ne 'ReviewRequired') { throw 'FAIL: mismatched endpoint backup was accepted' }
    [IO.File]::WriteAllText($backupJson,(ConvertTo-Json -InputObject $permanentBackup -Depth 8),(New-Object Text.UTF8Encoding($false)))
    $permanentBackup.DeviceId=$expectedDevice.ToString('D')
    [IO.File]::WriteAllText($backupJson,(ConvertTo-Json -InputObject $permanentBackup -Depth 8),(New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $install 'foreign.dll'),'unknown legacy file')
    $unknownFile=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    if($unknownFile.Outcome -ne 'ReviewRequired') { throw 'FAIL: unknown file in install directory was not preserved for review' }
    if (-not ($result.Findings | Where-Object { $_.Classification -eq 'MicBridgeCandidate' })) {
        throw 'FAIL: MicBridge-owned CLSID candidate was not identified'
    }
    if (-not ($result.Findings | Where-Object { $_.Classification -eq 'MicBridgeBinaryCandidate' })) {
        throw 'FAIL: MicBridge DLL candidate was not inventoried'
    }

    # A reparse point at the audit root must be reported and must not be traversed.
    $junctionTarget = Join-Path $root 'install-junction-target'
    $junctionRoot = Join-Path $root 'install-junction'
    New-Item -ItemType Directory -Path $junctionTarget -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $junctionTarget 'foreign.dll'),'outside target')
    New-Item -ItemType Junction -Path $junctionRoot -Target $junctionTarget -ErrorAction Stop | Out-Null
    try {
        $rootJunctionAudit = Test-MBLegacyInstallationState -InstallDirectory $junctionRoot -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
        if (-not ($rootJunctionAudit.Findings | Where-Object { $_.Name -eq 'InstallDirectory' -and $_.Classification -eq 'ReparsePointPreserved' })) {
            throw 'FAIL: install root junction was not explicitly preserved for review.'
        }
        if ($rootJunctionAudit.Outcome -ne 'ReviewRequired') { throw 'FAIL: install root junction did not block clean-state classification.' }
    } finally { Remove-Item -LiteralPath $junctionRoot -Force -ErrorAction Stop }

    $dataJunctionTarget = Join-Path $root 'data-junction-target'
    $dataJunctionRoot = Join-Path $root 'data-junction'
    New-Item -ItemType Directory -Path $dataJunctionTarget -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $dataJunctionTarget 'foreign.dat'),'outside data')
    # Put otherwise-valid transaction evidence behind the junction. The audit
    # must not follow it to validate the matching publish backup.
    $junctionBackupRoot = Join-Path $dataJunctionTarget 'dll-backups'
    $junctionTransactionRoot = Join-Path $dataJunctionTarget 'transactions-v2-20261129-120000-001'
    New-Item -ItemType Directory -Path $junctionBackupRoot,$junctionTransactionRoot -Force | Out-Null
    Copy-Item -LiteralPath $backupDll -Destination (Join-Path $junctionBackupRoot (Split-Path -Leaf $backupDll))
    Copy-Item -LiteralPath (Join-Path $transactionRoot 'state.json') -Destination (Join-Path $junctionTransactionRoot 'state.json')
    New-Item -ItemType Junction -Path $dataJunctionRoot -Target $dataJunctionTarget -ErrorAction Stop | Out-Null
    try {
        $dataRootJunctionAudit = Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $dataJunctionRoot -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
        if (-not ($dataRootJunctionAudit.Findings | Where-Object { $_.Name -eq 'DataDirectory' -and $_.Classification -eq 'ReparsePointPreserved' })) {
            throw 'FAIL: data root junction was not explicitly preserved for review.'
        }
        if ($dataRootJunctionAudit.Outcome -ne 'ReviewRequired') { throw 'FAIL: data root junction did not block clean-state classification.' }
        $junctionPublishFinding = @($dataRootJunctionAudit.Findings | Where-Object { $_.Path -eq $publishBak })
        if ($junctionPublishFinding.Count -ne 1 -or $junctionPublishFinding[0].Classification -ne 'UnclassifiedFile') {
            throw 'FAIL: audit trusted transaction evidence reachable only through a data-root junction.'
        }
    } finally { Remove-Item -LiteralPath $dataJunctionRoot -Force -ErrorAction Stop }


    # The single-root layout keeps the signed manifest and application files
    # directly under Program Files\\MicBridgeAPO. Only paths supplied by the
    # verified package inventory are candidates; neighboring unknown files
    # must remain unclassified and continue to require review.
    $rootPackageFiles = @(
        @{ Path='install-manifest.json'; Content='{}' },
        @{ Path='install-manifest.p7s'; Content='signature-fixture' },
        @{ Path='MicBridgeUI.ps1'; Content='# verified UI fixture' },
        @{ Path='tools\\MicBridge.InstallProvenanceManifest.psm1'; Content='# verified verifier fixture' }
    )
    foreach($fixture in $rootPackageFiles) {
        $fixturePath=Join-Path $install $fixture.Path
        $fixtureDirectory=Split-Path -Parent $fixturePath
        if(-not (Test-Path -LiteralPath $fixtureDirectory -PathType Container)) {
            New-Item -ItemType Directory -Force -Path $fixtureDirectory | Out-Null
        }
        [IO.File]::WriteAllText($fixturePath,$fixture.Content,(New-Object Text.UTF8Encoding($false)))
    }
    $verifiedRootPaths=@('install-manifest.json','install-manifest.p7s','MicBridgeUI.ps1','tools/MicBridge.InstallProvenanceManifest.psm1')
    $rootLayoutAudit=Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice -VerifiedPackageRelativePaths $verifiedRootPaths
    foreach($relativePath in $verifiedRootPaths) {
        $fixturePath=Join-Path $install $relativePath.Replace('/',[IO.Path]::DirectorySeparatorChar)
        $fixtureFinding=@($rootLayoutAudit.Findings | Where-Object { $_.Path -eq $fixturePath })
        if($fixtureFinding.Count -ne 1 -or $fixtureFinding[0].Classification -ne 'MicBridgeSupportFileCandidate') {
            throw "FAIL: verified single-root application file was not inventoried as a support-file candidate: $relativePath"
        }
    }
    $unlistedRootFinding=@($rootLayoutAudit.Findings | Where-Object { $_.Path -eq (Join-Path $install 'foreign.dll') })
    if($unlistedRootFinding.Count -ne 1 -or $unlistedRootFinding[0].Classification -ne 'UnclassifiedFile' -or
        $rootLayoutAudit.Outcome -ne 'ReviewRequired' -or $rootLayoutAudit.CleanupAllowed -or $rootLayoutAudit.OwnershipProven) {
        throw 'FAIL: single-root verification incorrectly trusted an unlisted file or weakened the read-only audit gate.'
    }

    $afterDll = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
    $afterLog = (Get-FileHash -LiteralPath (Join-Path $data 'Install.log') -Algorithm SHA256).Hash
    $afterClsid = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$registrySub\SOFTWARE\Classes\CLSID\$clsid")
    $afterApo = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$registrySub\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\$clsid")
    try {
        if (-not $afterClsid -or -not $afterApo) { throw 'FAIL: audit removed a registry key' }
        $afterFriendly = [string]$afterApo.GetValue('FriendlyName')
        $afterServer = [string]$afterClsid.OpenSubKey('InprocServer32').GetValue('')
    } finally { if ($afterClsid) {$afterClsid.Dispose()}; if ($afterApo) {$afterApo.Dispose()} }
    # Nested junctions are reported, never traversed. Files reachable only
    # through the junction must not be inventoried as installation-owned.
    $nestedTarget = Join-Path $root 'nested-install-target'
    $nestedLink = Join-Path $install 'external-link'
    New-Item -ItemType Directory -Path $nestedTarget -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $nestedTarget 'foreign-through-junction.dll'),'external')
    New-Item -ItemType Junction -Path $nestedLink -Target $nestedTarget -ErrorAction Stop | Out-Null
    try {
        $nestedAudit = Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
        if (-not ($nestedAudit.Findings | Where-Object { $_.Path -eq $nestedLink -and $_.Classification -eq 'ReparsePointPreserved' })) {
            throw 'FAIL: nested install junction was not reported as preserved.'
        }
        if ($nestedAudit.Findings | Where-Object { $_.Path -eq (Join-Path $nestedTarget 'foreign-through-junction.dll') }) {
            throw 'FAIL: audit traversed a nested install junction and inventoried an external file.'
        }
    } finally { Remove-Item -LiteralPath $nestedLink -Force -ErrorAction Stop }

    $nestedDataTarget = Join-Path $root 'nested-data-target'
    $nestedDataLink = Join-Path $data 'external-data-link'
    New-Item -ItemType Directory -Path $nestedDataTarget -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $nestedDataTarget 'foreign-through-junction.dat'),'external')
    New-Item -ItemType Junction -Path $nestedDataLink -Target $nestedDataTarget -ErrorAction Stop | Out-Null
    try {
        $nestedDataAudit = Test-MBLegacyInstallationState -InstallDirectory $install -DataDirectory $data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
        if (-not ($nestedDataAudit.Findings | Where-Object { $_.Path -eq $nestedDataLink -and $_.Classification -eq 'ReparsePointPreserved' })) {
            throw 'FAIL: nested data junction was not reported as preserved.'
        }
        if ($nestedDataAudit.Findings | Where-Object { $_.Path -eq (Join-Path $nestedDataTarget 'foreign-through-junction.dat') }) {
            throw 'FAIL: audit traversed a nested data junction and inventoried an external file.'
        }
    } finally { Remove-Item -LiteralPath $nestedDataLink -Force -ErrorAction Stop }

    if ($beforeDll -ne $afterDll -or $beforeLog -ne $afterLog -or $beforeFriendly -ne $afterFriendly -or $beforeServer -ne $afterServer) {
        throw 'FAIL: read-only audit changed Registry or file state'
    }

    # Reproduce the reported 208-finding scale with a deterministic isolated fixture.
    # Every generated file is intentionally unclassified; the audit must inventory
    # all of them without authorizing cleanup or mutating the fixture.
    $finding208Root = Join-Path $root 'finding-208'
    $finding208ProgramFiles = Join-Path $finding208Root 'ProgramFiles'
    $finding208ProgramData = Join-Path $finding208Root 'ProgramData'
    $finding208Install = Join-Path $finding208ProgramFiles 'MicBridgeAPO'
    $finding208Data = Join-Path $finding208ProgramData 'MicBridgeAPO'
    New-Item -ItemType Directory -Force -Path $finding208Install,$finding208Data | Out-Null
    $finding208Paths = @()
    for($findingIndex=1; $findingIndex -le 208; $findingIndex++) {
        $findingPath = Join-Path $finding208Install ('unknown-{0:D3}.dat' -f $findingIndex)
        [IO.File]::WriteAllText($findingPath,('unknown legacy evidence {0}' -f $findingIndex),(New-Object Text.UTF8Encoding($false)))
        $finding208Paths += $findingPath
    }
    $finding208Audit = Test-MBLegacyInstallationState -InstallDirectory $finding208Install -DataDirectory $finding208Data -RegistryRoot $registryRoot -ExpectedDeviceId $expectedDevice
    $finding208InstallPrefix = [IO.Path]::GetFullPath($finding208Install).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $finding208Matches = @($finding208Audit.Findings | Where-Object {
        $_.Classification -eq 'UnclassifiedFile' -and
        ([IO.Path]::GetFullPath([string]$_.Path)).StartsWith($finding208InstallPrefix,[StringComparison]::OrdinalIgnoreCase)
    })
    if($finding208Matches.Count -ne 208 -or $finding208Audit.Outcome -ne 'ReviewRequired' -or $finding208Audit.CleanupAllowed -or $finding208Audit.OwnershipProven) {
        throw ("FAIL: 208-finding legacy audit fixture was not preserved. expected=208; actual={0}; outcome={1}; cleanup={2}; ownership={3}" -f $finding208Matches.Count,$finding208Audit.Outcome,$finding208Audit.CleanupAllowed,$finding208Audit.OwnershipProven)
    }
    foreach($findingPath in $finding208Paths) {
        if(-not (Test-Path -LiteralPath $findingPath -PathType Leaf)) { throw "FAIL: 208-finding audit removed an unknown file: $findingPath" }
    }

    Write-Host 'PASS: legacy audit inventories MicBridge candidates, makes no cleanup/baseline claim, and leaves HKCU/files unchanged'
} finally {
    if ($clsidKey) { $clsidKey.Dispose() }
    if ($apoKey) { $apoKey.Dispose() }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registrySub,$false)
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
