<#
.SYNOPSIS
    Monitoring page of the Operations Console (v5.0, phase 2).

.DESCRIPTION
    A watch list of Windows hosts (this PC first), checked in the background with the
    existing Get-WindowsServerHealth, plus on-demand details per host
    (Get-ProcessMonitor, Get-CriticalServiceStatus, Test-NetworkConnectivityHealth)
    and a Linux check over SSH (Get-LinuxServerHealth, which needs Posh-SSH).

    Everything is read-only. Remote Windows hosts are queried over CIM with the
    identity of the user running the console; the account needs rights on the target.
    The watch list is saved in Config\monitoring.local.psd1 (git-ignored).
#>

$Script:Mon = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Test-MonitoringHostName {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value.Trim() -match '^[A-Za-z0-9\.\-_:\[\]]{1,253}$')
}

function ConvertTo-MonitoringHostName {
    # 'localhost', '.' and the loopback address mean "this PC": use the real name so
    # the toolkit functions take their local (non-remote) code path.
    param([string]$Value)
    $v = ([string]$Value).Trim()
    if ($v -in 'localhost', '.', '127.0.0.1', '::1') { return $env:COMPUTERNAME }
    return $v
}

function ConvertTo-HostsPsd1 {
    param([string[]]$HostName)
    $lines = @('@{', '    Hosts = @(')
    $items = @($HostName | Where-Object { Test-MonitoringHostName -Value $_ })
    for ($i = 0; $i -lt $items.Count; $i++) {
        $comma = if ($i -lt $items.Count - 1) { ',' } else { '' }
        $lines += "        '$($items[$i])'$comma"
    }
    $lines += '    )'
    $lines += '}'
    return ($lines -join "`r`n")
}

function Get-StoredHostList {
    param([string]$RootPath)
    $path = [System.IO.Path]::Combine($RootPath, 'Config', 'monitoring.local.psd1')
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $data = Import-PowerShellDataFile -Path $path -ErrorAction Stop
        return @($data.Hosts | Where-Object { Test-MonitoringHostName -Value $_ })
    }
    catch {
        Write-ToolkitLog -Message "Could not read monitoring.local.psd1: $($_.Exception.Message)" -Level WARN -Module GUI
        return @()
    }
}

function Save-StoredHostList {
    param([string]$RootPath, [string[]]$HostName)
    $path = [System.IO.Path]::Combine($RootPath, 'Config', 'monitoring.local.psd1')
    Set-Content -Path $path -Value (ConvertTo-HostsPsd1 -HostName $HostName) -Encoding UTF8
}

function Get-HostRowModel {
    <#
    .SYNOPSIS
        What one row of the watch list shows, from that host's last health check.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Entry)

    $m = @{ Level = 'NA'; Status = ''; Cpu = '--'; Memory = '--'; Disk = '--'; Uptime = '--'; Issues = '' }
    switch ($Entry.Status) {
        'Idle'    { $m.Status = 'Not checked'; return $m }
        'Loading' { $m.Status = 'Checking...'; return $m }
        'Error' {
            $text = [string]$Entry.Message
            $m.Level = 'CRITICAL'
            $m.Status = if ($text -match 'Access is denied|UnauthorizedAccess|access denied') { 'Access denied' }
                        elseif ($text -match 'RPC server|network path|timed out|time out|cannot connect|WinRM|WS-Management|No such host|could not be resolved|unreachable|not found') { 'Unreachable' }
                        else { 'Check failed' }
            $m.Issues = if ($text.Length -gt 70) { $text.Substring(0, 67) + '...' } else { $text }
            return $m
        }
    }

    $d = $Entry.Data
    $issues = @($d.Issues | Where-Object { $_ })
    $m.Level = if ($issues.Count -eq 0) { 'OK' } elseif (@($issues | Where-Object { [string]$_ -match 'CRITICAL|DOWN' }).Count -gt 0) { 'CRITICAL' } else { 'WARNING' }
    $m.Status = switch ($m.Level) { 'OK' { 'Healthy' } 'WARNING' { 'Attention' } default { 'Critical' } }
    $m.Cpu = "$($d.CPULoad)%"
    $m.Memory = "$($d.MemoryPercent)%"
    $m.Uptime = "$($d.UptimeDays) d"
    $fullest = @($d.Disks) | Where-Object { $null -ne $_ } | Sort-Object -Property PercentUsed -Descending | Select-Object -First 1
    if ($fullest) { $m.Disk = "$($fullest.Drive) $($fullest.PercentUsed)%" }
    if ($issues.Count -gt 0) { $m.Issues = [string]$issues[0]; if ($issues.Count -gt 1) { $m.Issues += " (+$($issues.Count - 1))" } }
    return $m
}

