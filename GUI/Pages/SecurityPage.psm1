<#
.SYNOPSIS
    Security page of the Operations Console (v5.0, phase 2).

.DESCRIPTION
    Calls the existing security functions in the background (Get-FailedLogonEvents,
    Get-SuccessfulLogonEvents, Get-PrivilegedLogonEvents, Get-UserCreationEvents,
    Get-UserDeletionEvents, Get-GroupMembershipChangeEvents, Get-LocalAdministratorsAudit,
    Get-UserActivityInvestigation, New-SecurityTimeline, Search-SecurityEventLogs and the
    Active Directory audits) and only decides how to display the results.
    Everything here is read-only. Reading the Security log needs Administrator rights;
    without them the tiles say so instead of showing zeros.
#>

$Script:Sec = $null

$Script:SecKinds = @('Failed', 'Success', 'Privileged', 'Created', 'Deleted', 'Group')

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function ConvertTo-LookbackHours {
    # Returns the hours as [int] (1-720), or $null when the input is not valid.
    param([string]$Value)
    $hours = 0
    if ([int]::TryParse(([string]$Value).Trim(), [ref]$hours) -and $hours -ge 1 -and $hours -le 720) { return $hours }
    return $null
}

function Test-UserNameInput {
    # The investigation matches with -like "*name*": wildcard characters would silently
    # widen the search, so only plain account-name characters are accepted.
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value.Trim() -match '^[\w\.\-@\\ ]{1,100}$')
}

function ConvertTo-LogonTypeText {
    param($Type)
    $names = @{ 2 = 'Interactive'; 3 = 'Network'; 4 = 'Batch'; 5 = 'Service'; 7 = 'Unlock'; 8 = 'Network (cleartext)'
                9 = 'New credentials'; 10 = 'Remote desktop (RDP)'; 11 = 'Cached interactive' }
    $n = 0
    if ($null -ne $Type -and [int]::TryParse([string]$Type, [ref]$n) -and $names.ContainsKey($n)) { return "$n - $($names[$n])" }
    return [string]$Type
}

function Get-SecurityKindInfo {
    param([string]$Kind)
    switch ($Kind) {
        'Failed'     { return @{ Title = 'Failed logons';     Noun = 'failed logons' } }
        'Success'    { return @{ Title = 'Successful logons'; Noun = 'successful logons' } }
        'Privileged' { return @{ Title = 'Privileged logons'; Noun = 'privileged logons (special privileges assigned)' } }
        'Created'    { return @{ Title = 'Accounts created';  Noun = 'accounts created' } }
        'Deleted'    { return @{ Title = 'Accounts deleted';  Noun = 'accounts deleted' } }
        'Group'      { return @{ Title = 'Group changes';     Noun = 'group membership changes' } }
    }
}

function New-SecurityScanState {
    $state = [ordered]@{}
    foreach ($kind in $Script:SecKinds) { $state[$kind] = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null } }
    return $state
}

function Get-SecurityTileModel {
    <#
    .SYNOPSIS
        Value / sub-text / level of one summary tile from its scan entry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)]$Entry,
        [int]$Hours = 24,
        [int]$SampleSize = 500,
        $Thresholds
    )

    $m = @{ Value = '--'; Sub = ''; Level = 'NA' }
    switch ($Entry.Status) {
        'Idle'        { $m.Sub = 'Not scanned yet'; return $m }
        'Loading'     { $m.Value = '...'; $m.Sub = 'Loading...'; return $m }
        'Unavailable' { $m.Sub = [string]$Entry.Message; return $m }
        'Error'       { $m.Value = '!'; $m.Level = 'CRITICAL'; $m.Sub = $(if ($Entry.Message.Length -gt 80) { $Entry.Message.Substring(0, 77) + '...' } else { $Entry.Message }); return $m }
    }

    $events = @($Entry.Data | Where-Object { $null -ne $_ })
    $count = $events.Count
    $m.Value = if ($count -ge $SampleSize) { "$count+" } else { [string]$count }
    $m.Sub = "Last $Hours h"

    $accountProperty = switch ($Kind) {
        'Failed' { 'TargetUserName' } 'Success' { 'TargetUserName' } 'Privileged' { 'SubjectUserName' }
        'Created' { 'CreatedBy' } 'Deleted' { 'DeletedBy' } 'Group' { 'ChangedBy' }
    }
    $top = $events | Where-Object { $_.$accountProperty } | Group-Object -Property $accountProperty | Sort-Object -Property Count -Descending | Select-Object -First 1
    if ($top) { $m.Sub += " - most: $($top.Name) ($($top.Count))" }

    switch ($Kind) {
        'Failed' {
            $warn = if ($Thresholds) { [int]$Thresholds.FailedLogonWarning } else { 5 }
            $crit = if ($Thresholds) { [int]$Thresholds.FailedLogonCritical } else { 20 }
            $m.Level = if ($count -ge $crit) { 'CRITICAL' } elseif ($count -ge $warn) { 'WARNING' } else { 'OK' }
        }
        { $_ -in 'Created', 'Deleted', 'Group' } { $m.Level = if ($count -gt 0) { 'WARNING' } else { 'OK' } }
        default { $m.Level = 'NA' }   # successful / privileged logons are normal traffic: informational only
    }
    return $m
}

