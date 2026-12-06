Set-StrictMode -Version Latest

function ConvertTo-MBInstallMutationJsonLine {
    param([Parameter(Mandatory)][object]$Value)
    return (ConvertTo-Json -InputObject $Value -Depth 8 -Compress) + [char]10
}

function Get-MBInstallMutationJournalLines {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw 'Install mutation journal must be a regular non-reparse file.'
    }
    $lines = [IO.File]::ReadAllLines($Path,[Text.UTF8Encoding]::new($false,$true))
    if ($lines.Count -lt 1 -or [string]::IsNullOrWhiteSpace($lines[0])) { throw 'Install mutation journal header is missing.' }
    $header = $lines[0] | ConvertFrom-Json -ErrorAction Stop
    if ([int]$header.SchemaVersion -ne 1 -or $header.RecordType -ne 'Header' -or
        [guid]$header.TransactionId -ne $TransactionId -or [guid]$header.DeviceId -ne $DeviceId) {
        throw 'Install mutation journal identity or schema mismatch.'
    }
    $raw = [IO.File]::ReadAllBytes($Path)
    try {
        if ($raw.Length -eq 0 -or $raw[$raw.Length - 1] -ne 10) { throw 'Install mutation journal has an incomplete trailing record; refusing to append.' }
    } finally { [Array]::Clear($raw,0,$raw.Length) }
    return ,$lines
}

function New-MBInstallMutationJournal {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    if ($TransactionId -eq [guid]::Empty -or $DeviceId -eq [guid]::Empty) { throw 'Install mutation journal requires non-empty transaction and endpoint identities.' }
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Parent $fullPath
    $directory = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
    if (-not $directory.PSIsContainer -or (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Install mutation journal parent must be an existing non-reparse directory.' }
    if (Test-Path -LiteralPath $fullPath) { throw 'Install mutation journal already exists; refusing to overwrite.' }
    $header = [ordered]@{
        SchemaVersion = 1
        RecordType = 'Header'
        Operation = 'InstallRollback'
        TransactionId = $TransactionId.ToString('D')
        DeviceId = $DeviceId.ToString('D')
        CreatedUtc = [DateTimeOffset]::Now.ToString('o')
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-MBInstallMutationJsonLine -Value ([pscustomobject]$header)))
    $stream = $null
    try {
        $stream = New-Object IO.FileStream($fullPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read,4096,[IO.FileOptions]::WriteThrough)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally {
        if ($stream) { $stream.Dispose() }
        [Array]::Clear($bytes,0,$bytes.Length)
    }
    [pscustomobject]@{ Created=$true; Path=$fullPath; TransactionId=$TransactionId.ToString('D'); DeviceId=$DeviceId.ToString('D'); Durable=$true }
}

function Write-MBInstallMutationEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][ValidateSet('Intent','Succeeded','Failed')][string]$State,
        [Parameter(Mandatory)][string]$Operation,
        [string]$Detail = ''
    )
    if ([string]::IsNullOrWhiteSpace($Operation) -or $Operation.Length -gt 160) { throw 'Install mutation operation label is invalid.' }
    $lines = Get-MBInstallMutationJournalLines -Path $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId
    $sequence = [long]($lines.Count - 1)
    $record = [ordered]@{
        SchemaVersion = 1
        RecordType = 'Mutation'
        Sequence = $sequence
        State = $State
        Operation = $Operation
        TransactionId = $TransactionId.ToString('D')
        DeviceId = $DeviceId.ToString('D')
        Timestamp = [DateTimeOffset]::Now.ToString('o')
        Detail = (($Detail -replace '[\r\n\t]+',' ').Trim())
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-MBInstallMutationJsonLine -Value ([pscustomobject]$record)))
    $stream = $null
    try {
        $stream = New-Object IO.FileStream([IO.Path]::GetFullPath($JournalPath),[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::Read,4096,[IO.FileOptions]::WriteThrough)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally {
        if ($stream) { $stream.Dispose() }
        [Array]::Clear($bytes,0,$bytes.Length)
    }
    [pscustomobject]@{ Sequence=$sequence; State=$State; Operation=$Operation; Durable=$true }
}

function Invoke-MBInstallMutation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][guid]$TransactionId,
        [Parameter(Mandatory)][guid]$DeviceId,
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Intent -Operation $Operation)
    try {
        $result = & $Action
        [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Succeeded -Operation $Operation)
        return $result
    } catch {
        $failure = $_
        [void](Write-MBInstallMutationEvent -JournalPath $JournalPath -TransactionId $TransactionId -DeviceId $DeviceId -State Failed -Operation $Operation -Detail $failure.Exception.Message)
        throw $failure
    }
}

function Test-MBInstallMutationJournal {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][guid]$TransactionId,[Parameter(Mandatory)][guid]$DeviceId)
    $lines = Get-MBInstallMutationJournalLines -Path $Path -TransactionId $TransactionId -DeviceId $DeviceId
    return [pscustomobject]@{ Valid=$true; RecordCount=$lines.Count; TransactionId=$TransactionId.ToString('D'); DeviceId=$DeviceId.ToString('D') }
}

Export-ModuleMember -Function New-MBInstallMutationJournal,Test-MBInstallMutationJournal,Write-MBInstallMutationEvent,Invoke-MBInstallMutation
