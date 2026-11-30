<#
.SYNOPSIS
    System page of the Operations Console (v5.0, phase 2).

.DESCRIPTION
    Calls the existing SystemTools functions in the background
    (Get-SystemInfoReport, Get-DiskUsageReport, Get-RunningServicesReport,
    Get-InstalledSoftwareReport, Restart-ServiceCustom) and only decides how to
    display the results. Restarting a service is the one write action: it needs
    Administrator rights, a confirmation, and refuses a short list of services
    whose restart can crash or lock the machine.
#>

$Script:Sys = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Test-ProtectedService {
    # Services the GUI refuses to restart: stopping them takes down RPC/COM, logon
    # or security subsystems, so Windows itself fails or the session is lost.
    param([string]$Name)
    $protected = @('RpcSs', 'RpcEptMapper', 'DcomLaunch', 'LSM', 'SamSs', 'ProfSvc', 'Power', 'BrokerInfrastructure', 'SystemEventsBroker', 'CoreMessagingRegistrar')
    return ($protected -contains $Name)
}

function ConvertTo-RowFilter {
    # Builds a DataView.RowFilter for the services grid from what the user typed.
    param([string]$Text)

    $t = ([string]$Text).Trim()
    if ($t.Length -eq 0) { return '' }
    $t = $t.Replace("'", "''")
    # LIKE treats [ ] % * as wildcards: wrap them in brackets to match them literally.
    $t = [regex]::Replace($t, '[\[\]%*]', '[$0]')
    return "Service LIKE '%$t%' OR Display_name LIKE '%$t%'"
}

function Get-SystemInfoPair {
    param($Info)
    $boot = if ($Info.LastBoot) { ([datetime]$Info.LastBoot).ToString('yyyy-MM-dd HH:mm') } else { '' }
    return @(
        @{ Label = 'Computer';         Value = $Info.ComputerName },
        @{ Label = 'Operating system'; Value = "$($Info.OS) ($($Info.OSVersion))" },
        @{ Label = 'Model';            Value = "$($Info.Manufacturer) $($Info.Model)".Trim() },
        @{ Label = 'Processor';        Value = $Info.CPU },
        @{ Label = 'Installed RAM';    Value = "$($Info.TotalRAMGB) GB" },
        @{ Label = 'Last boot';        Value = $boot },
        @{ Label = 'Uptime';           Value = "$($Info.UptimeDays) day(s)" }
    )
}

function ConvertTo-DiskLevel {
    param([string]$Status)
    switch ($Status) { 'OK' { return 'OK' } 'CRITICAL' { return 'CRITICAL' } default { return 'WARNING' } }
}

function Get-SystemDetailModel {
    [CmdletBinding()]
    param($Info, $Disks, [string]$ComputerName = '')

    $sections = New-Object System.Collections.ArrayList
    if ($null -ne $Info) { [void]$sections.Add(@{ Heading = 'System'; Pairs = @(Get-SystemInfoPair -Info $Info) }) }
    $diskRows = @(@($Disks) | Where-Object { $null -ne $_ } | ForEach-Object {
        [PSCustomObject]@{ Drive = $_.Drive; Used_GB = $_.UsedGB; Free_GB = $_.FreeGB; Total_GB = $_.TotalGB; Percent_Used = $_.PercentUsed; Status = $_.Status }
    })
    if ($diskRows.Count -gt 0) {
        [void]$sections.Add(@{ Heading = 'Disks'; Columns = @('Drive', 'Used_GB', 'Free_GB', 'Total_GB', 'Percent_Used', 'Status'); Rows = $diskRows })
    }
    return @{ Key = 'System.Info'; Title = 'System information'; Subtitle = $ComputerName; CanRefresh = $false; Sections = @($sections) }
}