function Get-SecurityEventModel {
    <#
    .SYNOPSIS
        Detail-window model (see DetailWindow.psm1) listing the events of one category.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)]$Entry,
        [int]$Hours = 24,
        [int]$SampleSize = 500,
        [string]$ComputerName = ''
    )

    $info = Get-SecurityKindInfo -Kind $Kind
    $model = @{ Key = "Security.$Kind"; Title = $info.Title; Subtitle = "$ComputerName - last $Hours h"; CanRefresh = $false; Sections = @() }

    if ($Entry.Status -ne 'Ok') {
        $note = switch ($Entry.Status) { 'Error' { "Could not read the events: $($Entry.Message)" } 'Unavailable' { [string]$Entry.Message } default { 'Not scanned yet - use Scan.' } }
        $model.Sections = @(@{ Heading = $info.Title; Note = $note })
        return $model
    }

    $events = @($Entry.Data | Where-Object { $null -ne $_ } | Sort-Object -Property TimeCreated -Descending)
    $summary = @{ Heading = 'Summary'; Pairs = @(
        @{ Label = 'Events found'; Value = $(if ($events.Count -ge $SampleSize) { "$($events.Count)+ (capped at the scan sample size)" } else { $events.Count }) },
        @{ Label = 'Time window'; Value = "last $Hours h" }
    ) }
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add($summary)
    if ($events.Count -eq 0) { $summary.Note = "No $($info.Noun) in this window."; $model.Sections = @($sections); return $model }

    switch ($Kind) {
        'Failed' {
            [void]$sections.Add(@{ Heading = 'By account'; Columns = @('Account', 'Attempts')
                Rows = @($events | Group-Object -Property TargetUserName | Sort-Object -Property Count -Descending | ForEach-Object { [PSCustomObject]@{ Account = $(if ($_.Name) { $_.Name } else { '(unknown)' }); Attempts = $_.Count } }) })
            [void]$sections.Add(@{ Heading = 'By source (workstation or address)'; Columns = @('Source', 'Attempts')
                Rows = @($events | Group-Object -Property { if ($_.WorkstationName) { $_.WorkstationName } else { $_.IpAddress } } | Sort-Object -Property Count -Descending | ForEach-Object { [PSCustomObject]@{ Source = $(if ($_.Name) { $_.Name } else { '(unknown)' }); Attempts = $_.Count } }) })
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'Account', 'Domain', 'Logon_type', 'Workstation', 'Address', 'Reason')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Account = $_.TargetUserName; Domain = $_.TargetDomain; Logon_type = (ConvertTo-LogonTypeText -Type $_.LogonType); Workstation = $_.WorkstationName; Address = $_.IpAddress; Reason = $_.FailureReason } }) })
        }
        'Success' {
            $remote = @($events | Where-Object { [string]$_.LogonType -eq '10' })
            if ($remote.Count -gt 0) { $summary.Pairs += @{ Label = 'Remote desktop logons'; Value = $remote.Count; Level = 'WARNING' } }
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'Account', 'Domain', 'Logon_type', 'Workstation', 'Address')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Account = $_.TargetUserName; Domain = $_.TargetDomain; Logon_type = (ConvertTo-LogonTypeText -Type $_.LogonType); Workstation = $_.WorkstationName; Address = $_.IpAddress } }) })
        }
        'Privileged' {
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Note = 'Event 4672: a sign-in that was given special privileges. Normal for administrators and system accounts - look for unexpected accounts.'
                Columns = @('Time', 'Account', 'Domain', 'Privileges')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Account = $_.SubjectUserName; Domain = $_.SubjectDomain; Privileges = ([string]$_.PrivilegeList -replace '\s+', ' ').Trim() } }) })
        }
        'Created' {
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'New_account', 'Domain', 'Created_by')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; New_account = $_.NewAccountName; Domain = $_.NewAccountDomain; Created_by = $_.CreatedBy } }) })
        }
        'Deleted' {
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'Deleted_account', 'Domain', 'Deleted_by')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Deleted_account = $_.DeletedAccount; Domain = $_.AccountDomain; Deleted_by = $_.DeletedBy } }) })
        }
        'Group' {
            [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'Action', 'Member', 'Group', 'Changed_by')
                Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Action = $_.Action; Member = $_.MemberName; Group = $_.GroupName; Changed_by = $_.ChangedBy } }) })
        }
    }
    $model.Sections = @($sections)
    return $model
}

