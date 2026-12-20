$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$modulePath=Join-Path $PSScriptRoot '..\installer\Update-MicBridge.ps1'
$tokens=$null;$errors=$null
[System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $modulePath),[ref]$tokens,[ref]$errors) | Out-Null
if($errors.Count -gt 0) { throw ($errors | Out-String) }
. $modulePath
$root=Join-Path $env:TEMP ('MicBridgeUpdateTest-'+[guid]::NewGuid().ToString('N'))
$programFiles=Join-Path $root 'ProgramFiles'
$programData=Join-Path $root 'ProgramData'
$install=Join-Path $programFiles 'MicBridgeAPO'
$package=Join-Path $root 'package'
$state=Join-Path $programData 'MicBridgeAPO\RegistrationBaseline\{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}\baseline.json'
try {
    New-Item -ItemType Directory -Path $install,$package,(Split-Path -Parent $state) -Force | Out-Null
    $packageNames=@('MicBridgeAPO.dll','MicBridgeClean.exe','MicBridgeDeviceManager.ps1','Update-MicBridge.ps1')
    foreach($name in $packageNames) {
        Set-Content -LiteralPath (Join-Path $install $name) -Value ('old-'+$name)
        Set-Content -LiteralPath (Join-Path $package $name) -Value ('new-'+$name)
    }
    Set-Content -LiteralPath $state -Value 'baseline-preserved'
    $env:ProgramFiles=$programFiles
    $env:ProgramData=$programData
    $result=Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop
    if(-not $result.Success -or $result.UpdatedFiles -ne 4) { throw 'Update did not report the expected four-file application replacement.' }
    foreach($name in $packageNames) {
        if((Get-Content -LiteralPath (Join-Path $install $name) -Raw).Trim() -ne ('new-'+$name)) { throw ('Application file was not replaced: '+$name) }
    }
    if((Get-Content -LiteralPath $state -Raw).Trim() -ne 'baseline-preserved') { throw 'ProgramData baseline was modified.' }
    if($result.ProgramDataModified -or $result.ApoBindingsModified -or $result.ComRegistrationModified) { throw 'Update reported forbidden system mutations.' }

    $empty=Join-Path $root 'empty-package'
    New-Item -ItemType Directory -Path $empty -Force | Out-Null
    $before=(Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw)
    $failed=$false
    try { Invoke-MBInPlaceUpdate -Source $empty -Destination $install -NoProcessStop | Out-Null } catch { $failed=$true }
    if(-not $failed) { throw 'Empty package was not rejected.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw) -ne $before) { throw 'Failed preflight modified the installed binary.' }

    $unexpected=Join-Path $root 'unexpected-package'
    New-Item -ItemType Directory -Path $unexpected -Force | Out-Null
    foreach($name in $packageNames) { Copy-Item -LiteralPath (Join-Path $package $name) -Destination $unexpected }
    Set-Content -LiteralPath (Join-Path $unexpected 'unrelated.txt') -Value 'must-not-install'
    $rejected=$false
    try { Invoke-MBInPlaceUpdate -Source $unexpected -Destination $install -NoProcessStop | Out-Null } catch { $rejected=$true }
    if(-not $rejected) { throw 'Package containing an unapproved file was not rejected.' }
    if((Get-Content -LiteralPath (Join-Path $install 'MicBridgeClean.exe') -Raw) -ne $before) { throw 'Rejected package modified the installed binary.' }

    $uiPath=Join-Path $install 'MicBridgeDeviceManager.ps1'
    $powershellExe=Join-Path $env:SystemRoot 'System32\\WindowsPowerShell\\v1.0\\powershell.exe'
    $uiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File "'+$uiPath+'"') }
    $otherProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine='powershell.exe -NoProfile -File C:\\Temp\\unrelated.ps1' }
    $falsePositive=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -Command "Write-Output '+$uiPath+'"') }
    $unquotedUiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File '+$uiPath) }
    $equalsUiProcess=[pscustomobject]@{ ExecutablePath=$powershellExe; CommandLine=('powershell.exe -NoProfile -File="'+$uiPath+'"') }
    if(-not (Test-MBInstalledProcess -Process $uiProcess -Root $install)) { throw 'Updater did not recognize the quoted installed UI PowerShell host.' }
    if(-not (Test-MBInstalledProcess -Process $unquotedUiProcess -Root $install)) { throw 'Updater did not recognize the unquoted installed UI PowerShell host.' }
    if(-not (Test-MBInstalledProcess -Process $equalsUiProcess -Root $install)) { throw 'Updater did not recognize the equals-form installed UI PowerShell host.' }
    if(Test-MBInstalledProcess -Process $otherProcess -Root $install) { throw 'Updater matched an unrelated PowerShell script.' }
    if(Test-MBInstalledProcess -Process $falsePositive -Root $install) { throw 'Updater matched a path mentioned only in a PowerShell command string.' }

    # Exercise a real filesystem rollback failure using a deterministic
    # file-operation adapter. Production still uses Move-Item by default.
    $faultInstallDll=Join-Path $install 'MicBridgeAPO.dll'
    $faultingMove = {
        param([string]$LiteralPath,[string]$Destination,[switch]$Force)
        $isStagedDll = $LiteralPath -match '\\.MicBridgeAPO-update-stage-[^\\]+\\MicBridgeAPO\.dll
        if(($isStagedDll -or $isBackupRestore) -and
           [string]::Equals($Destination,$faultInstallDll,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Injected deterministic failure for replacement and immediate restore.'
        }
        if($Force) {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop
        } else {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop
        }
    }.GetNewClosure()
    $rollbackFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveFile $faultingMove | Out-Null
    } catch { $rollbackFailed=$true }
    if(-not $rollbackFailed) { throw 'Injected replacement and immediate-restore failures were not propagated.' }
    if(Test-Path -LiteralPath $faultInstallDll -PathType Leaf) {
        throw 'Failed replacement unexpectedly left a target DLL instead of preserving the original backup.'
    }
    $preservedBackups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*' -ErrorAction Stop)
    # The test fixture initially had a known installed DLL; verify the retained
    # backup is the pre-update content, not the replacement package content.
    $backupHasOldContent=$false
    foreach($candidate in $preservedBackups) {
        $candidateDll=Join-Path $candidate.FullName 'MicBridgeAPO.dll'
        if((Test-Path -LiteralPath $candidateDll -PathType Leaf) -and
           (Get-Content -LiteralPath $candidateDll -Raw).Trim() -eq 'old-MicBridgeAPO.dll') {
            $backupHasOldContent=$true
        }
    }
    if(-not $backupHasOldContent) { throw 'The preserved backup does not contain the original installed DLL.' }
    # Remove only this isolated test's intentionally retained backup.
    foreach($candidate in $preservedBackups) {
        Remove-Item -LiteralPath $candidate.FullName -Recurse -Force -ErrorAction Stop
    }
    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: four-file in-place update, ProgramData preservation, package boundaries, installed UI process matching, and runtime backup preservation after replacement plus immediate-restore failure.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

        $isBackupRestore = $LiteralPath -match '\\.MicBridgeAPO-update-backup-[^\\]+\\MicBridgeAPO\.dll
        if(($isStagedDll -or $isBackupRestore) -and
           [string]::Equals($Destination,$faultInstallDll,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Injected deterministic failure for replacement and immediate restore.'
        }
        if($Force) {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop
        } else {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop
        }
    }.GetNewClosure()
    $rollbackFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveFile $faultingMove | Out-Null
    } catch { $rollbackFailed=$true }
    if(-not $rollbackFailed) { throw 'Injected replacement and immediate-restore failures were not propagated.' }
    if(Test-Path -LiteralPath $faultInstallDll -PathType Leaf) {
        throw 'Failed replacement unexpectedly left a target DLL instead of preserving the original backup.'
    }
    $preservedBackups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*' -ErrorAction Stop)
    $preservedOriginal=$false
    foreach($candidate in $preservedBackups) {
        $candidateDll=Join-Path $candidate.FullName 'MicBridgeAPO.dll'
        if((Test-Path -LiteralPath $candidateDll -PathType Leaf) -and
           (Get-Content -LiteralPath $candidateDll -Raw).Trim() -eq 'new-MicBridgeAPO.dll') {
            $preservedOriginal=$true
        }
    }
    if(-not $preservedOriginal) {
        throw 'Original executable/DLL backup was not retained after immediate restoration failure.'
    }
    # The test fixture initially had a known installed DLL; verify the retained
    # backup is the pre-update content, not the replacement package content.
    $backupHasOldContent=$false
    foreach($candidate in $preservedBackups) {
        $candidateDll=Join-Path $candidate.FullName 'MicBridgeAPO.dll'
        if((Test-Path -LiteralPath $candidateDll -PathType Leaf) -and
           (Get-Content -LiteralPath $candidateDll -Raw).Trim() -eq 'old-MicBridgeAPO.dll') {
            $backupHasOldContent=$true
        }
    }
    if(-not $backupHasOldContent) { throw 'The preserved backup does not contain the original installed DLL.' }
    # Remove only this isolated test's intentionally retained backup.
    foreach($candidate in $preservedBackups) {
        Remove-Item -LiteralPath $candidate.FullName -Recurse -Force -ErrorAction Stop
    }
    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: four-file in-place update, ProgramData preservation, package boundaries, installed UI process matching, and runtime backup preservation after replacement plus immediate-restore failure.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

        if(($isStagedDll -or $isBackupRestore) -and
           [string]::Equals($Destination,$faultInstallDll,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Injected deterministic failure for replacement and immediate restore.'
        }
        if($Force) {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -Force -ErrorAction Stop
        } else {
            Move-Item -LiteralPath $LiteralPath -Destination $Destination -ErrorAction Stop
        }
    }.GetNewClosure()
    $rollbackFailed=$false
    try {
        Invoke-MBInPlaceUpdate -Source $package -Destination $install -NoProcessStop -MoveFile $faultingMove | Out-Null
    } catch { $rollbackFailed=$true }
    if(-not $rollbackFailed) { throw 'Injected replacement and immediate-restore failures were not propagated.' }
    if(Test-Path -LiteralPath $faultInstallDll -PathType Leaf) {
        throw 'Failed replacement unexpectedly left a target DLL instead of preserving the original backup.'
    }
    $preservedBackups=@(Get-ChildItem -LiteralPath $programFiles -Directory -Filter '.MicBridgeAPO-update-backup-*' -ErrorAction Stop)
    $preservedOriginal=$false
    foreach($candidate in $preservedBackups) {
        $candidateDll=Join-Path $candidate.FullName 'MicBridgeAPO.dll'
        if((Test-Path -LiteralPath $candidateDll -PathType Leaf) -and
           (Get-Content -LiteralPath $candidateDll -Raw).Trim() -eq 'new-MicBridgeAPO.dll') {
            $preservedOriginal=$true
        }
    }
    if(-not $preservedOriginal) {
        throw 'Original executable/DLL backup was not retained after immediate restoration failure.'
    }
    # The test fixture initially had a known installed DLL; verify the retained
    # backup is the pre-update content, not the replacement package content.
    $backupHasOldContent=$false
    foreach($candidate in $preservedBackups) {
        $candidateDll=Join-Path $candidate.FullName 'MicBridgeAPO.dll'
        if((Test-Path -LiteralPath $candidateDll -PathType Leaf) -and
           (Get-Content -LiteralPath $candidateDll -Raw).Trim() -eq 'old-MicBridgeAPO.dll') {
            $backupHasOldContent=$true
        }
    }
    if(-not $backupHasOldContent) { throw 'The preserved backup does not contain the original installed DLL.' }
    # Remove only this isolated test's intentionally retained backup.
    foreach($candidate in $preservedBackups) {
        Remove-Item -LiteralPath $candidate.FullName -Recurse -Force -ErrorAction Stop
    }
    $outside=Join-Path $root 'wrong-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $blocked=$false
    try { Invoke-MBInPlaceUpdate -Source $package -Destination $outside -NoProcessStop | Out-Null } catch { $blocked=$true }
    if(-not $blocked) { throw 'Non-canonical target was not rejected.' }
    Write-Output 'PASS: four-file in-place update, ProgramData preservation, package boundaries, installed UI process matching, and runtime backup preservation after replacement plus immediate-restore failure.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
