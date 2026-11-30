<#
.SYNOPSIS
    Main window of the Operations Console (v5.0): theme, navigation, page host, status bar.

.DESCRIPTION
    A page is a small object { Id; View; OnShow; OnHide } returned by a factory
    function (New-DashboardPage ...). The shell creates a page the first time it
    is opened, keeps it alive, and calls OnShow / OnHide when the user switches.
    Pages that are not built yet get a placeholder, so the navigation already
    shows the final layout.
#>

$Script:Shell = $null

# 24x24 stroke icons (simple path data, drawn with the nav text color).
$Script:Icons = @{
    Dashboard  = 'M4,4 H10 V10 H4 Z M14,4 H20 V10 H14 Z M4,14 H10 V20 H4 Z M14,14 H20 V20 H14 Z'
    Network    = 'M10,3 H14 V7 H10 Z M3,17 H7 V21 H3 Z M17,17 H21 V21 H17 Z M12,7 V12 M12,12 L5,17 M12,12 L19,17'
    System     = 'M3,4 H21 V16 H3 Z M9,20 H15 M12,16 V20'
    Security   = 'M12,3 L20,6 V12 C20,17 16.5,20 12,21 C7.5,20 4,17 4,12 V6 Z M8.5,12 L11,14.5 L15.5,9.5'
    Monitoring = 'M3,12 H7 L9.5,5 L14.5,19 L17,12 H21'
    Directory  = 'M8.5,8 A3.5,3.5 0 1 1 15.5,8 A3.5,3.5 0 1 1 8.5,8 Z M4,20 C4,16 8,14 12,14 C16,14 20,16 20,20'
    Reports    = 'M6,3 H14 L19,8 V21 H6 Z M14,3 V8 H19 M9,13 H16 M9,17 H16'
    Logs       = 'M4,6 H20 M4,12 H20 M4,18 H14'
    Endpoint   = 'M5,10 H19 V20 H5 Z M8,10 V4 H16 V10 M9.5,14 H11 M13,14 H14.5'
    Settings   = 'M4,7 H20 M4,17 H20 M9,4 V10 M15,14 V20'
}

function Get-ConsolePageDefinition {
    return @(
        @{ Id = 'Dashboard';  Title = 'Dashboard';        Icon = 'Dashboard';  Factory = 'New-DashboardPage' }
        @{ Id = 'Network';    Title = 'Network';          Icon = 'Network';    Factory = 'New-NetworkPage' }
        @{ Id = 'System';     Title = 'System';           Icon = 'System';     Factory = 'New-SystemPage' }
        @{ Id = 'Security';   Title = 'Security';         Icon = 'Security';   Factory = 'New-SecurityPage' }
        @{ Id = 'Monitoring'; Title = 'Monitoring';       Icon = 'Monitoring'; Factory = 'New-MonitoringPage' }
        @{ Id = 'Directory';  Title = 'Active Directory'; Icon = 'Directory';  Factory = 'New-ActiveDirectoryPage' }
        @{ Id = 'Endpoint';   Title = 'Endpoint security'; Icon = 'Endpoint';   Factory = 'New-EndpointPage' }
        @{ Id = 'Reports';    Title = 'Reports';          Icon = 'Reports';    Factory = 'New-ReportsPage' }
        @{ Id = 'Logs';       Title = 'Logs';             Icon = 'Logs';       Factory = 'New-LogsPage' }
        @{ Id = 'Settings';   Title = 'Settings';         Icon = 'Settings';   Factory = 'New-SettingsPage' }
    )
}

function Get-ShortcutAction {
    # Pure mapping of a key press to an action. Key is a System.Windows.Input.Key name (D1, NumPad1, F5, F...).
    param([string]$Key, [bool]$Control = $false, [int]$PageCount = 0)
    if (-not $Control -and $Key -eq 'F5') { return @{ Action = 'Refresh'; Index = -1 } }
    if ($Control -and $Key -eq 'F') { return @{ Action = 'Find'; Index = -1 } }
    if ($Control -and $Key -match '^(D|NumPad)([0-9])$') {
        $n = [int]$Matches[2]
        if ($n -eq 0) { $n = 10 }          # Ctrl+0 = the tenth page
        if ($n -le $PageCount) { return @{ Action = 'Page'; Index = ($n - 1) } }
    }
    return $null
}