function Get-LocalAdminModel {
    param($Result)
    $model = @{ Key = 'Security.LocalAdmins'; Title = 'Local administrators'; Subtitle = ''; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Note = 'Loading...' }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Note = "Could not read the Administrators group: $($Result.Errors -join '; ')" }); return $model }

    $members = @($Result.Output | Where-Object { $null -ne $_ })
    $level = if ($members.Count -gt 3) { 'WARNING' } else { 'OK' }
    $sections = @(@{ Pairs = @(@{ Label = 'Members'; Value = $members.Count; Level = $level }) })
    if ($members.Count -gt 0) {
        $sections += @{ Columns = @('Name', 'Source', 'Type')
            Rows = @($members | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Source = [string]$_.PrincipalSource; Type = [string]$_.ObjectClass } }) }
    }
    $model.Sections = $sections
    return $model
}

function Get-InvestigationModel {
    [CmdletBinding()]
    param($Result, [string]$UserName, [int]$Hours = 24)

    $model = @{ Key = 'Security.Investigate'; Title = "Activity of '$UserName'"; Subtitle = "last $Hours h"; CanRefresh = $false; Sections = @() }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Failed'; Note = "Investigation failed: $($Result.Errors -join '; ')" }); return $model }
    if (@($Result.Warnings | Where-Object { $_ -match 'Access denied' }).Count -gt 0) {
        $model.Sections = @(@{ Heading = 'Access denied'; Note = 'Reading the Security log requires Administrator rights.' }); return $model
    }

    $events = @($Result.Output | Where-Object { $null -ne $_ })
    $failed = @($events | Where-Object { $_.EventType -eq 'Failed Logon' }).Count
    $ok     = @($events | Where-Object { $_.EventType -eq 'Successful Logon' }).Count
    $priv   = @($events | Where-Object { $_.EventType -eq 'Privileged Logon' }).Count
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Summary'; Note = 'The account name is matched by part of the name (ali also finds alice, CORP\ali, ali@corp.local).'; Pairs = @(
        @{ Label = 'Failed logons'; Value = $failed; Level = $(if ($failed -gt 3) { 'WARNING' } else { 'OK' }) },
        @{ Label = 'Successful logons'; Value = $ok },
        @{ Label = 'Privileged logons'; Value = $priv }
    ) })
    if ($events.Count -eq 0) { $sections[0].Note += "`nNo activity found for this name in the window." }
    else {
        [void]$sections.Add(@{ Heading = 'Activity (oldest first)'; Columns = @('Time', 'Event', 'Detail')
            Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Event = $_.EventType; Detail = $_.Detail } }) })
    }
    $model.Sections = @($sections)
    return $model
}

function Get-TimelineModel {
    [CmdletBinding()]
    param($Result, [int]$Hours = 24, [bool]$IncludeSuccessful = $false)

    $model = @{ Key = 'Security.Timeline'; Title = 'Security timeline'; Subtitle = "last $Hours h"; CanRefresh = $false; Sections = @() }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Failed'; Note = "Timeline failed: $($Result.Errors -join '; ')" }); return $model }
    $events = @($Result.Output | Where-Object { $null -ne $_ })
    if (@($Result.Warnings | Where-Object { $_ -match 'Access denied' }).Count -gt 0 -and $events.Count -eq 0) {
        $model.Sections = @(@{ Heading = 'Access denied'; Note = 'Reading the Security log requires Administrator rights.' }); return $model
    }
    $byCategory = @($events | Group-Object -Property Category | Sort-Object -Property Count -Descending | ForEach-Object { [PSCustomObject]@{ Category = $_.Name; Events = $_.Count } })
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Summary'; Note = $(if ($IncludeSuccessful) { 'Successful logons are included.' } else { 'Successful logons are not included (tick the box to add them).' })
        Pairs = @(@{ Label = 'Events'; Value = $events.Count }) })
    if ($events.Count -gt 0) {
        [void]$sections.Add(@{ Heading = 'By category'; Columns = @('Category', 'Events'); Rows = $byCategory })
        [void]$sections.Add(@{ Heading = 'Timeline (oldest first)'; Columns = @('Time', 'Category', 'Detail')
            Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Category = $_.Category; Detail = $_.Detail } }) })
    }
    $model.Sections = @($sections)
    return $model
}

