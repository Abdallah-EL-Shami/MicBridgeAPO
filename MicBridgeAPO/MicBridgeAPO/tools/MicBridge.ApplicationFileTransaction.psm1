Set-StrictMode -Version Latest

function Write-MBApplicationTransactionEvent {
    param(
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][string]$Phase,
        [Parameter(Mandatory)][ValidateSet('Started','Succeeded','Failed','Checkpoint','Warning')][string]$Status,
        [string]$Message='',
        [string]$ErrorType=''
    )
    $tx=[IO.Path]::GetFullPath($TransactionDirectory)
    if(-not (Test-Path -LiteralPath $tx -PathType Container) -or -not (Test-MBApplicationTransactionAcl -Path $tx)) {
        throw 'Cannot write transaction diagnostics: transaction directory is missing or its ACL is unsafe.'
    }
    $id=[IO.Path]::GetFileName($tx).Substring(18)
    $now=[DateTimeOffset]::Now
    $zone=[TimeZoneInfo]::Local
    $record=[ordered]@{
        TimestampLocal=$now.ToString('o')
        TimeZone=$zone.Id
        UtcOffset=$now.Offset.ToString()
        TransactionId=$id
        Operation=$Operation
        Phase=$Phase
        Status=$Status
        Message=$Message
        ErrorType=$ErrorType
    }
    $line=(ConvertTo-Json -InputObject $record -Compress -Depth 4)+[Environment]::NewLine
    $bytes=[Text.UTF8Encoding]::new($false).GetBytes($line)
    $path=Join-Path $tx 'events.jsonl'
    $stream=[IO.File]::Open($path,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Get-MBApplicationFileHash {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
}
function ConvertTo-MBApplicationTransactionPathKey {
    param([Parameter(Mandatory)][string]$RelativePath)
    $segments=$RelativePath -split '[\\/]'
    $reservedPattern='^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\\..*)?
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Root)
    try {
        $full=[IO.Path]::GetFullPath($Path)
        $rootFull=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
        $base=$rootFull+[IO.Path]::DirectorySeparatorChar
        if(-not $full.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)) { return $false }
        $current=$full
        while($true) {
            if(Test-Path -LiteralPath $current) {
                $item=Get-Item -LiteralPath $current -Force -ErrorAction Stop
                if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
            if($current.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase)) { break }
            $parent=[IO.Directory]::GetParent($current)
            if($null -eq $parent) { return $false }
            $current=$parent.FullName.TrimEnd('\','/')
            if(-not ($current.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase) -or $current.StartsWith($base,[StringComparison]::OrdinalIgnoreCase))) { return $false }
        }
        return $true
    } catch { return $false }
}
function Set-MBApplicationTransactionAcl {
    param([Parameter(Mandatory)][string]$Path)
    $full=[IO.Path]::GetFullPath($Path)
    $item=Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if(-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Application transaction root must be a regular directory.'
    }
    $security=[Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true,$false)
    $principals=@(
        [Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'),
        [Security.Principal.WindowsIdentity]::GetCurrent().User
    )
    foreach($sid in $principals) {
        $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
        [void]$security.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $full -AclObject $security -ErrorAction Stop
    $verified=Get-Acl -LiteralPath $full -ErrorAction Stop
    if(-not $verified.AreAccessRulesProtected) { throw 'Application transaction ACL inheritance was not disabled.' }
    $allowed=@($verified.Access | Where-Object { $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl) })
    foreach($sid in $principals) {
        if(-not (@($allowed | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid.Value }).Count)) {
            throw 'Application transaction ACL is missing a required trusted principal.'
        }
    }
    return $true
}
function Test-MBApplicationTransactionAcl {
    param([Parameter(Mandatory)][string]$Path)
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if(-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { return $false }
    $acl=Get-Acl -LiteralPath $Path -ErrorAction Stop
    if(-not $acl.AreAccessRulesProtected) { return $false }
    $required=@('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    $allowed=@($acl.Access | Where-Object { $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl) })
    foreach($sid in $required) {
        if(-not (@($allowed | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid }).Count)) { return $false }
    }
    foreach($ace in $acl.Access) {
        if($ace.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow) {
            $sid=$ace.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
            if($sid -notin $required -and ($ace.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Write)) { return $false }
        }
    }
    return $true
}
function Write-MBApplicationFileDurable {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][byte[]]$Bytes)
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $stream.Write($Bytes,0,$Bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Invoke-MBApplicationAtomicReplace {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    $destination=[IO.Path]::GetFullPath($DestinationPath)
    $parent=[IO.Path]::GetDirectoryName($destination)
    if(-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    $temp=Join-Path $parent ('.'+[IO.Path]::GetFileName($destination)+'.'+[guid]::NewGuid().ToString('N')+'.publish')
    $replaceBackup=$temp+'.previous'
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $temp -ErrorAction Stop
        $stream=[IO.File]::Open($temp,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
        try { $stream.Flush($true) } finally { $stream.Dispose() }
        if((Get-MBApplicationFileHash $temp) -ne $ExpectedSha256) { throw 'Atomic publication staging hash mismatch.' }
        if(Test-Path -LiteralPath $destination -PathType Leaf) {
            [IO.File]::Replace($temp,$destination,$replaceBackup)
            if(Test-Path -LiteralPath $replaceBackup) { Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction Stop }
        } elseif(Test-Path -LiteralPath $destination) {
            throw 'Atomic publication destination is not a regular file.'
        } else {
            [IO.File]::Move($temp,$destination)
        }
        if((Get-MBApplicationFileHash $destination) -ne $ExpectedSha256) { throw 'Atomic publication destination hash mismatch.' }
    } finally {
        if(Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}
function Save-MBApplicationFileJournal {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][object]$Journal)
    $tmp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    $backup=$tmp+'.previous'
    $bytes=[Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Journal -Depth 12))
    try {
        Write-MBApplicationFileDurable -Path $tmp -Bytes $bytes
        if(Test-Path -LiteralPath $Path -PathType Leaf) {
            [IO.File]::Replace($tmp,$Path,$backup)
            if(Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop }
        } else { [IO.File]::Move($tmp,$Path) }
    } finally {
        if(Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
function Get-MBApplicationFileJournal {
    param([Parameter(Mandatory)][string]$TransactionDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory)
    if([IO.Path]::GetFileName($tx) -notmatch '^application-files-[A-Fa-f0-9-]{36}$') { throw 'Transaction directory name is not application-transaction-owned.' }
    if(-not (Test-MBApplicationTransactionAcl -Path $tx)) { throw 'Application transaction directory ACL is unsafe.' }
    $path=Join-Path $tx 'transaction.json'
    if(-not (Test-Path -LiteralPath $path -PathType Leaf) -or -not (Test-MBApplicationFileSafePath -Path $path -Root $tx)) { throw 'Application file transaction journal is missing or unsafe.' }
    $j=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if($j.SchemaVersion -ne 1 -or [string]$j.TransactionId -ne [IO.Path]::GetFileName($tx).Substring(18)) { throw 'Application file transaction identity or schema is invalid.' }
    return $j
}
function Invoke-MBApplicationFileTransactionCore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceDirectory,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [string[]]$ProtectedFiles=@(),
        [ValidateSet('AfterStage','AfterBackup','AfterPublish')][string]$FaultAt
    )
    $source=[IO.Path]::GetFullPath($SourceDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $id=[IO.Path]::GetFileName($tx).Substring(18)
    if([IO.Path]::GetFileName($tx) -notmatch '^application-files-[A-Fa-f0-9-]{36}$' -or $id -notmatch '^[A-Fa-f0-9-]{36}$') { throw 'Invalid application transaction directory.' }
    if(-not (Test-Path -LiteralPath $source -PathType Container) -or -not (Test-Path -LiteralPath $install -PathType Container)) { throw 'Source and install directories must already exist.' }
    if(Test-Path -LiteralPath $tx) { throw 'Transaction directory already exists.' }
    $seen=@{}
    $protected=@{}
    foreach($protectedPath in @($ProtectedFiles)) {
        $protectedKey=ConvertTo-MBApplicationTransactionPathKey -RelativePath ([string]$protectedPath)
        if($protected.ContainsKey($protectedKey)) { throw "Duplicate protected application path: $protectedPath" }
        $protected[$protectedKey]=$true
    }
    $plan=@()
    foreach($f in $Files) {
        $rel=[string]$f.RelativePath
        $segments=$rel -split '[\\/]'
        $reservedPattern='^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$'
        if([string]::IsNullOrWhiteSpace($rel) -or $rel.Contains(':') -or $rel.StartsWith('/') -or $rel.StartsWith('\') -or $rel -match '[*?]' -or
            @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' -or $_.EndsWith('.') -or $_.EndsWith(' ') -or $_ -match $reservedPattern }).Count -gt 0) {
            throw "Unsafe relative payload path: $rel"
        }
        $key=($segments -join '\').ToLowerInvariant()
        if($seen.ContainsKey($key)) { throw "Duplicate application payload path (case/slash insensitive): $rel" }
        if($protected.ContainsKey($key)) { throw "Application payload path is protected by an APO receipt: $rel" }
        $seen[$key]=$true
        $src=Join-Path $source $rel
        if(-not (Test-MBApplicationFileSafePath -Path $src -Root $source) -or -not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Payload file is missing or unsafe: $rel" }
        $hash=Get-MBApplicationFileHash $src
        if([string]$f.Sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or $hash -ne ([string]$f.Sha256).ToUpperInvariant()) { throw "Payload hash mismatch: $rel" }
        $dest=Join-Path $install $rel
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Install destination traverses a reparse point: $rel" }
        $exists=Test-Path -LiteralPath $dest
        if($exists -and -not (Test-Path -LiteralPath $dest -PathType Leaf)) { throw "Install destination is not a regular file: $rel" }
        $plan += [pscustomobject]@{RelativePath=$rel;Source=$src;NewSha256=$hash;Existed=$exists;OriginalSha256=$(if($exists){Get-MBApplicationFileHash $dest}else{$null})}
    }
    if($plan.Count -eq 0) { throw 'Application file transaction cannot be empty.' }
    New-Item -ItemType Directory -Path $tx -ErrorAction Stop | Out-Null
    Set-MBApplicationTransactionAcl -Path $tx | Out-Null
    Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Initialize' -Status 'Started' -Message ("Preparing {0} managed files." -f $plan.Count)
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Stage' -Status 'Started' -Message 'Copying and verifying staged payload.'
        foreach($p in $plan) {
            $staged=Join-Path $stage $p.RelativePath
            $backupFile=Join-Path $backup $p.RelativePath
            $parent=Split-Path -Parent $staged; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            $parent=Split-Path -Parent $backupFile; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item -LiteralPath $p.Source -Destination $staged -ErrorAction Stop
            if((Get-MBApplicationFileHash $staged) -ne $p.NewSha256) { throw "Staged payload hash mismatch: $($p.RelativePath)" }
            $backupHash=$null
            if($p.Existed) {
                Copy-Item -LiteralPath (Join-Path $install $p.RelativePath) -Destination $backupFile -ErrorAction Stop
                $backupHash=Get-MBApplicationFileHash $backupFile
                if($backupHash -ne $p.OriginalSha256) { throw "Durable backup hash mismatch: $($p.RelativePath)" }
                $stream=[IO.File]::Open($backupFile,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read); try{$stream.Flush($true)}finally{$stream.Dispose()}
            }
            $entries += [pscustomobject]@{RelativePath=$p.RelativePath;StagedPath=$staged;BackupPath=$(if($p.Existed){$backupFile}else{$null});Existed=$p.Existed;OriginalSha256=$p.OriginalSha256;BackupSha256=$backupHash;NewSha256=$p.NewSha256;State='Staged'}
        }
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Stage' -Status 'Succeeded' -Message ("Staged and hash-verified {0} files." -f $entries.Count)
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Backup' -Status 'Succeeded' -Message ("Verified durable backups for {0} files." -f @($entries | Where-Object { $_.Existed }).Count)
        $journal=[pscustomobject]@{SchemaVersion=1;TransactionId=$id;State='Staged';InstallRoot=$install;Entries=@($entries)}
        Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAt -eq 'AfterStage') { throw 'Injected fault after staging.' }
        foreach($e in $journal.Entries) {
            if($e.Existed -and $e.BackupSha256 -ne $e.OriginalSha256) { throw "Backup verification failed: $($e.RelativePath)" }
        }
        $journal.State='BackedUp'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAt -eq 'AfterBackup') { throw 'Injected fault after backup.' }
        foreach($e in $journal.Entries) {
            $dest=Join-Path $install $e.RelativePath
            Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'PublishFile' -Status 'Started' -Message 'Publishing next verified file.'
            if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Destination became unsafe: $($e.RelativePath)" }
            if($e.Existed) {
                if((Get-MBApplicationFileHash $dest) -ne $e.OriginalSha256) { throw "Destination changed after snapshot: $($e.RelativePath)" }
                Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
            } else {
                if(Test-Path -LiteralPath $dest) { throw "Destination appeared after snapshot: $($e.RelativePath)" }
                $parent=Split-Path -Parent $dest; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
            }
            if((Get-MBApplicationFileHash $dest) -ne $e.NewSha256) { throw "Published file hash mismatch: $($e.RelativePath)" }
            Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'PublishFile' -Status 'Succeeded' -Message 'File publication and destination hash verification succeeded.'
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Publish' -Status 'Checkpoint' -Message 'All file publication checkpoints completed.'
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Invoke-MBApplicationFileTransactionResumeCore {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $journal=Get-MBApplicationFileJournal -TransactionDirectory $tx
    if(-not $install.Equals([string]$journal.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Install root differs from transaction journal.' }
    if([string]$journal.State -eq 'RolledBack') { throw 'A rolled-back application transaction cannot be resumed.' }
    if([string]$journal.State -notin @('Staged','BackedUp','Published')) { throw 'Application transaction state cannot be resumed.' }

    # Validate every staged file, backup and destination before publishing any file.
    foreach($e in $journal.Entries) {
        $staged=[string]$e.StagedPath
        if(-not (Test-MBApplicationFileSafePath -Path $staged -Root (Join-Path $tx 'stage')) -or
            -not (Test-Path -LiteralPath $staged -PathType Leaf) -or
            (Get-MBApplicationFileHash $staged) -ne [string]$e.NewSha256) {
            throw "Staged application file is missing or changed: $($e.RelativePath)"
        }
        if($e.Existed) {
            if(-not (Test-MBApplicationFileSafePath -Path $e.BackupPath -Root (Join-Path $tx 'backup')) -or
                -not (Test-Path -LiteralPath $e.BackupPath -PathType Leaf) -or
                (Get-MBApplicationFileHash $e.BackupPath) -ne [string]$e.BackupSha256 -or
                [string]$e.BackupSha256 -ne [string]$e.OriginalSha256) {
                throw "Application backup is missing or changed: $($e.RelativePath)"
            }
        }
        $dest=Join-Path $install $e.RelativePath
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Unsafe application destination: $($e.RelativePath)" }
        if(Test-Path -LiteralPath $dest -PathType Leaf) {
            $current=Get-MBApplicationFileHash $dest
            if($current -ne [string]$e.NewSha256 -and (-not $e.Existed -or $current -ne [string]$e.OriginalSha256)) {
                throw "Application destination changed outside this transaction: $($e.RelativePath)"
            }
        } elseif($e.Existed) {
            throw "Original application destination is missing: $($e.RelativePath)"
        }
    }

    foreach($e in $journal.Entries) {
        $dest=Join-Path $install $e.RelativePath
        $currentExists=Test-Path -LiteralPath $dest -PathType Leaf
        $alreadyPublished=$false
        if($currentExists) { $alreadyPublished=(Get-MBApplicationFileHash $dest) -eq [string]$e.NewSha256 }
        if(-not $alreadyPublished) {
            $parent=Split-Path -Parent $dest
            if(-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null }
            Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
        }
        $e.State='Published'
        Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    }
    $journal.State='Published'
    Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;TransactionId=$journal.TransactionId;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
}
function Invoke-MBApplicationFileTransactionRestoreCore {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore,[switch]$FaultAfterFirstRestoreBeforeJournal)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $journal=Get-MBApplicationFileJournal -TransactionDirectory $tx
    if(-not $install.Equals([string]$journal.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Install root differs from transaction journal.' }
    # Complete preflight before the first write: foreign edits and damaged backups block all rollback.
    foreach($e in $journal.Entries) {
        $dest=Join-Path $install $e.RelativePath
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Unsafe rollback destination: $($e.RelativePath)" }
        if(Test-Path -LiteralPath $dest) {
            if(-not (Test-Path -LiteralPath $dest -PathType Leaf)) { throw "Rollback destination is not a regular file: $($e.RelativePath)" }
            $h=Get-MBApplicationFileHash $dest
            if($h -ne $e.NewSha256 -and (-not $e.Existed -or $h -ne $e.OriginalSha256)) { throw "Foreign destination change; refusing rollback: $($e.RelativePath)" }
        } elseif($e.Existed) { throw "Original destination unexpectedly missing: $($e.RelativePath)" }
        if($e.Existed) {
            if(-not (Test-MBApplicationFileSafePath -Path $e.BackupPath -Root (Join-Path $tx 'backup')) -or (Get-MBApplicationFileHash $e.BackupPath) -ne $e.BackupSha256) { throw "Backup missing, unsafe or corrupt: $($e.RelativePath)" }
        }
    }
    $restored=0
    $rollbackEntries=@($journal.Entries)
    for($entryIndex=$rollbackEntries.Count-1; $entryIndex -ge 0; $entryIndex--) {
        $e=$rollbackEntries[$entryIndex]
        $dest=Join-Path $install $e.RelativePath
        if($e.Existed) {
            if((Get-MBApplicationFileHash $dest) -ne $e.OriginalSha256) {
                Invoke-MBApplicationAtomicReplace -SourcePath $e.BackupPath -DestinationPath $dest -ExpectedSha256 $e.OriginalSha256
            }
        } elseif(Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction Stop }
        if($FaultAfterFirstRestoreBeforeJournal -and $restored -eq 0) { throw 'Injected fault after destination restore but before journal update.' }
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
function New-MBApplicationFileTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceDirectory,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [ValidateSet('AfterStage','AfterBackup','AfterPublish')][string]$FaultAt
    )
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        if(Test-Path -LiteralPath $tx -PathType Container) { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Execution' -Status 'Started' -Message 'Application file transaction requested.' }
        $result=Invoke-MBApplicationFileTransactionCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Publish' -Status 'Succeeded' -Message ("Published and verified {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Execution' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
function Resume-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Started' -Message 'Resume requested.'
        $result=Invoke-MBApplicationFileTransactionResumeCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Succeeded' -Message ("Verified published state for {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore,[switch]$FaultAfterFirstRestoreBeforeJournal)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Started' -Message 'Rollback requested.'
        $result=Invoke-MBApplicationFileTransactionRestoreCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Succeeded' -Message ("Restored transaction state for {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Resume-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction

    if([string]::IsNullOrWhiteSpace($RelativePath) -or $RelativePath.Contains(':') -or
        $RelativePath.StartsWith('/') -or $RelativePath.StartsWith('\\') -or
        $RelativePath -match '[*?]' -or
        @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' -or $_.EndsWith('.') -or $_.EndsWith(' ') -or $_ -match $reservedPattern }).Count -gt 0) {
        throw "Unsafe protected application path: $RelativePath"
    }
    return ($segments -join '\\').ToLowerInvariant()
}
function Test-MBApplicationFileSafePath {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Root)
    try {
        $full=[IO.Path]::GetFullPath($Path)
        $rootFull=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
        $base=$rootFull+[IO.Path]::DirectorySeparatorChar
        if(-not $full.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)) { return $false }
        $current=$full
        while($true) {
            if(Test-Path -LiteralPath $current) {
                $item=Get-Item -LiteralPath $current -Force -ErrorAction Stop
                if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
            if($current.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase)) { break }
            $parent=[IO.Directory]::GetParent($current)
            if($null -eq $parent) { return $false }
            $current=$parent.FullName.TrimEnd('\','/')
            if(-not ($current.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase) -or $current.StartsWith($base,[StringComparison]::OrdinalIgnoreCase))) { return $false }
        }
        return $true
    } catch { return $false }
}
function Set-MBApplicationTransactionAcl {
    param([Parameter(Mandatory)][string]$Path)
    $full=[IO.Path]::GetFullPath($Path)
    $item=Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if(-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Application transaction root must be a regular directory.'
    }
    $security=[Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true,$false)
    $principals=@(
        [Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'),
        [Security.Principal.WindowsIdentity]::GetCurrent().User
    )
    foreach($sid in $principals) {
        $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
        [void]$security.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $full -AclObject $security -ErrorAction Stop
    $verified=Get-Acl -LiteralPath $full -ErrorAction Stop
    if(-not $verified.AreAccessRulesProtected) { throw 'Application transaction ACL inheritance was not disabled.' }
    $allowed=@($verified.Access | Where-Object { $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl) })
    foreach($sid in $principals) {
        if(-not (@($allowed | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid.Value }).Count)) {
            throw 'Application transaction ACL is missing a required trusted principal.'
        }
    }
    return $true
}
function Test-MBApplicationTransactionAcl {
    param([Parameter(Mandatory)][string]$Path)
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if(-not $item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { return $false }
    $acl=Get-Acl -LiteralPath $Path -ErrorAction Stop
    if(-not $acl.AreAccessRulesProtected) { return $false }
    $required=@('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    $allowed=@($acl.Access | Where-Object { $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and (($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl) })
    foreach($sid in $required) {
        if(-not (@($allowed | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid }).Count)) { return $false }
    }
    foreach($ace in $acl.Access) {
        if($ace.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow) {
            $sid=$ace.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
            if($sid -notin $required -and ($ace.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Write)) { return $false }
        }
    }
    return $true
}
function Write-MBApplicationFileDurable {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][byte[]]$Bytes)
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $stream.Write($Bytes,0,$Bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Invoke-MBApplicationAtomicReplace {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    $destination=[IO.Path]::GetFullPath($DestinationPath)
    $parent=[IO.Path]::GetDirectoryName($destination)
    if(-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    $temp=Join-Path $parent ('.'+[IO.Path]::GetFileName($destination)+'.'+[guid]::NewGuid().ToString('N')+'.publish')
    $replaceBackup=$temp+'.previous'
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $temp -ErrorAction Stop
        $stream=[IO.File]::Open($temp,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
        try { $stream.Flush($true) } finally { $stream.Dispose() }
        if((Get-MBApplicationFileHash $temp) -ne $ExpectedSha256) { throw 'Atomic publication staging hash mismatch.' }
        if(Test-Path -LiteralPath $destination -PathType Leaf) {
            [IO.File]::Replace($temp,$destination,$replaceBackup)
            if(Test-Path -LiteralPath $replaceBackup) { Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction Stop }
        } elseif(Test-Path -LiteralPath $destination) {
            throw 'Atomic publication destination is not a regular file.'
        } else {
            [IO.File]::Move($temp,$destination)
        }
        if((Get-MBApplicationFileHash $destination) -ne $ExpectedSha256) { throw 'Atomic publication destination hash mismatch.' }
    } finally {
        if(Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}
function Save-MBApplicationFileJournal {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][object]$Journal)
    $tmp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    $backup=$tmp+'.previous'
    $bytes=[Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Journal -Depth 12))
    try {
        Write-MBApplicationFileDurable -Path $tmp -Bytes $bytes
        if(Test-Path -LiteralPath $Path -PathType Leaf) {
            [IO.File]::Replace($tmp,$Path,$backup)
            if(Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop }
        } else { [IO.File]::Move($tmp,$Path) }
    } finally {
        if(Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
function Get-MBApplicationFileJournal {
    param([Parameter(Mandatory)][string]$TransactionDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory)
    if([IO.Path]::GetFileName($tx) -notmatch '^application-files-[A-Fa-f0-9-]{36}$') { throw 'Transaction directory name is not application-transaction-owned.' }
    if(-not (Test-MBApplicationTransactionAcl -Path $tx)) { throw 'Application transaction directory ACL is unsafe.' }
    $path=Join-Path $tx 'transaction.json'
    if(-not (Test-Path -LiteralPath $path -PathType Leaf) -or -not (Test-MBApplicationFileSafePath -Path $path -Root $tx)) { throw 'Application file transaction journal is missing or unsafe.' }
    $j=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if($j.SchemaVersion -ne 1 -or [string]$j.TransactionId -ne [IO.Path]::GetFileName($tx).Substring(18)) { throw 'Application file transaction identity or schema is invalid.' }
    return $j
}
function Invoke-MBApplicationFileTransactionCore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceDirectory,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [ValidateSet('AfterStage','AfterBackup','AfterPublish')][string]$FaultAt
    )
    $source=[IO.Path]::GetFullPath($SourceDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $id=[IO.Path]::GetFileName($tx).Substring(18)
    if([IO.Path]::GetFileName($tx) -notmatch '^application-files-[A-Fa-f0-9-]{36}$' -or $id -notmatch '^[A-Fa-f0-9-]{36}$') { throw 'Invalid application transaction directory.' }
    if(-not (Test-Path -LiteralPath $source -PathType Container) -or -not (Test-Path -LiteralPath $install -PathType Container)) { throw 'Source and install directories must already exist.' }
    if(Test-Path -LiteralPath $tx) { throw 'Transaction directory already exists.' }
    $seen=@{}
    $plan=@()
    foreach($f in $Files) {
        $rel=[string]$f.RelativePath
        $segments=$rel -split '[\\/]'
        $reservedPattern='^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$'
        if([string]::IsNullOrWhiteSpace($rel) -or $rel.Contains(':') -or $rel.StartsWith('/') -or $rel.StartsWith('\') -or $rel -match '[*?]' -or
            @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' -or $_.EndsWith('.') -or $_.EndsWith(' ') -or $_ -match $reservedPattern }).Count -gt 0) {
            throw "Unsafe relative payload path: $rel"
        }
        $key=($segments -join '\').ToLowerInvariant()
        if($seen.ContainsKey($key)) { throw "Duplicate application payload path (case/slash insensitive): $rel" }
        $seen[$key]=$true
        $src=Join-Path $source $rel
        if(-not (Test-MBApplicationFileSafePath -Path $src -Root $source) -or -not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Payload file is missing or unsafe: $rel" }
        $hash=Get-MBApplicationFileHash $src
        if([string]$f.Sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or $hash -ne ([string]$f.Sha256).ToUpperInvariant()) { throw "Payload hash mismatch: $rel" }
        $dest=Join-Path $install $rel
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Install destination traverses a reparse point: $rel" }
        $exists=Test-Path -LiteralPath $dest
        if($exists -and -not (Test-Path -LiteralPath $dest -PathType Leaf)) { throw "Install destination is not a regular file: $rel" }
        $plan += [pscustomobject]@{RelativePath=$rel;Source=$src;NewSha256=$hash;Existed=$exists;OriginalSha256=$(if($exists){Get-MBApplicationFileHash $dest}else{$null})}
    }
    if($plan.Count -eq 0) { throw 'Application file transaction cannot be empty.' }
    New-Item -ItemType Directory -Path $tx -ErrorAction Stop | Out-Null
    Set-MBApplicationTransactionAcl -Path $tx | Out-Null
    Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Initialize' -Status 'Started' -Message ("Preparing {0} managed files." -f $plan.Count)
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Stage' -Status 'Started' -Message 'Copying and verifying staged payload.'
        foreach($p in $plan) {
            $staged=Join-Path $stage $p.RelativePath
            $backupFile=Join-Path $backup $p.RelativePath
            $parent=Split-Path -Parent $staged; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            $parent=Split-Path -Parent $backupFile; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item -LiteralPath $p.Source -Destination $staged -ErrorAction Stop
            if((Get-MBApplicationFileHash $staged) -ne $p.NewSha256) { throw "Staged payload hash mismatch: $($p.RelativePath)" }
            $backupHash=$null
            if($p.Existed) {
                Copy-Item -LiteralPath (Join-Path $install $p.RelativePath) -Destination $backupFile -ErrorAction Stop
                $backupHash=Get-MBApplicationFileHash $backupFile
                if($backupHash -ne $p.OriginalSha256) { throw "Durable backup hash mismatch: $($p.RelativePath)" }
                $stream=[IO.File]::Open($backupFile,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read); try{$stream.Flush($true)}finally{$stream.Dispose()}
            }
            $entries += [pscustomobject]@{RelativePath=$p.RelativePath;StagedPath=$staged;BackupPath=$(if($p.Existed){$backupFile}else{$null});Existed=$p.Existed;OriginalSha256=$p.OriginalSha256;BackupSha256=$backupHash;NewSha256=$p.NewSha256;State='Staged'}
        }
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Stage' -Status 'Succeeded' -Message ("Staged and hash-verified {0} files." -f $entries.Count)
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Backup' -Status 'Succeeded' -Message ("Verified durable backups for {0} files." -f @($entries | Where-Object { $_.Existed }).Count)
        $journal=[pscustomobject]@{SchemaVersion=1;TransactionId=$id;State='Staged';InstallRoot=$install;Entries=@($entries)}
        Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAt -eq 'AfterStage') { throw 'Injected fault after staging.' }
        foreach($e in $journal.Entries) {
            if($e.Existed -and $e.BackupSha256 -ne $e.OriginalSha256) { throw "Backup verification failed: $($e.RelativePath)" }
        }
        $journal.State='BackedUp'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAt -eq 'AfterBackup') { throw 'Injected fault after backup.' }
        foreach($e in $journal.Entries) {
            $dest=Join-Path $install $e.RelativePath
            Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'PublishFile' -Status 'Started' -Message 'Publishing next verified file.'
            if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Destination became unsafe: $($e.RelativePath)" }
            if($e.Existed) {
                if((Get-MBApplicationFileHash $dest) -ne $e.OriginalSha256) { throw "Destination changed after snapshot: $($e.RelativePath)" }
                Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
            } else {
                if(Test-Path -LiteralPath $dest) { throw "Destination appeared after snapshot: $($e.RelativePath)" }
                $parent=Split-Path -Parent $dest; if(-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
            }
            if((Get-MBApplicationFileHash $dest) -ne $e.NewSha256) { throw "Published file hash mismatch: $($e.RelativePath)" }
            Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'PublishFile' -Status 'Succeeded' -Message 'File publication and destination hash verification succeeded.'
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Publish' -Status 'Checkpoint' -Message 'All file publication checkpoints completed.'
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Invoke-MBApplicationFileTransactionResumeCore {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $journal=Get-MBApplicationFileJournal -TransactionDirectory $tx
    if(-not $install.Equals([string]$journal.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Install root differs from transaction journal.' }
    if([string]$journal.State -eq 'RolledBack') { throw 'A rolled-back application transaction cannot be resumed.' }
    if([string]$journal.State -notin @('Staged','BackedUp','Published')) { throw 'Application transaction state cannot be resumed.' }

    # Validate every staged file, backup and destination before publishing any file.
    foreach($e in $journal.Entries) {
        $staged=[string]$e.StagedPath
        if(-not (Test-MBApplicationFileSafePath -Path $staged -Root (Join-Path $tx 'stage')) -or
            -not (Test-Path -LiteralPath $staged -PathType Leaf) -or
            (Get-MBApplicationFileHash $staged) -ne [string]$e.NewSha256) {
            throw "Staged application file is missing or changed: $($e.RelativePath)"
        }
        if($e.Existed) {
            if(-not (Test-MBApplicationFileSafePath -Path $e.BackupPath -Root (Join-Path $tx 'backup')) -or
                -not (Test-Path -LiteralPath $e.BackupPath -PathType Leaf) -or
                (Get-MBApplicationFileHash $e.BackupPath) -ne [string]$e.BackupSha256 -or
                [string]$e.BackupSha256 -ne [string]$e.OriginalSha256) {
                throw "Application backup is missing or changed: $($e.RelativePath)"
            }
        }
        $dest=Join-Path $install $e.RelativePath
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Unsafe application destination: $($e.RelativePath)" }
        if(Test-Path -LiteralPath $dest -PathType Leaf) {
            $current=Get-MBApplicationFileHash $dest
            if($current -ne [string]$e.NewSha256 -and (-not $e.Existed -or $current -ne [string]$e.OriginalSha256)) {
                throw "Application destination changed outside this transaction: $($e.RelativePath)"
            }
        } elseif($e.Existed) {
            throw "Original application destination is missing: $($e.RelativePath)"
        }
    }

    foreach($e in $journal.Entries) {
        $dest=Join-Path $install $e.RelativePath
        $currentExists=Test-Path -LiteralPath $dest -PathType Leaf
        $alreadyPublished=$false
        if($currentExists) { $alreadyPublished=(Get-MBApplicationFileHash $dest) -eq [string]$e.NewSha256 }
        if(-not $alreadyPublished) {
            $parent=Split-Path -Parent $dest
            if(-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null }
            Invoke-MBApplicationAtomicReplace -SourcePath $e.StagedPath -DestinationPath $dest -ExpectedSha256 $e.NewSha256
        }
        $e.State='Published'
        Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    }
    $journal.State='Published'
    Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;TransactionId=$journal.TransactionId;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
}
function Invoke-MBApplicationFileTransactionRestoreCore {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore,[switch]$FaultAfterFirstRestoreBeforeJournal)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd('\','/')
    $install=[IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\','/')
    $journal=Get-MBApplicationFileJournal -TransactionDirectory $tx
    if(-not $install.Equals([string]$journal.InstallRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Install root differs from transaction journal.' }
    # Complete preflight before the first write: foreign edits and damaged backups block all rollback.
    foreach($e in $journal.Entries) {
        $dest=Join-Path $install $e.RelativePath
        if(-not (Test-MBApplicationFileSafePath -Path $dest -Root $install)) { throw "Unsafe rollback destination: $($e.RelativePath)" }
        if(Test-Path -LiteralPath $dest) {
            if(-not (Test-Path -LiteralPath $dest -PathType Leaf)) { throw "Rollback destination is not a regular file: $($e.RelativePath)" }
            $h=Get-MBApplicationFileHash $dest
            if($h -ne $e.NewSha256 -and (-not $e.Existed -or $h -ne $e.OriginalSha256)) { throw "Foreign destination change; refusing rollback: $($e.RelativePath)" }
        } elseif($e.Existed) { throw "Original destination unexpectedly missing: $($e.RelativePath)" }
        if($e.Existed) {
            if(-not (Test-MBApplicationFileSafePath -Path $e.BackupPath -Root (Join-Path $tx 'backup')) -or (Get-MBApplicationFileHash $e.BackupPath) -ne $e.BackupSha256) { throw "Backup missing, unsafe or corrupt: $($e.RelativePath)" }
        }
    }
    $restored=0
    $rollbackEntries=@($journal.Entries)
    for($entryIndex=$rollbackEntries.Count-1; $entryIndex -ge 0; $entryIndex--) {
        $e=$rollbackEntries[$entryIndex]
        $dest=Join-Path $install $e.RelativePath
        if($e.Existed) {
            if((Get-MBApplicationFileHash $dest) -ne $e.OriginalSha256) {
                Invoke-MBApplicationAtomicReplace -SourcePath $e.BackupPath -DestinationPath $dest -ExpectedSha256 $e.OriginalSha256
            }
        } elseif(Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction Stop }
        if($FaultAfterFirstRestoreBeforeJournal -and $restored -eq 0) { throw 'Injected fault after destination restore but before journal update.' }
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
function New-MBApplicationFileTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceDirectory,
        [Parameter(Mandatory)][string]$InstallDirectory,
        [Parameter(Mandatory)][string]$TransactionDirectory,
        [Parameter(Mandatory)][object[]]$Files,
        [ValidateSet('AfterStage','AfterBackup','AfterPublish')][string]$FaultAt
    )
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        if(Test-Path -LiteralPath $tx -PathType Container) { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Execution' -Status 'Started' -Message 'Application file transaction requested.' }
        $result=Invoke-MBApplicationFileTransactionCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Publish' -Status 'Succeeded' -Message ("Published and verified {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Create' -Phase 'Execution' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
function Resume-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Started' -Message 'Resume requested.'
        $result=Invoke-MBApplicationFileTransactionResumeCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Succeeded' -Message ("Verified published state for {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Resume' -Phase 'Recovery' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore,[switch]$FaultAfterFirstRestoreBeforeJournal)
    $tx=[IO.Path]::GetFullPath($TransactionDirectory).TrimEnd([char[]]@(92,47))
    try {
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Started' -Message 'Rollback requested.'
        $result=Invoke-MBApplicationFileTransactionRestoreCore @PSBoundParameters
        Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Succeeded' -Message ("Restored transaction state for {0} files." -f $result.FileCount)
        return $result
    } catch {
        if(Test-Path -LiteralPath $tx -PathType Container) {
            try { Write-MBApplicationTransactionEvent -TransactionDirectory $tx -Operation 'Restore' -Phase 'Rollback' -Status 'Failed' -Message $_.Exception.Message -ErrorType $_.Exception.GetType().FullName } catch { }
        }
        throw
    }
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Resume-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction
