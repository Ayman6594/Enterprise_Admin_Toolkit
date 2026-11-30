<#
.SYNOPSIS
    Dashboard page of the Operations Console (v5.0).

.DESCRIPTION
    Four background queries feed six tiles and four panels. The page never
    re-implements monitoring logic: it calls existing toolkit functions
    (Get-WindowsServerHealth, Get-CriticalServiceStatus, Get-FailedLogonEvents)
    plus Get-ADUserSummary (new in ADTools) and only decides how to display
    the results.

    Structure (so it can be tested without a window):
      state  ->  Get-DashboardTileModel / Get-DashboardAlerts   (pure functions)
      model  ->  Update-DashboardView                           (touches controls)
#>

$Script:Page = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function New-DashboardState {
    $state = [ordered]@{}
    foreach ($source in 'Health', 'Services', 'Failed', 'AD') {
        $state[$source] = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null }
    }
    return $state
}

function Get-IssueLevel {
    # Health issues look like "CPU: WARNING" / "Memory: CRITICAL".
    param($Issues, [string]$Prefix)
    foreach ($issue in @($Issues)) {
        if ([string]$issue -like "$Prefix*") {
            if ([string]$issue -match 'CRITICAL') { return 'CRITICAL' }
            return 'WARNING'
        }
    }
    return 'OK'
}

function ConvertTo-LevelFromStatus {
    param([string]$Status)
    switch -Regex ($Status) {
        '^OK$'               { return 'OK' }
        '^(CRITICAL|DOWN)$'  { return 'CRITICAL' }
        default              { return 'WARNING' }
    }
}

function Test-SecurityLogDenied {
    # The Security log refuses standard users. The module reports this either as a warning
    # ("Access denied") or as an exception whose text depends on the Windows language, so
    # also treat any failed read by a non-admin user as "needs Administrator".
    param($Result, [bool]$IsAdmin)
    if (@($Result.Warnings | Where-Object { $_ -match 'Access denied' }).Count -gt 0) { return $true }
    if ($Result.Success) { return $false }
    if (($Result.Errors -join ' ') -match 'unauthorized|access (is )?denied|not authorized|non autoris|acc[e\u00e8]s (est )?refus') { return $true }
    return (-not $IsAdmin)
}

function Get-FailedLogonCount {
    param($State, $Thresholds)
    $rows = @($State.Failed.Data | Where-Object { $null -ne $_ })
    $count = $rows.Count
    $capped = ($count -ge [int]$Thresholds.FailedLogonSampleSize)
    return [PSCustomObject]@{ Count = $count; Capped = $capped }
}

function Get-DashboardAlerts {
    <#
    .SYNOPSIS
        Builds the alert list from whatever query results are available.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)]$Thresholds
    )

    $alerts   = New-Object System.Collections.ArrayList
    $services = @{}

    if ($State.Health.Status -eq 'Ok' -and $null -ne $State.Health.Data) {
        $h = $State.Health.Data

        foreach ($issue in @($h.Issues)) {
            if ([string]$issue -match '^CPU:\s*(.+)$') {
                $sev = ConvertTo-LevelFromStatus -Status $Matches[1].Trim()
                [void]$alerts.Add([PSCustomObject]@{ Severity = $sev; Source = 'CPU'; Message = "CPU load is $($h.CPULoad)% ($($Matches[1].Trim()))" })
            }
            elseif ([string]$issue -match '^Memory:\s*(.+)$') {
                $sev = ConvertTo-LevelFromStatus -Status $Matches[1].Trim()
                [void]$alerts.Add([PSCustomObject]@{ Severity = $sev; Source = 'Memory'; Message = "Memory usage is $($h.MemoryPercent)% ($($Matches[1].Trim()))" })
            }
        }

        foreach ($disk in @($h.Disks)) {
            if ($disk.Status -and $disk.Status -ne 'OK') {
                [void]$alerts.Add([PSCustomObject]@{
                    Severity = (ConvertTo-LevelFromStatus -Status $disk.Status)
                    Source   = 'Storage'
                    Message  = "Drive $($disk.Drive) is $($disk.PercentUsed)% full ($($disk.FreeGB) GB free)"
                })
            }
        }

        foreach ($svc in @($h.Services)) {
            if ($svc.Status -and $svc.Status -ne 'OK') { $services[[string]$svc.ServiceName] = $svc }
        }
    }

    if ($State.Services.Status -eq 'Ok') {
        foreach ($svc in @($State.Services.Data)) {
            if ($svc.Status -and $svc.Status -ne 'OK') { $services[[string]$svc.ServiceName] = $svc }
        }
    }

    foreach ($name in $services.Keys) {
        $svc = $services[$name]
        $label = if ($svc.DisplayName -and $svc.DisplayName -ne 'N/A') { "$($svc.DisplayName) ($name)" } else { $name }
        switch ($svc.Status) {
            'DOWN'      { $sev = 'CRITICAL'; $msg = "Service $label is $($svc.State)" }
            'NOT FOUND' { $sev = 'WARNING';  $msg = "Service $label was not found" }
            default     { $sev = 'WARNING';  $msg = "Service $label could not be queried" }
        }
        [void]$alerts.Add([PSCustomObject]@{ Severity = $sev; Source = 'Services'; Message = $msg })
    }

    if ($State.Failed.Status -eq 'Ok') {
        $f = Get-FailedLogonCount -State $State -Thresholds $Thresholds
        $shown = if ($f.Capped) { "$($f.Count)+" } else { "$($f.Count)" }
        if ($f.Count -ge [int]$Thresholds.FailedLogonCritical) {
            [void]$alerts.Add([PSCustomObject]@{ Severity = 'CRITICAL'; Source = 'Security'; Message = "$shown failed logons in the last $($Thresholds.SecurityLookbackHours) h" })
        }
        elseif ($f.Count -ge [int]$Thresholds.FailedLogonWarning) {
            [void]$alerts.Add([PSCustomObject]@{ Severity = 'WARNING'; Source = 'Security'; Message = "$shown failed logons in the last $($Thresholds.SecurityLookbackHours) h" })
        }
    }

    if ($State.AD.Status -eq 'Ok' -and $null -ne $State.AD.Data) {
        $locked = [int]$State.AD.Data.LockedOutUsers
        if ($locked -gt 0) {
            [void]$alerts.Add([PSCustomObject]@{ Severity = 'WARNING'; Source = 'Active Directory'; Message = "$locked account(s) currently locked out" })
        }
    }

    $labels = @{ Health = 'server health'; Services = 'critical services'; Failed = 'failed logons'; AD = 'Active Directory' }
    foreach ($source in $labels.Keys) {
        if ($State[$source].Status -eq 'Error') {
            [void]$alerts.Add([PSCustomObject]@{ Severity = 'WARNING'; Source = 'Dashboard'; Message = "Could not read $($labels[$source]): $($State[$source].Message)" })
        }
    }

    $order = @{ 'CRITICAL' = 0; 'WARNING' = 1 }
    return @($alerts | Sort-Object -Property @{ Expression = { $order[$_.Severity] } }, Source)
}

