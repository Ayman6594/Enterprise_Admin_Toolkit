<#
.SYNOPSIS
    Event Log Monitoring module (v3.0) for Enterprise Admin Toolkit.

.DESCRIPTION
    Wraps Get-WinEvent -FilterHashtable (not the older Get-EventLog) for each
    monitored Security event ID.

.NOTES
    REQUIRES: PowerShell running as Administrator (or membership in the
    built-in "Event Log Readers" group).
#>

function Get-SecurityEventsByID {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [int[]]$EventID,
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    $filter = @{
        LogName   = "Security"
        ID        = $EventID
        StartTime = (Get-Date).AddHours(-$Hours)
    }

    try {
        return Get-WinEvent -FilterHashtable $filter -MaxEvents $MaxEvents -ErrorAction Stop
    }
    catch [System.UnauthorizedAccessException] {
        Write-ToolkitLog -Message "Access denied reading Security log - PowerShell must run as Administrator" -Level ERROR -Module Security
        Write-Warning "Access denied. Re-launch PowerShell as Administrator to read the Security event log."
        return @()
    }
    catch {
        if ($_.Exception.Message -match "No events were found") {
            return @()
        }
        Write-ToolkitLog -Message "Failed to query Security log for Event ID(s) $($EventID -join ','): $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

function Get-FailedLogonEvents {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying failed logon events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID 4625 -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        # FailureReason via Properties[8] can return an unresolved message-table
        # reference (e.g. "%%2304") instead of readable text - a known Get-WinEvent
        # quirk on this specific field. The full .Message text always resolves it
        # correctly, so extract it from there instead, falling back to the raw
        # property only if the message format ever doesn't match.
        $reasonMatch  = [regex]::Match($e.Message, "Failure Reason:\s*(.+)")
        $failureReason = if ($reasonMatch.Success) { $reasonMatch.Groups[1].Value.Trim() } else { $e.Properties[8].Value }

        [PSCustomObject]@{
            TimeCreated     = $e.TimeCreated
            TargetUserName  = $e.Properties[5].Value
            TargetDomain    = $e.Properties[6].Value
            FailureReason   = $failureReason
            LogonType       = $e.Properties[10].Value
            WorkstationName = $e.Properties[13].Value
            IpAddress       = $e.Properties[19].Value
            RawMessage      = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) failed logon event(s)" -Level $(if ((Get-ItemCount $result) -gt 0) { "WARN" } else { "SUCCESS" }) -Module Security
    return $result
}

function Get-SuccessfulLogonEvents {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying successful logon events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID 4624 -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        [PSCustomObject]@{
            TimeCreated     = $e.TimeCreated
            TargetUserName  = $e.Properties[5].Value
            TargetDomain    = $e.Properties[6].Value
            LogonType       = $e.Properties[8].Value
            WorkstationName = $e.Properties[11].Value
            IpAddress       = $e.Properties[18].Value
            RawMessage      = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) successful logon event(s)" -Level SUCCESS -Module Security
    return $result
}

function Get-PrivilegedLogonEvents {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying privileged logon events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID 4672 -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        [PSCustomObject]@{
            TimeCreated    = $e.TimeCreated
            SubjectUserName = $e.Properties[1].Value
            SubjectDomain   = $e.Properties[2].Value
            PrivilegeList   = $e.Properties[4].Value
            RawMessage      = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) privileged logon event(s)" -Level SUCCESS -Module Security
    return $result
}

function Get-UserCreationEvents {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying user creation events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID 4720 -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        [PSCustomObject]@{
            TimeCreated       = $e.TimeCreated
            NewAccountName    = $e.Properties[0].Value
            NewAccountDomain  = $e.Properties[1].Value
            CreatedBy         = $e.Properties[4].Value
            RawMessage        = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) user creation event(s)" -Level SUCCESS -Module Security
    return $result
}

function Get-UserDeletionEvents {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying user deletion events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID 4726 -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        [PSCustomObject]@{
            TimeCreated      = $e.TimeCreated
            DeletedAccount   = $e.Properties[0].Value
            AccountDomain    = $e.Properties[1].Value
            DeletedBy        = $e.Properties[4].Value
            RawMessage       = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) user deletion event(s)" -Level $(if ((Get-ItemCount $result) -gt 0) { "WARN" } else { "SUCCESS" }) -Module Security
    return $result
}

function Get-GroupMembershipChangeEvents {
    <#
    .DESCRIPTION
        The roadmap names Event ID 4732 specifically, but that only covers
        LOCAL security groups. Most real AD group activity uses GLOBAL scope
        groups, which log as 4728/4729 instead. Both included by default.
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [int[]]$EventID = @(4728, 4729, 4732, 4733),
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 100
    )

    Write-ToolkitLog -Message "Querying group membership change events (last $Hours hour(s))" -Level INFO -Module Security
    $events = Get-SecurityEventsByID -EventID $EventID -Hours $Hours -MaxEvents $MaxEvents

    $result = foreach ($e in $events) {
        $action = switch ($e.Id) {
            { $_ -in 4728, 4732 } { "Added" }
            { $_ -in 4729, 4733 } { "Removed" }
            default { "Unknown" }
        }
        [PSCustomObject]@{
            TimeCreated = $e.TimeCreated
            EventID     = $e.Id
            Action      = $action
            MemberName  = $e.Properties[0].Value
            GroupName   = $e.Properties[2].Value
            ChangedBy   = $e.Properties[6].Value
            RawMessage  = $e.Message
        }
    }

    Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) group membership change event(s)" -Level SUCCESS -Module Security
    return $result
}

Export-ModuleMember -Function Get-FailedLogonEvents, Get-SuccessfulLogonEvents, Get-PrivilegedLogonEvents, Get-UserCreationEvents, Get-UserDeletionEvents, Get-GroupMembershipChangeEvents
