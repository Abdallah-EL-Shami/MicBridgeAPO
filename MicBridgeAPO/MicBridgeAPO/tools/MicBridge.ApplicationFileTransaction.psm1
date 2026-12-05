Set-StrictMode -Version Latest

function Get-MBApplicationFileHash {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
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
    $txName=[IO.Path]::GetFileName($tx)
    if($txName -notmatch '^application-files-[A-Fa-f0-9-]{36}$') { throw 'Transaction directory name is not application-transaction-owned.' }
    if(-not (Test-MBApplicationTransactionAcl -Path $tx)) { throw 'Application transaction directory ACL is unsafe.' }
    $path=Join-Path $tx 'transaction.json'
    if(-not (Test-Path -LiteralPath $path -PathType Leaf) -or -not (Test-MBApplicationFileSafePath -Path $path -Root $tx)) { throw 'Application file transaction journal is missing or unsafe.' }
    $j=Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if($j.SchemaVersion -ne 1 -or [string]$j.TransactionId -ne $txName.Substring(18) -or
        [string]$j.State -notin @('Staged','BackedUp','Published','RolledBack') -or
        -not [IO.Path]::IsPathRooted([string]$j.InstallRoot) -or @($j.Entries).Count -eq 0) {
        throw 'Application file transaction identity, state or schema is invalid.'
    }
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $install=[IO.Path]::GetFullPath([string]$j.InstallRoot).TrimEnd('\','/')
    foreach($e in @($j.Entries)) {
        $rel=[string]$e.RelativePath
        $segments=$rel -split '[\\/]'
        $reservedPattern='^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$'
        if([string]::IsNullOrWhiteSpace($rel) -or $rel.Contains(':') -or $rel.StartsWith('/') -or $rel.StartsWith('\') -or $rel -match '[*?]' -or
            @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' -or $_.EndsWith('.') -or $_.EndsWith(' ') -or $_ -match $reservedPattern }).Count -gt 0 -or
            -not $seen.Add(($segments -join '\'))) {
            throw 'Application transaction journal contains an unsafe or duplicate relative path.'
        }
        if([string]$e.NewSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or [string]$e.State -notin @('Staged','Published','Restored')) {
            throw "Application transaction journal entry metadata is invalid: $rel"
        }
        $expectedStage=[IO.Path]::GetFullPath((Join-Path (Join-Path $tx 'stage') $rel))
        $actualStage=[IO.Path]::GetFullPath([string]$e.StagedPath)
        if(-not $actualStage.Equals($expectedStage,[StringComparison]::OrdinalIgnoreCase) -or
            -not (Test-MBApplicationFileSafePath -Path $actualStage -Root (Join-Path $tx 'stage'))) {
            throw "Application transaction staged path is invalid: $rel"
        }
        if([bool]$e.Existed) {
            $expectedBackup=[IO.Path]::GetFullPath((Join-Path (Join-Path $tx 'backup') $rel))
            $actualBackup=[IO.Path]::GetFullPath([string]$e.BackupPath)
            if([string]$e.OriginalSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
                [string]$e.BackupSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
                -not $actualBackup.Equals($expectedBackup,[StringComparison]::OrdinalIgnoreCase) -or
                -not (Test-MBApplicationFileSafePath -Path $actualBackup -Root (Join-Path $tx 'backup'))) {
                throw "Application transaction backup metadata is invalid: $rel"
            }
        } elseif($null -ne $e.BackupPath -or $null -ne $e.OriginalSha256 -or $null -ne $e.BackupSha256) {
            throw "Application transaction unexpectedly records a backup for a new file: $rel"
        }
        $destination=Join-Path $install $rel
        if(-not (Test-MBApplicationFileSafePath -Path $destination -Root $install)) {
            throw "Application transaction destination path is unsafe: $rel"
        }
    }
    return $j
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
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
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
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore)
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
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction

        if([string]::IsNullOrWhiteSpace($rel) -or $rel.Contains(':') -or $rel.StartsWith('/') -or $rel.StartsWith('\') -or $rel -match '[*?]' -or
            @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' -or $_.EndsWith('.') -or $_.EndsWith(' ') -or $_ -match $reservedPattern }).Count -gt 0 -or
            -not $seen.Add(($segments -join '\'))) {
            throw 'Application transaction journal contains an unsafe or duplicate relative path.'
        }
        if([string]$e.NewSha256 -notmatch '^[A-Fa-f0-9]{64}
function New-MBApplicationFileTransaction {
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
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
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
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore)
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
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction
 -or [string]$e.State -notin @('Staged','Published','Restored')) {
            throw "Application transaction journal entry metadata is invalid: $rel"
        }
        $expectedStage=[IO.Path]::GetFullPath((Join-Path (Join-Path $tx 'stage') $rel))
        $actualStage=[IO.Path]::GetFullPath([string]$e.StagedPath)
        if(-not $actualStage.Equals($expectedStage,[StringComparison]::OrdinalIgnoreCase) -or
            -not (Test-MBApplicationFileSafePath -Path $actualStage -Root (Join-Path $tx 'stage'))) {
            throw "Application transaction staged path is invalid: $rel"
        }
        if([bool]$e.Existed) {
            $expectedBackup=[IO.Path]::GetFullPath((Join-Path (Join-Path $tx 'backup') $rel))
            $actualBackup=[IO.Path]::GetFullPath([string]$e.BackupPath)
            if([string]$e.OriginalSha256 -notmatch '^[A-Fa-f0-9]{64}
function New-MBApplicationFileTransaction {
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
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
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
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore)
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
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction
 -or
                [string]$e.BackupSha256 -notmatch '^[A-Fa-f0-9]{64}
function New-MBApplicationFileTransaction {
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
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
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
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore)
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
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction
 -or
                -not $actualBackup.Equals($expectedBackup,[StringComparison]::OrdinalIgnoreCase) -or
                -not (Test-MBApplicationFileSafePath -Path $actualBackup -Root (Join-Path $tx 'backup'))) {
                throw "Application transaction backup metadata is invalid: $rel"
            }
        } elseif($null -ne $e.BackupPath -or $null -ne $e.OriginalSha256 -or $null -ne $e.BackupSha256) {
            throw "Application transaction unexpectedly records a backup for a new file: $rel"
        }
        $destination=Join-Path $install $rel
        if(-not (Test-MBApplicationFileSafePath -Path $destination -Root $install)) {
            throw "Application transaction destination path is unsafe: $rel"
        }
    }
    return $j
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
    $stage=Join-Path $tx 'stage'; $backup=Join-Path $tx 'backup'
    New-Item -ItemType Directory -Path $stage,$backup -ErrorAction Stop | Out-Null
    $entries=@()
    try {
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
            $e.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
            if($FaultAt -eq 'AfterPublish') { throw 'Injected fault after file publication.' }
        }
        $journal.State='Published'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        return [pscustomobject]@{Success=$true;TransactionId=$id;TransactionDirectory=$tx;FileCount=$journal.Entries.Count;State=$journal.State}
    } catch { throw }
}
function Restore-MBApplicationFileTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TransactionDirectory,[Parameter(Mandatory)][string]$InstallDirectory,[switch]$FaultAfterFirstRestore)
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
        $e.State='Restored'; $restored++; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
        if($FaultAfterFirstRestore -and $restored -eq 1) { throw 'Injected fault after first restore.' }
    }
    $journal.State='RolledBack'; Save-MBApplicationFileJournal -Path (Join-Path $tx 'transaction.json') -Journal $journal
    return [pscustomobject]@{Success=$true;State=$journal.State;FileCount=$journal.Entries.Count}
}
Export-ModuleMember -Function New-MBApplicationFileTransaction,Restore-MBApplicationFileTransaction