function Get-FleetSummary {
    param($Entries)
    $ok = 0; $warn = 0; $crit = 0
    foreach ($key in @($Entries.Keys)) {
        $row = Get-HostRowModel -Entry $Entries[$key]
        switch ($row.Level) { 'OK' { $ok++ } 'WARNING' { $warn++ } 'CRITICAL' { $crit++ } }
    }
    return [PSCustomObject]@{ Healthy = $ok; Attention = $warn; Failed = $crit }
}

function Get-HostHealthModel {
    # Reuses the dashboard's health detail so both views stay identical.
    param([string]$HostName, $Entry, $Thresholds)
    $state = New-DashboardState
    $state.Health.Status = $Entry.Status
    $state.Health.Data = $Entry.Data
    $state.Health.Message = $Entry.Message
    $model = Get-DashboardDetail -Key 'Health' -State $state -Extra (New-DashboardExtraState) -Thresholds $Thresholds -ComputerName $HostName
    $model.Key = "Monitoring.Health.$HostName"
    $model.Title = "Server health - $HostName"
    $model.CanRefresh = $false
    return $model
}

function Get-ProcessesModel {
    [CmdletBinding()]
    param($Result, [string]$SortBy = 'CPU', [string]$HostName = '', [bool]$Remote = $false)

    $title = if ($SortBy -eq 'CPU') { "Top processes by CPU time - $HostName" } else { "Top processes by memory - $HostName" }
    $model = @{ Key = "Monitoring.Processes.$SortBy.$HostName"; Title = $title; Subtitle = $HostName; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Processes'; Note = 'Reading processes...' }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Processes'; Note = "Could not read the process list: $($Result.Errors -join '; ')" }); return $model }

    $rows = @($Result.Output | Where-Object { $null -ne $_ } | ForEach-Object {
        # Remote hosts report WMI UserModeTime (100-nanosecond units); convert to seconds like the local value.
        $cpu = if ($Remote -and $null -ne $_.CPU) { [math]::Round([double]$_.CPU / 1e7, 1) } else { $_.CPU }
        [PSCustomObject]@{ Process = $_.Name; CPU_time_sec = $cpu; Memory_MB = $_.MemoryMB }
    })
    $note = 'CPU time is the processor time a process has used since it started - it shows who has been busy, not the current percentage.'
    if ($Remote) { $note += ' For remote hosts it is the user-mode time reported by WMI, converted to seconds.' }
    $model.Sections = @(@{ Heading = "Top $($rows.Count) by $(if ($SortBy -eq 'CPU') { 'CPU time' } else { 'memory' })"; Note = $note; Columns = @('Process', 'CPU_time_sec', 'Memory_MB'); Rows = $rows })
    return $model
}

function Get-HostServicesModel {
    [CmdletBinding()]
    param($Result, [string]$HostName = '')

    $model = @{ Key = "Monitoring.Services.$HostName"; Title = "Critical services - $HostName"; Subtitle = $HostName; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Services'; Note = 'Checking services...' }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Services'; Note = "Could not check the services: $($Result.Errors -join '; ')" }); return $model }

    $rows = @($Result.Output | Where-Object { $null -ne $_ })
    $down = @($rows | Where-Object { $_.Status -ne 'OK' }).Count
    $model.Sections = @(
        @{ Heading = 'Summary'; Pairs = @(@{ Label = 'Services not running'; Value = $down; Level = $(if ($down -eq 0) { 'OK' } else { 'CRITICAL' }) }) },
        @{ Heading = 'Services'; Columns = @('Service', 'Name', 'State', 'Start_mode', 'Status')
           Rows = @($rows | ForEach-Object { [PSCustomObject]@{ Service = $_.DisplayName; Name = $_.ServiceName; State = $_.State; Start_mode = $_.StartMode; Status = $_.Status } }) }
    )
    return $model
}