function Get-DashboardTileModel {
    <#
    .SYNOPSIS
        Value / sub-text / level for each of the six tiles.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)]$Thresholds
    )

    $loading = { param($entry) $entry.Status -in 'Idle', 'Loading' }
    $short   = { param($text) if ($text.Length -gt 80) { $text.Substring(0, 77) + '...' } else { $text } }
    $tiles   = @{}

    # --- Domain users + locked accounts (one AD query feeds both) ---
    $ad = $State.AD
    foreach ($key in 'Users', 'Locked') {
        $m = @{ Value = '--'; Sub = ''; Level = 'NA' }
        if (& $loading $ad)                    { $m.Value = '...'; $m.Sub = 'Loading...' }
        elseif ($ad.Status -eq 'Unavailable')  { $m.Sub = $ad.Message }
        elseif ($ad.Status -eq 'Error')        { $m.Value = '!'; $m.Sub = (& $short $ad.Message); $m.Level = 'CRITICAL' }
        elseif ($null -ne $ad.Data) {
            $d = $ad.Data
            if ($key -eq 'Users') {
                $m.Value = [string]$d.TotalUsers
                $m.Sub   = "$($d.EnabledUsers) enabled, $($d.DisabledUsers) disabled - $($d.DomainName)"
                $m.Level = 'OK'
            }
            else {
                $m.Value = [string]$d.LockedOutUsers
                $m.Sub   = if ([int]$d.LockedOutUsers -eq 0) { 'No locked accounts' } else { 'Accounts currently locked out' }
                $m.Level = if ([int]$d.LockedOutUsers -eq 0) { 'OK' } else { 'WARNING' }
            }
        }
        $tiles[$key] = $m
    }

    # --- Failed logons ---
    $fl = $State.Failed
    $m = @{ Value = '--'; Sub = ''; Level = 'NA' }
    if (& $loading $fl)                    { $m.Value = '...'; $m.Sub = 'Loading...' }
    elseif ($fl.Status -eq 'Unavailable')  { $m.Sub = $fl.Message }
    elseif ($fl.Status -eq 'Error')        { $m.Value = '!'; $m.Sub = (& $short $fl.Message); $m.Level = 'CRITICAL' }
    else {
        $f = Get-FailedLogonCount -State $State -Thresholds $Thresholds
        $m.Value = if ($f.Capped) { "$($f.Count)+" } else { [string]$f.Count }
        $m.Sub   = "Last $($Thresholds.SecurityLookbackHours) h"
        $top = @($fl.Data) | Where-Object { $_.TargetUserName } | Group-Object -Property TargetUserName | Sort-Object -Property Count -Descending | Select-Object -First 1
        if ($top) { $m.Sub += " - most: $($top.Name) ($($top.Count))" }
        $m.Level = if ($f.Count -ge [int]$Thresholds.FailedLogonCritical) { 'CRITICAL' }
                   elseif ($f.Count -ge [int]$Thresholds.FailedLogonWarning) { 'WARNING' }
                   else { 'OK' }
    }
    $tiles['Failed'] = $m

    # --- Server health + storage (one health query feeds both) ---
    $he = $State.Health
    $mh = @{ Value = '--'; Sub = ''; Level = 'NA' }
    $ms = @{ Value = '--'; Sub = ''; Level = 'NA' }
    if (& $loading $he) {
        $mh.Value = '...'; $mh.Sub = 'Loading...'
        $ms.Value = '...'; $ms.Sub = 'Loading...'
    }
    elseif ($he.Status -eq 'Error') {
        $mh.Value = '!'; $mh.Sub = (& $short $he.Message); $mh.Level = 'CRITICAL'
        $ms.Value = '!'; $ms.Sub = 'Health query failed'; $ms.Level = 'CRITICAL'
    }
    elseif ($null -ne $he.Data) {
        $d = $he.Data
        $issues = @($d.Issues | Where-Object { $_ })
        $mh.Value = if ($issues.Count -eq 0) { 'Healthy' } else { 'Attention' }
        $mh.Sub   = "CPU $($d.CPULoad)% - RAM $($d.MemoryPercent)% - up $($d.UptimeDays) d"
        $mh.Level = if ($issues.Count -eq 0) { 'OK' }
                    elseif (@($issues | Where-Object { [string]$_ -match 'CRITICAL|DOWN' }).Count -gt 0) { 'CRITICAL' }
                    else { 'WARNING' }

        $fullest = @($d.Disks) | Sort-Object -Property PercentUsed -Descending | Select-Object -First 1
        if ($fullest) {
            $ms.Value = "$($fullest.PercentUsed)%"
            $ms.Sub   = "Drive $($fullest.Drive) - $($fullest.UsedGB) of $($fullest.TotalGB) GB used"
            $ms.Level = ConvertTo-LevelFromStatus -Status ([string]$fullest.Status)
        }
        else { $ms.Sub = 'No fixed disks reported' }
    }
    $tiles['Health']  = $mh
    $tiles['Storage'] = $ms

    # --- Critical alerts ---
    $alerts = @(Get-DashboardAlerts -State $State -Thresholds $Thresholds)
    $crit = @($alerts | Where-Object { $_.Severity -eq 'CRITICAL' }).Count
    $warn = @($alerts | Where-Object { $_.Severity -eq 'WARNING' }).Count
    $anyLoaded = @($State.Values | Where-Object { $_.Status -notin 'Idle', 'Loading' }).Count -gt 0
    $ma = @{ Value = '...'; Sub = 'Loading...'; Level = 'NA' }
    if ($anyLoaded) {
        $ma.Value = [string]$crit
        $ma.Sub   = "$warn warning(s)"
        $ma.Level = if ($crit -gt 0) { 'CRITICAL' } elseif ($warn -gt 0) { 'WARNING' } else { 'OK' }
    }
    $tiles['Alerts'] = $ma

    return $tiles
}


# ---------------------------------------------------------------------------
# Detail views (pure): state -> model for the generic detail window
# ---------------------------------------------------------------------------

function New-DashboardExtraState {
    # Data fetched only when a detail view asks for it.
    $extra = [ordered]@{}
    foreach ($source in 'Memory', 'SystemInfo', 'TopCpu', 'TopMem', 'LockedUsers') {
        $extra[$source] = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null }
    }
    return $extra
}

function Get-EntryNote {
    # $null when the entry has data; otherwise a short explanation for the detail window.
    param($Entry, [string]$What)
    switch ($Entry.Status) {
        'Ok'          { return $null }
        'Error'       { return "Could not read ${What}: $($Entry.Message)" }
        'Unavailable' { return [string]$Entry.Message }
        default       { return "Loading $What..." }
    }
}

function Get-DashboardDetailFetcher {
    # Extra background queries a detail view needs (key -> list of @{ Source; Script; Modules }).
    param([string]$Key, [bool]$ADAvailable)
    switch ($Key) {
        'Memory' {
            return @(
                @{ Source = 'Memory'; Script = { Get-PhysicalMemoryInfo } },
                @{ Source = 'TopMem'; Script = { Get-ProcessMonitor -SortBy Memory -Top 10 } }
            )
        }
        'Cpu' {
            return @(
                @{ Source = 'SystemInfo'; Script = { Get-SystemInfoReport } },
                @{ Source = 'TopCpu'; Script = { Get-ProcessMonitor -SortBy CPU -Top 10 } }
            )
        }
        'Locked' {
            if ($ADAvailable) {
                return @( @{ Source = 'LockedUsers'; Script = { Get-LockedADUsers }; Modules = @('ActiveDirectory') } )
            }
            return @()
        }
        default { return @() }
    }
}

