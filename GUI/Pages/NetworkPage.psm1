<#
.SYNOPSIS
    Network page of the Operations Console (v5.0, phase 2).

.DESCRIPTION
    Calls the existing NetworkTools functions in the background (Get-FullIPConfig,
    Test-InternetConnectivity, Get-PingStatistics, Invoke-CustomTraceroute,
    Test-DNSResolution, Test-PortConnectivity and the repair functions) and only
    decides how to display the results. Results are rendered with the same
    section renderer as the detail window, so they can be copied or saved as CSV.
#>

$Script:Net = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Test-NetworkHostInput {
    # Accepts host names, IPv4 and IPv6 literals. Values are passed to functions as
    # parameters (never built into a command line), this just rejects obvious typos.
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value.Trim() -match '^[A-Za-z0-9\.\-_:\[\]]{1,253}$')
}

function ConvertTo-NetworkPort {
    # Returns the port as [int], or $null when it is not a valid TCP port.
    param([string]$Value)
    $port = 0
    if ([int]::TryParse(([string]$Value).Trim(), [ref]$port) -and $port -ge 1 -and $port -le 65535) { return $port }
    return $null
}

function Get-PortDescription {
    param([int]$Port)
    $known = @{
        20 = 'FTP data'; 21 = 'FTP'; 22 = 'SSH'; 23 = 'Telnet'; 25 = 'SMTP'; 53 = 'DNS'; 67 = 'DHCP'; 80 = 'HTTP'
        88 = 'Kerberos'; 110 = 'POP3'; 123 = 'NTP'; 135 = 'RPC endpoint mapper'; 139 = 'NetBIOS session'; 143 = 'IMAP'
        389 = 'LDAP'; 443 = 'HTTPS'; 445 = 'SMB file sharing'; 465 = 'SMTPS'; 587 = 'SMTP submission'; 636 = 'LDAPS'
        993 = 'IMAPS'; 1433 = 'SQL Server'; 3306 = 'MySQL'; 3389 = 'Remote Desktop (RDP)'; 5432 = 'PostgreSQL'
        5985 = 'WinRM (HTTP)'; 5986 = 'WinRM (HTTPS)'
    }
    if ($known.ContainsKey($Port)) { return $known[$Port] }
    return ''
}

function Get-InternetStatusRow {
    # Task result of Test-InternetConnectivity -> rows for the status list.
    param($Result)

    if (-not $Result.Success) {
        return @(@{ Level = 'CRITICAL'; Title = 'Connectivity test failed'; Detail = ($Result.Errors -join '; ') })
    }
    $targets = @($Result.Output | Where-Object { $null -ne $_ })
    $rows = @()
    $up = @($targets | Where-Object { $_.Reachable }).Count

    if ($targets.Count -eq 0)          { $rows += @{ Level = 'NA';       Title = 'No result';                                    Detail = '' } }
    elseif ($up -eq $targets.Count)    { $rows += @{ Level = 'OK';       Title = 'Internet reachable';                           Detail = '' } }
    elseif ($up -gt 0)                 { $rows += @{ Level = 'WARNING';  Title = 'Partially reachable';                          Detail = '' } }
    else                               { $rows += @{ Level = 'CRITICAL'; Title = 'No internet connectivity';                    Detail = 'check cable/Wi-Fi, gateway, firewall' } }

    foreach ($t in $targets) {
        $detail = if ($t.Reachable) { "$($t.AvgLatencyMs) ms" } else { 'unreachable' }
        $rows += @{ Level = $(if ($t.Reachable) { 'OK' } else { 'CRITICAL' }); Title = [string]$t.Target; Detail = $detail }
    }
    return $rows
}

