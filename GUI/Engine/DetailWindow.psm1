<#
.SYNOPSIS
    Generic "details" window for the Operations Console.

.DESCRIPTION
    Any page can open it with a model - no per-feature window code:

        @{
            Key        = 'Memory'                 # identifies the topic (used to refresh the open window)
            Title      = 'Memory'
            Subtitle   = 'LAB-CLIENT01'
            CanRefresh = $true                    # shows the Refresh button
            Sections   = @(
                @{ Heading = 'Usage'; Note = 'optional text'
                   Pairs   = @( @{ Label = 'In use'; Value = '41%'; Level = 'OK' } ) }
                @{ Heading = 'Modules'
                   Columns = @('Slot', 'Capacity_GB')   # property names; '_' is shown as a space
                   Rows    = $objects }
            )
        }

    Every detail view therefore gets Copy (tab-separated text, ready for a
    ticket or Excel) and Save CSV / Save HTML for free. The window is non-modal, so the
    dashboard keeps refreshing behind it, and it can be updated live.
#>

$Script:Detail = $null
$Script:MaxDisplayRows = 200

function Format-DetailValue {
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm:ss') }
    return [string]$Value
}

function Format-DetailText {
    param([hashtable]$Model, [switch]$NoTimestamp)

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("$($Model.Title) - $($Model.Subtitle)")
    if (-not $NoTimestamp) { [void]$sb.AppendLine("Generated " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) }

    foreach ($section in @($Model.Sections)) {
        [void]$sb.AppendLine('')
        if ($section.Heading) { [void]$sb.AppendLine("== $($section.Heading) ==") }
        if ($section.Note)    { [void]$sb.AppendLine([string]$section.Note) }
        foreach ($pair in @($section.Pairs)) {
            if ($pair) { [void]$sb.AppendLine("$($pair.Label): $($pair.Value)") }
        }
        $cols = @($section.Columns)
        if ($cols.Count -gt 0 -and $section.Rows) {
            [void]$sb.AppendLine(($cols | ForEach-Object { $_.Replace('_', ' ') }) -join "`t")
            foreach ($row in @($section.Rows)) {
                $cells = foreach ($c in $cols) { Format-DetailValue -Value $row.$c }
                [void]$sb.AppendLine($cells -join "`t")
            }
        }
    }
    return $sb.ToString()
}

function ConvertTo-DetailCsvText {
    param([hashtable]$Model)

    $lines = New-Object System.Collections.Generic.List[string]
    $multi = @($Model.Sections).Count -gt 1  # a '# heading' line only helps to tell sections apart; a one-table CSV must start with its header row
    foreach ($section in @($Model.Sections)) {
        if ($multi -and $section.Heading) { $lines.Add('# ' + $section.Heading) }
        $pairs = @($section.Pairs | Where-Object { $_ })
        if ($pairs.Count -gt 0) {
            $objects = foreach ($p in $pairs) { [PSCustomObject]@{ Item = $p.Label; Value = (Format-DetailValue -Value $p.Value) } }
            foreach ($l in @($objects | ConvertTo-Csv -NoTypeInformation)) { $lines.Add($l) }
        }
        $cols = @($section.Columns)
        if ($cols.Count -gt 0 -and $section.Rows) {
            $objects = foreach ($row in @($section.Rows)) {
                $o = [ordered]@{}
                foreach ($c in $cols) { $o[$c.Replace('_', ' ')] = Format-DetailValue -Value $row.$c }
                [PSCustomObject]$o
            }
            foreach ($l in @($objects | ConvertTo-Csv -NoTypeInformation)) { $lines.Add($l) }
        }
        $lines.Add('')
    }
    return ($lines -join "`r`n")
}

function ConvertTo-DetailHtmlText {
    # Standalone HTML (no script, every value encoded) for a ticket attachment or an e-mail.
    param([hashtable]$Model)

    $enc = { param($v) [System.Net.WebUtility]::HtmlEncode((Format-DetailValue -Value $v)) }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8"><title>' + (& $enc $Model.Title) + '</title><style>')
    [void]$sb.AppendLine('body{font-family:Segoe UI,Arial,sans-serif;background:#0d1117;color:#e6edf3;margin:24px}h1{margin:0}h2{margin-top:28px;border-bottom:1px solid #30363d;padding-bottom:4px}')
    [void]$sb.AppendLine('table{border-collapse:collapse;margin-top:8px}td,th{border:1px solid #30363d;padding:4px 10px;text-align:left;font-size:13px}th{background:#161b22}.muted{color:#8b949e}')
    [void]$sb.AppendLine('.ok{color:#3fb950}.warn{color:#d29922}.crit{color:#f85149}</style></head><body>')
    [void]$sb.AppendLine('<h1>' + (& $enc $Model.Title) + '</h1><div class="muted">' + (& $enc $Model.Subtitle) + ' - generated ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '</div>')

    foreach ($section in @($Model.Sections)) {
        if ($section.Heading) { [void]$sb.AppendLine('<h2>' + (& $enc $section.Heading) + '</h2>') }
        if ($section.Note)    { [void]$sb.AppendLine('<p class="muted">' + (& $enc $section.Note) + '</p>') }
        $pairs = @($section.Pairs | Where-Object { $_ })
        if ($pairs.Count -gt 0) {
            [void]$sb.AppendLine('<table>')
            foreach ($p in $pairs) {
                $class = switch ([string]$p.Level) { 'OK' { 'ok' } 'WARNING' { 'warn' } 'CRITICAL' { 'crit' } default { '' } }
                [void]$sb.AppendLine('<tr><th>' + (& $enc $p.Label) + '</th><td class="' + $class + '">' + (& $enc $p.Value) + '</td></tr>')
            }
            [void]$sb.AppendLine('</table>')
        }
        $cols = @($section.Columns)
        if ($cols.Count -gt 0 -and $section.Rows) {
            [void]$sb.AppendLine('<table><tr>' + (($cols | ForEach-Object { '<th>' + (& $enc $_.Replace('_', ' ')) + '</th>' }) -join '') + '</tr>')
            foreach ($row in @($section.Rows)) {
                [void]$sb.AppendLine('<tr>' + (($cols | ForEach-Object { '<td>' + (& $enc $row.$_) + '</td>' }) -join '') + '</tr>')
            }
            [void]$sb.AppendLine('</table>')
        }
    }
    [void]$sb.AppendLine('</body></html>')
    return $sb.ToString()
}

function Export-DetailModel {
    # Save dialog + write + log. Returns the saved path, or $null when cancelled.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Model,
        [Parameter(Mandatory = $true)][ValidateSet('Html', 'Csv')][string]$Format,
        [Parameter()]$Owner
    )

    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $ext = $Format.ToLower()
    $dialog.Filter = if ($Format -eq 'Html') { 'HTML file (*.html)|*.html' } else { 'CSV file (*.csv)|*.csv' }
    $dialog.FileName = '{0}-{1}.{2}' -f $Model.Key, (Get-Date).ToString('yyyyMMdd-HHmm'), $ext
    $dialog.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
    $chosen = if ($Owner) { $dialog.ShowDialog($Owner) } else { $dialog.ShowDialog() }
    if (-not $chosen) { return $null }

    $text = if ($Format -eq 'Html') { ConvertTo-DetailHtmlText -Model $Model } else { ConvertTo-DetailCsvText -Model $Model }
    Set-Content -Path $dialog.FileName -Value $text -Encoding UTF8
    Write-ToolkitLog -Message "'$($Model.Key)' exported ($Format) to $($dialog.FileName)" -Level INFO -Module GUI
    return $dialog.FileName
}