function Get-DashboardDetail {
    <#
    .SYNOPSIS
        Builds the detail-window model (see DetailWindow.psm1) for one dashboard element.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)]$Extra,
        [Parameter(Mandatory = $true)]$Thresholds,
        [string]$ComputerName = ''
    )

    $model = @{ Key = $Key; Title = $Key; Subtitle = $ComputerName; CanRefresh = $true; Sections = @() }
    $sections = New-Object System.Collections.ArrayList

    $rsatHint = 'Install RSAT on Windows 10/11 (run as Administrator): Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0   - the machine must also be able to reach a domain controller. Then restart the console.'

    switch ($Key) {

        'Health' {
            $model.Title = 'Server health'
            $note = Get-EntryNote -Entry $State.Health -What 'server health'
            if ($note) { [void]$sections.Add(@{ Heading = 'Summary'; Note = $note }); break }
            $d = $State.Health.Data
            $issues = @($d.Issues | Where-Object { $_ })
            [void]$sections.Add(@{ Heading = 'Summary'; Pairs = @(
                @{ Label = 'Overall'; Value = $d.OverallStatus; Level = $(if ($issues.Count -eq 0) { 'OK' } else { 'WARNING' }) },
                @{ Label = 'CPU load'; Value = "$($d.CPULoad)%"; Level = (Get-IssueLevel -Issues $d.Issues -Prefix 'CPU') },
                @{ Label = 'Memory in use'; Value = "$($d.MemoryPercent)%"; Level = (Get-IssueLevel -Issues $d.Issues -Prefix 'Memory') },
                @{ Label = 'Uptime'; Value = "$($d.UptimeDays) day(s)" }
            ) })
            if ($issues.Count -gt 0) {
                $rows = @($issues | ForEach-Object { [PSCustomObject]@{ Severity = $(if ([string]$_ -match 'CRITICAL|DOWN') { 'CRITICAL' } else { 'WARNING' }); Issue = [string]$_ } })
                [void]$sections.Add(@{ Heading = 'Issues'; Columns = @('Severity', 'Issue'); Rows = $rows })
            }
            [void]$sections.Add(@{ Heading = 'Disks'; Columns = @('Drive', 'Used_GB', 'Free_GB', 'Total_GB', 'Percent_Used', 'Status')
                Rows = @(@($d.Disks) | ForEach-Object { [PSCustomObject]@{ Drive = $_.Drive; Used_GB = $_.UsedGB; Free_GB = $_.FreeGB; Total_GB = $_.TotalGB; Percent_Used = $_.PercentUsed; Status = $_.Status } }) })
            [void]$sections.Add(@{ Heading = 'Services checked by the health report'; Columns = @('Service', 'Name', 'State', 'Status')
                Rows = @(@($d.Services) | ForEach-Object { [PSCustomObject]@{ Service = $_.DisplayName; Name = $_.ServiceName; State = $_.State; Status = $_.Status } }) })
        }

        'Storage' {
            $model.Title = 'Storage usage'
            $note = Get-EntryNote -Entry $State.Health -What 'disk usage'
            if ($note) { [void]$sections.Add(@{ Heading = 'Disks'; Note = $note }); break }
            $d = $State.Health.Data
            [void]$sections.Add(@{ Heading = 'Fixed disks'; Note = 'Status thresholds come from the Monitoring module (Get-RemoteDiskUsage).'
                Columns = @('Drive', 'Used_GB', 'Free_GB', 'Total_GB', 'Percent_Used', 'Status')
                Rows = @(@($d.Disks) | Sort-Object -Property PercentUsed -Descending | ForEach-Object { [PSCustomObject]@{ Drive = $_.Drive; Used_GB = $_.UsedGB; Free_GB = $_.FreeGB; Total_GB = $_.TotalGB; Percent_Used = $_.PercentUsed; Status = $_.Status } }) })
        }

        'Cpu' {
            $model.Title = 'CPU'
            $he = $State.Health
            $pairs = @()
            if ($he.Status -eq 'Ok' -and $he.Data) {
                $pairs += @{ Label = 'Current load'; Value = "$($he.Data.CPULoad)%"; Level = (Get-IssueLevel -Issues $he.Data.Issues -Prefix 'CPU') }
            }
            $si = $Extra.SystemInfo
            if ($si.Status -eq 'Ok' -and $si.Data) {
                $pairs += @{ Label = 'Processor'; Value = $si.Data.CPU }
                $pairs += @{ Label = 'Computer'; Value = "$($si.Data.Manufacturer) $($si.Data.Model)" }
                $pairs += @{ Label = 'Operating system'; Value = "$($si.Data.OS) ($($si.Data.OSVersion))" }
            }
            $summary = @{ Heading = 'Summary'; Pairs = $pairs }
            $n = Get-EntryNote -Entry $si -What 'processor details'
            if ($n -and $si.Status -ne 'Ok') { $summary.Note = $n }
            [void]$sections.Add($summary)

            $top = @{ Heading = 'Top processes by CPU time'; Note = 'CPU time is the total processor time each process has used since it started - it shows who has been busy, not the current percentage.' }
            $n = Get-EntryNote -Entry $Extra.TopCpu -What 'processes'
            if ($n) { $top.Note = $n }
            else {
                $top.Columns = @('Process', 'CPU_time_sec', 'Memory_MB')
                $top.Rows = @(@($Extra.TopCpu.Data) | ForEach-Object { [PSCustomObject]@{ Process = $_.Name; CPU_time_sec = $_.CPU; Memory_MB = $_.MemoryMB } })
            }
            [void]$sections.Add($top)
        }

        'Memory' {
            $model.Title = 'Memory'
            $he = $State.Health
            $mem = $Extra.Memory
            $pairs = @()
            if ($he.Status -eq 'Ok' -and $he.Data) {
                $pairs += @{ Label = 'In use'; Value = "$($he.Data.MemoryPercent)%"; Level = (Get-IssueLevel -Issues $he.Data.Issues -Prefix 'Memory') }
            }
            if ($mem.Status -eq 'Ok' -and $mem.Data) {
                $m = $mem.Data
                $pairs += @{ Label = 'Installed'; Value = "$($m.TotalGB) GB" }
                $pairs += @{ Label = 'Memory slots'; Value = "$($m.SlotsUsed) of $($m.SlotsTotal) used" }
                if ($m.MaxCapacityGB) { $pairs += @{ Label = 'Maximum supported'; Value = "$($m.MaxCapacityGB) GB (as reported by the firmware)" } }
            }
            [void]$sections.Add(@{ Heading = 'Summary'; Pairs = $pairs })

            $slots = @{ Heading = 'Memory modules (per slot)' }
            $n = Get-EntryNote -Entry $mem -What 'memory modules'
            if ($n) { $slots.Note = $n }
            elseif (@($mem.Data.Slots).Count -eq 0) { $slots.Note = 'No physical memory modules were reported (this is normal on a virtual machine).' }
            else {
                $slots.Columns = @('Slot', 'Bank', 'Capacity_GB', 'Speed_MHz', 'Type', 'Manufacturer', 'Part_number', 'Status')
                $slots.Rows = @(@($mem.Data.Slots) | ForEach-Object { [PSCustomObject]@{ Slot = $_.Slot; Bank = $_.Bank; Capacity_GB = $(if ($_.Status -eq 'Empty') { '-' } else { $_.CapacityGB }); Speed_MHz = $_.SpeedMHz; Type = $_.Type; Manufacturer = $_.Manufacturer; Part_number = $_.PartNumber; Status = $_.Status } })
            }
            [void]$sections.Add($slots)

            $top = @{ Heading = 'Top processes by memory' }
            $n = Get-EntryNote -Entry $Extra.TopMem -What 'processes'
            if ($n) { $top.Note = $n }
            else {
                $top.Columns = @('Process', 'Memory_MB')
                $top.Rows = @(@($Extra.TopMem.Data) | ForEach-Object { [PSCustomObject]@{ Process = $_.Name; Memory_MB = $_.MemoryMB } })
            }
            [void]$sections.Add($top)
        }

        'Failed' {
            $model.Title = 'Failed logons'
            $fl = $State.Failed
            $note = Get-EntryNote -Entry $fl -What 'failed logons'
            if ($note) { [void]$sections.Add(@{ Heading = 'Summary'; Note = $note }); break }
            $events = @($fl.Data | Where-Object { $null -ne $_ })
            $f = Get-FailedLogonCount -State $State -Thresholds $Thresholds
            $shown = if ($f.Capped) { "$($f.Count)+ (capped at the sample size)" } else { "$($f.Count)" }
            $level = if ($f.Count -ge [int]$Thresholds.FailedLogonCritical) { 'CRITICAL' } elseif ($f.Count -ge [int]$Thresholds.FailedLogonWarning) { 'WARNING' } else { 'OK' }
            [void]$sections.Add(@{ Heading = 'Summary'; Pairs = @(
                @{ Label = 'Failed logons'; Value = $shown; Level = $level },
                @{ Label = 'Time window'; Value = "last $($Thresholds.SecurityLookbackHours) h" }
            ) })

            if ($events.Count -gt 0) {
                [void]$sections.Add(@{ Heading = 'By account'; Columns = @('Account', 'Attempts')
                    Rows = @($events | Group-Object -Property TargetUserName | Sort-Object -Property Count -Descending | ForEach-Object { [PSCustomObject]@{ Account = $(if ($_.Name) { $_.Name } else { '(unknown)' }); Attempts = $_.Count } }) })
                [void]$sections.Add(@{ Heading = 'By source (workstation or address)'; Columns = @('Source', 'Attempts')
                    Rows = @($events | Group-Object -Property { if ($_.WorkstationName) { $_.WorkstationName } else { $_.IpAddress } } | Sort-Object -Property Count -Descending | ForEach-Object { [PSCustomObject]@{ Source = $(if ($_.Name) { $_.Name } else { '(unknown)' }); Attempts = $_.Count } }) })
                [void]$sections.Add(@{ Heading = 'Events (newest first)'; Columns = @('Time', 'Account', 'Workstation', 'Address', 'Reason')
                    Rows = @($events | Sort-Object -Property TimeCreated -Descending | ForEach-Object { [PSCustomObject]@{ Time = $_.TimeCreated; Account = $_.TargetUserName; Workstation = $_.WorkstationName; Address = $_.IpAddress; Reason = $_.FailureReason } }) })
            }
        }

        'Users' {
            $model.Title = 'Domain users'
            $ad = $State.AD
            $note = Get-EntryNote -Entry $ad -What 'Active Directory'
            if ($note) {
                $section = @{ Heading = 'Summary'; Note = $note }
                if ($ad.Status -eq 'Unavailable') { $section.Heading = 'Active Directory is not available here'; $section.Note = if ($note -like '*RSAT*') { "$note`n`n$rsatHint" } else { "$note`n`nThe ActiveDirectory module is installed, but this PC cannot find a domain controller: it may not be joined to the domain, the VPN may be off, or the DC may be down." } }
                [void]$sections.Add($section); break
            }
            $d = $ad.Data
            [void]$sections.Add(@{ Heading = 'Accounts'; Note = 'The total includes built-in accounts (Administrator, Guest, krbtgt).'; Pairs = @(
                @{ Label = 'Domain'; Value = $d.DomainName },
                @{ Label = 'Total user accounts'; Value = $d.TotalUsers },
                @{ Label = 'Enabled'; Value = $d.EnabledUsers },
                @{ Label = 'Disabled'; Value = $d.DisabledUsers },
                @{ Label = 'Locked out'; Value = $d.LockedOutUsers; Level = $(if ([int]$d.LockedOutUsers -gt 0) { 'WARNING' } else { 'OK' }) }
            ) })
        }

        'Locked' {
            $model.Title = 'Locked accounts'
            $ad = $State.AD
            if ($ad.Status -eq 'Unavailable') {
                [void]$sections.Add(@{ Heading = 'Active Directory is not available here'; Note = "$($ad.Message)`n`n$rsatHint" }); break
            }
            $lu = $Extra.LockedUsers
            $n = Get-EntryNote -Entry $lu -What 'locked accounts'
            if ($n) { [void]$sections.Add(@{ Heading = 'Locked accounts'; Note = $n }); break }
            $rows = @(@($lu.Data) | Where-Object { $null -ne $_ } | ForEach-Object { [PSCustomObject]@{ Account = $_.SamAccountName; Name = $_.Name; Last_logon = $_.LastLogonDate } })
            if ($rows.Count -eq 0) { [void]$sections.Add(@{ Heading = 'Locked accounts'; Note = 'No accounts are currently locked out.' }) }
            else { [void]$sections.Add(@{ Heading = 'Locked accounts'; Columns = @('Account', 'Name', 'Last_logon'); Rows = $rows }) }
        }

        'Services' {
            $model.Title = 'Critical services'
            $note = Get-EntryNote -Entry $State.Services -What 'services'
            if ($note) { [void]$sections.Add(@{ Heading = 'Services'; Note = $note }); break }
            [void]$sections.Add(@{ Heading = 'Services'; Columns = @('Service', 'Name', 'State', 'Status')
                Rows = @(@($State.Services.Data) | ForEach-Object { [PSCustomObject]@{ Service = $_.DisplayName; Name = $_.ServiceName; State = $_.State; Status = $_.Status } }) })
        }

        'Alerts' {
            $model.Title = 'Alerts'
            $alerts = @(Get-DashboardAlerts -State $State -Thresholds $Thresholds)
            if ($alerts.Count -eq 0) { [void]$sections.Add(@{ Heading = 'Alerts'; Note = 'No active alerts.' }) }
            else { [void]$sections.Add(@{ Heading = 'Active alerts'; Columns = @('Severity', 'Source', 'Message'); Rows = @($alerts | ForEach-Object { [PSCustomObject]@{ Severity = $_.Severity; Source = $_.Source; Message = $_.Message } }) }) }
        }

        default { [void]$sections.Add(@{ Heading = $Key; Note = 'No details are available for this item.' }) }
    }

    $model.Sections = @($sections)
    return $model
}

