<#
.SYNOPSIS
    Settings page of the Operations Console (v5.0, phase 3).

.DESCRIPTION
    The form is generated from SettingsStore\Get-SettingDefinition. Save writes only the values
    that changed to Config\config.local.psd1 (git-ignored), updates the running configuration,
    and records the change in the audit chain. Profiles load into the form first, so every change
    is reviewed before it is saved. Needs the Admin role (Settings.Edit); other roles see the
    values and the About card read-only.
#>

$Script:St = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Get-SettingChange {
    # Differences between two flat value sets: Id, Old, New (as text), Restart.
    [CmdletBinding()]
    param([hashtable]$Before, [hashtable]$After)

    $changes = New-Object System.Collections.ArrayList
    foreach ($def in @(Get-SettingDefinition)) {
        $id = Get-SettingId -Definition $def
        if (-not $After.ContainsKey($id)) { continue }
        $old = Format-SettingValue -Value $Before[$id]
        $new = Format-SettingValue -Value $After[$id]
        if ($old -ne $new) { [void]$changes.Add([PSCustomObject]@{ Id = $id; Old = $old; New = $new; Restart = [bool]$def.Restart }) }
    }
    return @($changes)
}

function Format-ChangeDetail {
    param($Change, [int]$MaxLength = 500)
    $text = (@($Change) | ForEach-Object { "$($_.Id): $($_.Old) -> $($_.New)" }) -join '; '
    if ($text.Length -gt $MaxLength) { $text = $text.Substring(0, $MaxLength - 4) + ' ...' }
    return $text
}