function Get-SearchModel {
    [CmdletBinding()]
    param($Result, [string]$Keyword = '', [int]$Hours = 24)

    $title = if ($Keyword) { "Search: $Keyword" } else { 'Security log search' }
    $model = @{ Key = 'Security.Search'; Title = $title; Subtitle = "last $Hours h"; CanRefresh = $false; Sections = @() }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Failed'; Note = "Search failed: $($Result.Errors -join '; ')" }); return $model }
    $events = @($Result.Output | Where-Object { $null -ne $_ })
    if ($events.Count -eq 0) {
        $denied = @($Result.Warnings | Where-Object { $_ -match 'Access denied' }).Count -gt 0
        $model.Sections = @(@{ Heading = 'Result'; Note = $(if ($denied) { 'Reading the Security log requires Administrator rights.' } else { 'No matching events.' }) })
        return $model
    }
    $model.Sections = @(@{ Heading = "$($events.Count) matching event(s)"; Note = 'Searches logons (4624/4625/4672) and account or group changes.'
        Columns = @('Time', 'Id', 'Level', 'Summary')
        Rows = @($events | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Id = $_.Id; Level = $_.LevelDisplayName; Summary = ([string]$_.Summary).Trim() } }) })
    return $model
}

function Get-AuditModel {
    <#
    .SYNOPSIS
        Model for the Active Directory audits (domain admins, lockouts, disabled accounts, password policy).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][ValidateSet('DomainAdmins', 'Lockout', 'Disabled', 'Policy')][string]$Kind, $Result)

    $titles = @{ DomainAdmins = 'Domain admins'; Lockout = 'Lockout audit'; Disabled = 'Disabled accounts'; Policy = 'Password policy' }
    $model = @{ Key = "Security.$Kind"; Title = $titles[$Kind]; Subtitle = 'Active Directory'; CanRefresh = $false; Sections = @() }

    if (-not $Result.Success) {
        $text = $Result.Errors -join '; '
        $hint = if ($text -match 'Unable to find a default server|Cannot contact|server is not operational') { ' This PC cannot find a domain controller (not joined to the domain, VPN off, or the DC is down).' } else { '' }
        $model.Sections = @(@{ Heading = 'Could not read Active Directory'; Note = "$text$hint" })
        return $model
    }
    $rows = @($Result.Output | Where-Object { $null -ne $_ })

    switch ($Kind) {
        'DomainAdmins' {
            if ($rows.Count -eq 0) { $model.Sections = @(@{ Heading = 'Domain admins'; Note = 'No members returned.' }); break }
            $model.Sections = @(@{ Heading = "$($rows.Count) member(s) of Domain Admins"; Note = 'Every account here can do anything in the domain: keep the list short and review disabled or unused ones.'
                Columns = @('Account', 'Name', 'Enabled', 'Last_logon')
                Rows = @($rows | ForEach-Object { [PSCustomObject]@{ Account = $_.SamAccountName; Name = $_.Name; Enabled = $_.Enabled; Last_logon = $_.LastLogonDate } }) })
        }
        'Lockout' {
            if ($rows.Count -eq 0) { $model.Sections = @(@{ Heading = 'Lockout audit'; Note = 'No locked accounts.' }); break }
            $model.Sections = @(@{ Heading = "$($rows.Count) locked account(s)"
                Columns = @('Account', 'Name', 'Bad_password_count', 'Last_bad_attempt')
                Rows = @($rows | ForEach-Object { [PSCustomObject]@{ Account = $_.SamAccountName; Name = $_.Name; Bad_password_count = $_.BadPasswordCount; Last_bad_attempt = $_.LastBadPasswordAttempt } }) })
        }
        'Disabled' {
            if ($rows.Count -eq 0) { $model.Sections = @(@{ Heading = 'Disabled accounts'; Note = 'No disabled accounts.' }); break }
            $model.Sections = @(@{ Heading = "$($rows.Count) disabled account(s)"
                Columns = @('Account', 'Name', 'Created', 'Last_logon', 'Account_age_days', 'Description')
                Rows = @($rows | ForEach-Object { [PSCustomObject]@{ Account = $_.SamAccountName; Name = $_.Name; Created = $_.Created; Last_logon = $_.LastLogonDate; Account_age_days = $_.AccountAgeDays; Description = $_.Description } }) })
        }
        'Policy' {
            $p = $rows | Select-Object -First 1
            if ($null -eq $p) { $model.Sections = @(@{ Heading = 'Password policy'; Note = 'No policy returned.' }); break }
            $model.Sections = @(@{ Heading = 'Default domain password policy'; Pairs = @(
                @{ Label = 'Minimum length'; Value = $p.MinPasswordLength; Level = $(if ([int]$p.MinPasswordLength -lt 8) { 'CRITICAL' } elseif ([int]$p.MinPasswordLength -lt 12) { 'WARNING' } else { 'OK' }) },
                @{ Label = 'Complexity required'; Value = $p.ComplexityEnabled; Level = $(if ($p.ComplexityEnabled) { 'OK' } else { 'WARNING' }) },
                @{ Label = 'Maximum password age'; Value = "$($p.MaxPasswordAgeDays) days" },
                @{ Label = 'Minimum password age'; Value = "$($p.MinPasswordAgeDays) days" },
                @{ Label = 'Password history'; Value = $p.PasswordHistoryCount },
                @{ Label = 'Lockout threshold'; Value = $(if ([int]$p.LockoutThreshold -eq 0) { '0 (accounts never lock out)' } else { "$($p.LockoutThreshold) bad attempts" }); Level = $(if ([int]$p.LockoutThreshold -eq 0) { 'WARNING' } else { 'OK' }) },
                @{ Label = 'Lockout duration'; Value = "$($p.LockoutDurationMin) min" },
                @{ Label = 'Lockout observation window'; Value = "$($p.LockoutObservationMin) min" }
            ) })
        }
    }
    return $model
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function Get-SecurityHours {
    # Reads the look-back box; shows a message and returns $null when it is invalid.
    $s = $Script:Sec
    $hours = ConvertTo-LookbackHours -Value $s.C.hoursBox.Text
    if ($null -eq $hours) { $s.C.queryStatus.Text = 'Look back must be a whole number of hours between 1 and 720.' }
    return $hours
}