function Get-NetworkResultModel {
    <#
    .SYNOPSIS
        Detail-window style model (see DetailWindow.psm1) for a diagnostic tool result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Ping', 'Trace', 'Dns', 'Port')][string]$Tool,
        [Parameter(Mandatory = $true)][string]$Target,
        [int]$Port = 0,
        [Parameter(Mandatory = $true)]$Result
    )

    $title = switch ($Tool) {
        'Ping'  { "Ping $Target" }
        'Trace' { "Traceroute to $Target" }
        'Dns'   { "DNS lookup: $Target" }
        'Port'  { "Port test: ${Target}:$Port" }
    }
    $model = @{ Key = "Network.$Tool"; Title = $title; Subtitle = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); CanRefresh = $false; Sections = @() }
    $sections = New-Object System.Collections.ArrayList

    if (-not $Result.Success) {
        $hint = switch ($Tool) {
            'Dns'   { ' The name may not exist, or the configured DNS servers are not answering.' }
            'Ping'  { ' The host name may not resolve, or the network is down.' }
            default { '' }
        }
        [void]$sections.Add(@{ Heading = 'Failed'; Note = (($Result.Errors -join '; ') + $hint) })
        $model.Sections = @($sections)
        return $model
    }

    $first = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1

    switch ($Tool) {
        'Ping' {
            if ($null -eq $first) { [void]$sections.Add(@{ Heading = 'Ping'; Note = 'No data returned.' }); break }
            $loss = [double]$first.PacketLossPercent
            $lossLevel = if ($loss -eq 0) { 'OK' } elseif ($loss -lt 20) { 'WARNING' } else { 'CRITICAL' }
            $pairs = @(
                @{ Label = 'Target'; Value = $first.TargetHost },
                @{ Label = 'Packets'; Value = "$($first.Received) received of $($first.Sent) sent" },
                @{ Label = 'Packet loss'; Value = "$($first.PacketLossPercent)%"; Level = $lossLevel }
            )
            if ($first.Received -gt 0) {
                $pairs += @{ Label = 'Latency (min / avg / max)'; Value = "$($first.MinMs) / $($first.AvgMs) / $($first.MaxMs) ms" }
                $pairs += @{ Label = 'Jitter'; Value = "$($first.JitterMs) ms" }
            }
            $section = @{ Heading = 'Result'; Pairs = $pairs }
            if ($first.Received -eq 0) { $section.Note = 'No replies. The host may be down, blocking ICMP, or the name did not resolve - try the DNS lookup and a port test.' }
            [void]$sections.Add($section)
        }
        'Trace' {
            if ($null -eq $first) { [void]$sections.Add(@{ Heading = 'Traceroute'; Note = 'No data returned.' }); break }
            $hops = @($first.TraceRoute | Where-Object { $null -ne $_ })
            [void]$sections.Add(@{ Heading = 'Summary'; Pairs = @(
                @{ Label = 'Target'; Value = $first.ComputerName },
                @{ Label = 'Resolved address'; Value = $first.RemoteAddress },
                @{ Label = 'Hops'; Value = $hops.Count }
            ) })
            if ($hops.Count -gt 0) {
                $i = 0
                $rows = foreach ($h in $hops) { $i++; [PSCustomObject]@{ Hop = $i; Address = [string]$h } }
                [void]$sections.Add(@{ Heading = 'Path'; Note = 'An address of 0.0.0.0 means that hop did not answer (many routers do not).'; Columns = @('Hop', 'Address'); Rows = @($rows) })
            }
        }
        'Dns' {
            $records = @($Result.Output | Where-Object { $null -ne $_ })
            if ($records.Count -eq 0) { [void]$sections.Add(@{ Heading = 'Records'; Note = 'No records returned.' }); break }
            [void]$sections.Add(@{ Heading = 'Records'; Columns = @('Name', 'Type', 'Address')
                Rows = @($records | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Type = $_.Type; Address = $_.IPAddress } }) })
        }
        'Port' {
            if ($null -eq $first) { [void]$sections.Add(@{ Heading = 'Port test'; Note = 'No data returned.' }); break }
            $open = [bool]$first.TcpTestSucceeded
            $pairs = @(
                @{ Label = 'Target'; Value = $first.TargetHost },
                @{ Label = 'Port'; Value = $first.Port },
                @{ Label = 'Result'; Value = $(if ($open) { 'Open - the connection succeeded' } else { 'Closed, filtered or unreachable' }); Level = $(if ($open) { 'OK' } else { 'CRITICAL' }) },
                @{ Label = 'Resolved address'; Value = $first.RemoteAddress }
            )
            $use = Get-PortDescription -Port ([int]$first.Port)
            if ($use) { $pairs += @{ Label = 'Port is normally used for'; Value = $use } }
            [void]$sections.Add(@{ Heading = 'Result'; Pairs = $pairs })
        }
    }

    if (@($Result.Warnings).Count -gt 0) { [void]$sections.Add(@{ Heading = 'Warnings'; Note = (@($Result.Warnings) -join "`n") }) }
    $model.Sections = @($sections)
    return $model
}

