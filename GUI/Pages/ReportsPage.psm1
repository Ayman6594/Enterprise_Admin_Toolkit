<#
.SYNOPSIS
    Reports page of the Operations Console (v5.0, phase 3).

.DESCRIPTION
    Runs the existing Reports module functions (New-DailyHealthReport,
    New-SecurityReportSummary, New-ServerAuditReport, New-HTMLDashboard) in the
    background and shows each result in the generic detail window, which already
    offers Copy, Save CSV and Save HTML. Only the HTML dashboard writes a file
    directly, at a location the user picks.
#>

$Script:Rp = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function ConvertTo-ReportHours {
    # Empty = default. Returns [int] 1-720, or $null when invalid.
    param([string]$Value, [int]$Default = 24)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Default }
    $h = 0
    if ([int]::TryParse($Value.Trim(), [ref]$h) -and $h -ge 1 -and $h -le 720) { return $h }
    return $null
}

function Test-ReportHostName {
    # Empty = this computer. Same character rule as the Network page.
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $true }
    return ($Value.Trim() -match '^[A-Za-z0-9\.\-_]{1,253}$')
}

function ConvertTo-ReportLevel {
    param([string]$Status)
    switch ($Status) { 'OK' { 'OK' } 'HEALTHY' { 'OK' } 'CRITICAL' { 'CRITICAL' } 'DOWN' { 'CRITICAL' } default { 'WARNING' } }
}

function Get-HealthReportModel {
    param($Report)
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Summary'; Pairs = @(
        @{ Label = 'Computer';       Value = $Report.ComputerName },
        @{ Label = 'Overall status'; Value = $Report.OverallStatus; Level = (ConvertTo-ReportLevel -Status $Report.OverallStatus) },
        @{ Label = 'CPU load';       Value = "$($Report.CPULoad) %" },
        @{ Label = 'Memory used';    Value = "$($Report.MemoryPercent) %" },
        @{ Label = 'Uptime';         Value = "$($Report.UptimeDays) day(s)" }) })
    $disks = @(@($Report.DiskSummary) | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ Disk = [string]$_ } })
    if ($disks.Count -gt 0) { [void]$sections.Add(@{ Heading = 'Disks'; Columns = @('Disk'); Rows = $disks }) }
    $issues = @(@($Report.Issues) | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ Issue = [string]$_ } })
    if ($issues.Count -gt 0) { [void]$sections.Add(@{ Heading = 'Issues'; Columns = @('Issue'); Rows = $issues }) }
    else { [void]$sections.Add(@{ Heading = 'Issues'; Note = 'No issue detected.' }) }
    return @{ Key = 'Reports.Health'; Title = 'Daily health report'; Subtitle = "$($Report.ComputerName) - $($Report.GeneratedAt)"; CanRefresh = $false; Sections = @($sections) }
}

function Get-SecurityReportModel {
    param($Report, [bool]$Denied = $false, [int]$Hours = 24)
    $model = @{ Key = 'Reports.Security'; Title = 'Security report'; Subtitle = "last $Hours hour(s)"; CanRefresh = $false; Sections = @() }
    if ($Denied) {
        $model.Sections = @(@{ Heading = 'Not available'; Note = 'Reading the Security log needs Administrator rights. Use "Restart as Administrator" in the status bar, then generate the report again.' })
        return $model
    }
    $failedLevel = if ([int]$Report.FailedLogonCount -gt 20) { 'CRITICAL' } elseif ([int]$Report.FailedLogonCount -gt 5) { 'WARNING' } else { 'OK' }
    $model.Sections = @(
        @{ Heading = 'Summary'; Pairs = @(
            @{ Label = 'Window';          Value = "$($Report.WindowHours) hour(s)" },
            @{ Label = 'Security events'; Value = $Report.TotalEvents },
            @{ Label = 'Failed logons';   Value = $Report.FailedLogonCount; Level = $failedLevel }) })
    $cats = @(@($Report.EventsByCategory) | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ Category = $_.Name; Count = $_.Count } })
    if ($cats.Count -gt 0) { $model.Sections += @{ Heading = 'Events by category'; Columns = @('Category', 'Count'); Rows = $cats } }
    if ($Report.MostRecentFailure) {
        $f = $Report.MostRecentFailure
        $model.Sections += @{ Heading = 'Most recent failed logon'; Pairs = @(
            @{ Label = 'Time';    Value = $f.TimeCreated },
            @{ Label = 'Account'; Value = $f.TargetUserName },
            @{ Label = 'Source';  Value = $f.IpAddress }) }
    }
    return $model
}