function Update-SecurityTiles {
    $s = $Script:Sec
    foreach ($kind in $Script:SecKinds) {
        $m = Get-SecurityTileModel -Kind $kind -Entry $s.Scan[$kind] -Hours $s.ScanHours -SampleSize ([int]$s.Context.Config.Security.ScanSampleSize) -Thresholds $s.Context.Config.Dashboard
        $s.C["tile$($kind)Value"].Text = $m.Value
        $s.C["tile$($kind)Sub"].Text   = $m.Sub
        Set-LevelIndicator -Shape $s.C["tile$($kind)Dot"] -Level $m.Level
    }
}

function Update-SecurityBusy {
    $s = $Script:Sec
    $idle = -not $s.QueryRunning
    $s.C.scanButton.IsEnabled = ($s.Context.IsAdmin -and $s.ScanPending -eq 0)
    foreach ($name in 'investigateButton', 'timelineButton', 'searchButton') { $s.C[$name].IsEnabled = ($idle -and $s.Context.IsAdmin) }
    foreach ($name in 'domainAdminsButton', 'lockoutButton', 'disabledButton', 'policyButton') { $s.C[$name].IsEnabled = ($idle -and $s.Context.ADAvailable) }
}

function Show-SecurityResult {
    param([hashtable]$Model)
    $s = $Script:Sec
    $s.LastModel = $Model
    $s.C.resultTitle.Text = $Model.Title
    $s.C.resultHost.Children.Clear()
    foreach ($section in @($Model.Sections)) { Add-DetailSection -Panel $s.C.resultHost -Section $section }
    $s.C.resultCard.Visibility = [System.Windows.Visibility]::Visible
}