function Get-SoftwareModel {
    # Result of Get-InstalledSoftwareReport (task result object) -> detail model.
    [CmdletBinding()]
    param($Result, [string]$ComputerName = '')

    $model = @{ Key = 'System.Software'; Title = 'Installed software'; Subtitle = $ComputerName; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) {
        $model.Sections = @(@{ Heading = 'Software'; Note = 'Reading installed software...' })
        return $model
    }
    if (-not $Result.Success) {
        $model.Sections = @(@{ Heading = 'Software'; Note = "Could not read installed software: $($Result.Errors -join '; ')" })
        return $model
    }

    $rows = @($Result.Output | Where-Object { $null -ne $_ } | ForEach-Object {
        $installed = [string]$_.InstallDate
        if ($installed -match '^(\d{4})(\d{2})(\d{2})$') { $installed = "$($Matches[1])-$($Matches[2])-$($Matches[3])" }
        [PSCustomObject]@{ Name = $_.DisplayName; Version = $_.DisplayVersion; Publisher = $_.Publisher; Installed = $installed }
    })
    if ($rows.Count -eq 0) {
        $model.Sections = @(@{ Heading = 'Software'; Note = 'No installed software found in the Uninstall registry keys.' })
    }
    else {
        $model.Sections = @(@{ Heading = "$($rows.Count) programs"; Note = 'Read from the Uninstall registry keys (Win32_Product is deliberately not used: it triggers MSI repairs).'
            Columns = @('Name', 'Version', 'Publisher', 'Installed'); Rows = $rows })
    }
    return $model
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function Update-SystemBusy {
    $s = $Script:Sys
    $selected = $null
    if ($s.C.servicesGrid.SelectedItem) { $selected = [string]$s.C.servicesGrid.SelectedItem['Service'] }
    $s.C.restartButton.IsEnabled = ($s.Context.IsAdmin -and $null -ne $selected -and -not $s.RestartRunning -and (Test-RoleAllows -Role $s.Context.Role -ActionId 'System.RestartService'))
    $s.C.softwareButton.IsEnabled = -not $s.SoftwareRunning
}

function Update-SystemSelection {
    $s = $Script:Sys
    $item = $s.C.servicesGrid.SelectedItem
    if ($null -eq $item) {
        $s.C.selectedText.Text = if ($s.Context.IsAdmin) { 'Select a service in the list to restart it.' } else { 'Restarting a service needs Administrator rights.' }
    }
    else {
        $s.C.selectedText.Text = "Selected: $($item['Display_name']) ($($item['Service']))"
    }
    Update-SystemBusy
}

function Complete-SystemPart {
    $s = $Script:Sys
    $s.Pending = [Math]::Max(0, $s.Pending - 1)
    if ($s.Pending -eq 0) {
        $s.C.refreshButton.IsEnabled = $true
        $s.C.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
        $s.LastRefresh = Get-Date
    }
}

function Complete-SystemInfo {
    param($Result)
    $s = $Script:Sys
    if ($null -eq $s) { return }
    $s.C.infoHost.Children.Clear()
    if ($Result.Success -and @($Result.Output).Count -gt 0) {
        $s.Info = @($Result.Output)[0]
        Add-DetailSection -Panel $s.C.infoHost -Section @{ Pairs = @(Get-SystemInfoPair -Info $s.Info) }
    }
    else {
        [void]$s.C.infoHost.Children.Add((New-StatusRow -Level 'CRITICAL' -Title "Could not read system information: $($Result.Errors -join '; ')"))
    }
    Complete-SystemPart
}

function Complete-SystemDisks {
    param($Result)
    $s = $Script:Sys
    if ($null -eq $s) { return }
    $s.C.disksHost.Children.Clear()
    if ($Result.Success) {
        $s.Disks = @($Result.Output | Where-Object { $null -ne $_ })
        foreach ($d in $s.Disks) {
            [void]$s.C.disksHost.Children.Add((New-ProgressRow -Label ([string]$d.Drive) -Detail "$($d.UsedGB) / $($d.TotalGB) GB  ($($d.PercentUsed)%)" -Value ([double]$d.PercentUsed) -Level (ConvertTo-DiskLevel -Status ([string]$d.Status))))
        }
        if ($s.Disks.Count -eq 0) { [void]$s.C.disksHost.Children.Add((New-StatusRow -Level 'NA' -Title 'No fixed disks reported')) }
    }
    else {
        [void]$s.C.disksHost.Children.Add((New-StatusRow -Level 'CRITICAL' -Title "Could not read disk usage: $($Result.Errors -join '; ')"))
    }
    Complete-SystemPart
}

function Update-ServiceCount {
    $s = $Script:Sys
    if ($null -eq $s.ServicesView) { $s.C.serviceCountText.Text = ''; return }
    $s.C.serviceCountText.Text = "$($s.ServicesView.Count) of $($s.ServiceTotal) shown"
}

function Complete-SystemServices {
    param($Result)
    $s = $Script:Sys
    if ($null -eq $s) { return }
    $c = $s.C

    if (-not $Result.Success) {
        $c.servicesMessage.Text = "Could not read the service list: $($Result.Errors -join '; ')"
        $c.servicesMessage.Visibility = [System.Windows.Visibility]::Visible
        $c.servicesGrid.Visibility = [System.Windows.Visibility]::Collapsed
    }
    else {
        $rows = @($Result.Output | Where-Object { $null -ne $_ } | ForEach-Object {
            [PSCustomObject]@{ Service = $_.Name; Display_name = $_.DisplayName; Start_type = [string]$_.StartType }
        })
        $s.ServiceTotal = $rows.Count
        $view = ConvertTo-UiDataView -InputObject $rows -Property 'Service', 'Display_name', 'Start_type'
        $view.RowFilter = ConvertTo-RowFilter -Text $c.filterBox.Text
        $s.ServicesView = $view
        $c.servicesGrid.ItemsSource = $view
        $c.servicesMessage.Visibility = [System.Windows.Visibility]::Collapsed
        $c.servicesGrid.Visibility = [System.Windows.Visibility]::Visible
        Update-ServiceCount
    }
    Update-SystemSelection
    Complete-SystemPart
}

function Invoke-SystemRefresh {
    $s = $Script:Sys
    if ($null -eq $s -or $s.Pending -gt 0) { return }
    $s.C.refreshButton.IsEnabled = $false
    $s.C.lastRefreshText.Text = 'Refreshing...'

    if (Start-ConsoleTask -Name 'System.Info' -Key 'System.Info' -ScriptBlock { Get-SystemInfoReport } -OnComplete {
            param($result, $state) Complete-SystemInfo -Result $result }) { $s.Pending++ }
    if (Start-ConsoleTask -Name 'System.Disks' -Key 'System.Disks' -ScriptBlock { Get-DiskUsageReport } -OnComplete {
            param($result, $state) Complete-SystemDisks -Result $result }) { $s.Pending++ }
    if (Start-ConsoleTask -Name 'System.Services' -Key 'System.Services' -ScriptBlock { Get-RunningServicesReport } -OnComplete {
            param($result, $state) Complete-SystemServices -Result $result }) { $s.Pending++ }
    if ($s.Pending -eq 0) { $s.C.refreshButton.IsEnabled = $true; $s.C.lastRefreshText.Text = '' }
}

function Complete-SystemSoftware {
    param($Result)
    $s = $Script:Sys
    if ($null -eq $s) { return }
    $s.SoftwareRunning = $false
    Update-SystemBusy
    Update-DetailWindow -Model (Get-SoftwareModel -Result $Result -ComputerName $s.Context.ComputerName)
}

function Open-SystemSoftware {
    $s = $Script:Sys
    if ($s.SoftwareRunning) { return }
    $s.SoftwareRunning = $true
    Update-SystemBusy
    Show-DetailWindow -Model (Get-SoftwareModel -Result $null -ComputerName $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
    $started = Start-ConsoleTask -Name 'System.Software' -Key 'System.Software' -ScriptBlock { Get-InstalledSoftwareReport } -OnComplete {
        param($result, $state) Complete-SystemSoftware -Result $result }
    if (-not $started) { $s.SoftwareRunning = $false; Update-SystemBusy }
}

function Complete-SystemRestart {
    param($Result, $State)
    $s = $Script:Sys
    if ($null -eq $s) { return }
    $s.RestartRunning = $false
    $restartError = (@($Result.Errors) -join '; ')
    [void](Write-ActionAudit -Action 'System.RestartService' -Target $State -Detail $restartError.Substring(0, [Math]::Min(200, $restartError.Length)) -Result $(if ($Result.Success) { 'SUCCESS' } else { 'FAILED' }))

    if (-not $Result.Success) { $s.C.serviceStatus.Text = "Restart of '$State' failed: $($Result.Errors -join '; ')" }
    else {
        $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
        if ($out) { $s.C.serviceStatus.Text = "$($out.DisplayName) restarted - status: $($out.Status)" }
        else { $s.C.serviceStatus.Text = "'$State' was not restarted. $(@($Result.Warnings) -join ' ')".Trim() }
    }
    Update-SystemBusy

    # Reload only the service list (the restart cannot change disks or system info).
    if (Start-ConsoleTask -Name 'System.Services' -Key 'System.Services' -ScriptBlock { Get-RunningServicesReport } -OnComplete {
            param($result, $state) Complete-SystemServices -Result $result }) { $s.Pending++ }
}

function Invoke-SystemRestart {
    $s = $Script:Sys
    $item = $s.C.servicesGrid.SelectedItem
    if ($s.RestartRunning -or $null -eq $item) { return }

    $name = [string]$item['Service']
    $display = [string]$item['Display_name']

    if (-not $s.Context.IsAdmin) {
        $s.C.serviceStatus.Text = "Restarting a service needs Administrator rights. Use 'Restart as Administrator' in the status bar."
        return
    }
    if (Test-ProtectedService -Name $name) {
        [void][System.Windows.MessageBox]::Show($s.Context.Window,
            "'$display' ($name) is a core Windows service. Restarting it can crash or lock the machine, so the console does not allow it.`n`nIf it really needs a restart, reboot the computer.",
            'Service protected', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
        return
    }

    $gate = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'System.RestartService'
    if (-not $gate.Allowed) {
        $s.C.serviceStatus.Text = $gate.DenyText
        [void](Write-ActionAudit -Action 'System.RestartService' -Target $name -Detail 'refused by role' -Result 'DENIED')
        return
    }

    $answer = [System.Windows.MessageBox]::Show($s.Context.Window,
        "Restart '$display' ($name)?`n`nThe service stops and starts again. Programs that use it, and services that depend on it, may be interrupted.",
        'Restart service', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.serviceStatus.Text = 'Restart cancelled.'; return }
    if ($gate.Simulate) {
        [void](Write-ActionAudit -Action 'System.RestartService' -Target $name -Detail 'simulation' -Result 'SIMULATED' -Simulated)
        $s.C.serviceStatus.Text = "SIMULATION - nothing was changed: '$display' would have been restarted."
        return
    }
    if (-not (Write-ActionAudit -Action 'System.RestartService' -Target $name -Result 'STARTED')) {
        $s.C.serviceStatus.Text = 'Not restarted: the audit chain could not be written (see Logs\toolkit.log).'
        return
    }

    $s.RestartRunning = $true
    $s.C.serviceStatus.Text = "Restarting $display ..."
    Update-SystemBusy
    Write-ToolkitLog -Message "Restart requested from the GUI: $name" -Level WARN -Module GUI
    $started = Start-ConsoleTask -Name "System.Restart.$name" -Key 'System.Restart' -ScriptBlock { param($svc) Restart-ServiceCustom -ServiceName $svc -Confirm:$false } `
        -ArgumentList @($name) -State $name -OnComplete { param($result, $state) Complete-SystemRestart -Result $result -State $state }
    if (-not $started) { $s.RestartRunning = $false; Update-SystemBusy }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-SystemPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'SystemPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'refreshButton', 'infoHost', 'infoDetailsButton', 'softwareButton', 'disksHost',
               'serviceCountText', 'serviceHint', 'filterBox', 'servicesMessage', 'servicesGrid', 'restartButton', 'selectedText', 'serviceStatus')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:Sys = @{
        Context = $Context; View = $view; C = $controls
        Pending = 0; LastRefresh = $null; Info = $null; Disks = @(); ServicesView = $null; ServiceTotal = 0
        RestartRunning = $false; SoftwareRunning = $false
    }

    $controls.subtitleText.Text = "$($Context.ComputerName) - system information, disks and services"
    $controls.serviceHint.Text = if ($Context.IsAdmin) { 'Select a service and use Restart. Core Windows services are protected. Only running services are listed.' }
                                 else { 'Read-only: restarting a service needs Administrator rights (use "Restart as Administrator" in the status bar). Only running services are listed.' }
    $controls.servicesGrid.Add_AutoGeneratingColumn({ param($s, $e) $e.Column.Header = Get-UiText -Text (([string]$e.PropertyName).Replace('_', ' ')) })

    $controls.refreshButton.Add_Click({ try { Invoke-SystemRefresh } catch { Write-ToolkitLog -Message "System refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.softwareButton.Add_Click({ try { Open-SystemSoftware } catch { Write-ToolkitLog -Message "Installed software failed to open: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.infoDetailsButton.Add_Click({
        try {
            $s = $Script:Sys
            Show-DetailWindow -Model (Get-SystemDetailModel -Info $s.Info -Disks $s.Disks -ComputerName $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
        }
        catch { Write-ToolkitLog -Message "System details failed to open: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.filterBox.Add_TextChanged({
        try {
            $s = $Script:Sys
            if ($null -ne $s.ServicesView) {
                $s.ServicesView.RowFilter = ConvertTo-RowFilter -Text $s.C.filterBox.Text
                Update-ServiceCount
            }
        }
        catch { Write-ToolkitLog -Message "Service filter failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.servicesGrid.Add_SelectionChanged({ try { Update-SystemSelection } catch { } })
    $controls.restartButton.Add_Click({ try { Invoke-SystemRestart } catch { Write-ToolkitLog -Message "Service restart failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-SystemSelection

    return [PSCustomObject]@{
        Id     = 'System'
        View   = $view
        OnShow = {
            $s = $Script:Sys
            if ($null -eq $s.LastRefresh -or ((Get-Date) - $s.LastRefresh).TotalSeconds -gt 30) { Invoke-SystemRefresh }
        }
        OnHide = { }
    }
}

Export-ModuleMember -Function New-SystemPage, Test-ProtectedService, ConvertTo-RowFilter, Get-SystemInfoPair, Get-SystemDetailModel, Get-SoftwareModel, ConvertTo-DiskLevel