# ---------------------------------------------------------------------------
# View (touches WPF controls - runs on the UI thread only)
# ---------------------------------------------------------------------------

function Set-DashboardTile {
    param([string]$Key, [hashtable]$Model)
    $c = $Script:Page.C
    $c["tile${Key}Value"].Text = $Model.Value
    $c["tile${Key}Sub"].Text   = $Model.Sub
    Set-LevelIndicator -Shape $c["tile${Key}Dot"] -Level $Model.Level
}

function Update-DashboardResources {
    $c  = $Script:Page.C
    $he = $Script:Page.State.Health
    $c.disksHost.Children.Clear()

    if ($he.Status -ne 'Ok' -or $null -eq $he.Data) {
        $c.cpuText.Text = '--'; $c.cpuBar.Value = 0
        $c.memText.Text = '--'; $c.memBar.Value = 0
        $c.uptimeText.Text = ''
        $msg = switch ($he.Status) { 'Error' { 'Health query failed.' } default { 'Loading...' } }
        [void]$c.disksHost.Children.Add((New-StatusRow -Level 'NA' -Title $msg))
        return
    }

    $d = $he.Data
    $c.cpuBar.Value = [double]$d.CPULoad
    $c.cpuText.Text = "$($d.CPULoad)%"
    $c.cpuBar.Foreground = Get-UiBrush -Key (Get-LevelBrushKey -Level (Get-IssueLevel -Issues $d.Issues -Prefix 'CPU'))
    $c.memBar.Value = [double]$d.MemoryPercent
    $c.memText.Text = "$($d.MemoryPercent)%"
    $c.memBar.Foreground = Get-UiBrush -Key (Get-LevelBrushKey -Level (Get-IssueLevel -Issues $d.Issues -Prefix 'Memory'))
    $c.uptimeText.Text = (Get-UiText -Text 'Uptime: {0} day(s)' -FormatArgs @($d.UptimeDays))

    foreach ($disk in @($d.Disks)) {
        $level = ConvertTo-LevelFromStatus -Status ([string]$disk.Status)
        $row = New-ProgressRow -Label ([string]$disk.Drive) -Detail "$($disk.UsedGB) / $($disk.TotalGB) GB  ($($disk.PercentUsed)%)" -Value ([double]$disk.PercentUsed) -Level $level
        [void]$c.disksHost.Children.Add($row)
    }
}