function Complete-SecurityScan {
    param($Result, [string]$Kind)
    $s = $Script:Sec
    if ($null -eq $s) { return }
    $entry = $s.Scan[$Kind]
    $entry.Updated = Get-Date
    $entry.Message = ''

    if (Test-SecurityLogDenied -Result $Result -IsAdmin ([bool]$s.Context.IsAdmin)) {
        $entry.Status = 'Unavailable'
        $entry.Message = 'Reading the Security log requires Administrator rights.'
    }
    elseif (-not $Result.Success) {
        $entry.Status = 'Error'
        $entry.Message = ($Result.Errors -join '; ')
        Write-ToolkitLog -Message "Security scan '$Kind' failed: $($entry.Message)" -Level WARN -Module GUI
    }
    else {
        $entry.Status = 'Ok'
        $entry.Data = @($Result.Output | Where-Object { $null -ne $_ })
    }

    $s.ScanPending = [Math]::Max(0, $s.ScanPending - 1)
    Update-SecurityTiles
    if ($s.ScanPending -eq 0) {
        $s.C.lastScanText.Text = 'Scanned ' + (Get-Date).ToString('HH:mm:ss')
        $s.LastScan = Get-Date
        Update-SecurityBusy
    }
    # keep an open event list in step with the new data
    $key = "Security.$Kind"
    if (Test-DetailWindowOpen -Key $key) {
        Update-DetailWindow -Model (Get-SecurityEventModel -Kind $Kind -Entry $entry -Hours $s.ScanHours -SampleSize ([int]$s.Context.Config.Security.ScanSampleSize) -ComputerName $s.Context.ComputerName)
    }
}

function Invoke-SecurityScan {
    $s = $Script:Sec
    if ($null -eq $s -or $s.ScanPending -gt 0) { return }
    if (-not $s.Context.IsAdmin) { return }
    $hours = Get-SecurityHours
    if ($null -eq $hours) { return }

    $s.C.queryStatus.Text = ''
    $s.ScanHours = $hours
    $sample = [int]$s.Context.Config.Security.ScanSampleSize
    $s.C.lastScanText.Text = 'Scanning...'
    Write-ToolkitLog -Message "Security scan started (last $hours h)" -Level INFO -Module GUI

    $scripts = @{
        Failed     = { param($h, $m) Get-FailedLogonEvents -Hours $h -MaxEvents $m }
        Success    = { param($h, $m) Get-SuccessfulLogonEvents -Hours $h -MaxEvents $m }
        Privileged = { param($h, $m) Get-PrivilegedLogonEvents -Hours $h -MaxEvents $m }
        Created    = { param($h, $m) Get-UserCreationEvents -Hours $h -MaxEvents $m }
        Deleted    = { param($h, $m) Get-UserDeletionEvents -Hours $h -MaxEvents $m }
        Group      = { param($h, $m) Get-GroupMembershipChangeEvents -Hours $h -MaxEvents $m }
    }
    foreach ($kind in $Script:SecKinds) {
        $s.Scan[$kind].Status = 'Loading'
        $started = Start-ConsoleTask -Name "Security.Scan.$kind" -Key "Security.Scan.$kind" -ScriptBlock $scripts[$kind] -ArgumentList @($hours, $sample) -State $kind -OnComplete {
            param($result, $state) Complete-SecurityScan -Result $result -Kind $state }
        if ($started) { $s.ScanPending++ } else { $s.Scan[$kind].Status = 'Idle' }
    }
    Update-SecurityTiles
    Update-SecurityBusy
}

function Complete-SecurityAdmins {
    param($Result)
    $s = $Script:Sec
    if ($null -eq $s) { return }
    $s.C.adminsHost.Children.Clear()
    $model = Get-LocalAdminModel -Result $Result
    foreach ($section in @($model.Sections)) { Add-DetailSection -Panel $s.C.adminsHost -Section $section }
}

function Invoke-SecurityAdmins {
    $s = $Script:Sec
    [void](Start-ConsoleTask -Name 'Security.LocalAdmins' -Key 'Security.LocalAdmins' -ScriptBlock { Get-LocalAdministratorsAudit } -OnComplete {
        param($result, $state) Complete-SecurityAdmins -Result $result })
}

