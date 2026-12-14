Set-StrictMode -Version Latest

function Get-MBApplicationUpdateCanonicalPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
}
function Test-MBApplicationUpdateReceiptInstallRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReceiptInstallRoot,
        [Parameter(Mandatory)][string]$ExpectedInstallRoot
    )
    $receiptRoot = Get-MBApplicationUpdateCanonicalPath -Path $ReceiptInstallRoot
    $expectedRoot = Get-MBApplicationUpdateCanonicalPath -Path $ExpectedInstallRoot
    return [string]::Equals($receiptRoot,$expectedRoot,[StringComparison]::OrdinalIgnoreCase)
}

function Assert-MBApplicationUpdateDirectory {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Label)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw "$Label is not a regular directory; read-only preflight is blocked."
    }
    return $true
}

function Read-MBApplicationUpdateRecoveryJournal {
    param([Parameter(Mandatory)][string]$Path)
    # Deliberately parse raw JSON only. Never import or call the recovery module:
    # Read-MBRecoveryJournal can restore .previous and write to disk.
    $raw = [IO.File]::ReadAllText($Path)
    $journal = $raw | ConvertFrom-Json -ErrorAction Stop
    $deviceId = [guid]::Empty
    $transactionId = [guid]::Empty
    $created = [DateTime]::MinValue
    $updated = [DateTime]::MinValue
    if ($journal.SchemaVersion -ne 1 -or
        $journal.Operation -notin @('InstallRollback','Uninstall','EndpointDetach') -or
        -not [guid]::TryParse([string]$journal.DeviceId,[ref]$deviceId) -or
        -not [guid]::TryParse([string]$journal.TransactionId,[ref]$transactionId) -or
        -not [DateTime]::TryParse([string]$journal.CreatedUtc,[ref]$created) -or
        -not [DateTime]::TryParse([string]$journal.UpdatedUtc,[ref]$updated) -or
        $null -eq $journal.Steps -or @($journal.Steps).Count -eq 0) {
        throw 'Recovery journal schema, timestamps, or identity are invalid.'
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $pending = New-Object 'System.Collections.Generic.List[string]'
    foreach ($step in @($journal.Steps)) {
        if ([string]$step.Id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$' -or
            [string]$step.State -notin @('Pending','Running','Completed') -or
            [int]$step.Attempts -lt 0 -or -not $seen.Add([string]$step.Id)) {
            throw 'Recovery journal contains invalid or duplicate step data.'
        }
        if ([string]$step.State -ne 'Completed') { $pending.Add([string]$step.Id) }
    }
    return [pscustomobject]@{
        Path=[IO.Path]::GetFullPath($Path)
        Operation=[string]$journal.Operation
        TransactionId=$transactionId.ToString('D')
        DeviceId=$deviceId.ToString('D')
        PendingSteps=@($pending.ToArray())
        AllStepsCompleted=($pending.Count -eq 0)
    }
}

function Get-MBApplicationUpdatePreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallRoot,
        [Parameter(Mandatory)][string]$ProgramDataRoot
    )

    $reasons = New-Object 'System.Collections.Generic.List[string]'
    $evidence = New-Object 'System.Collections.Generic.List[object]'
    $status = 'SafeToProceed'
    $installFull = Get-MBApplicationUpdateCanonicalPath -Path $InstallRoot
    $dataFull = Get-MBApplicationUpdateCanonicalPath -Path $ProgramDataRoot
    $hasInstallContent = $false

    try {
        if (Assert-MBApplicationUpdateDirectory -Path $installFull -Label 'Application install root') {
            $children = @(Get-ChildItem -LiteralPath $installFull -Force -ErrorAction Stop)
            $hasInstallContent = ($children.Count -gt 0)
            if ($hasInstallContent) {
                $evidence.Add([pscustomobject]@{ Kind='ExistingInstallContent'; Path=$installFull; Count=$children.Count })
                $reasons.Add('Application files or directories already exist without an established receipt classification; preserve them and require component-scoped review.')
                if ($status -eq 'SafeToProceed') { $status='Ambiguous' }
            }
        }

        if (Assert-MBApplicationUpdateDirectory -Path $dataFull -Label 'ProgramData MicBridgeAPO root') {
            $apoReceipts = @(Get-ChildItem -LiteralPath $dataFull -File -Filter 'install-transaction-*.receipt' -Force -ErrorAction Stop)
            if ($apoReceipts.Count -gt 0) {
                Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
                foreach ($receipt in $apoReceipts) {
                    try {
                        $check = Test-MBInstallTransactionReceipt -ReceiptPath $receipt.FullName
                        if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound -or
                            -not (Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot ([string]$check.InstallRoot) -ExpectedInstallRoot $installFull) -or
                            $check.InstalledFilesVerified -or $check.OwnershipProven -or
                            $check.ComOwnershipProven -or $check.IsExecutionAuthorized) {
                            throw 'APO receipt verification returned incomplete or unsafe capability evidence.'
                        }
                        $evidence.Add([pscustomobject]@{
                            Kind='VerifiedApoTransactionReceipt'
                            Path=$receipt.FullName
                            TransactionId=[string]$check.TransactionId
                            ProductVersion=[string]$check.ProductVersion
                            ReceiptSchemaVersion=[int]$check.ReceiptSchemaVersion
                            DetachedSignatureVerified=[bool]$check.DetachedSignatureVerified
                            ProtectedFiles=@($check.InstalledFiles | ForEach-Object { [string]$_.RelativePath })
                        })
                    } catch {
                        $status='Blocked'
                        $reasons.Add("APO transaction receipt could not be verified; preserve it and stop: $($receipt.Name): $($_.Exception.Message)")
                    }
                }
                if ($status -ne 'Blocked') {
                    $status='Ambiguous'
                    $reasons.Add('APO receipts are present and verified, but their protected file sets must be reconciled with the signed application component before any file update.')
                }
            }

            # The first-generation installer on main used this ProgramData snapshot
            # before machine-bound APO transaction receipts existed. Treat it only as
            # historical evidence: never infer APO ownership or mutation authority.
            $legacyApoBackup = Join-Path $dataFull 'backup.json'
            if (Test-Path -LiteralPath $legacyApoBackup) {
                $legacyBackupItem = Get-Item -LiteralPath $legacyApoBackup -Force -ErrorAction Stop
                if ($legacyBackupItem.PSIsContainer -or
                    (($legacyBackupItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    $status='Blocked'
                    $reasons.Add('Legacy APO backup.json is not a regular file; preserve it and stop.')
                } else {
                    $evidence.Add([pscustomobject]@{
                        Kind='LegacyApoBackupSnapshot'
                        Path=[IO.Path]::GetFullPath($legacyApoBackup)
                        Length=[long]$legacyBackupItem.Length
                        LastWriteTimeUtc=$legacyBackupItem.LastWriteTimeUtc
                        IsReadOnly=$true
                        OwnershipProven=$false
                        ComOwnershipProven=$false
                        IsExecutionAuthorized=$false
                    })
                    if ($status -eq 'SafeToProceed') { $status='Ambiguous' }
                    $reasons.Add('A first-generation APO backup snapshot exists without a modern transaction receipt; preserve it as historical recovery evidence. It does not establish ownership or authorize APO/Registry changes.')
                }
            }

            $legacyDataReceipt = Join-Path $dataFull 'application-install.receipt'
            if (Test-Path -LiteralPath $legacyDataReceipt) {
                $item = Get-Item -LiteralPath $legacyDataReceipt -Force -ErrorAction Stop
                if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    $status='Blocked'
                    $reasons.Add('Legacy ProgramData application receipt is not a regular file; preserve it.')
                } else {
                    $evidence.Add([pscustomobject]@{ Kind='LegacyProgramDataApplicationReceipt'; Path=$legacyDataReceipt })
                    if ($status -eq 'SafeToProceed') { $status='Ambiguous' }
                    $reasons.Add('A legacy application receipt exists in ProgramData; its historical location requires explicit compatibility review.')
                }
            }

            $transactionDirectories = @(Get-ChildItem -LiteralPath $dataFull -Directory -Filter 'transactions-v2-*' -Force -ErrorAction Stop)
            foreach ($directory in $transactionDirectories) {
                if (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $status='Blocked'
                    $reasons.Add("Recovery transaction directory is a reparse point: $($directory.FullName)")
                    continue
                }

                # state.json is an install-time snapshot, not a recovery journal.
                # Read only the narrow state needed to correlate a started DLL replacement.
                $snapshotPath = Join-Path $directory.FullName 'state.json'
                $dllReplacementStarted = $false
                if (Test-Path -LiteralPath $snapshotPath -PathType Leaf) {
                    try {
                        $snapshotItem = Get-Item -LiteralPath $snapshotPath -Force -ErrorAction Stop
                        if (($snapshotItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                            throw 'Transaction state snapshot is a reparse point.'
                        }
                        $snapshot = ([IO.File]::ReadAllText($snapshotPath) | ConvertFrom-Json -ErrorAction Stop)
                        $startedProperty = $snapshot.PSObject.Properties['DllReplacementStarted']
                        if ($null -eq $startedProperty -or $startedProperty.Value -isnot [bool]) {
                            throw 'Transaction state snapshot does not contain a Boolean DllReplacementStarted field.'
                        }
                        $dllReplacementStarted = [bool]$startedProperty.Value
                        $evidence.Add([pscustomobject]@{
                            Kind='TransactionSnapshot'
                            Path=[IO.Path]::GetFullPath($snapshotPath)
                            TransactionDirectory=[IO.Path]::GetFullPath($directory.FullName)
                            DllReplacementStarted=$dllReplacementStarted
                        })
                    } catch {
                        $status='Blocked'
                        $reasons.Add("Transaction state snapshot is invalid or unreadable; preserve it and stop: $snapshotPath; $($_.Exception.Message)")
                    }
                }

                # Only current journals describe the current recovery state.
                # .previous is a retained backup and must not override a valid current journal.
                $completedInstallRollbackJournal = $false
                $currentJournalCount = 0
                foreach ($journalName in @('rollback-recovery.json','journal.json')) {
                    $journalPath = Join-Path $directory.FullName $journalName
                    if (-not (Test-Path -LiteralPath $journalPath -PathType Leaf)) { continue }
                    $currentJournalCount++
                    try {
                        $journalItem = Get-Item -LiteralPath $journalPath -Force -ErrorAction Stop
                        if (($journalItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                            throw 'Recovery journal is a reparse point.'
                        }
                        $journal = Read-MBApplicationUpdateRecoveryJournal -Path $journalPath
                        $evidence.Add([pscustomobject]@{
                            Kind='RecoveryJournal'
                            Path=$journal.Path
                            TransactionDirectory=[IO.Path]::GetFullPath($directory.FullName)
                            Operation=$journal.Operation
                            TransactionId=$journal.TransactionId
                            AllStepsCompleted=$journal.AllStepsCompleted
                            PendingSteps=@($journal.PendingSteps)
                        })
                        if (-not $journal.AllStepsCompleted) {
                            $status='Blocked'
                            $reasons.Add("Recovery journal has unfinished steps; no application update may proceed: $journalPath")
                        } else {
                            if ($journal.Operation -eq 'InstallRollback') { $completedInstallRollbackJournal = $true }
                            if ($status -eq 'SafeToProceed') {
                                $status='Ambiguous'
                                $reasons.Add("A completed current recovery journal remains as historical transaction evidence: $journalPath")
                            }
                        }
                    } catch {
                        $status='Blocked'
                        $reasons.Add("Recovery journal is invalid or unreadable; preserve it and stop: $journalPath; $($_.Exception.Message)")
                    }
                }

                $previousJournalPath = Join-Path $directory.FullName 'rollback-recovery.json.previous'
                if (Test-Path -LiteralPath $previousJournalPath -PathType Leaf) {
                    try {
                        $previousItem = Get-Item -LiteralPath $previousJournalPath -Force -ErrorAction Stop
                        if (($previousItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                            throw 'Previous recovery journal is a reparse point.'
                        }
                        $evidence.Add([pscustomobject]@{
                            Kind='RecoveryJournalPreviousBackup'
                            Path=[IO.Path]::GetFullPath($previousJournalPath)
                            TransactionDirectory=[IO.Path]::GetFullPath($directory.FullName)
                        })
                    } catch {
                        $status='Blocked'
                        $reasons.Add("Previous recovery journal backup is unsafe or unreadable; preserve it and stop: $previousJournalPath; $($_.Exception.Message)")
                    }
                }

                if ($dllReplacementStarted -and -not $completedInstallRollbackJournal) {
                    $status='Blocked'
                    $reasons.Add("DLL replacement was recorded as started but no completed current InstallRollback journal exists in this transaction directory: $($directory.FullName)")
                }
            }

            $indexRoot = Join-Path $dataFull 'ApplicationReceipts'
            if (Assert-MBApplicationUpdateDirectory -Path $indexRoot -Label 'Application receipt index root') {
                $indexChildren = @(Get-ChildItem -LiteralPath $indexRoot -Force -ErrorAction Stop)
                $pointerPath = Join-Path $indexRoot 'active.pointer'
                if (Test-Path -LiteralPath $pointerPath -PathType Leaf) {
                    try {
                        Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationReceiptIndex.psm1') -Force -ErrorAction Stop
                        Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationInstallReceipt.psm1') -Force -ErrorAction Stop
                        $active = Get-MBApplicationReceiptIndexActiveReceipt -StoreRoot $indexRoot
                        try {
                            $check = Test-MBApplicationInstallReceipt -ReceiptPath $active.ReceiptPath -ExpectedInstallRoot $installFull -VerifyInstalledFiles -IndexedReceipt
                            if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound -or
                                -not $check.InstalledFilesVerified -or $check.OwnershipProven -or
                                $check.ComOwnershipProven -or $check.IsExecutionAuthorized) {
                                throw 'Indexed application receipt verification returned incomplete or unsafe capability evidence.'
                            }
                            $evidence.Add([pscustomobject]@{
                                Kind='VerifiedIndexedApplicationReceipt'
                                Path=$active.ReceiptPath
                                ApplicationTransactionId=[string]$check.ApplicationTransactionId
                                ProductVersion=[string]$check.ProductVersion
                            })
                        } finally {
                            if ($null -ne $active.ReceiptBytes) { [Array]::Clear($active.ReceiptBytes,0,$active.ReceiptBytes.Length) }
                        }
                        if ($status -eq 'SafeToProceed') { $status='Ambiguous' }
                        $reasons.Add('An indexed application receipt is present and verified; component-scoped update compatibility must be established before publication.')
                    } catch {
                        $status='Blocked'
                        $reasons.Add("Active application receipt index could not be verified; preserve all index evidence and stop: $($_.Exception.Message)")
                    }
                } else {
                    $orphanReceipts = @($indexChildren | Where-Object {
                        $_.PSIsContainer -and $_.Name -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' -and
                        (Test-Path -LiteralPath (Join-Path $_.FullName 'receipt.bin') -PathType Leaf)
                    })
                    if ($orphanReceipts.Count -gt 0) {
                        $status='Ambiguous'
                        $evidence.Add([pscustomobject]@{ Kind='OrphanedIndexedApplicationReceipts'; Path=$indexRoot; Count=$orphanReceipts.Count })
                        $reasons.Add('Indexed application receipt files exist without an authenticated active pointer; preserve them and require manual/index recovery review.')
                    }
                }
            }
        }

        $legacyInstallReceipt = Join-Path $installFull 'application-install.receipt'
        if (Test-Path -LiteralPath $legacyInstallReceipt -PathType Leaf) {
            try {
                Import-Module (Join-Path $PSScriptRoot 'MicBridge.ApplicationInstallReceipt.psm1') -Force -ErrorAction Stop
                $check = Test-MBApplicationInstallReceipt -ReceiptPath $legacyInstallReceipt -ExpectedInstallRoot $installFull -VerifyInstalledFiles
                if (-not $check.ReceiptIntegrityVerified -or -not $check.MachineBound -or
                    -not $check.InstalledFilesVerified -or $check.OwnershipProven -or
                    $check.ComOwnershipProven -or $check.IsExecutionAuthorized) {
                    throw 'Legacy application receipt verification returned incomplete or unsafe capability evidence.'
                }
                $evidence.Add([pscustomobject]@{
                    Kind='VerifiedLegacyApplicationReceipt'
                    Path=$legacyInstallReceipt
                    ApplicationTransactionId=[string]$check.ApplicationTransactionId
                    ProductVersion=[string]$check.ProductVersion
                })
                if ($status -eq 'SafeToProceed') { $status='Ambiguous' }
                $reasons.Add('A legacy application receipt is present and verified; preserve it pending component-scoped update compatibility.')
            } catch {
                $status='Blocked'
                $reasons.Add("Legacy application receipt could not be verified; preserve it and stop: $($_.Exception.Message)")
            }
        }
    } catch {
        $status='Blocked'
        $reasons.Add("Read-only Application Update preflight failed closed: $($_.Exception.Message)")
    }

    if ($status -eq 'SafeToProceed' -and $hasInstallContent) {
        $status='Ambiguous'
        $reasons.Add('Existing install content is not classified by a verified application receipt.')
    }
    return [pscustomobject]@{
        Status=$status
        SafeToProceed=($status -eq 'SafeToProceed')
        Blocked=($status -eq 'Blocked')
        Ambiguous=($status -eq 'Ambiguous')
        IsReadOnly=$true
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        InstallRoot=$installFull
        ProgramDataRoot=$dataFull
        ExistingInstallContent=$hasInstallContent
        Evidence=@($evidence.ToArray())
        Reasons=@($reasons.ToArray())
        Note='This preflight only inventories and verifies existing evidence. It never repairs journals, changes ACLs, deletes, moves, rewrites, publishes, or authorizes APO/Registry/microphone mutations.'
    }
}


function ConvertTo-MBApplicationUpdateRelativePath {
    param([Parameter(Mandatory)][string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath) -or
        [IO.Path]::IsPathRooted($RelativePath) -or
        $RelativePath.Contains(':') -or
        $RelativePath -match '(^|[\\/])\.{1,2}([\\/]|$)') {
        throw 'Application update file inventory contains an invalid relative path.'
    }
    $normalized = $RelativePath.Replace('\','/')
    $parts = @($normalized -split '/')
    $reservedPattern = '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$'
    if ($parts.Count -eq 0 -or @($parts | Where-Object {
        [string]::IsNullOrWhiteSpace($_) -or $_.EndsWith('.') -or $_.EndsWith(' ') -or
        $_ -match '[*?]' -or $_ -match $reservedPattern
    }).Count -gt 0) {
        throw 'Application update file inventory contains an invalid Windows relative path.'
    }
    return ($parts -join '/')
}

function Compare-MBApplicationUpdateFileSets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$ApoReceiptFiles,
        [Parameter(Mandatory)][object[]]$ApplicationComponentFiles
    )
    $protected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($record in $ApoReceiptFiles) {
        $path = ConvertTo-MBApplicationUpdateRelativePath -RelativePath ([string]$record.RelativePath)
        if (-not $protected.Add($path)) {
            throw "APO receipt file inventory contains a duplicate path: $path"
        }
    }
    $seenApplication = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $classified = [Collections.Generic.List[object]]::new()
    $conflicts = [Collections.Generic.List[string]]::new()
    foreach ($record in $ApplicationComponentFiles) {
        $path = ConvertTo-MBApplicationUpdateRelativePath -RelativePath ([string]$record.RelativePath)
        if (-not $seenApplication.Add($path)) {
            throw "Application component file inventory contains a duplicate path: $path"
        }
        # The signed application component manifest is the ownership boundary for
        # application payload paths. An APO receipt may also list those same files
        # because older installers deployed them together; that historical overlap
        # must not freeze ordinary application updates. APO-specific binaries and
        # registration remain outside the application component and are not candidates.
        $listedByApoReceipt = $protected.Contains($path)
        # The APO runtime binary is updated only through the separate APO lifecycle.
        # Historical receipt overlap must not freeze ordinary application support files.
        $apoRuntimeBinary = [string]::Equals($path,'MicBridgeAPO.dll',[StringComparison]::OrdinalIgnoreCase)
        if ($apoRuntimeBinary -and $listedByApoReceipt) { $conflicts.Add($path) }
        $classified.Add([pscustomobject]@{
            RelativePath=$path
            ApoReceiptListed=$listedByApoReceipt
            ApoReceiptProtected=$apoRuntimeBinary
            Classification=$(if ($apoRuntimeBinary) { 'ApoRuntimeBinaryExcluded' } else { 'SignedApplicationComponentFile' })
            NotProtectedByApoReceipt=(-not $apoRuntimeBinary)
            UpdateEligible=$false
        })
    }
    return [pscustomobject]@{
        ComponentFiles=@($classified.ToArray())
        ProtectedConflicts=@($conflicts.ToArray())
        # Exclude only the APO runtime binary; ordinary signed app files remain candidates.
        UnprotectedComponentCandidates=@($classified | Where-Object { $_.NotProtectedByApoReceipt } | ForEach-Object { $_.RelativePath })
        HasProtectedConflicts=($conflicts.Count -gt 0)
        IsReadOnly=$true
        OwnershipProven=$false
        IsExecutionAuthorized=$false
    }
}

function New-MBApplicationUpdateReadOnlyPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ExpectedInstallRoot,
        [Parameter(Mandatory)][object]$ComponentVerification,
        [Parameter()][string[]]$ApoReceiptPaths=@()
    )
    $installRoot=Get-MBApplicationUpdateCanonicalPath -Path $ExpectedInstallRoot
    if (-not $ComponentVerification.ComponentManifestVerified -or
        -not $ComponentVerification.ComponentFilesVerified -or
        -not $ComponentVerification.ComponentFilesPinned -or
        $ComponentVerification.OwnershipProven -or
        $ComponentVerification.IsExecutionAuthorized -or
        $null -eq $ComponentVerification.VerifiedFiles -or
        @($ComponentVerification.VerifiedFiles).Count -eq 0) {
        throw 'A read-only update plan requires a pinned, verified application component receipt binding.'
    }

    Import-Module (Join-Path $PSScriptRoot 'MicBridge.InstallTransactionReceipt.psm1') -Force -ErrorAction Stop
    $protectedFiles=New-Object 'System.Collections.Generic.List[object]'
    $receiptInventory=New-Object 'System.Collections.Generic.List[object]'
    foreach ($receiptPath in @($ApoReceiptPaths)) {
        if ([string]::IsNullOrWhiteSpace($receiptPath)) {
            throw 'An APO receipt path is empty.'
        }
        # Authenticate the actual on-disk receipt. Do not accept caller-supplied
        # objects or booleans as evidence of DPAPI, machine binding, or signature validity.
        # Deliberately omit -VerifyInstalledFiles: application files may have changed
        # since APO installed them, while the authenticated receipt path list remains protected.
        $receipt=Test-MBInstallTransactionReceipt -ReceiptPath $receiptPath
        if (-not $receipt.IsReadOnly -or -not $receipt.ReceiptIntegrityVerified -or
            -not $receipt.MachineBound -or $receipt.InstalledFilesVerified -or
            $receipt.OwnershipProven -or $receipt.ComOwnershipProven -or
            $receipt.IsExecutionAuthorized -or
            -not (Test-MBApplicationUpdateReceiptInstallRoot -ReceiptInstallRoot ([string]$receipt.InstallRoot) -ExpectedInstallRoot $installRoot)) {
            throw 'An APO receipt failed integrity, machine-binding, install-root, or capability checks.'
        }
        if ($receipt.DetachedSignatureRequired -and -not $receipt.DetachedSignatureVerified) {
            throw 'An APO receipt requires a detached signature that has not been verified.'
        }
        $receiptInventory.Add([pscustomobject]@{
            ReceiptPath=[IO.Path]::GetFullPath($receiptPath)
            TransactionId=[string]$receipt.TransactionId
            ProductVersion=[string]$receipt.ProductVersion
            ReceiptSchemaVersion=[int]$receipt.ReceiptSchemaVersion
            DetachedSignatureVerified=[bool]$receipt.DetachedSignatureVerified
            Classification='UnresolvedHistory'
        })
        foreach ($record in @($receipt.InstalledFiles)) {
            # Keep every authenticated historical receipt path protected until a
            # separately verified archive/transition record exists. Classification
            # never removes a path from this preservation set.
            $protectedFiles.Add([pscustomobject]@{ RelativePath=[string]$record.RelativePath })
        }
    }

    $receiptSelection=$null
    $receiptClassificationBasis='NoApoReceipts'
    if ($receiptInventory.Count -eq 1) {
        $receiptSelection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receiptInventory | ForEach-Object { $_.ReceiptPath })
        $receiptClassificationBasis='SingleAuthenticatedReceipt'
    } elseif ($receiptInventory.Count -gt 1) {
        # APO receipts are stored beside the install/upgrade diagnostic logs
        # under ProgramData\MicBridgeAPO. Derive the log root from the authenticated
        # receipt location, never from Program Files or a caller-supplied path.
        $receiptLogRoot=Split-Path -Parent ([IO.Path]::GetFullPath([string]$receiptInventory[0].ReceiptPath))
        $installLog=Join-Path $receiptLogRoot 'Install.log'
        $upgradeLog=Join-Path $receiptLogRoot 'Upgrade.log'
        if ((Test-Path -LiteralPath $installLog -PathType Leaf) -and (Test-Path -LiteralPath $upgradeLog -PathType Leaf)) {
            $receiptSelection=Select-MBActiveInstallTransactionReceipt -ReceiptPaths @($receiptInventory | ForEach-Object { $_.ReceiptPath }) -InstallLogPath $installLog -UpgradeLogPath $upgradeLog
            $receiptClassificationBasis='AuthenticatedReceiptsAndCorrelatedLogs'
        } else {
            $receiptClassificationBasis='MultipleReceiptsWithoutCompleteLineageLogs'
        }
    }
    if ($null -ne $receiptSelection) {
        foreach ($item in $receiptInventory) {
            if ($item.TransactionId -eq $receiptSelection.ActiveTransactionId) {
                $item.Classification='Active'
            } elseif (@($receiptSelection.SupersededReceipts | Where-Object { $_.TransactionId -eq $item.TransactionId }).Count -gt 0) {
                $item.Classification='Superseded'
            } elseif (@($receiptSelection.SkippedRolledBackReceipts | Where-Object { $_.TransactionId -eq $item.TransactionId }).Count -gt 0) {
                $item.Classification='RolledBack'
            } else {
                $item.Classification='UnresolvedHistory'
            }
        }
    }

    $classification=Compare-MBApplicationUpdateFileSets -ApoReceiptFiles @($protectedFiles.ToArray()) -ApplicationComponentFiles @($ComponentVerification.VerifiedFiles)
    $status=if ($classification.HasProtectedConflicts) { 'ProtectedFileConflict' } else { 'CandidatePlanOnly' }
    return [pscustomobject]@{
        Status=$status
        InstallRoot=$installRoot
        ComponentId=[string]$ComponentVerification.ComponentId
        ComponentVersion=[string]$ComponentVerification.ComponentVersion
        VerifiedComponentFileCount=@($ComponentVerification.VerifiedFiles).Count
        ProtectedComponentFiles=@($classification.ComponentFiles | Where-Object { $_.ApoReceiptProtected } | ForEach-Object { $_.RelativePath })
        ApoReceiptClassificationBasis=$receiptClassificationBasis
        ApoReceiptClassifications=@($receiptInventory.ToArray())
        CandidateFiles=@($classification.UnprotectedComponentCandidates)
        UpdateEligible=$false
        IsReadOnly=$true
        OwnershipProven=$false
        ComOwnershipProven=$false
        IsExecutionAuthorized=$false
        Note='This is a read-only comparison plan. CandidateFiles are not permission to replace files; no file, receipt, registry entry, ACL, APO state, or microphone setting is changed.'
    }
}

Export-ModuleMember -Function Get-MBApplicationUpdatePreflight,Test-MBApplicationUpdateReceiptInstallRoot,Compare-MBApplicationUpdateFileSets,New-MBApplicationUpdateReadOnlyPlan