function Get-DiagnosticText {
    # Plain text for a support ticket. Contains no secret: only versions, role, settings values and recent problems.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context, $AuditStatus, [string[]]$RecentIssue = @())

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('Enterprise Operations Console - diagnostics')
    [void]$sb.AppendLine('Generated   : ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
    [void]$sb.AppendLine("Console     : v$($Context.Version)")
    [void]$sb.AppendLine('PowerShell  : ' + $PSVersionTable.PSVersion.ToString())
    [void]$sb.AppendLine('OS          : ' + [System.Environment]::OSVersion.VersionString)
    [void]$sb.AppendLine("Computer    : $($Context.ComputerName)")
    [void]$sb.AppendLine("User        : $($Context.UserName)")
    [void]$sb.AppendLine("Elevated    : $($Context.IsAdmin)")
    [void]$sb.AppendLine("AD module   : $($Context.ADAvailable)")
    [void]$sb.AppendLine("Role        : $($Context.Role) ($($Context.RoleSource))")
    [void]$sb.AppendLine("Simulation  : $([bool]$Context.Config.Safety.SimulationMode)")
    if ($AuditStatus) { [void]$sb.AppendLine("Audit chain : $($AuditStatus.Message) Last hash: $($AuditStatus.LastHash)") }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Settings (effective values; role mappings omitted)')
    foreach ($def in @(Get-SettingDefinition | Where-Object { $_.Section -ne 'Access' })) {
        [void]$sb.AppendLine('  ' + (Get-SettingId -Definition $def) + ' = ' + (Format-SettingValue -Value (Get-SettingValueFromConfig -Config $Context.Config -Definition $def)))
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Recent warnings and errors')
    if (@($RecentIssue).Count -eq 0) { [void]$sb.AppendLine('  none') } else { foreach ($l in $RecentIssue) { [void]$sb.AppendLine('  ' + $l) } }
    return $sb.ToString()
}

# ---------------------------------------------------------------------------
# Form
# ---------------------------------------------------------------------------

function New-SettingInput {
    param($Definition)

    $escape = { param($t) [System.Security.SecurityElement]::Escape([string]$t) }
    $ns = 'xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"'
    $xaml = switch ($Definition.Type) {
        'Bool'   { "<CheckBox $ns Style=`"{DynamicResource DarkCheck}`" VerticalAlignment=`"Center`" HorizontalAlignment=`"Left`"/>" }
        'Choice' { "<Button $ns Style=`"{DynamicResource GhostButton}`" HorizontalAlignment=`"Left`" Padding=`"14,6,14,6`" MinWidth=`"110`" ToolTip=`"Click to change`"/>" }
        'List'   { "<TextBox $ns Style=`"{DynamicResource DarkTextBox}`" VerticalAlignment=`"Center`" TextWrapping=`"Wrap`" MaxLength=`"2000`"/>" }
        default  { "<TextBox $ns Style=`"{DynamicResource DarkTextBox}`" VerticalAlignment=`"Center`" MaxLength=`"12`"/>" }
    }
    $control = ConvertFrom-XamlText -Xaml $xaml
    $control.Uid = (Get-SettingId -Definition $Definition)
    if ($Definition.Type -eq 'Choice') {
        $control.Add_Click({
            param($sender, $e)
            $entry = $Script:St.Inputs[$sender.Uid]
            $choices = @($entry.Def.Choices)
            $index = [array]::IndexOf($choices, [string]$sender.Tag)
            $next = $choices[($index + 1) % $choices.Count]
            $sender.Tag = $next; $sender.Content = $next
        })
    }
    return $control
}

function New-SettingRow {
    param($Definition, $Control)

    $label = [System.Security.SecurityElement]::Escape((Get-UiText -Text ([string]$Definition.Label)))
    $help = Get-UiText -Text ([string]$Definition.Help)
    if ($Definition.Restart) { $help += ' ' + (Get-UiText -Text 'Takes effect after a restart.') }
    $help = [System.Security.SecurityElement]::Escape($help.Trim())
    $xaml = @"
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="0,7,0,7">
  <Grid.ColumnDefinitions>
    <ColumnDefinition Width="*"/>
    <ColumnDefinition Width="240"/>
  </Grid.ColumnDefinitions>
  <StackPanel Grid.Column="0" Margin="0,0,18,0">
    <TextBlock Text="$label" Foreground="{DynamicResource TextBrush}" TextWrapping="Wrap"/>
    <TextBlock Text="$help" Style="{DynamicResource Caption}" TextWrapping="Wrap" Margin="0,2,0,0"/>
  </StackPanel>
</Grid>
"@
    $row = ConvertFrom-XamlText -Xaml $xaml
    [System.Windows.Controls.Grid]::SetColumn($Control, 1)
    [void]$row.Children.Add($Control)
    return $row
}

function Set-SettingInput {
    param([string]$Id, $Value)
    $entry = $Script:St.Inputs[$Id]
    $c = $entry.Control
    switch ($entry.Def.Type) {
        'Bool'   { $c.IsChecked = [bool]$Value }
        'Choice' { $c.Tag = [string]$Value; $c.Content = [string]$Value }
        'List'   { $c.Text = (@($Value) -join ', ') }
        default  { $c.Text = [string]$Value }
    }
    Clear-SettingError -Control $c
}

function Get-SettingInput {
    param([string]$Id)
    $entry = $Script:St.Inputs[$Id]
    switch ($entry.Def.Type) {
        'Bool'   { return [bool]$entry.Control.IsChecked }
        'Choice' { return [string]$entry.Control.Tag }
        default  { return [string]$entry.Control.Text }
    }
}

function Clear-SettingError {
    param($Control)
    if ($Control -is [System.Windows.Controls.TextBox]) {
        $Control.ClearValue([System.Windows.Controls.Control]::BorderBrushProperty)
        $Control.ClearValue([System.Windows.FrameworkElement]::ToolTipProperty)
    }
}

function Read-SettingForm {
    # Validates every input. Returns @{ Flat = validated values; Errors = messages }.
    $s = $Script:St
    $flat = @{}
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($id in @($s.Inputs.Keys)) {
        $entry = $s.Inputs[$id]
        Clear-SettingError -Control $entry.Control
        $check = Test-SettingValue -Definition $entry.Def -Value (Get-SettingInput -Id $id)
        if ($check.Valid) { $flat[$id] = $check.Value; continue }
        $errors.Add("$($entry.Def.Label): $($check.Message)")
        if ($entry.Control -is [System.Windows.Controls.TextBox]) {
            $entry.Control.BorderBrush = Get-UiBrush -Key 'CritBrush'
            $entry.Control.ToolTip = $check.Message
        }
    }
    if ($errors.Count -eq 0) { foreach ($e in @(Test-SettingSet -Flat $flat)) { $errors.Add($e) } }
    return @{ Flat = $flat; Errors = @($errors) }
}

function Initialize-SettingForm {
    $s = $Script:St
    $s.C.settingsHost.Children.Clear()
    $s.Inputs = @{}

    $groups = [ordered]@{}
    foreach ($def in @(Get-SettingDefinition)) {
        if (-not $groups.Contains($def.Group)) { $groups[$def.Group] = New-Object System.Collections.ArrayList }
        [void]$groups[$def.Group].Add($def)
    }
    foreach ($name in $groups.Keys) {
        $card = ConvertFrom-XamlText -Xaml ('<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{DynamicResource Card}" Margin="0,0,0,14"><StackPanel/></Border>')
        $panel = $card.Child
        $title = ConvertFrom-XamlText -Xaml ('<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="' + [System.Security.SecurityElement]::Escape((Get-UiText -Text $name)) + '" Style="{DynamicResource H2}" Margin="0,0,0,4"/>')
        [void]$panel.Children.Add($title)
        foreach ($def in $groups[$name]) {
            $control = New-SettingInput -Definition $def
            $s.Inputs[(Get-SettingId -Definition $def)] = @{ Def = $def; Control = $control }
            [void]$panel.Children.Add((New-SettingRow -Definition $def -Control $control))
        }
        [void]$s.C.settingsHost.Children.Add($card)
    }
}

function Sync-SettingForm {
    # Show the running configuration in the form and remember it as the baseline for "what changed".
    $s = $Script:St
    $flat = ConvertTo-SettingFlat -Config $s.Context.Config
    foreach ($id in @($flat.Keys)) { Set-SettingInput -Id $id -Value $flat[$id] }
    $s.Original = $flat
}

function Set-SettingFormEnabled {
    $s = $Script:St
    foreach ($id in @($s.Inputs.Keys)) { $s.Inputs[$id].Control.IsEnabled = $s.CanEdit }
    foreach ($b in 'saveButton', 'revertButton', 'defaultsButton', 'loadProfileButton', 'deleteProfileButton', 'saveProfileButton') { $s.C[$b].IsEnabled = $s.CanEdit }
    $s.C.profileNameBox.IsEnabled = $s.CanEdit
}

function Update-SettingStatusRestart {
    $s = $Script:St
    $s.C.restartButton.Visibility = if ($s.RestartPending.Count -gt 0) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

function Get-SettingsGate {
    $s = $Script:St
    return (Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'Settings.Edit')
}

function Invoke-SettingsSave {
    $s = $Script:St
    $c = $s.C
    $gate = Get-SettingsGate
    if (-not $gate.Allowed) { $c.settingsStatus.Text = $gate.DenyText; return }

    $form = Read-SettingForm
    if ($form.Errors.Count -gt 0) {
        $c.settingsStatus.Text = 'Not saved - ' + (($form.Errors | Select-Object -First 3) -join ' | ')
        return
    }
    $changes = @(Get-SettingChange -Before $s.Original -After $form.Flat)
    if ($changes.Count -eq 0) { $c.settingsStatus.Text = 'Nothing to save: no value was changed.'; return }

    $detail = Format-ChangeDetail -Change $changes
    if (-not (Write-ActionAudit -Action 'Settings.Save' -Target 'config.local.psd1' -Detail $detail -Result 'STARTED')) {
        $c.settingsStatus.Text = 'Not saved: the audit chain could not be written (see Logs\toolkit.log).'
        return
    }
    try {
        $subset = @{}
        foreach ($ch in $changes) { $subset[$ch.Id] = $form.Flat[$ch.Id] }
        $set = ConvertTo-SettingTree -Flat $subset
        $file = Update-LocalSettingsFile -RootPath $s.Context.RootPath -Set $set
    }
    catch {
        [void](Write-ActionAudit -Action 'Settings.Save' -Target 'config.local.psd1' -Detail $_.Exception.Message -Result 'FAILED')
        $c.settingsStatus.Text = "Save failed: $($_.Exception.Message)"
        return
    }

    foreach ($ch in $changes) {
        $parts = $ch.Id.Split('.', 2)
        $s.Context.Config[$parts[0]][$parts[1]] = $form.Flat[$ch.Id]
        if ($ch.Restart) { $s.RestartPending[$ch.Id] = $true }
    }
    $s.Original = ConvertTo-SettingFlat -Config $s.Context.Config
    [void](Write-ActionAudit -Action 'Settings.Save' -Target 'config.local.psd1' -Detail "$($changes.Count) value(s) saved" -Result 'SUCCESS')
    Write-ToolkitLog -Message "Settings saved from the GUI: $detail" -Level INFO -Module GUI

    $needRestart = @($changes | Where-Object { $_.Restart }).Count
    $text = "Saved $($changes.Count) value(s) to Config\config.local.psd1."
    if ($needRestart -gt 0) { $text += " $needRestart of them need a restart of the console." }
    if ($file.Note) { $text += " $($file.Note)" }
    $c.settingsStatus.Text = $text
    Update-SettingStatusRestart
    Update-ConsoleStatus
}

function Invoke-SettingsDefaults {
    $s = $Script:St
    $c = $s.C
    $gate = Get-SettingsGate
    if (-not $gate.Allowed) { $c.settingsStatus.Text = $gate.DenyText; return }

    $answer = [System.Windows.MessageBox]::Show($s.Context.Window,
        "Remove every console override from Config\config.local.psd1 and go back to the built-in values (including the role mapping and the safety options)?`n`nThe change of role mapping applies after a restart.",
        'Back to defaults', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $c.settingsStatus.Text = 'Cancelled.'; return }

    $ids = @(Get-SettingDefinition | ForEach-Object { Get-SettingId -Definition $_ })
    if (-not (Write-ActionAudit -Action 'Settings.Defaults' -Target 'config.local.psd1' -Detail 'all overrides removed' -Result 'STARTED')) {
        $c.settingsStatus.Text = 'Not done: the audit chain could not be written (see Logs\toolkit.log).'; return
    }
    try {
        [void](Update-LocalSettingsFile -RootPath $s.Context.RootPath -Remove $ids)
        $fresh = Get-ConsoleConfig -RootPath $s.Context.RootPath
        $before = $s.Original
        $flat = ConvertTo-SettingFlat -Config $fresh
        foreach ($id in @($flat.Keys)) {
            $parts = $id.Split('.', 2)
            $s.Context.Config[$parts[0]][$parts[1]] = $flat[$id]
        }
        foreach ($ch in @(Get-SettingChange -Before $before -After $flat)) { if ($ch.Restart) { $s.RestartPending[$ch.Id] = $true } }
        Sync-SettingForm
        [void](Write-ActionAudit -Action 'Settings.Defaults' -Target 'config.local.psd1' -Detail 'all overrides removed' -Result 'SUCCESS')
        $c.settingsStatus.Text = 'Back to the built-in values.' + $(if ($s.RestartPending.Count -gt 0) { ' Some of them need a restart of the console.' } else { '' })
        Update-SettingStatusRestart
        Update-ConsoleStatus
    }
    catch {
        [void](Write-ActionAudit -Action 'Settings.Defaults' -Target 'config.local.psd1' -Detail $_.Exception.Message -Result 'FAILED')
        $c.settingsStatus.Text = "Could not reset: $($_.Exception.Message)"
    }
}

function Update-ProfileList {
    $s = $Script:St
    $rows = @(Get-SettingsProfileList -RootPath $s.Context.RootPath | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Modified = $_.Modified } })
    $s.C.profilesGrid.ItemsSource = ConvertTo-UiDataView -InputObject $rows -Property 'Name', 'Modified'
}

function Get-SelectedProfileName {
    $item = $Script:St.C.profilesGrid.SelectedItem
    if ($null -eq $item) { return '' }
    return [string]$item['Name']
}

function Invoke-ProfileLoad {
    $s = $Script:St
    $name = Get-SelectedProfileName
    if (-not $name) { $s.C.profileStatus.Text = 'Select a profile in the list first.'; return }
    $profile = Read-SettingsProfile -RootPath $s.Context.RootPath -Name $name
    if ($profile.Errors.Count -gt 0) { $s.C.profileStatus.Text = "Profile '$name' not loaded - " + (($profile.Errors | Select-Object -First 3) -join ' | '); return }
    foreach ($id in @($profile.Values.Keys)) { Set-SettingInput -Id $id -Value $profile.Values[$id] }
    $s.C.profileNameBox.Text = $name
    $text = "Profile '$name' loaded into the form ($($profile.Values.Count) value(s)). Review it, then press Save."
    if ($profile.Ignored.Count -gt 0) { $text += " Ignored (unknown to this version): $(($profile.Ignored | Select-Object -First 5) -join ', ')." }
    $s.C.profileStatus.Text = $text
}

function Invoke-ProfileSave {
    $s = $Script:St
    $name = $s.C.profileNameBox.Text.Trim()
    if (-not (Test-ProfileName -Name $name)) { $s.C.profileStatus.Text = 'Profile name: 1 to 40 characters - letters, digits, space, - and _ (start with a letter or digit).'; return }
    $form = Read-SettingForm
    if ($form.Errors.Count -gt 0) { $s.C.profileStatus.Text = 'Not saved - ' + (($form.Errors | Select-Object -First 3) -join ' | '); return }

    $exists = @(Get-SettingsProfileList -RootPath $s.Context.RootPath | Where-Object { $_.Name -ieq $name }).Count -gt 0
    if ($exists) {
        $answer = [System.Windows.MessageBox]::Show($s.Context.Window, "Replace the profile '$name'?", 'Save profile', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::No)
        if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.profileStatus.Text = 'Cancelled.'; return }
    }
    try {
        $path = Save-SettingsProfile -RootPath $s.Context.RootPath -Name $name -Flat $form.Flat
        [void](Write-ActionAudit -Action 'Settings.ProfileSave' -Target $name -Detail $path -Result 'SUCCESS')
        $s.C.profileStatus.Text = "Profile '$name' saved ($path)."
        Update-ProfileList
    }
    catch { $s.C.profileStatus.Text = "Could not save the profile: $($_.Exception.Message)" }
}

function Invoke-ProfileDelete {
    $s = $Script:St
    $name = Get-SelectedProfileName
    if (-not $name) { $s.C.profileStatus.Text = 'Select a profile in the list first.'; return }
    $answer = [System.Windows.MessageBox]::Show($s.Context.Window, "Delete the profile '$name'? This does not change the current settings.", 'Delete profile',
        [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.profileStatus.Text = 'Cancelled.'; return }
    try {
        Remove-SettingsProfile -RootPath $s.Context.RootPath -Name $name
        [void](Write-ActionAudit -Action 'Settings.ProfileDelete' -Target $name -Result 'SUCCESS')
        $s.C.profileStatus.Text = "Profile '$name' deleted."
        Update-ProfileList
    }
    catch { $s.C.profileStatus.Text = "Could not delete the profile: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
# About
# ---------------------------------------------------------------------------

function Update-AboutCard {
    $s = $Script:St
    $ctx = $s.Context
    $audit = Test-AuditChain
    $s.Audit = $audit
    $host_ = $s.C.aboutHost
    $host_.Children.Clear()
    $rows = @(
        @{ L = 'NA';  T = 'Version';       D = "v$($ctx.Version)" },
        @{ L = 'NA';  T = 'PowerShell';    D = $PSVersionTable.PSVersion.ToString() },
        @{ L = 'NA';  T = 'Windows';       D = [System.Environment]::OSVersion.VersionString },
        @{ L = 'OK';  T = 'Role';          D = "$($ctx.Role) - $($ctx.RoleSource)" },
        @{ L = $(if ($ctx.IsAdmin) { 'OK' } else { 'WARNING' }); T = 'Windows rights'; D = $(if ($ctx.IsAdmin) { 'Administrator' } else { 'Standard user' }) },
        @{ L = $(if ($audit.Valid) { 'OK' } else { 'CRITICAL' }); T = 'Audit chain'; D = $audit.Message }
    )
    foreach ($r in $rows) { [void]$host_.Children.Add((New-StatusRow -Level $r.L -Title $r.T -Detail $r.D)) }
}

function Get-RecentIssueLine {
    $s = $Script:St
    $path = [System.IO.Path]::Combine($s.Context.RootPath, 'Logs', 'toolkit.log')
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $lines = Read-LogTail -Path $path -MaxLines 2000
        $rows = ConvertTo-LogRow -Line $lines
        return @(@($rows) | Where-Object { $_.Level -in 'WARN', 'ERROR' } | Select-Object -Last 10 | ForEach-Object { "$($_.Time) [$($_.Level)] [$($_.Module)] $($_.Message)" })
    }
    catch { return @() }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-SettingsPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'SettingsPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'readOnlyBanner', 'readOnlyText', 'profilesGrid', 'loadProfileButton', 'deleteProfileButton', 'profileNameBox', 'saveProfileButton', 'profileStatus',
               'settingsHost', 'saveButton', 'revertButton', 'defaultsButton', 'restartButton', 'settingsStatus', 'aboutHost', 'verifyAuditButton', 'copyDiagButton', 'aboutStatus')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:St = @{ Context = $Context; View = $view; C = $controls; Inputs = @{}; Original = @{}; RestartPending = @{}; CanEdit = $false; Audit = $null }
    $Script:St.CanEdit = [bool](Test-RoleAllows -Role $Context.Role -ActionId 'Settings.Edit')

    $controls.subtitleText.Text = "Role: $($Context.Role) ($($Context.RoleSource)) - values are saved in Config\config.local.psd1"
    if (-not $Script:St.CanEdit) {
        $controls.readOnlyText.Text = "Read-only: the $($Context.Role) role cannot change settings (it needs Admin). You can still read the values and copy the diagnostics."
        $controls.readOnlyBanner.Visibility = [System.Windows.Visibility]::Visible
    }

    Initialize-SettingForm
    Sync-SettingForm
    Set-SettingFormEnabled
    $controls.profilesGrid.Add_AutoGeneratingColumn({ param($s, $e) $e.Column.Header = Get-UiText -Text (([string]$e.PropertyName).Replace('_', ' ')) })
    $controls.profilesGrid.IsReadOnly = $true

    $controls.saveButton.Add_Click({ try { Invoke-SettingsSave } catch { Write-ToolkitLog -Message "Settings save failed: $($_.Exception.Message)" -Level ERROR -Module GUI; $Script:St.C.settingsStatus.Text = "Save failed: $($_.Exception.Message)" } })
    $controls.revertButton.Add_Click({ try { Sync-SettingForm; $Script:St.C.settingsStatus.Text = 'Form restored to the current settings.' } catch { } })
    $controls.defaultsButton.Add_Click({ try { Invoke-SettingsDefaults } catch { Write-ToolkitLog -Message "Settings reset failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.restartButton.Add_Click({ try { Restart-OperationsConsole } catch { $Script:St.C.settingsStatus.Text = "Could not restart: $($_.Exception.Message)" } })
    $controls.loadProfileButton.Add_Click({ try { Invoke-ProfileLoad } catch { $Script:St.C.profileStatus.Text = "Could not load the profile: $($_.Exception.Message)" } })
    $controls.saveProfileButton.Add_Click({ try { Invoke-ProfileSave } catch { $Script:St.C.profileStatus.Text = "Could not save the profile: $($_.Exception.Message)" } })
    $controls.deleteProfileButton.Add_Click({ try { Invoke-ProfileDelete } catch { $Script:St.C.profileStatus.Text = "Could not delete the profile: $($_.Exception.Message)" } })
    $controls.verifyAuditButton.Add_Click({
        try {
            Update-AboutCard
            $a = $Script:St.Audit
            $Script:St.C.aboutStatus.Text = $a.Message + $(if ($a.Entries -gt 0) { " Last hash: $($a.LastHash)" } else { '' })
        }
        catch { $Script:St.C.aboutStatus.Text = "Verification failed: $($_.Exception.Message)" }
    })
    $controls.copyDiagButton.Add_Click({
        try {
            $s = $Script:St
            [System.Windows.Clipboard]::SetText((Get-DiagnosticText -Context $s.Context -AuditStatus (Test-AuditChain) -RecentIssue (Get-RecentIssueLine)))
            $s.C.aboutStatus.Text = 'Diagnostics copied to the clipboard.'
        }
        catch { $Script:St.C.aboutStatus.Text = "Copy failed: $($_.Exception.Message)" }
    })

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Update-ProfileList

    return [PSCustomObject]@{
        Id     = 'Settings'
        View   = $view
        OnShow = { try { Update-AboutCard; Update-ProfileList } catch { Write-ToolkitLog -Message "Settings page refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } }
        OnHide = { }
    }
}

Export-ModuleMember -Function New-SettingsPage, Get-SettingChange, Format-ChangeDetail, Get-DiagnosticText