function Invoke-ShellShortcut {
    param($KeyEventArgs)
    $shell = $Script:Shell
    $ctrl = (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0)
    $key = [string]$KeyEventArgs.Key
    if ($key -eq 'System') { $key = [string]$KeyEventArgs.SystemKey }
    $action = Get-ShortcutAction -Key $key -Control $ctrl -PageCount @($shell.Definitions).Count
    if ($null -eq $action) { return }
    $page = if ($shell.CurrentId) { $shell.Pages[$shell.CurrentId] } else { $null }
    switch ($action.Action) {
        'Page' {
            $item = @($shell.Controls.navHost.Children)[$action.Index]
            if ($null -ne $item) { $item.IsChecked = $true; $KeyEventArgs.Handled = $true }
        }
        'Refresh' {
            if ($null -ne $page) {
                $b = $page.View.FindName('refreshButton')
                if ($null -ne $b -and $b.IsEnabled) {
                    $b.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
                    $KeyEventArgs.Handled = $true
                }
            }
        }
        'Find' {
            if ($null -ne $page) {
                foreach ($n in 'filterBox', 'searchBox') {
                    $t = $page.View.FindName($n)
                    if ($null -ne $t -and $t.IsEnabled) { [void]$t.Focus(); $t.SelectAll(); $KeyEventArgs.Handled = $true; break }
                }
            }
        }
    }
}

function New-PlaceholderPage {
    param([hashtable]$Definition)

    $title = [System.Security.SecurityElement]::Escape((Get-UiText -Text $Definition.Title))
    $bullets = ''
    foreach ($item in @($Definition.Planned)) {
        $bullets += '<TextBlock Text="- ' + [System.Security.SecurityElement]::Escape($item) + '" Style="{DynamicResource Muted}" Margin="0,3,0,0"/>' + "`n"
    }
    $xaml = @"
<StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="28,24,28,24">
  <TextBlock Text="$title" Style="{DynamicResource H1}"/>
  <TextBlock Text="Planned for phase $($Definition.Phase) of v5.0 - not built yet." Style="{DynamicResource Muted}" Margin="0,4,0,22"/>
  <Border Style="{DynamicResource Card}" MaxWidth="560" HorizontalAlignment="Left">
    <StackPanel>
      <TextBlock Text="WILL CONTAIN" Style="{DynamicResource KpiLabel}" Margin="0,0,0,8"/>
      $bullets
    </StackPanel>
  </Border>
</StackPanel>
"@
    $view = ConvertFrom-XamlText -Xaml $xaml
    return [PSCustomObject]@{ Id = $Definition.Id; View = $view; OnShow = { }; OnHide = { } }
}