function Update-DashboardAlerts {
    $p = $Script:Page
    $c = $p.C
    $c.alertsHost.Children.Clear()

    $alerts = @(Get-DashboardAlerts -State $p.State -Thresholds $p.Context.Config.Dashboard)
    $loaded = @($p.State.Values | Where-Object { $_.Status -notin 'Idle', 'Loading' }).Count

    if ($alerts.Count -eq 0) {
        $text = if ($loaded -eq 0) { 'Loading...' } else { 'No active alerts' }
        $level = if ($loaded -eq 0) { 'NA' } else { 'OK' }
        [void]$c.alertsHost.Children.Add((New-StatusRow -Level $level -Title $text))
        $c.alertCountText.Text = ''
        return
    }

    $c.alertCountText.Text = "$($alerts.Count) active"
    foreach ($alert in $alerts) {
        [void]$c.alertsHost.Children.Add((New-StatusRow -Level $alert.Severity -Title $alert.Message -Detail $alert.Source))
    }
}

function Update-DashboardServices {
    $c  = $Script:Page.C
    $se = $Script:Page.State.Services
    $c.servicesHost.Children.Clear()

    if ($se.Status -ne 'Ok') {
        $text = if ($se.Status -eq 'Error') { "Query failed: $($se.Message)" } else { 'Loading...' }
        [void]$c.servicesHost.Children.Add((New-StatusRow -Level 'NA' -Title $text))
        return
    }
    foreach ($svc in @($se.Data)) {
        $title = if ($svc.DisplayName -and $svc.DisplayName -ne 'N/A') { [string]$svc.DisplayName } else { [string]$svc.ServiceName }
        [void]$c.servicesHost.Children.Add((New-StatusRow -Level (ConvertTo-LevelFromStatus -Status ([string]$svc.Status)) -Title $title -Detail ([string]$svc.State)))
    }
}

function Update-DashboardFailedLogons {
    $p  = $Script:Page
    $c  = $p.C
    $fl = $p.State.Failed

    $showMessage = { param($text)
        $c.failedMessage.Text = $text
        $c.failedMessage.Visibility = [System.Windows.Visibility]::Visible
        $c.failedGrid.Visibility = [System.Windows.Visibility]::Collapsed
    }

    switch ($fl.Status) {
        'Ok' {
            $rows = @($fl.Data)
            if ($rows.Count -eq 0) {
                & $showMessage "No failed logons in the last $($p.Context.Config.Dashboard.SecurityLookbackHours) h."
                return
            }
            $take = [int]$p.Context.Config.Dashboard.RecentFailedLogonRows
            $display = @($rows | Sort-Object -Property TimeCreated -Descending | Select-Object -First $take | ForEach-Object {
                [PSCustomObject]@{
                    Time        = if ($_.TimeCreated) { ([datetime]$_.TimeCreated).ToString('MM-dd HH:mm') } else { '' }
                    Account     = $_.TargetUserName
                    Workstation = if ($_.WorkstationName) { $_.WorkstationName } else { $_.IpAddress }
                    Reason      = $_.FailureReason
                }
            })
            $c.failedGrid.ItemsSource = ConvertTo-UiDataView -InputObject $display -Property 'Time', 'Account', 'Workstation', 'Reason'
            $c.failedMessage.Visibility = [System.Windows.Visibility]::Collapsed
            $c.failedGrid.Visibility = [System.Windows.Visibility]::Visible
        }
        'Unavailable' { & $showMessage $fl.Message }
        'Error'       { & $showMessage "Query failed: $($fl.Message)" }
        default       { & $showMessage 'Loading...' }
    }
}