function Get-ReachabilityModel {
    [CmdletBinding()]
    param($Result, [string]$HostName = '')

    $model = @{ Key = "Monitoring.Ping.$HostName"; Title = "Reachability - $HostName"; Subtitle = $HostName; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Reachability'; Note = 'Pinging...' }); return $model }
    if (-not $Result.Success) {
        $model.Sections = @(@{ Heading = 'Not reachable'; Pairs = @(@{ Label = 'Result'; Value = 'No reply'; Level = 'CRITICAL' }); Note = "$($Result.Errors -join '; ') The host may be down, blocking ICMP, or the name may not resolve." })
        return $model
    }
    $r = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $r) { $model.Sections = @(@{ Heading = 'Reachability'; Note = 'No data returned.' }); return $model }
    $model.Sections = @(@{ Heading = 'Result'; Pairs = @(
        @{ Label = 'Reachable'; Value = $(if ($r.Reachable) { 'Yes' } else { 'No' }); Level = $(if ($r.Reachable) { 'OK' } else { 'CRITICAL' }) },
        @{ Label = 'Replies'; Value = "$($r.PacketsGot) of $($r.PacketsSent)" },
        @{ Label = 'Average latency'; Value = "$($r.AvgLatencyMs) ms" }
    ) })
    return $model
}

function ConvertFrom-DfOutput {
    # Parses the lines of: df -h --output=source,pcent,target  (header line is skipped).
    param($Lines)
    $rows = @()
    foreach ($line in @($Lines)) {
        if ([string]$line -match '^\s*(\S+)\s+(\d{1,3})%\s+(.+?)\s*$') {
            $rows += [PSCustomObject]@{ Filesystem = $Matches[1]; Used_percent = [int]$Matches[2]; Mounted_on = $Matches[3] }
        }
    }
    return $rows
}

function Get-LinuxHealthModel {
    [CmdletBinding()]
    param($Result, [string]$HostName = '')

    $model = @{ Key = "Monitoring.Linux.$HostName"; Title = "Linux host - $HostName"; Subtitle = 'checked over SSH'; CanRefresh = $false; Sections = @() }
    $untested = 'This check has not been tested against a real Linux host yet: if a value looks wrong, the parsing of that distribution output is the first suspect.'
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Linux host'; Note = "Connecting over SSH...`n$untested" }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'SSH check failed'; Note = "$($Result.Errors -join '; ')`n$untested" }); return $model }

    $r = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $r) {
        $why = if (@($Result.Warnings).Count -gt 0) { @($Result.Warnings) -join ' ' } else { 'No data returned.' }
        $model.Sections = @(@{ Heading = 'No result'; Note = $why }); return $model
    }

    $mem = [double]$r.MemoryPercent
    $memLevel = if ($mem -ge 90) { 'CRITICAL' } elseif ($mem -ge 75) { 'WARNING' } else { 'OK' }
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Summary'; Note = $untested; Pairs = @(
        @{ Label = 'Host'; Value = $r.HostName },
        @{ Label = 'Uptime'; Value = ((@($r.Uptime) -join ' ').Trim()) },
        @{ Label = 'Memory in use'; Value = "$($r.MemoryPercent)%"; Level = $memLevel }
    ) })
    $disks = @(ConvertFrom-DfOutput -Lines $r.DiskUsageRaw)
    if ($disks.Count -gt 0) {
        [void]$sections.Add(@{ Heading = 'Disks (warning from 75%, critical from 90%)'; Columns = @('Filesystem', 'Used_percent', 'Mounted_on'); Rows = $disks })
    }
    $model.Sections = @($sections)
    return $model
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function New-HostRowElement {
    param([string]$HostName, $Model, [bool]$Selected)

    $brush = Get-LevelBrushKey -Level $Model.Level
    $bg = if ($Selected) { 'Background="{DynamicResource SelectedBrush}"' } else { '' }
    $tag = [System.Security.SecurityElement]::Escape($HostName)
    $e = { param($t) [System.Security.SecurityElement]::Escape([string]$t) }
    $xaml = @"
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Tag="$tag" Style="{DynamicResource ClickBlock}" Margin="0,0,0,2" Padding="10,9,10,9" $bg>
  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="24"/><ColumnDefinition Width="2*"/><ColumnDefinition Width="1.4*"/>
      <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="1.3*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="1.6*"/>
    </Grid.ColumnDefinitions>
    <Path Grid.Column="0" Width="10" Height="10" Stretch="Uniform" Data="$(Get-LevelShapeData -Level $Model.Level)" HorizontalAlignment="Left" VerticalAlignment="Center" Fill="{DynamicResource $brush}"/>
    <TextBlock Grid.Column="1" Text="$(& $e $HostName)" FontWeight="SemiBold" Foreground="{DynamicResource TextBrush}" TextTrimming="CharacterEllipsis"/>
    <TextBlock Grid.Column="2" Text="$(& $e $Model.Status)" Foreground="{DynamicResource $brush}"/>
    <TextBlock Grid.Column="3" Text="$(& $e $Model.Cpu)" Foreground="{DynamicResource TextBrush}"/>
    <TextBlock Grid.Column="4" Text="$(& $e $Model.Memory)" Foreground="{DynamicResource TextBrush}"/>
    <TextBlock Grid.Column="5" Text="$(& $e $Model.Disk)" Foreground="{DynamicResource TextBrush}"/>
    <TextBlock Grid.Column="6" Text="$(& $e $Model.Uptime)" Foreground="{DynamicResource TextBrush}"/>
    <TextBlock Grid.Column="7" Text="$(& $e $Model.Issues)" Foreground="{DynamicResource TextMutedBrush}" TextTrimming="CharacterEllipsis"/>
  </Grid>
</Border>
"@
    $row = ConvertFrom-XamlText -Xaml $xaml
    $row.Add_PreviewMouseLeftButtonUp({
        param($sender, $ev)
        try { Select-MonitoringHost -Name ([string]$sender.Tag) }
        catch { Write-ToolkitLog -Message "Could not select the host: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    return , $row
}

function Update-MonitoringView {
    $s = $Script:Mon
    if ($null -eq $s) { return }
    $c = $s.C

    $c.hostsHost.Children.Clear()
    foreach ($name in $s.Hosts) {
        $model = Get-HostRowModel -Entry $s.Entries[$name]
        [void]$c.hostsHost.Children.Add((New-HostRowElement -HostName $name -Model $model -Selected ($name -eq $s.Selected)))
    }

    $sum = Get-FleetSummary -Entries $s.Entries
    $c.sumOkValue.Text = [string]$sum.Healthy;     $c.sumOkDot.Fill   = Get-UiBrush -Key $(if ($sum.Healthy -gt 0) { 'OkBrush' } else { 'NaBrush' })
    $c.sumWarnValue.Text = [string]$sum.Attention; $c.sumWarnDot.Fill = Get-UiBrush -Key $(if ($sum.Attention -gt 0) { 'WarnBrush' } else { 'NaBrush' })
    $c.sumCritValue.Text = [string]$sum.Failed;    $c.sumCritDot.Fill = Get-UiBrush -Key $(if ($sum.Failed -gt 0) { 'CritBrush' } else { 'NaBrush' })

    $c.selectedText.Text = if ($s.Selected) { "Selected: $($s.Selected)" } else { 'Click a host to see its details.' }
    Update-MonitoringButtons
}

function Update-MonitoringButtons {
    $s = $Script:Mon
    $has = [bool]$s.Selected
    foreach ($name in 'healthButton', 'cpuProcButton', 'memProcButton', 'servicesButton', 'pingButton') { $s.C[$name].IsEnabled = $has }
    $s.C.removeHostButton.IsEnabled = ($has -and $s.Selected -ne $env:COMPUTERNAME)
    $s.C.linuxButton.IsEnabled = -not $s.LinuxRunning
}

function Select-MonitoringHost {
    param([string]$Name)
    $s = $Script:Mon
    $s.Selected = $Name
    Update-MonitoringView
}

function Complete-MonitoringHost {
    param($Result, [string]$HostName)
    $s = $Script:Mon
    if ($null -eq $s -or -not $s.Entries.Contains($HostName)) { return }
    $entry = $s.Entries[$HostName]
    $entry.Updated = Get-Date
    $entry.Message = ''
    if (-not $Result.Success) {
        $entry.Status = 'Error'
        $entry.Message = ($Result.Errors -join '; ')
        Write-ToolkitLog -Message "Monitoring check of '$HostName' failed: $($entry.Message)" -Level WARN -Module GUI
    }
    else {
        $first = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
        if ($null -eq $first) { $entry.Status = 'Error'; $entry.Message = 'The check returned no data.' }
        else { $entry.Status = 'Ok'; $entry.Data = $first }
    }

    $s.Pending = [Math]::Max(0, $s.Pending - 1)
    Update-MonitoringView
    if ($s.Pending -eq 0) {
        $s.C.refreshButton.IsEnabled = $true
        $s.C.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
        $s.LastRefresh = Get-Date
    }
    # keep an open health window of this host current
    if (Test-DetailWindowOpen -Key "Monitoring.Health.$HostName") {
        Update-DetailWindow -Model (Get-HostHealthModel -HostName $HostName -Entry $entry -Thresholds $s.Context.Config.Dashboard)
    }
}

function Start-MonitoringHostCheck {
    param([string]$HostName)
    $s = $Script:Mon
    $s.Entries[$HostName].Status = 'Loading'
    $started = Start-ConsoleTask -Name "Monitoring.Health.$HostName" -Key "Monitoring.Health.$HostName" -ScriptBlock { param($h) Get-WindowsServerHealth -ComputerName $h } `
        -ArgumentList @($HostName) -State $HostName -OnComplete { param($result, $state) Complete-MonitoringHost -Result $result -HostName $state }
    if ($started) { $s.Pending++ } else { $s.Entries[$HostName].Status = 'Idle' }
}

function Invoke-MonitoringRefresh {
    $s = $Script:Mon
    if ($null -eq $s -or $s.Pending -gt 0) { return }
    $s.C.refreshButton.IsEnabled = $false
    $s.C.lastRefreshText.Text = 'Refreshing...'
    foreach ($name in $s.Hosts) { Start-MonitoringHostCheck -HostName $name }
    Update-MonitoringView
    if ($s.Pending -eq 0) { $s.C.refreshButton.IsEnabled = $true; $s.C.lastRefreshText.Text = '' }
}

function Test-MonitoringEditAllowed {
    $s = $Script:Mon
    $gate = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'Monitoring.EditHosts'
    if (-not $gate.Allowed) { $s.C.selectedText.Text = $gate.DenyText }
    return [bool]$gate.Allowed
}

function Add-MonitoringHost {
    $s = $Script:Mon
    if (-not (Test-MonitoringEditAllowed)) { return }
    $raw = $s.C.hostBox.Text
    if (-not (Test-MonitoringHostName -Value $raw)) { $s.C.selectedText.Text = 'Enter a valid host name or IP address.'; return }
    $name = ConvertTo-MonitoringHostName -Value $raw
    if (@($s.Hosts | Where-Object { $_ -ieq $name }).Count -gt 0) { $s.C.selectedText.Text = "$name is already in the list."; return }
    if ($s.Hosts.Count -ge [int]$s.Context.Config.Monitoring.MaxHosts) { $s.C.selectedText.Text = "The list is limited to $($s.Context.Config.Monitoring.MaxHosts) hosts (Monitoring.MaxHosts in config)."; return }

    [void]$s.Hosts.Add($name)
    $s.Entries[$name] = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null }
    $s.Selected = $name
    $s.C.hostBox.Text = ''
    try { Save-StoredHostList -RootPath $s.Context.RootPath -HostName @($s.Hosts | Where-Object { $_ -ne $env:COMPUTERNAME }) }
    catch { Write-ToolkitLog -Message "Could not save the host list: $($_.Exception.Message)" -Level WARN -Module GUI }
    Write-ToolkitLog -Message "Monitoring host added: $name" -Level INFO -Module GUI
    Start-MonitoringHostCheck -HostName $name
    Update-MonitoringView
}

function Remove-MonitoringHost {
    $s = $Script:Mon
    if (-not (Test-MonitoringEditAllowed)) { return }
    $name = $s.Selected
    if (-not $name -or $name -eq $env:COMPUTERNAME) { return }
    $answer = [System.Windows.MessageBox]::Show($s.Context.Window, "Remove $name from the monitored list?`n`nNothing is changed on that host.", 'Remove host',
        [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $s.Hosts.Remove($name)
    $s.Entries.Remove($name)
    $s.Selected = $null
    try { Save-StoredHostList -RootPath $s.Context.RootPath -HostName @($s.Hosts | Where-Object { $_ -ne $env:COMPUTERNAME }) }
    catch { Write-ToolkitLog -Message "Could not save the host list: $($_.Exception.Message)" -Level WARN -Module GUI }
    Write-ToolkitLog -Message "Monitoring host removed: $name" -Level INFO -Module GUI
    Update-MonitoringView
}

function Complete-MonitoringAction {
    param($Result, $State)
    $s = $Script:Mon
    if ($null -eq $s) { return }
    $remote = ($State.HostName -ne $env:COMPUTERNAME)
    $model = switch ($State.Action) {
        'CpuProc'  { Get-ProcessesModel -Result $Result -SortBy 'CPU' -HostName $State.HostName -Remote $remote }
        'MemProc'  { Get-ProcessesModel -Result $Result -SortBy 'Memory' -HostName $State.HostName -Remote $remote }
        'Services' { Get-HostServicesModel -Result $Result -HostName $State.HostName }
        'Ping'     { Get-ReachabilityModel -Result $Result -HostName $State.HostName }
        'Linux'    { $s.LinuxRunning = $false; Update-MonitoringButtons; Get-LinuxHealthModel -Result $Result -HostName $State.HostName }
    }
    Update-DetailWindow -Model $model
}

function Start-MonitoringAction {
    param([string]$Action, [string]$HostName, [object[]]$Arguments = @(), [scriptblock]$ActionScript)
    $s = $Script:Mon
    $loading = switch ($Action) {
        'CpuProc'  { Get-ProcessesModel -Result $null -SortBy 'CPU' -HostName $HostName }
        'MemProc'  { Get-ProcessesModel -Result $null -SortBy 'Memory' -HostName $HostName }
        'Services' { Get-HostServicesModel -Result $null -HostName $HostName }
        'Ping'     { Get-ReachabilityModel -Result $null -HostName $HostName }
        'Linux'    { Get-LinuxHealthModel -Result $null -HostName $HostName }
    }
    Show-DetailWindow -Model $loading -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
    Write-ToolkitLog -Message "Monitoring action '$Action' on $HostName" -Level INFO -Module GUI
    $started = Start-ConsoleTask -Name "Monitoring.$Action.$HostName" -Key "Monitoring.$Action.$HostName" -ScriptBlock $ActionScript -ArgumentList $Arguments `
        -State @{ Action = $Action; HostName = $HostName } -OnComplete { param($result, $state) Complete-MonitoringAction -Result $result -State $state }
    if (-not $started -and $Action -eq 'Linux') { $s.LinuxRunning = $false; Update-MonitoringButtons }
}

function Invoke-MonitoringHostAction {
    param([string]$Action)
    $s = $Script:Mon
    $name = $s.Selected
    if (-not $name) { return }
    switch ($Action) {
        'Health' {
            Show-DetailWindow -Model (Get-HostHealthModel -HostName $name -Entry $s.Entries[$name] -Thresholds $s.Context.Config.Dashboard) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
        }
        'CpuProc'  { Start-MonitoringAction -Action 'CpuProc' -HostName $name -Arguments @($name) -ActionScript { param($h) Get-ProcessMonitor -SortBy CPU -Top 15 -ComputerName $h } }
        'MemProc'  { Start-MonitoringAction -Action 'MemProc' -HostName $name -Arguments @($name) -ActionScript { param($h) Get-ProcessMonitor -SortBy Memory -Top 15 -ComputerName $h } }
        'Services' { Start-MonitoringAction -Action 'Services' -HostName $name -Arguments @($name) -ActionScript { param($h) Get-CriticalServiceStatus -ComputerName $h } }
        'Ping'     { Start-MonitoringAction -Action 'Ping' -HostName $name -Arguments @($name) -ActionScript { param($h) Test-NetworkConnectivityHealth -ComputerName $h } }
    }
}

function Start-LinuxCheck {
    $s = $Script:Mon
    if ($s.LinuxRunning) { return }
    $name = $s.C.linuxBox.Text.Trim()
    if (-not (Test-MonitoringHostName -Value $name)) { $s.C.linuxNote.Text = 'Enter a valid host name or IP address of the Linux server.'; return }

    $credential = $null
    try { $credential = Get-Credential -Message "SSH credentials for $name (used for this check only, never stored)" }
    catch { $credential = $null }
    if ($null -eq $credential) { $s.C.linuxNote.Text = 'Cancelled - no credentials were given.'; return }

    $s.LinuxRunning = $true
    Update-MonitoringButtons
    Start-MonitoringAction -Action 'Linux' -HostName $name -Arguments @($name, $credential) -ActionScript { param($h, $c) Get-LinuxServerHealth -HostName $h -Credential $c }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-MonitoringPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'MonitoringPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'autoRefreshCheck', 'refreshButton',
               'sumOkValue', 'sumOkDot', 'sumWarnValue', 'sumWarnDot', 'sumCritValue', 'sumCritDot',
               'hostsNote', 'hostBox', 'addHostButton', 'hostsHost', 'selectedText',
               'healthButton', 'cpuProcButton', 'memProcButton', 'servicesButton', 'pingButton', 'removeHostButton',
               'linuxNote', 'linuxBox', 'linuxButton')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $hosts = New-Object System.Collections.ArrayList
    [void]$hosts.Add($env:COMPUTERNAME)
    $limit = [int]$Context.Config.Monitoring.MaxHosts
    foreach ($stored in @(Get-StoredHostList -RootPath $Context.RootPath)) {
        $n = ConvertTo-MonitoringHostName -Value $stored
        if ($hosts.Count -lt $limit -and @($hosts | Where-Object { $_ -ieq $n }).Count -eq 0) { [void]$hosts.Add($n) }
    }
    $entries = [ordered]@{}
    foreach ($h in $hosts) { $entries[$h] = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null } }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds([int]$Context.Config.Monitoring.RefreshSeconds)
    $timer.Add_Tick({
        try { Invoke-MonitoringRefresh }
        catch { Write-ToolkitLog -Message "Monitoring auto-refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    $Script:Mon = @{
        Context = $Context; View = $view; C = $controls; Hosts = $hosts; Entries = $entries; Selected = $env:COMPUTERNAME
        Pending = 0; LastRefresh = $null; Timer = $timer; Visible = $false; LinuxRunning = $false
    }

    $controls.subtitleText.Text = "Watch list of Windows hosts - this PC is always first"
    $controls.hostsNote.Text = 'Remote hosts are queried over CIM with your Windows account, which needs administrative rights on the target (WinRM or DCOM reachable). The list is saved in Config\monitoring.local.psd1.'
    $controls.linuxNote.Text = 'Uses the Posh-SSH module (Install-Module Posh-SSH -Scope CurrentUser). The module accepts the host key automatically on first connection - only use it on networks you trust. Not tested against a real Linux host yet.'
    $controls.autoRefreshCheck.IsChecked = [bool]$Context.Config.Monitoring.AutoRefreshEnabled
    $controls.autoRefreshCheck.ToolTip = "Refresh every $($Context.Config.Monitoring.RefreshSeconds) seconds while this page is open"

    $controls.refreshButton.Add_Click({ try { Invoke-MonitoringRefresh } catch { Write-ToolkitLog -Message "Monitoring refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.autoRefreshCheck.Add_Click({
        $s = $Script:Mon
        if ($s.C.autoRefreshCheck.IsChecked -and $s.Visible) { $s.Timer.Start() } else { $s.Timer.Stop() }
    })
    $controls.addHostButton.Add_Click({ try { Add-MonitoringHost } catch { Write-ToolkitLog -Message "Add host failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.hostBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { try { Add-MonitoringHost } catch { } } })
    $controls.removeHostButton.Add_Click({ try { Remove-MonitoringHost } catch { Write-ToolkitLog -Message "Remove host failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.linuxButton.Add_Click({ try { Start-LinuxCheck } catch { $Script:Mon.LinuxRunning = $false; Write-ToolkitLog -Message "Linux check failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $actions = @{ healthButton = 'Health'; cpuProcButton = 'CpuProc'; memProcButton = 'MemProc'; servicesButton = 'Services'; pingButton = 'Ping' }
    foreach ($buttonName in $actions.Keys) {
        $controls[$buttonName].Tag = $actions[$buttonName]
        $controls[$buttonName].Add_Click({
            param($sender, $e)
            try { Invoke-MonitoringHostAction -Action ([string]$sender.Tag) }
            catch { Write-ToolkitLog -Message "Host action failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-MonitoringView

    return [PSCustomObject]@{
        Id     = 'Monitoring'
        View   = $view
        OnShow = {
            $s = $Script:Mon
            $s.Visible = $true
            Invoke-MonitoringRefresh
            if ($s.C.autoRefreshCheck.IsChecked) { $s.Timer.Start() }
        }
        OnHide = { $s = $Script:Mon; $s.Visible = $false; $s.Timer.Stop() }
    }
}

Export-ModuleMember -Function New-MonitoringPage, Test-MonitoringHostName, ConvertTo-MonitoringHostName, ConvertTo-HostsPsd1, Get-StoredHostList, Get-HostRowModel, Get-FleetSummary, Get-HostHealthModel, Get-ProcessesModel, Get-HostServicesModel, Get-ReachabilityModel, ConvertFrom-DfOutput, Get-LinuxHealthModel