function Get-AuditReportModel {
    param($Report)
    $sections = New-Object System.Collections.ArrayList
    if ($Report.SystemInfo) { [void]$sections.Add(@{ Heading = 'System'; Pairs = @(Get-SystemInfoPair -Info $Report.SystemInfo) + @(@{ Label = 'Installed programs'; Value = $Report.InstalledSoftwareCount }) }) }
    $admins = @(@($Report.LocalAdministrators) | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Source = $_.PrincipalSource; Type = $_.ObjectClass } })
    if ($admins.Count -gt 0) { [void]$sections.Add(@{ Heading = 'Local administrators'; Columns = @('Name', 'Source', 'Type'); Rows = $admins }) }
    $disks = @(@($Report.Disks) | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ Drive = $_.Drive; Used_GB = $_.UsedGB; Free_GB = $_.FreeGB; Total_GB = $_.TotalGB; Percent_Used = $_.PercentUsed; Status = $_.Status } })
    if ($disks.Count -gt 0) { [void]$sections.Add(@{ Heading = 'Disks'; Columns = @('Drive', 'Used_GB', 'Free_GB', 'Total_GB', 'Percent_Used', 'Status'); Rows = $disks }) }
    return @{ Key = 'Reports.Audit'; Title = 'Server audit'; Subtitle = [string]$Report.GeneratedAt; CanRefresh = $false; Sections = @($sections) }
}

function Get-DashboardFileModel {
    # Status line for the HTML dashboard task result.
    param($Result)
    if (-not $Result.Success) { return @{ Ok = $false; Path = ''; Text = "Dashboard failed: $(Get-CleanErrorText -Text ($Result.Errors -join '; '))" } }
    $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -Last 1
    if ($null -eq $out -or -not $out.Path) { return @{ Ok = $false; Path = ''; Text = 'Dashboard failed: no file was reported.' } }
    return @{ Ok = $true; Path = [string]$out.Path; Text = "Dashboard written: $($out.Path)" }
}

# ---------------------------------------------------------------------------
# Page
# ---------------------------------------------------------------------------

function Set-ReportBusy {
    param([bool]$Busy, [string]$Text = '')
    $c = $Script:Rp.C
    $Script:Rp.Busy = $Busy
    foreach ($b in 'healthButton', 'secButton', 'auditButton', 'dashButton') { $c[$b].IsEnabled = (-not $Busy) }
    if ($Text) { $c.reportStatus.Text = $Text }
}

function Show-ReportModel {
    param([hashtable]$Model)
    $s = $Script:Rp
    Show-DetailWindow -Model $Model -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
}

function Start-ReportTask {
    # One task, one builder: the builder turns the task result into a detail model.
    param([string]$Name, [scriptblock]$QueryScript, [object[]]$ArgumentList = @(), [scriptblock]$Builder, $State)

    $s = $Script:Rp
    Set-ReportBusy -Busy $true -Text "Generating $Name ..."
    $started = Start-ConsoleTask -Name "Reports.$Name" -Key "Reports.$Name" -ScriptBlock $QueryScript -ArgumentList $ArgumentList -State @{ Builder = $Builder; State = $State; Name = $Name } -OnComplete {
        param($result, $state)
        try {
            if (-not $result.Success) { Set-ReportBusy -Busy $false -Text "$($state.Name) failed: $(Get-CleanErrorText -Text ($result.Errors -join '; '))"; return }
            $report = @($result.Output | Where-Object { $null -ne $_ }) | Select-Object -Last 1
            $model = & $state.Builder $report $result $state.State
            Show-ReportModel -Model $model
            Set-ReportBusy -Busy $false -Text "$($state.Name) ready ($([math]::Round($result.Duration.TotalSeconds, 1)) s)."
        }
        catch {
            Set-ReportBusy -Busy $false -Text "$($state.Name) failed: $($_.Exception.Message)"
            Write-ToolkitLog -Message "Report '$($state.Name)' display failed: $($_.Exception.Message)" -Level ERROR -Module GUI
        }
    }
    if (-not $started) { Set-ReportBusy -Busy $false -Text "$Name is already running." }
}

