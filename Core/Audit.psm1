<#
.SYNOPSIS
    Tamper-evident audit trail for actions that change something (v5.0).

.DESCRIPTION
    Logs\toolkit.log is a plain text file: anyone with write access can edit it.
    Logs\audit.chain is a second, smaller record of WRITE actions only. Each line is a
    JSON object that carries the SHA-256 hash of the previous line, so editing or
    removing a line in the middle breaks every hash after it, and Test-AuditChain
    reports the first broken line.

    Honest limits: removing the LAST lines, or deleting the whole file, cannot be
    detected from the file alone. For that, copy the last hash (shown by
    Test-AuditChain and in the console's About card) somewhere the local admin
    cannot write to - a ticket, a mail, a SIEM.

    Never put a password or secret in -Detail.
#>

$Script:AuditPath = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Logs\audit.chain'
$Script:AuditGenesis = ('0' * 64)

function ConvertTo-AuditField {
    # Escapes the separator so two different entries can never hash the same text.
    param($Value)
    $t = [string]$Value
    $t = $t.Replace('\', '\\').Replace('|', '\|')
    return ([regex]::Replace($t, '[\r\n]+', ' '))
}

function Get-AuditHash {
    [CmdletBinding()]
    param([string]$Previous, [object[]]$Field)

    $text = $Previous + '|' + ((@($Field) | ForEach-Object { ConvertTo-AuditField -Value $_ }) -join '|')
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text)) }
    finally { $sha.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-AuditEntryField {
    param($Entry)
    return @($Entry.ts, $Entry.user, $Entry.host, $Entry.action, $Entry.target, $Entry.detail, $Entry.result, ([string]$Entry.sim).ToLower())
}

function Write-AuditEntry {
    <#
    .SYNOPSIS
        Appends one entry to the chain. Throws when the file cannot be written, so a caller
        can refuse to run a change that it could not record.
    .PARAMETER Result
        STARTED, SUCCESS, FAILED, SIMULATED, DENIED or any short word.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$Target = '',
        [string]$Detail = '',
        [string]$Result = 'STARTED',
        [switch]$Simulated,
        [string]$Path = $Script:AuditPath
    )

    $dir = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }

    $mutex = New-Object System.Threading.Mutex($false, 'Local\EnterpriseAdminToolkitAudit')
    $hasLock = $false
    try {
        try { $hasLock = $mutex.WaitOne(5000) }
        catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
        if (-not $hasLock) { throw 'Audit file is busy.' }

        $previous = $Script:AuditGenesis
        if (Test-Path -LiteralPath $Path) {
            $last = @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_.Trim().Length -gt 0 }) | Select-Object -Last 1
            if ($last) {
                $prevEntry = $last | ConvertFrom-Json -ErrorAction Stop
                $previous = [string]$prevEntry.hash
            }
        }

        $entry = [ordered]@{
            ts     = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            user   = "$env:USERDOMAIN\$env:USERNAME"
            host   = $env:COMPUTERNAME
            action = $Action
            target = $Target
            detail = $Detail
            result = $Result
            sim    = [bool]$Simulated
            prev   = $previous
        }
        $entry['hash'] = Get-AuditHash -Previous $previous -Field (Get-AuditEntryField -Entry ([PSCustomObject]$entry))
        $line = ($entry | ConvertTo-Json -Compress)
        [System.IO.File]::AppendAllText($Path, $line + "`n", (New-Object System.Text.UTF8Encoding($false)))
        return [PSCustomObject]$entry
    }
    finally {
        if ($hasLock) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Test-AuditChain {
    [CmdletBinding()]
    param([string]$Path = $Script:AuditPath)

    $result = [PSCustomObject]@{ Valid = $true; Entries = 0; BadLine = 0; Message = 'No audit entry yet.'; LastHash = $Script:AuditGenesis }
    if (-not (Test-Path -LiteralPath $Path)) { return $result }

    $previous = $Script:AuditGenesis
    $number = 0
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line.Trim().Length -eq 0) { continue }
        $number++
        try { $e = $line | ConvertFrom-Json -ErrorAction Stop }
        catch { $result.Valid = $false; $result.BadLine = $number; $result.Message = "Line $number is not valid JSON."; return $result }

        if ([string]$e.prev -ne $previous) { $result.Valid = $false; $result.BadLine = $number; $result.Message = "Line $number does not follow the previous one (a line was changed, removed or inserted before it)."; return $result }
        $expected = Get-AuditHash -Previous $previous -Field (Get-AuditEntryField -Entry $e)
        if ([string]$e.hash -ne $expected) { $result.Valid = $false; $result.BadLine = $number; $result.Message = "Line $number was modified (its hash does not match)."; return $result }
        $previous = [string]$e.hash
    }
    $result.Entries = $number
    $result.LastHash = $previous
    $result.Message = if ($number -eq 0) { 'No audit entry yet.' } else { "$number entries, chain intact." }
    return $result
}

Export-ModuleMember -Function Write-AuditEntry, Test-AuditChain