function Update-DashboardView {
    $p = $Script:Page
    if ($null -eq $p) { return }

    $tiles = Get-DashboardTileModel -State $p.State -Thresholds $p.Context.Config.Dashboard
    foreach ($key in 'Users', 'Locked', 'Failed', 'Health', 'Storage', 'Alerts') {
        Set-DashboardTile -Key $key -Model $tiles[$key]
    }
    Update-DashboardResources
    Update-DashboardAlerts
    Update-DashboardServices
    Update-DashboardFailedLogons
    Update-OpenDashboardDetail
}

# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------

function Complete-DashboardQuery {
    param($Result, [string]$Source)

    $p = $Script:Page
    if ($null -eq $p) { return }
    $entry = $p.State[$Source]
    $entry.Updated = Get-Date
    $entry.Message = ''

    if (-not $Result.Success -and $Source -eq 'AD' -and ($Result.Errors -join ' ') -match 'Unable to find a default server|Cannot contact|server is not operational|no domain') {
        # RSAT is installed but there is no domain controller to talk to (workgroup PC, VPN off, DC down).
        $entry.Status = 'Unavailable'
        $entry.Message = 'No domain controller reachable from this PC'
        Write-ToolkitLog -Message "Dashboard AD query skipped: $($Result.Errors -join '; ')" -Level INFO -Module GUI
    }
    elseif ($Source -eq 'Failed' -and (Test-SecurityLogDenied -Result $Result -IsAdmin ([bool]$p.Context.IsAdmin))) {
        $entry.Status = 'Unavailable'
        $entry.Message = 'Reading the Security log requires Administrator rights.'
    }
    elseif (-not $Result.Success) {
        $entry.Status = 'Error'
        $entry.Message = ($Result.Errors -join '; ')
        Write-ToolkitLog -Message "Dashboard query '$Source' failed: $($entry.Message)" -Level WARN -Module GUI
    }
    elseif ($Source -in 'Health', 'AD') {
        $first = @($Result.Output) | Select-Object -First 1
        if ($null -eq $first) {
            $entry.Status = 'Error'
            $entry.Message = 'The query returned no data.'
        }
        else { $entry.Status = 'Ok'; $entry.Data = $first }
    }
    else {
        $entry.Status = 'Ok'
        $entry.Data = @($Result.Output)
    }

    $p.Pending = [Math]::Max(0, $p.Pending - 1)
    Update-DashboardView

    if ($p.Pending -eq 0) {
        $p.C.refreshButton.IsEnabled = $true
        $p.C.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
    }
}

function Start-DashboardQuery {
    param([string]$Source, [string]$Name, [scriptblock]$QueryScript, [object[]]$Arguments = @(), [string[]]$Modules = @())

    $p = $Script:Page
    $p.State[$Source].Status = 'Loading'
    $started = Start-ConsoleTask -Name $Name -Key $Name -ScriptBlock $QueryScript -ArgumentList $Arguments -Modules $Modules -State $Source -OnComplete {
        param($result, $source)
        Complete-DashboardQuery -Result $result -Source $source
    }
    if ($started) { $p.Pending++ }
}

function Invoke-DashboardRefresh {
    $p = $Script:Page
    if ($null -eq $p -or $p.Pending -gt 0) { return }

    $cfg = $p.Context.Config.Dashboard
    $p.C.refreshButton.IsEnabled = $false
    $p.C.lastRefreshText.Text = 'Refreshing...'
    Write-ToolkitLog -Message 'Dashboard refresh started' -Level INFO -Module GUI

    Start-DashboardQuery -Source 'Health' -Name 'Dashboard.Health' -QueryScript {
        Get-WindowsServerHealth
    }
    Start-DashboardQuery -Source 'Services' -Name 'Dashboard.Services' -QueryScript {
        Get-CriticalServiceStatus
    }
    Start-DashboardQuery -Source 'Failed' -Name 'Dashboard.Failed' -QueryScript {
        param($hours, $max)
        Get-FailedLogonEvents -Hours $hours -MaxEvents $max
    } -Arguments @([int]$cfg.SecurityLookbackHours, [int]$cfg.FailedLogonSampleSize)

    if ($p.Context.ADAvailable) {
        Start-DashboardQuery -Source 'AD' -Name 'Dashboard.AD' -QueryScript {
            Get-ADUserSummary
        } -Modules @('ActiveDirectory')
    }
    else {
        $p.State.AD.Status  = 'Unavailable'
        $p.State.AD.Message = 'Active Directory module (RSAT) not installed'
    }

    Update-DashboardView
    if ($p.Pending -eq 0) {
        $p.C.refreshButton.IsEnabled = $true
        $p.C.lastRefreshText.Text = ''
    }
}

# ---------------------------------------------------------------------------
# Detail windows (click on a tile or panel)
# ---------------------------------------------------------------------------

function Get-CurrentDashboardDetail {
    $p = $Script:Page
    return Get-DashboardDetail -Key $p.DetailKey -State $p.State -Extra $p.Extra `
        -Thresholds $p.Context.Config.Dashboard -ComputerName $p.Context.ComputerName
}

function Update-OpenDashboardDetail {
    $p = $Script:Page
    if ($null -eq $p -or -not $p.DetailKey) { return }
    if (-not (Test-DetailWindowOpen -Key $p.DetailKey)) { return }
    Update-DetailWindow -Model (Get-CurrentDashboardDetail)
}

function Complete-DashboardDetailQuery {
    param($Result, [string]$Source)

    $p = $Script:Page
    if ($null -eq $p) { return }
    $entry = $p.Extra[$Source]
    $entry.Updated = Get-Date
    $entry.Message = ''

    if (-not $Result.Success) {
        $entry.Status = 'Error'
        $entry.Message = ($Result.Errors -join '; ')
        Write-ToolkitLog -Message "Detail query '$Source' failed: $($entry.Message)" -Level WARN -Module GUI
    }
    elseif ($Source -in 'Memory', 'SystemInfo') {
        $first = @($Result.Output) | Select-Object -First 1
        if ($null -eq $first) { $entry.Status = 'Error'; $entry.Message = 'The query returned no data.' }
        else { $entry.Status = 'Ok'; $entry.Data = $first }
    }
    else {
        $entry.Status = 'Ok'
        $entry.Data = @($Result.Output)
    }
    Update-OpenDashboardDetail
}

function Start-DashboardDetailQueries {
    param([string]$Key)

    $p = $Script:Page
    foreach ($fetcher in @(Get-DashboardDetailFetcher -Key $Key -ADAvailable ([bool]$p.Context.ADAvailable))) {
        $p.Extra[$fetcher.Source].Status = 'Loading'
        $modules = if ($fetcher.Modules) { @($fetcher.Modules) } else { @() }
        [void](Start-ConsoleTask -Name "Detail.$($fetcher.Source)" -Key "Detail.$($fetcher.Source)" -ScriptBlock $fetcher.Script -Modules $modules -State $fetcher.Source -OnComplete {
            param($result, $source)
            Complete-DashboardDetailQuery -Result $result -Source $source
        })
    }
}

function Open-DashboardDetail {
    param([string]$Key)

    $p = $Script:Page
    $p.DetailKey = $Key
    Write-ToolkitLog -Message "Opening dashboard details: $Key" -Level INFO -Module GUI
    Start-DashboardDetailQueries -Key $Key

    Show-DetailWindow -Model (Get-CurrentDashboardDetail) -GuiRoot $p.Context.GuiRoot -Owner $p.Context.Window -OnRefresh {
        Invoke-DashboardDetailRefresh
    }
}

function Invoke-DashboardDetailRefresh {
    $p = $Script:Page
    if ($null -eq $p -or -not $p.DetailKey) { return }
    Start-DashboardDetailQueries -Key $p.DetailKey
    Invoke-DashboardRefresh
    Update-OpenDashboardDetail
}

function Set-DashboardAutoRefresh {
    $p = $Script:Page
    if ($null -eq $p) { return }
    if ($p.C.autoRefreshCheck.IsChecked -and $p.Visible) { $p.Timer.Start() } else { $p.Timer.Stop() }
}

# ---------------------------------------------------------------------------
# Page factory (contract used by the shell: View, OnShow, OnHide)
# ---------------------------------------------------------------------------

function New-DashboardPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'DashboardPage.xaml'))

    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'autoRefreshCheck', 'refreshButton',
               'machineText', 'cpuText', 'cpuBar', 'memText', 'memBar', 'uptimeText', 'disksHost',
               'alertCountText', 'alertsHost', 'servicesHost', 'failedMessage', 'failedGrid',
               'cpuBlock', 'memBlock', 'disksBlock', 'alertsCard', 'servicesCard', 'failedCard')
    foreach ($key in 'Users', 'Locked', 'Failed', 'Health', 'Storage', 'Alerts') {
        $names += "tile${key}Value", "tile${key}Sub", "tile${key}Dot", "tile${key}Card"
    }
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds([int]$Context.Config.GUI.AutoRefreshSeconds)
    $timer.Add_Tick({
        try { Invoke-DashboardRefresh }
        catch { Write-ToolkitLog -Message "Dashboard auto-refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    $Script:Page = @{
        Context = $Context
        View    = $view
        C       = $controls
        State   = (New-DashboardState)
        Extra   = (New-DashboardExtraState)
        DetailKey = $null
        Pending = 0
        Timer   = $timer
        Visible = $false
    }

    $role = if ($Context.IsAdmin) { 'Administrator' } else { 'Standard user' }
    $controls.subtitleText.Text = "$($Context.ComputerName) - $($Context.UserName) - $role"
    $controls.machineText.Text  = "Local machine: $($Context.ComputerName)"
    $controls.autoRefreshCheck.IsChecked = [bool]$Context.Config.GUI.AutoRefreshEnabled
    $controls.autoRefreshCheck.ToolTip = "Refresh every $($Context.Config.GUI.AutoRefreshSeconds) seconds while this page is open"

    $controls.refreshButton.Add_Click({
        try { Invoke-DashboardRefresh }
        catch { Write-ToolkitLog -Message "Dashboard refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.autoRefreshCheck.Add_Click({ Set-DashboardAutoRefresh })

    # Every clickable element carries its detail key in Tag (set in the XAML).
    $clickable = @('cpuBlock', 'memBlock', 'disksBlock', 'alertsCard', 'servicesCard', 'failedCard')
    foreach ($key in 'Users', 'Locked', 'Failed', 'Health', 'Storage', 'Alerts') { $clickable += "tile${key}Card" }
    foreach ($name in $clickable) {
        # Preview (tunnelling) event: fires even when the click lands on a DataGrid or text.
        $controls[$name].Add_PreviewMouseLeftButtonUp({
            param($sender, $e)
            try { Open-DashboardDetail -Key ([string]$sender.Tag) }
            catch { Write-ToolkitLog -Message "Could not open details: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-DashboardView

    return [PSCustomObject]@{
        Id     = 'Dashboard'
        View   = $view
        OnShow = { $Script:Page.Visible = $true; Invoke-DashboardRefresh; Set-DashboardAutoRefresh }
        OnHide = { $Script:Page.Visible = $false; Set-DashboardAutoRefresh }
    }
}

Export-ModuleMember -Function New-DashboardPage, Test-SecurityLogDenied, Get-DashboardTileModel, Get-DashboardAlerts, New-DashboardState, New-DashboardExtraState, Get-DashboardDetail, Get-DashboardDetailFetcher