function New-DetailPairRow {
    param([string]$Label, [string]$Value, [string]$Level)

    $valueBrush = switch ($Level) {
        'OK'       { 'OkBrush' }
        'WARNING'  { 'WarnBrush' }
        'CRITICAL' { 'CritBrush' }
        default    { 'TextBrush' }
    }
    $l = [System.Security.SecurityElement]::Escape((Get-UiText -Text $Label))
    $v = [System.Security.SecurityElement]::Escape($Value)
    # A shape next to the value (circle / triangle / square) so the state never depends on color alone.
    $shape = ''
    if ($Level -in 'OK', 'WARNING', 'CRITICAL') {
        $shape = '<Path Grid.Column="1" Width="10" Height="10" Stretch="Uniform" Data="' + (Get-LevelShapeData -Level $Level) + '" Fill="{DynamicResource ' + $valueBrush + '}" VerticalAlignment="Top" Margin="0,4,0,0"/>'
    }
    $xaml = @"
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="0,3,0,3">
  <Grid.ColumnDefinitions>
    <ColumnDefinition Width="200"/>
    <ColumnDefinition Width="18"/>
    <ColumnDefinition Width="*"/>
  </Grid.ColumnDefinitions>
  <TextBlock Grid.Column="0" Text="$l" Foreground="{DynamicResource TextMutedBrush}" TextWrapping="Wrap"/>
  $shape
  <TextBlock Grid.Column="2" Text="$v" Foreground="{DynamicResource $valueBrush}" TextWrapping="Wrap"/>
</Grid>
"@
    return , (ConvertFrom-XamlText -Xaml $xaml)
}

function Add-DetailSection {
    param($Panel, [hashtable]$Section)

    if ($Section.Heading) {
        $h = [System.Security.SecurityElement]::Escape((Get-UiText -Text ([string]$Section.Heading)))
        [void]$Panel.Children.Add((ConvertFrom-XamlText -Xaml ('<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="' + $h + '" Style="{DynamicResource H2}" Margin="0,20,0,8"/>')))
    }
    if ($Section.Note) {
        $n = [System.Security.SecurityElement]::Escape([string]$Section.Note)
        [void]$Panel.Children.Add((ConvertFrom-XamlText -Xaml ('<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="' + $n + '" Style="{DynamicResource Muted}" TextWrapping="Wrap" Margin="0,0,0,8"/>')))
    }
    foreach ($pair in @($Section.Pairs)) {
        if ($pair) { [void]$Panel.Children.Add((New-DetailPairRow -Label ([string]$pair.Label) -Value (Format-DetailValue -Value $pair.Value) -Level ([string]$pair.Level))) }
    }

    $cols = @($Section.Columns)
    $rows = @($Section.Rows | Where-Object { $null -ne $_ })
    if ($cols.Count -gt 0 -and $rows.Count -gt 0) {
        $shown = @($rows | Select-Object -First $Script:MaxDisplayRows)
        $border = ConvertFrom-XamlText -Xaml @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{DynamicResource Card}" Padding="6">
  <DataGrid Style="{DynamicResource DarkGrid}" ColumnWidth="Auto"
            VerticalScrollBarVisibility="Disabled" HorizontalScrollBarVisibility="Auto"/>
</Border>
'@
        $grid = $border.Child
        $grid.Add_AutoGeneratingColumn({ param($s, $e) $e.Column.Header = Get-UiText -Text (([string]$e.PropertyName).Replace('_', ' ')) })
        $grid.ItemsSource = ConvertTo-UiDataView -InputObject $shown -Property $cols
        [void]$Panel.Children.Add($border)

        if ($rows.Count -gt $shown.Count) {
            $note = "Showing the first $($shown.Count) of $($rows.Count) rows. Copy and Save CSV include all of them."
            [void]$Panel.Children.Add((ConvertFrom-XamlText -Xaml ('<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Text="' + $note + '" Style="{DynamicResource Caption}" Margin="2,6,0,0"/>')))
        }
    }
}

function Update-DetailView {
    $d = $Script:Detail
    if ($null -eq $d) { return }
    $m = $d.Model
    $c = $d.Controls

    $d.Window.Title = "$($m.Title) - details"
    $c.detailTitle.Text = [string]$m.Title
    $c.detailSubtitle.Text = [string]$m.Subtitle
    $c.refreshDetailButton.Visibility = if ($m.CanRefresh) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }

    $c.sectionsHost.Children.Clear()
    foreach ($section in @($m.Sections)) { Add-DetailSection -Panel $c.sectionsHost -Section $section }
    $c.footerText.Text = 'Updated ' + (Get-Date).ToString('HH:mm:ss')
    $d.Signature = Format-DetailText -Model $m -NoTimestamp
}