function Invoke-PageHook {
    param($Page, [string]$Hook)
    if ($null -eq $Page) { return }
    try { & $Page.$Hook }
    catch { Write-ToolkitLog -Message "Page '$($Page.Id)' $Hook failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
}

function Select-ConsolePage {
    param([string]$Id)

    $shell = $Script:Shell
    if ($shell.CurrentId -eq $Id) { return }

    if ($shell.CurrentId) { Invoke-PageHook -Page $shell.Pages[$shell.CurrentId] -Hook 'OnHide' }

    if (-not $shell.Pages.ContainsKey($Id)) {
        $definition = $shell.Definitions | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
        try {
            if ($definition.Factory) { $page = @(& $definition.Factory -Context $shell.Context) | Select-Object -Last 1 }
            else { $page = New-PlaceholderPage -Definition $definition }
        }
        catch {
            Write-ToolkitLog -Message "Could not build page '$Id': $($_.Exception.Message)" -Level ERROR -Module GUI
            [System.Windows.MessageBox]::Show("Could not open page '$($definition.Title)':`n`n$($_.Exception.Message)", 'Enterprise Operations Console', 'OK', 'Error') | Out-Null
            return
        }
        $shell.Pages[$Id] = $page
    }

    $shell.CurrentId = $Id
    $shell.Controls.pageHost.Content = $shell.Pages[$Id].View
    Invoke-PageHook -Page $shell.Pages[$Id] -Hook 'OnShow'
}

function New-NavItem {
    param([hashtable]$Definition)
    $title = [System.Security.SecurityElement]::Escape((Get-UiText -Text $Definition.Title))
    $title = [System.Security.SecurityElement]::Escape($Definition.Title)
    $icon  = $Script:Icons[$Definition.Icon]
    $dim   = if ($Definition.Phase) { '0.6' } else { '1' }
    $xaml = @"
<RadioButton xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
             GroupName="consoleNav" Style="{DynamicResource NavButton}" Opacity="$dim">
  <StackPanel Orientation="Horizontal">
    <Path Data="$icon" Width="18" Height="18" Stretch="Uniform" StrokeThickness="1.6"
          StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
          Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}"/>
    <TextBlock Text="$title" Margin="12,0,0,0" VerticalAlignment="Center"/>
  </StackPanel>
</RadioButton>
"@
    $button = ConvertFrom-XamlText -Xaml $xaml
    $button.Tag = $Definition.Id
    $index = [array]::IndexOf(@($Script:Shell.Definitions | ForEach-Object { $_.Id }), $Definition.Id)
    if ($index -ge 0 -and $index -le 8) { $button.ToolTip = 'Ctrl+' + ($index + 1) }
    elseif ($index -eq 9) { $button.ToolTip = 'Ctrl+0' }
    $button.Add_Checked({
        param($sender, $e)
        try { Select-ConsolePage -Id $sender.Tag }
        catch { Write-ToolkitLog -Message "Navigation failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    return $button
}

function Update-StatusBar {
    $shell = $Script:Shell
    $c = $shell.Controls
    $ctx = $shell.Context

    if ($ctx.IsAdmin) {
        $c.adminDot.Fill = Get-UiBrush -Key 'OkBrush'
        $c.adminText.Text = Get-UiText -Text 'Administrator'
        $c.elevateButton.Visibility = [System.Windows.Visibility]::Collapsed
    }
    else {
        $c.adminDot.Fill = Get-UiBrush -Key 'WarnBrush'
        $c.adminText.Text = Get-UiText -Text 'Standard user - some data needs Administrator'
        $c.elevateButton.Visibility = [System.Windows.Visibility]::Visible
    }
    $c.roleDot.Fill = Get-UiBrush -Key $(if ($ctx.Role -eq 'Viewer') { 'WarnBrush' } else { 'OkBrush' })
    $c.roleText.Text = (Get-UiText -Text 'Role') + ': ' + $ctx.Role
    $c.roleText.ToolTip = $ctx.RoleSource
    $simOn = [bool]$ctx.Config.Safety.SimulationMode
    $vis = if ($simOn) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $c.simDot.Visibility = $vis
    $c.simText.Visibility = $vis
    if ($simOn) { $c.simDot.Fill = Get-UiBrush -Key 'WarnBrush'; $c.simText.Text = Get-UiText -Text 'SIMULATION - nothing is changed' }

    if ($ctx.ADAvailable) {
        $c.adDot.Fill = Get-UiBrush -Key 'OkBrush'
        $c.adText.Text = Get-UiText -Text 'Active Directory module available'
    }
    else {
        $c.adDot.Fill = Get-UiBrush -Key 'NaBrush'
        $c.adText.Text = Get-UiText -Text 'Active Directory module (RSAT) not installed'
    }
}

function Update-ConsoleStatus { Update-StatusBar }

function Restart-OperationsConsole {
    # Same account, same elevation: a child of an elevated process is elevated too.
    $shell = $Script:Shell
    $exe    = (Get-Process -Id $PID).Path
    $policy = (Get-ExecutionPolicy).ToString()
    $arguments = "-NoProfile -STA -ExecutionPolicy $policy -File `"$($shell.Context.LauncherPath)`""
    Write-ToolkitLog -Message 'Restarting the console' -Level INFO -Module GUI
    Start-Process -FilePath $exe -ArgumentList $arguments -ErrorAction Stop
    $shell.Window.Close()
}

function Restart-ConsoleElevated {
    $shell = $Script:Shell
    try {
        $exe    = (Get-Process -Id $PID).Path
        $policy = (Get-ExecutionPolicy).ToString()
        $arguments = "-NoProfile -STA -ExecutionPolicy $policy -File `"$($shell.Context.LauncherPath)`""
        Write-ToolkitLog -Message 'Restarting the console elevated' -Level INFO -Module GUI
        Start-Process -FilePath $exe -ArgumentList $arguments -Verb RunAs -ErrorAction Stop
        $shell.Window.Close()
    }
    catch {
        # Typical cause: the user declined the UAC prompt.
        Write-ToolkitLog -Message "Elevation not started: $($_.Exception.Message)" -Level WARN -Module GUI
        $shell.Controls.taskText.Text = 'Elevation cancelled'
    }
}

function Show-OperationsConsole {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    Add-WpfAssembly

    $guiRoot = $Context.GuiRoot
    $theme   = Import-ConsoleTheme -GuiRoot $guiRoot
    Set-UiTheme -Theme $theme

    $window = Import-XamlFile -Path ([System.IO.Path]::Combine($guiRoot, 'Views', 'MainWindow.xaml'))
    [void]$window.Resources.MergedDictionaries.Add($theme)

    $controls = @{}
    foreach ($name in 'versionText', 'userText', 'hostText', 'navHost', 'pageHost',
                      'adminDot', 'adminText', 'adDot', 'adText', 'roleDot', 'roleText', 'simDot', 'simText', 'taskText', 'elevateButton') {
        $controls[$name] = Find-UiElement -Root $window -Name $name
    }

    $Context.Window = $window

    $Script:Shell = @{
        Window      = $window
        Context     = $Context
        Controls    = $controls
        Definitions = @(Get-ConsolePageDefinition)
        Pages       = @{}
        CurrentId   = $null
        FirstItem   = $null
        LastTasks   = -1
        StartPageId = ''
        Timer       = $null
    }

    $role = Get-UiText -Text $(if ($Context.IsAdmin) { 'Administrator' } else { 'Standard user' })
    $controls.versionText.Text = "v$($Context.Version)"
    $controls.userText.Text    = "$($Context.UserName) ($role)"
    $controls.hostText.Text    = $Context.ComputerName
    $window.Width  = [Math]::Min($window.Width,  [System.Windows.SystemParameters]::WorkArea.Width)
    $window.Height = [Math]::Min($window.Height, [System.Windows.SystemParameters]::WorkArea.Height)

    # Remember size, position and last page between runs.
    $state = Read-ConsoleState -RootPath $Context.RootPath
    $area = [System.Windows.SystemParameters]::WorkArea
    $place = Get-WindowPlacement -Saved $state -AreaLeft $area.Left -AreaTop $area.Top -AreaWidth $area.Width -AreaHeight $area.Height -MinWidth $window.MinWidth -MinHeight $window.MinHeight
    if ($null -ne $place) {
        $window.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
        $window.Left = $place.Left; $window.Top = $place.Top; $window.Width = $place.Width; $window.Height = $place.Height
        if ($place.Maximized) { $window.WindowState = [System.Windows.WindowState]::Maximized }
    }
    $Script:Shell.StartPageId = [string]$state.LastPage

    $first = $null
    foreach ($definition in $Script:Shell.Definitions) {
        $item = New-NavItem -Definition $definition
        [void]$controls.navHost.Children.Add($item)
        if ($null -eq $first) { $first = $item }
    }
    $Script:Shell.FirstItem = $first
    Update-StatusBar

    $controls.elevateButton.Add_Click({ Restart-ConsoleElevated })

    # One timer on the UI thread: harvests finished background tasks and refreshes the status bar.
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Add_Tick({
        try {
            [void](Update-ConsoleTasks)
            $count = Get-ConsoleTaskCount
            if ($count -ne $Script:Shell.LastTasks) {
                $Script:Shell.LastTasks = $count
                $Script:Shell.Controls.taskText.Text = if ($count -gt 0) { (Get-UiText -Text 'Running {0} background task(s)...' -FormatArgs @($count)) } else { '' }
            }
        }
        catch { Write-ToolkitLog -Message "Task pump failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $Script:Shell.Timer = $timer

    $window.Add_PreviewKeyDown({
        param($sender, $e)
        try { Invoke-ShellShortcut -KeyEventArgs $e }
        catch { Write-ToolkitLog -Message "Shortcut failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    $window.Add_SourceInitialized({ param($sender, $e) Set-DarkTitleBar -Window $sender })

    # Show the window first, then load the first page (its queries start in the background).
    $window.Add_ContentRendered({
        if ($null -eq $Script:Shell.CurrentId) {
            $target = @($Script:Shell.Controls.navHost.Children | Where-Object { $_.Tag -eq $Script:Shell.StartPageId }) | Select-Object -First 1
            if ($null -eq $target) { $target = $Script:Shell.FirstItem }
            $target.IsChecked = $true
        }
    })

    $window.Add_Closing({
        try {
            if ($Script:Shell.CurrentId) { Invoke-PageHook -Page $Script:Shell.Pages[$Script:Shell.CurrentId] -Hook 'OnHide' }
            $w = $Script:Shell.Window
            $b = $w.RestoreBounds
            Save-ConsoleState -RootPath $Script:Shell.Context.RootPath -State @{
                Left = [int][math]::Round($b.Left); Top = [int][math]::Round($b.Top); Width = [int][math]::Round($b.Width); Height = [int][math]::Round($b.Height)
                Maximized = ($w.WindowState -eq [System.Windows.WindowState]::Maximized); LastPage = [string]$Script:Shell.CurrentId }
            $Script:Shell.Timer.Stop()
            Stop-TaskEngine
            Write-ToolkitLog -Message 'Operations Console closed' -Level INFO -Module GUI
        }
        catch { }
    })

    # A bug inside an event handler must not kill the whole console.
    $window.Dispatcher.Add_UnhandledException({
        param($sender, $e)
        Write-ToolkitLog -Message "Unhandled UI error: $($e.Exception.Message)" -Level ERROR -Module GUI
        $e.Handled = $true
    })

    $timer.Start()
    Write-ToolkitLog -Message 'Operations Console opened' -Level INFO -Module GUI
    [void]$window.ShowDialog()
}

Export-ModuleMember -Function Get-ShortcutAction, Show-OperationsConsole, Update-ConsoleStatus, Restart-OperationsConsole