function Complete-SecurityQuery {
    param($Result, $State)
    $s = $Script:Sec
    if ($null -eq $s) { return }
    $s.QueryRunning = $false
    $s.C.queryStatus.Text = ''
    Update-SecurityBusy

    $model = switch ($State.Id) {
        'Investigate'  { Get-InvestigationModel -Result $Result -UserName $State.UserName -Hours $State.Hours }
        'Timeline'     { Get-TimelineModel -Result $Result -Hours $State.Hours -IncludeSuccessful $State.IncludeSuccessful }
        'Search'       { Get-SearchModel -Result $Result -Keyword $State.Keyword -Hours $State.Hours }
        'DomainAdmins' { Get-AuditModel -Kind 'DomainAdmins' -Result $Result }
        'Lockout'      { Get-AuditModel -Kind 'Lockout' -Result $Result }
        'Disabled'     { Get-AuditModel -Kind 'Disabled' -Result $Result }
        'Policy'       { Get-AuditModel -Kind 'Policy' -Result $Result }
    }
    $model.Subtitle = "$($s.Context.ComputerName) - $($model.Subtitle)".Trim(' ', '-')
    Show-SecurityResult -Model $model
}

function Start-SecurityQuery {
    param([string]$Id)

    $s = $Script:Sec
    if ($s.QueryRunning) { return }
    $state = @{ Id = $Id; Hours = 24; UserName = ''; Keyword = ''; IncludeSuccessful = $false }
    $modules = @()
    $arguments = @()
    $label = $Id

    switch ($Id) {
        { $_ -in 'Investigate', 'Timeline', 'Search' } {
            $hours = Get-SecurityHours
            if ($null -eq $hours) { return }
            $state.Hours = $hours
        }
    }

    switch ($Id) {
        'Investigate' {
            $user = $s.C.userBox.Text.Trim()
            if (-not (Test-UserNameInput -Value $user)) { $s.C.queryStatus.Text = 'Enter an account name (letters, digits and . - _ @ \ only).'; return }
            $state.UserName = $user; $label = "investigating $user"
            $script = { param($u, $h) Get-UserActivityInvestigation -UserName $u -Hours $h }
            $arguments = @($user, $state.Hours)
        }
        'Timeline' {
            $state.IncludeSuccessful = [bool]$s.C.timelineCheck.IsChecked; $label = 'building the timeline'
            $script = { param($h, $inc) if ($inc) { New-SecurityTimeline -Hours $h -IncludeSuccessfulLogons } else { New-SecurityTimeline -Hours $h } }
            $arguments = @($state.Hours, $state.IncludeSuccessful)
        }
        'Search' {
            $keyword = $s.C.keywordBox.Text.Trim()
            if ($keyword.Length -gt 100) { $s.C.queryStatus.Text = 'Keyword is too long (100 characters maximum).'; return }
            $state.Keyword = $keyword; $label = 'searching the log'
            $script = { param($h, $k) if ($k) { Search-SecurityEventLogs -Hours $h -Keyword $k } else { Search-SecurityEventLogs -Hours $h } }
            $arguments = @($state.Hours, $keyword)
        }
        'DomainAdmins' { $script = { Get-DomainAdminAudit };      $modules = @('ActiveDirectory'); $label = 'reading Domain Admins' }
        'Lockout'      { $script = { Get-AccountLockoutAudit };   $modules = @('ActiveDirectory'); $label = 'running the lockout audit' }
        'Disabled'     { $script = { Get-DisabledAccountsReport }; $modules = @('ActiveDirectory'); $label = 'listing disabled accounts' }
        'Policy'       { $script = { Get-PasswordPolicyReview };  $modules = @('ActiveDirectory'); $label = 'reading the password policy' }
    }

    $s.QueryRunning = $true
    $s.C.queryStatus.Text = "Working: $label ..."
    Update-SecurityBusy
    Write-ToolkitLog -Message "Security query: $Id" -Level INFO -Module GUI
    $started = Start-ConsoleTask -Name "Security.Query.$Id" -Key 'Security.Query' -ScriptBlock $script -ArgumentList $arguments -Modules $modules -State $state -OnComplete {
        param($result, $taskState) Complete-SecurityQuery -Result $result -State $taskState }
    if (-not $started) { $s.QueryRunning = $false; Update-SecurityBusy }
}