function New-ReportsPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'ReportsPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'healthHostBox', 'healthButton', 'secHoursBox', 'secButton', 'auditButton', 'dashButton', 'openFileButton', 'reportStatus')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:Rp = @{ Context = $Context; View = $view; C = $controls; Busy = $false; LastFile = '' }
    $controls.subtitleText.Text = "$($Context.ComputerName) - generate a report, then copy it or save it as CSV / HTML"
    $controls.healthHostBox.Text = $Context.ComputerName
    $controls.secHoursBox.Text = [string][int]$Context.Config.Security.DefaultHours

    $controls.healthButton.Add_Click({
        try {
            $s = $Script:Rp
            if (-not (Test-ReportHostName -Value $s.C.healthHostBox.Text)) { $s.C.reportStatus.Text = 'Invalid computer name (letters, digits, . - _ only).'; return }
            $h = $s.C.healthHostBox.Text.Trim(); if (-not $h) { $h = $s.Context.ComputerName }
            Start-ReportTask -Name 'Health' -QueryScript { param($h) New-DailyHealthReport -ComputerName $h } -ArgumentList @($h) -Builder { param($r, $res, $st) Get-HealthReportModel -Report $r }
        }
        catch { Write-ToolkitLog -Message "Health report failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.secButton.Add_Click({
        try {
            $s = $Script:Rp
            $hours = ConvertTo-ReportHours -Value $s.C.secHoursBox.Text -Default ([int]$s.Context.Config.Security.DefaultHours)
            if ($null -eq $hours) { $s.C.reportStatus.Text = 'Hours must be a whole number between 1 and 720.'; return }
            Start-ReportTask -Name 'Security' -QueryScript { param($h) New-SecurityReportSummary -Hours $h } -ArgumentList @($hours) -State @{ Hours = $hours; IsAdmin = $s.Context.IsAdmin } `
                -Builder { param($r, $res, $st)
                    $denied = Test-SecurityLogDenied -Result $res -IsAdmin ([bool]$st.IsAdmin)
                    Get-SecurityReportModel -Report $r -Denied $denied -Hours $st.Hours }
        }
        catch { Write-ToolkitLog -Message "Security report failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.auditButton.Add_Click({
        try { Start-ReportTask -Name 'Audit' -QueryScript { New-ServerAuditReport } -Builder { param($r, $res, $st) Get-AuditReportModel -Report $r } }
        catch { Write-ToolkitLog -Message "Audit report failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.dashButton.Add_Click({
        try {
            $s = $Script:Rp
            $dialog = New-Object Microsoft.Win32.SaveFileDialog
            $dialog.Filter = 'HTML file (*.html)|*.html'
            $dialog.FileName = 'dashboard-{0}.html' -f (Get-Date).ToString('yyyyMMdd-HHmm')
            $dialog.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
            if (-not $dialog.ShowDialog($s.Context.Window)) { return }

            Set-ReportBusy -Busy $true -Text 'Generating the HTML dashboard (this can take a minute) ...'
            $started = Start-ConsoleTask -Name 'Reports.Dashboard' -Key 'Reports.Dashboard' -ArgumentList @($dialog.FileName) -ScriptBlock { param($p) New-HTMLDashboard -OutputPath $p } -OnComplete {
                param($result, $state)
                $info = Get-DashboardFileModel -Result $result
                Set-ReportBusy -Busy $false -Text $info.Text
                $Script:Rp.LastFile = $info.Path
                $Script:Rp.C.openFileButton.Visibility = if ($info.Ok) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
            }
            if (-not $started) { Set-ReportBusy -Busy $false -Text 'The dashboard is already being generated.' }
        }
        catch { Write-ToolkitLog -Message "Dashboard failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.openFileButton.Add_Click({
        try { if ($Script:Rp.LastFile) { Start-Process -FilePath $Script:Rp.LastFile } }
        catch { $Script:Rp.C.reportStatus.Text = "Could not open the file: $($_.Exception.Message)" }
    })

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    return [PSCustomObject]@{ Id = 'Reports'; View = $view; OnShow = { }; OnHide = { } }
}

Export-ModuleMember -Function New-ReportsPage, ConvertTo-ReportHours, Test-ReportHostName, Get-HealthReportModel, Get-SecurityReportModel, Get-AuditReportModel, Get-DashboardFileModel