# Actions that change the machine have an id in Engine\Access.psm1 (role, simulation, audit chain).
$Script:NetworkAuditIds = @{ flush = 'Network.Flush'; renew = 'Network.Renew'; winsock = 'Network.Winsock'; tcpip = 'Network.Tcpip' }

function Get-NetworkActionDefinition {
    # Everything the page needs to know about a repair/shortcut action.
    param([string]$Id)
    switch ($Id) {
        'flush'  { return @{ Label = 'Flush DNS cache'; Admin = $false; Confirm = ''; Script = { Clear-DNSCacheCustom }; Refresh = $true } }
        'renew'  { return @{ Label = 'Release / renew IP'; Admin = $true; Refresh = $true; Script = { Reset-IPAddress -Confirm:$false }
                             Confirm = "This releases and renews the IP address of ALL adapters.`n`nThe connection drops for a few seconds. If you are connected to this PC over the network (RDP, remote tools), the session may disconnect.`n`nContinue?" } }
        'winsock'{ return @{ Label = 'Reset Winsock'; Admin = $true; Refresh = $false; Script = { Reset-WinsockCatalog -Confirm:$false }
                             Confirm = "This resets the Winsock catalog.`n`nA reboot is required afterwards. Software that hooks into networking (VPN clients, some antivirus products) may need to be reinstalled or repaired.`n`nContinue?" } }
        'tcpip'  { return @{ Label = 'Reset TCP/IP stack'; Admin = $true; Refresh = $false; Script = { Reset-TCPIPStack -Confirm:$false }
                             Confirm = "This resets the TCP/IP stack to its defaults.`n`nA reboot is required afterwards, and custom IP settings (for example a static address) may be lost.`n`nContinue?" } }
        'settings'        { return @{ Label = 'Network settings'; Admin = $false; Confirm = ''; Refresh = $false; Script = { Open-NetworkSettingsTool } } }
        'troubleshooter'  { return @{ Label = 'Network troubleshooter'; Admin = $false; Confirm = ''; Refresh = $false; Script = { Open-NetworkTroubleshooterTool } } }
        'devmgr'          { return @{ Label = 'Device Manager'; Admin = $false; Confirm = ''; Refresh = $false; Script = { Open-DeviceManagerTool } } }
    }
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function Update-NetworkBusy {
    $n = $Script:Net
    $busy = ($n.ToolRunning -or $n.ActionRunning)
    foreach ($name in 'pingButton', 'traceButton', 'dnsButton', 'portButton') { $n.C[$name].IsEnabled = -not $n.ToolRunning }
    foreach ($id in 'flush', 'renew', 'winsock', 'tcpip', 'settings', 'troubleshooter', 'devmgr') {
        $def = Get-NetworkActionDefinition -Id $id
        $auditId = $Script:NetworkAuditIds[$id]
        $roleOk = ((-not $auditId) -or (Test-RoleAllows -Role $n.Context.Role -ActionId $auditId))
        $n.C["$($id)Button"].IsEnabled = (-not $n.ActionRunning) -and ((-not $def.Admin) -or $n.Context.IsAdmin) -and $roleOk
    }
}

function Show-NetworkResult {
    param([hashtable]$Model)
    $n = $Script:Net
    $n.LastModel = $Model
    $n.C.resultTitle.Text = $Model.Title
    $n.C.resultHost.Children.Clear()
    foreach ($section in @($Model.Sections)) { Add-DetailSection -Panel $n.C.resultHost -Section $section }
    $n.C.resultCard.Visibility = [System.Windows.Visibility]::Visible
}

function Complete-NetworkAdapters {
    param($Result)
    $n = $Script:Net
    if ($null -eq $n) { return }
    $c = $n.C

    if (-not $Result.Success) {
        $c.adaptersMessage.Text = "Could not read the IP configuration: $($Result.Errors -join '; ')"
        $c.adaptersMessage.Visibility = [System.Windows.Visibility]::Visible
        $c.adaptersGrid.Visibility = [System.Windows.Visibility]::Collapsed
    }
    else {
        $rows = @($Result.Output | Where-Object { $null -ne $_ } | ForEach-Object {
            [PSCustomObject]@{ Adapter = $_.InterfaceAlias; IPv4 = $_.IPv4Address; Gateway = $_.IPv4Gateway; DNS = ([string]$_.DNSServers -replace ',\s*', "`n"); MAC = $_.MACAddress }
        })
        if ($rows.Count -eq 0) {
            $c.adaptersMessage.Text = 'No active network adapter. Check the cable, Wi-Fi or the adapter in Device Manager.'
            $c.adaptersMessage.Visibility = [System.Windows.Visibility]::Visible
            $c.adaptersGrid.Visibility = [System.Windows.Visibility]::Collapsed
        }
        else {
            $c.adaptersGrid.ItemsSource = ConvertTo-UiDataView -InputObject $rows -Property 'Adapter', 'IPv4', 'Gateway', 'DNS', 'MAC'
            $c.adaptersMessage.Visibility = [System.Windows.Visibility]::Collapsed
            $c.adaptersGrid.Visibility = [System.Windows.Visibility]::Visible
        }
    }
    Complete-NetworkRefreshPart
}

function Complete-NetworkInternet {
    param($Result)
    $n = $Script:Net
    if ($null -eq $n) { return }
    $n.C.internetHost.Children.Clear()
    foreach ($row in @(Get-InternetStatusRow -Result $Result)) {
        [void]$n.C.internetHost.Children.Add((New-StatusRow -Level $row.Level -Title $row.Title -Detail $row.Detail))
    }
    Complete-NetworkRefreshPart
}

function Complete-NetworkRefreshPart {
    $n = $Script:Net
    $n.Pending = [Math]::Max(0, $n.Pending - 1)
    if ($n.Pending -eq 0) {
        $n.C.refreshButton.IsEnabled = $true
        $n.C.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
        $n.LastRefresh = Get-Date
    }
}

function Invoke-NetworkRefresh {
    $n = $Script:Net
    if ($null -eq $n -or $n.Pending -gt 0) { return }
    $n.C.refreshButton.IsEnabled = $false
    $n.C.lastRefreshText.Text = 'Refreshing...'
    $n.C.internetHost.Children.Clear()
    [void]$n.C.internetHost.Children.Add((New-StatusRow -Level 'NA' -Title 'Testing...'))

    if (Start-ConsoleTask -Name 'Network.Adapters' -Key 'Network.Adapters' -ScriptBlock { Get-FullIPConfig } -OnComplete {
            param($result, $state) Complete-NetworkAdapters -Result $result }) { $n.Pending++ }
    if (Start-ConsoleTask -Name 'Network.Internet' -Key 'Network.Internet' -ScriptBlock { Test-InternetConnectivity } -OnComplete {
            param($result, $state) Complete-NetworkInternet -Result $result }) { $n.Pending++ }
    if ($n.Pending -eq 0) { $n.C.refreshButton.IsEnabled = $true; $n.C.lastRefreshText.Text = '' }
}

function Complete-NetworkTool {
    param($Result, $State)
    $n = $Script:Net
    if ($null -eq $n) { return }
    $n.ToolRunning = $false
    $n.C.toolStatus.Text = ''
    Update-NetworkBusy
    $model = Get-NetworkResultModel -Tool $State.Tool -Target $State.Target -Port $State.Port -Result $Result
    Show-NetworkResult -Model $model
}

function Start-NetworkTool {
    param([ValidateSet('Ping', 'Trace', 'Dns', 'Port')][string]$Tool)

    $n = $Script:Net
    if ($n.ToolRunning) { return }
    $target = $n.C.hostBox.Text.Trim()
    if (-not (Test-NetworkHostInput -Value $target)) {
        $n.C.toolStatus.Text = 'Enter a valid host name or IP address first.'
        return
    }
    $port = 0
    if ($Tool -eq 'Port') {
        $port = ConvertTo-NetworkPort -Value $n.C.portBox.Text
        if ($null -eq $port) { $n.C.toolStatus.Text = 'Port must be a number between 1 and 65535.'; return }
    }

    $script = switch ($Tool) {
        'Ping'  { { param($t, $p) Get-PingStatistics -TargetHost $t -Count 10 } }
        'Trace' { { param($t, $p) Invoke-CustomTraceroute -TargetHost $t } }
        'Dns'   { { param($t, $p) Test-DNSResolution -TargetHost $t } }
        'Port'  { { param($t, $p) Test-PortConnectivity -TargetHost $t -Port $p } }
    }

    $n.ToolRunning = $true
    $n.C.toolStatus.Text = "Running $Tool on $target ..."
    Update-NetworkBusy
    Write-ToolkitLog -Message "Network tool: $Tool $target" -Level INFO -Module GUI

    $started = Start-ConsoleTask -Name "Network.Tool.$Tool" -Key 'Network.Tool' -ScriptBlock $script -ArgumentList @($target, [int]$port) `
        -State @{ Tool = $Tool; Target = $target; Port = [int]$port } -OnComplete {
            param($result, $state) Complete-NetworkTool -Result $result -State $state }
    if (-not $started) { $n.ToolRunning = $false; Update-NetworkBusy }
}

function Complete-NetworkAction {
    param($Result, $State)
    $n = $Script:Net
    if ($null -eq $n) { return }
    $n.ActionRunning = $false
    Update-NetworkBusy

    $def = Get-NetworkActionDefinition -Id $State
    if ($Script:NetworkAuditIds[$State]) {
        $auditResult = if ($Result.Success) { 'SUCCESS' } else { 'FAILED' }
        [void](Write-ActionAudit -Action $Script:NetworkAuditIds[$State] -Target $env:COMPUTERNAME -Detail ((@($Result.Errors) -join '; ').Substring(0, [Math]::Min(200, (@($Result.Errors) -join '; ').Length))) -Result $auditResult)
    }
    $text = ''
    if (-not $Result.Success) { $text = "$($def.Label) failed: $($Result.Errors -join '; ')" }
    else {
        $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
        if ($out) { $text = "$($def.Label): $($out.Status)" }
        elseif (@($Result.Warnings).Count -gt 0) { $text = "$($def.Label) did not run: $(@($Result.Warnings) -join ' ')" }
        else { $text = "$($def.Label) done." }
        if ($out -and @($Result.Warnings).Count -gt 0) { $text += "  " + (@($Result.Warnings) -join ' ') }
    }
    $n.C.actionStatus.Text = $text
    if ($Result.Success -and $def.Refresh) { Invoke-NetworkRefresh }
}

function Invoke-NetworkAction {
    param([string]$Id)

    $n = $Script:Net
    if ($n.ActionRunning) { return }
    $def = Get-NetworkActionDefinition -Id $Id
    if ($def.Admin -and -not $n.Context.IsAdmin) {
        $n.C.actionStatus.Text = "$($def.Label) needs Administrator rights. Use 'Restart as Administrator' in the status bar."
        return
    }
    $auditId = $Script:NetworkAuditIds[$Id]
    $gate = $null
    if ($auditId) {
        $gate = Get-ActionGate -Role $n.Context.Role -Safety $n.Context.Config.Safety -ActionId $auditId
        if (-not $gate.Allowed) {
            $n.C.actionStatus.Text = $gate.DenyText
            [void](Write-ActionAudit -Action $auditId -Target $env:COMPUTERNAME -Detail 'refused by role' -Result 'DENIED')
            return
        }
    }
    if ($def.Confirm) {
        $answer = [System.Windows.MessageBox]::Show($n.Context.Window, $def.Confirm, $def.Label, [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
        if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $n.C.actionStatus.Text = "$($def.Label) cancelled."; return }
    }
    if ($gate) {
        if ($gate.Simulate) {
            [void](Write-ActionAudit -Action $auditId -Target $env:COMPUTERNAME -Detail 'simulation' -Result 'SIMULATED' -Simulated)
            $n.C.actionStatus.Text = "SIMULATION - nothing was changed: '$($def.Label)' would have run."
            return
        }
        if (-not (Write-ActionAudit -Action $auditId -Target $env:COMPUTERNAME -Result 'STARTED')) {
            $n.C.actionStatus.Text = 'Not run: the audit chain could not be written (see Logs\toolkit.log).'
            return
        }
    }

    $n.ActionRunning = $true
    $n.C.actionStatus.Text = "$($def.Label) ..."
    Update-NetworkBusy
    Write-ToolkitLog -Message "Network action started: $($def.Label)" -Level WARN -Module GUI
    $started = Start-ConsoleTask -Name "Network.Action.$Id" -Key 'Network.Action' -ScriptBlock $def.Script -State $Id -OnComplete {
        param($result, $state) Complete-NetworkAction -Result $result -State $state }
    if (-not $started) { $n.ActionRunning = $false; Update-NetworkBusy }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-NetworkPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'NetworkPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'refreshButton', 'adaptersGrid', 'adaptersMessage', 'internetHost',
               'hostBox', 'portBox', 'pingButton', 'traceButton', 'dnsButton', 'portButton', 'toolStatus',
               'resultCard', 'resultTitle', 'resultHost', 'openResultButton',
               'flushButton', 'renewButton', 'winsockButton', 'tcpipButton', 'settingsButton', 'troubleshooterButton', 'devmgrButton',
               'actionStatus', 'adminHint')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:Net = @{
        Context = $Context; View = $view; C = $controls
        Pending = 0; ToolRunning = $false; ActionRunning = $false; LastModel = $null; LastRefresh = $null
    }

    $controls.subtitleText.Text = "$($Context.ComputerName) - local network configuration and diagnostics"
    $controls.adminHint.Text = if ($Context.IsAdmin) { 'Repair actions ask for confirmation before they run. Reset actions need a reboot.' }
                               else { 'Release/renew and reset actions need Administrator rights (they are disabled). Use "Restart as Administrator" in the status bar.' }

    $controls.refreshButton.Add_Click({ try { Invoke-NetworkRefresh } catch { Write-ToolkitLog -Message "Network refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.pingButton.Add_Click({ try { Start-NetworkTool -Tool 'Ping' } catch { Write-ToolkitLog -Message "Ping failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.traceButton.Add_Click({ try { Start-NetworkTool -Tool 'Trace' } catch { Write-ToolkitLog -Message "Traceroute failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.dnsButton.Add_Click({ try { Start-NetworkTool -Tool 'Dns' } catch { Write-ToolkitLog -Message "DNS lookup failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.portButton.Add_Click({ try { Start-NetworkTool -Tool 'Port' } catch { Write-ToolkitLog -Message "Port test failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.hostBox.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { try { Start-NetworkTool -Tool 'Ping' } catch { Write-ToolkitLog -Message "Ping failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } } })
    $controls.openResultButton.Add_Click({
        try {
            $n = $Script:Net
            if ($n.LastModel) { Show-DetailWindow -Model $n.LastModel -GuiRoot $n.Context.GuiRoot -Owner $n.Context.Window }
        }
        catch { Write-ToolkitLog -Message "Could not open result details: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    $map = @{ flushButton = 'flush'; renewButton = 'renew'; winsockButton = 'winsock'; tcpipButton = 'tcpip'
              settingsButton = 'settings'; troubleshooterButton = 'troubleshooter'; devmgrButton = 'devmgr' }
    foreach ($buttonName in $map.Keys) {
        $controls[$buttonName].Tag = $map[$buttonName]
        $controls[$buttonName].Add_Click({
            param($sender, $e)
            try { Invoke-NetworkAction -Id ([string]$sender.Tag) }
            catch { Write-ToolkitLog -Message "Network action failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-NetworkBusy

    return [PSCustomObject]@{
        Id     = 'Network'
        View   = $view
        OnShow = {
            $n = $Script:Net
            if ($null -eq $n.LastRefresh -or ((Get-Date) - $n.LastRefresh).TotalSeconds -gt 30) { Invoke-NetworkRefresh }
        }
        OnHide = { }
    }
}

Export-ModuleMember -Function New-NetworkPage, Test-NetworkHostInput, ConvertTo-NetworkPort, Get-NetworkResultModel, Get-InternetStatusRow, Get-NetworkActionDefinition, Get-PortDescription