function Open-SecurityTile {
    param([string]$Kind)
    $s = $Script:Sec
    $model = Get-SecurityEventModel -Kind $Kind -Entry $s.Scan[$Kind] -Hours $s.ScanHours -SampleSize ([int]$s.Context.Config.Security.ScanSampleSize) -ComputerName $s.Context.ComputerName
    Show-DetailWindow -Model $model -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-SecurityPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'SecurityPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastScanText', 'hoursBox', 'scanButton', 'scanHint', 'adminsHost',
               'userBox', 'investigateButton', 'timelineButton', 'timelineCheck', 'keywordBox', 'searchButton',
               'auditsNote', 'domainAdminsButton', 'lockoutButton', 'disabledButton', 'policyButton',
               'queryStatus', 'resultCard', 'resultTitle', 'resultHost', 'openResultButton')
    foreach ($kind in $Script:SecKinds) { $names += "tile${kind}Card", "tile${kind}Value", "tile${kind}Sub", "tile${kind}Dot" }
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $hours = [int]$Context.Config.Security.DefaultHours
    $Script:Sec = @{
        Context = $Context; View = $view; C = $controls
        Scan = (New-SecurityScanState); ScanPending = 0; ScanHours = $hours; LastScan = $null
        QueryRunning = $false; LastModel = $null
    }

    $controls.hoursBox.Text = [string]$hours
    $controls.subtitleText.Text = "$($Context.ComputerName) - Security event log, accounts and audits (read-only)"
    $controls.scanHint.Text = if ($Context.IsAdmin) { 'Click a tile to list its events. Scanning reads the Security log of this machine.' }
                              else { 'Reading the Security log needs Administrator rights - use "Restart as Administrator" in the status bar. Local administrators below are readable without them.' }
    $controls.auditsNote.Text = if ($Context.ADAvailable) { 'Read-only Active Directory reports. They need a reachable domain controller.' }
                                else { 'Disabled: the Active Directory module (RSAT) is not installed on this PC.' }

    $controls.scanButton.Add_Click({ try { Invoke-SecurityScan } catch { Write-ToolkitLog -Message "Security scan failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.investigateButton.Add_Click({ try { Start-SecurityQuery -Id 'Investigate' } catch { Write-ToolkitLog -Message "Investigation failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.userBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { try { Start-SecurityQuery -Id 'Investigate' } catch { } } })
    $controls.timelineButton.Add_Click({ try { Start-SecurityQuery -Id 'Timeline' } catch { Write-ToolkitLog -Message "Timeline failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.searchButton.Add_Click({ try { Start-SecurityQuery -Id 'Search' } catch { Write-ToolkitLog -Message "Search failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.keywordBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { try { Start-SecurityQuery -Id 'Search' } catch { } } })
    $audits = @{ domainAdminsButton = 'DomainAdmins'; lockoutButton = 'Lockout'; disabledButton = 'Disabled'; policyButton = 'Policy' }
    foreach ($buttonName in $audits.Keys) {
        $controls[$buttonName].Tag = $audits[$buttonName]
        $controls[$buttonName].Add_Click({
            param($sender, $e)
            try { Start-SecurityQuery -Id ([string]$sender.Tag) }
            catch { Write-ToolkitLog -Message "Audit failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }
    foreach ($kind in $Script:SecKinds) {
        $controls["tile${kind}Card"].Add_PreviewMouseLeftButtonUp({
            param($sender, $e)
            try { Open-SecurityTile -Kind ([string]$sender.Tag) }
            catch { Write-ToolkitLog -Message "Could not open the event list: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }
    $controls.openResultButton.Add_Click({
        try {
            $s = $Script:Sec
            if ($s.LastModel) { Show-DetailWindow -Model $s.LastModel -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window }
        }
        catch { Write-ToolkitLog -Message "Could not open result details: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    # Without Administrator rights the Security log cannot be read: say so on the tiles.
    if (-not $Context.IsAdmin) {
        foreach ($kind in $Script:SecKinds) { $Script:Sec.Scan[$kind].Status = 'Unavailable'; $Script:Sec.Scan[$kind].Message = 'Requires Administrator rights' }
    }

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-SecurityTiles
    Update-SecurityBusy

    return [PSCustomObject]@{
        Id     = 'Security'
        View   = $view
        OnShow = {
            $s = $Script:Sec
            if ($s.AdminsLoaded -ne $true) { $s.AdminsLoaded = $true; Invoke-SecurityAdmins }
            if ($s.Context.IsAdmin -and ($null -eq $s.LastScan -or ((Get-Date) - $s.LastScan).TotalSeconds -gt 120)) { Invoke-SecurityScan }
        }
        OnHide = { }
    }
}

Export-ModuleMember -Function New-SecurityPage, ConvertTo-LookbackHours, Test-UserNameInput, ConvertTo-LogonTypeText, Get-SecurityTileModel, Get-SecurityEventModel, Get-LocalAdminModel, Get-InvestigationModel, Get-TimelineModel, Get-SearchModel, Get-AuditModel, New-SecurityScanState