function Show-DetailWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Model,
        [Parameter(Mandatory = $true)][string]$GuiRoot,
        [Parameter()]$Owner,
        [Parameter()][scriptblock]$OnRefresh
    )

    if ($null -ne $Script:Detail) {
        $Script:Detail.Model = $Model
        $Script:Detail.OnRefresh = $OnRefresh
        Update-DetailView
        $Script:Detail.Window.Activate() | Out-Null
        return
    }

    $theme  = Import-ConsoleTheme -GuiRoot $GuiRoot
    $window = Import-XamlFile -Path ([System.IO.Path]::Combine($GuiRoot, 'Views', 'DetailWindow.xaml'))
    [void]$window.Resources.MergedDictionaries.Add($theme)
    if ($Owner) { $window.Owner = $Owner }

    $controls = @{}
    foreach ($name in 'detailTitle', 'detailSubtitle', 'detailScroll', 'sectionsHost', 'footerText',
                      'refreshDetailButton', 'copyButton', 'csvButton', 'htmlButton', 'closeButton') {
        $controls[$name] = Find-UiElement -Root $window -Name $name
    }

    $Script:Detail = @{ Window = $window; Controls = $controls; Model = $Model; OnRefresh = $OnRefresh }

    $controls.closeButton.Add_Click({ $Script:Detail.Window.Close() })
    $controls.refreshDetailButton.Add_Click({
        try { if ($Script:Detail.OnRefresh) { & $Script:Detail.OnRefresh } }
        catch { Write-ToolkitLog -Message "Detail refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.copyButton.Add_Click({
        try {
            [System.Windows.Clipboard]::SetText((Format-DetailText -Model $Script:Detail.Model))
            $Script:Detail.Controls.footerText.Text = 'Copied to the clipboard'
        }
        catch { $Script:Detail.Controls.footerText.Text = "Copy failed: $($_.Exception.Message)" }
    })
    foreach ($format in 'Csv', 'Html') {
        $controls["$($format.ToLower())Button"].Tag = $format
        $controls["$($format.ToLower())Button"].Add_Click({
            param($sender, $e)
            try {
                $path = Export-DetailModel -Model $Script:Detail.Model -Format $sender.Tag -Owner $Script:Detail.Window
                if ($path) { $Script:Detail.Controls.footerText.Text = "Saved: $path" }
            }
            catch { $Script:Detail.Controls.footerText.Text = "Save failed: $($_.Exception.Message)" }
        })
    }
    $window.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Escape') { $sender.Close() } })
    $window.Add_SourceInitialized({ param($sender, $e) Set-DarkTitleBar -Window $sender })
    $window.Add_Closed({ $Script:Detail = $null })

    Enable-WheelScroll -ScrollViewer $controls.detailScroll
    Update-DetailView
    $window.Show()
}

function Test-DetailWindowOpen {
    param([string]$Key)
    if ($null -eq $Script:Detail) { return $false }
    if ($Key) { return ($Script:Detail.Model.Key -eq $Key) }
    return $true
}

function Update-DetailWindow {
    # Re-render the open window with a fresh model (same topic only).
    param([Parameter(Mandatory = $true)][hashtable]$Model)
    if ($null -eq $Script:Detail -or $Script:Detail.Model.Key -ne $Model.Key) { return }

    # Auto-refresh calls this every minute: when nothing changed, do not rebuild
    # (a rebuild would reset the scroll position under the user's eyes).
    if ((Format-DetailText -Model $Model -NoTimestamp) -eq $Script:Detail.Signature) {
        $Script:Detail.Controls.footerText.Text = 'Updated ' + (Get-Date).ToString('HH:mm:ss')
        return
    }
    $Script:Detail.Model = $Model
    Update-DetailView
}

function Close-DetailWindow {
    if ($null -ne $Script:Detail) { try { $Script:Detail.Window.Close() } catch { } }
}

Export-ModuleMember -Function Add-DetailSection, Show-DetailWindow, Update-DetailWindow, Test-DetailWindowOpen, Close-DetailWindow, Format-DetailText, ConvertTo-DetailCsvText, ConvertTo-DetailHtmlText, Export-DetailModel
