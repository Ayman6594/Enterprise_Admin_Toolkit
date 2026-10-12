<#
.SYNOPSIS
    Incident Response module (v3.0) for Enterprise Admin Toolkit.

.DESCRIPTION
    Composes the EventLogMonitoring functions rather than re-querying the
    event log directly - the query/parsing logic lives in one place only.
#>

function Search-SecurityEventLogs {
    [CmdletBinding()]
    param(
        [Parameter()] [int[]]$EventID = @(4624, 4625, 4672, 4720, 4726, 4728, 4729, 4732, 4733),
        [Parameter()] [string]$Keyword,
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [int]$MaxEvents = 50
    )

    Write-ToolkitLog -Message "Searching Security log - IDs: $($EventID -join ','), Keyword: '$Keyword', Window: ${Hours}h" -Level INFO -Module Security

    try {
        $filter = @{ LogName = "Security"; ID = $EventID; StartTime = (Get-Date).AddHours(-$Hours) }
        $events = Get-WinEvent -FilterHashtable $filter -MaxEvents ($MaxEvents * $EventID.Count) -ErrorAction Stop
    }
    catch {
        if ($_.Exception.Message -match "No events were found") {
            Write-ToolkitLog -Message "Search returned 0 events" -Level SUCCESS -Module Security
            return @()
        }
        Write-ToolkitLog -Message "Security log search failed: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }

    if ($Keyword) {
        $events = $events | Where-Object { $_.Message -match [regex]::Escape($Keyword) }
    }

    $result = $events | Select-Object TimeCreated, Id, LevelDisplayName,
        @{Name = "Summary"; Expression = { ($_.Message -split "`n")[0] } } |
        Sort-Object TimeCreated -Descending

    Write-ToolkitLog -Message "Search complete - $((Get-ItemCount $result)) matching event(s)" -Level SUCCESS -Module Security
    return $result
}

function Get-UserActivityInvestigation {
    <#
    .DESCRIPTION
        Matches by SUBSTRING, not exact equality - the same physical account
        can be logged under different formats depending on logon method
        (SamAccountName, UPN, DOMAIN\user, or a full email for Microsoft-
        account sign-ins). An exact match silently returns 0 results any
        time the format typed doesn't match the format Windows logged.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$UserName,
        [Parameter()] [int]$Hours = 24
    )

    Write-ToolkitLog -Message "Investigating activity for user '$UserName' (last $Hours hour(s))" -Level INFO -Module Security

    $failed      = Get-FailedLogonEvents -Hours $Hours -MaxEvents 500 | Where-Object { $_.TargetUserName -like "*$UserName*" }
    $successful  = Get-SuccessfulLogonEvents -Hours $Hours -MaxEvents 500 | Where-Object { $_.TargetUserName -like "*$UserName*" }
    $privileged  = Get-PrivilegedLogonEvents -Hours $Hours -MaxEvents 500 | Where-Object { $_.SubjectUserName -like "*$UserName*" }

    $timeline = @()
    $timeline += $failed     | ForEach-Object { [PSCustomObject]@{ TimeCreated = $_.TimeCreated; EventType = "Failed Logon";     Detail = "From $($_.WorkstationName) [$($_.IpAddress)] - Reason: $($_.FailureReason)" } }
    $timeline += $successful | ForEach-Object { [PSCustomObject]@{ TimeCreated = $_.TimeCreated; EventType = "Successful Logon"; Detail = "From $($_.WorkstationName) [$($_.IpAddress)] - LogonType: $($_.LogonType)" } }
    $timeline += $privileged | ForEach-Object { [PSCustomObject]@{ TimeCreated = $_.TimeCreated; EventType = "Privileged Logon"; Detail = "Privileges: $($_.PrivilegeList)" } }

    $result = $timeline | Sort-Object TimeCreated

    $level = if ((Get-ItemCount $failed) -gt 3) { "WARN" } else { "SUCCESS" }
    Write-ToolkitLog -Message "User activity investigation for '$UserName' complete - $((Get-ItemCount $result)) event(s), $((Get-ItemCount $failed)) failed logon(s)" -Level $level -Module Security
    return $result
}

function New-SecurityTimeline {
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Hours = 24,
        [Parameter()] [switch]$IncludeSuccessfulLogons
    )

    Write-ToolkitLog -Message "Generating consolidated security timeline (last $Hours hour(s))" -Level INFO -Module Security

    $timeline = @()

    $timeline += Get-FailedLogonEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
        [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Failed Logon"; Detail = "$($_.TargetUserName) from $($_.WorkstationName) [$($_.IpAddress)]" }
    }
    if ($IncludeSuccessfulLogons) {
        $timeline += Get-SuccessfulLogonEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
            [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Successful Logon"; Detail = "$($_.TargetUserName) from $($_.WorkstationName)" }
        }
    }
    $timeline += Get-PrivilegedLogonEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
        [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Privileged Logon"; Detail = "$($_.SubjectUserName) - $($_.PrivilegeList)" }
    }
    $timeline += Get-UserCreationEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
        [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Account Created"; Detail = "$($_.NewAccountName) created by $($_.CreatedBy)" }
    }
    $timeline += Get-UserDeletionEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
        [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Account Deleted"; Detail = "$($_.DeletedAccount) deleted by $($_.DeletedBy)" }
    }
    $timeline += Get-GroupMembershipChangeEvents -Hours $Hours -MaxEvents 200 | ForEach-Object {
        [PSCustomObject]@{ TimeCreated = $_.TimeCreated; Category = "Group Change ($($_.Action))"; Detail = "$($_.MemberName) -> $($_.GroupName) by $($_.ChangedBy)" }
    }

    $result = $timeline | Sort-Object TimeCreated

    Write-ToolkitLog -Message "Security timeline generated - $((Get-ItemCount $result)) total event(s) across all categories" -Level SUCCESS -Module Security
    return $result
}

Export-ModuleMember -Function Search-SecurityEventLogs, Get-UserActivityInvestigation, New-SecurityTimeline
