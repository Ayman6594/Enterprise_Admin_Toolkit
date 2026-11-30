<#
.SYNOPSIS
    Small WPF helpers shared by the console shell and its pages.

.DESCRIPTION
    Rule used everywhere in the GUI: XAML references theme brushes and styles
    with {DynamicResource ...}. Pages are loaded from separate files and only
    join the window's resource tree once attached, so StaticResource would
    fail at parse time. Nothing here touches WPF types at import time.
#>

$Script:Theme = $null

function Add-WpfAssembly {
    [CmdletBinding()]
    param()
    foreach ($name in 'PresentationFramework', 'PresentationCore', 'WindowsBase', 'System.Xaml', 'System.Data') {
        Add-Type -AssemblyName $name -ErrorAction Stop
    }
}

function Import-XamlFile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { throw "XAML file not found: $Path" }
    $text = ConvertTo-LocalizedXaml -Xaml ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8))
    try {
        $obj = [System.Windows.Markup.XamlReader]::Parse($text)
    }
    catch {
        $ex = $_.Exception
        while ($null -ne $ex.InnerException -and -not ($ex -is [System.Windows.Markup.XamlParseException])) {
            $ex = $ex.InnerException
        }
        $where = ''
        if ($ex -is [System.Windows.Markup.XamlParseException]) {
            $where = " (line $($ex.LineNumber), position $($ex.LinePosition))"
        }
        throw "Could not load XAML '$([System.IO.Path]::GetFileName($Path))'$where : $($ex.Message)"
    }
    return , $obj
}

function ConvertFrom-XamlText {
    param([Parameter(Mandatory = $true)][string]$Xaml)
    $obj = [System.Windows.Markup.XamlReader]::Parse($Xaml)
    return , $obj
}

function Find-UiElement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $element = $Root.FindName($Name)
    if ($null -eq $element) { throw "UI element '$Name' was not found in the loaded XAML." }
    return , $element
}

$Script:ThemeName = 'Dark'

function Set-UiThemeName {
    # Dark | Light | HighContrast. Anything else keeps the current one.
    param([string]$Name)
    if (@('Dark', 'Light', 'HighContrast') -contains $Name) { $Script:ThemeName = $Name }
}

function Get-UiThemeName { return $Script:ThemeName }

function Get-ThemeXamlText {
    # Dark.xaml holds the styles; the palette of the chosen theme (Themes\Palettes.psd1) is swapped in.
    param([Parameter(Mandatory = $true)][string]$GuiRoot, [string]$Name = 'Dark')
    $text = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($GuiRoot, 'Themes', 'Dark.xaml'), [System.Text.Encoding]::UTF8)
    $palettes = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($GuiRoot, 'Themes', 'Palettes.psd1'))
    $palette = $palettes[$Name]
    if ($null -eq $palette) { $palette = $palettes['Dark'] }
    foreach ($key in @($palette.Keys)) {
        $text = [regex]::Replace($text, '(x:Key="' + $key + 'Brush"\s+Color=")#[0-9A-Fa-f]{6,8}(")', ('${1}' + $palette[$key] + '${2}'))
    }
    return $text
}

function Import-ConsoleTheme {
    # A fresh ResourceDictionary of the current theme (each window needs its own instance).
    param([Parameter(Mandatory = $true)][string]$GuiRoot)
    return (ConvertFrom-XamlText -Xaml (Get-ThemeXamlText -GuiRoot $GuiRoot -Name $Script:ThemeName))
}

function Get-SystemThemeHint {
    # What Windows is set to: SystemLight (apps use the light theme) and HighContrast. Never throws.
    $hint = @{ SystemLight = $false; HighContrast = $false }
    try {
        $v = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme
        $hint.SystemLight = ([int]$v -eq 1)
    } catch { }
    try { Add-WpfAssembly; $hint.HighContrast = [bool][System.Windows.SystemParameters]::HighContrast } catch { }
    return $hint
}

# ---------------------------------------------------------------------------
# Language (English is the source text; Locales\<lang>.psd1 maps English -> translation)
# ---------------------------------------------------------------------------

$Script:Language = 'en'
$Script:Strings = @{}

function ConvertFrom-UnicodeEscape {
    # Locale files are plain ASCII: accents are written as \u00e9 and decoded here.
    param([string]$Text)
    return [regex]::Replace($Text, '\\u([0-9a-fA-F]{4})', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
}

function Initialize-UiLanguage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$GuiRoot, [string]$Language = 'en')

    $Script:Language = 'en'
    $Script:Strings = @{}
    if ($Language -eq 'en') { return }
    if ($Language -notmatch '^[a-z]{2}$') { return }
    $path = [System.IO.Path]::Combine($GuiRoot, 'Locales', "$Language.psd1")
    if (-not (Test-Path -LiteralPath $path)) { return }
    try {
        $raw = Import-PowerShellDataFile -Path $path -ErrorAction Stop
        $table = @{}
        foreach ($key in $raw.Keys) { $table[[string]$key] = (ConvertFrom-UnicodeEscape -Text ([string]$raw[$key])) }
        $Script:Strings = $table
        $Script:Language = $Language
    }
    catch { $Script:Language = 'en'; $Script:Strings = @{} }
}

function Get-UiLanguage { return $Script:Language }

function Find-UiTranslation {
    # Translation of $Text from $Table, or $null. Hashtable keys ignore case, so an ALL-CAPS source
    # ('MEMORY') finds 'Memory' and the result is upper-cased to keep the tile style.
    param([string]$Text, $Table)
    if (-not $Table.ContainsKey($Text)) { return $null }
    $v = [string]$Table[$Text]
    if ($Text -cmatch '[A-Z]' -and $Text -ceq $Text.ToUpperInvariant()) { return $v.ToUpperInvariant() }
    return $v
}

function Get-UiText {
    # Translation of an English text, or the text itself. -FormatArgs fills {0}, {1}... after translating.
    param([string]$Text, [object[]]$FormatArgs = @())
    $t = $Text
    $hit = Find-UiTranslation -Text $Text -Table $Script:Strings
    if ($null -ne $hit) { $t = $hit }
    if (@($FormatArgs).Count -gt 0) { return ([string]::Format($t, $FormatArgs)) }
    return $t
}

function ConvertTo-LocalizedXaml {
    # Translates the static text attributes of a XAML document (Text, Content, Header, ToolTip, Title).
    param([string]$Xaml)
    if ($Script:Strings.Count -eq 0) { return $Xaml }
    $table = $Script:Strings
    $find = ${function:Find-UiTranslation}
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{
        param($m)
        $decoded = [System.Net.WebUtility]::HtmlDecode($m.Groups[2].Value)
        $hit = & $find -Text $decoded -Table $table
        if ($null -ne $hit) { return $m.Groups[1].Value + '="' + [System.Security.SecurityElement]::Escape($hit) + '"' }
        return $m.Value
    }.GetNewClosure()
    return [regex]::Replace($Xaml, '\b(Text|Content|Header|ToolTip|Title)="([^"{][^"]*)"', $evaluator)
}

# ---------------------------------------------------------------------------
# Status shapes: color is never the only signal (circle = ok, triangle = warning, square = critical, small dot = unknown)
# ---------------------------------------------------------------------------

function Get-LevelShapeData {
    param([string]$Level)
    switch ($Level) {
        'OK'       { return 'M5,0 A5,5 0 1 1 5,10 A5,5 0 1 1 5,0 Z' }
        'WARNING'  { return 'M5,0 L10,9.5 L0,9.5 Z' }
        'CRITICAL' { return 'M1,1 H9 V9 H1 Z' }
        default    { return 'M5,2.2 A2.8,2.8 0 1 1 5,7.8 A2.8,2.8 0 1 1 5,2.2 Z' }
    }
}

function Set-LevelIndicator {
    param([Parameter(Mandatory = $true)]$Shape, [string]$Level)
    $Shape.Data = [System.Windows.Media.Geometry]::Parse((Get-LevelShapeData -Level $Level))
    $Shape.Fill = Get-UiBrush -Key (Get-LevelBrushKey -Level $Level)
}

function Set-UiTheme {
    param($Theme)
    $Script:Theme = $Theme
}

function Get-UiBrush {
    param([Parameter(Mandatory = $true)][string]$Key)
    if ($null -eq $Script:Theme) { throw "Theme is not loaded." }
    return , $Script:Theme[$Key]
}

function Get-LevelBrushKey {
    param([string]$Level)
    switch ($Level) {
        'OK'       { return 'OkBrush' }
        'WARNING'  { return 'WarnBrush' }
        'CRITICAL' { return 'CritBrush' }
        default    { return 'NaBrush' }
    }
}

function Format-InvariantNumber {
    # XAML attributes always use the invariant culture; on a French system
    # 43.2.ToString() would give "43,2" and break the markup.
    param([double]$Value, [string]$Format = '0.##')
    return $Value.ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-UiDataView {
    <#
    .SYNOPSIS
        Turns objects into a DataView for a DataGrid. Binding to a DataView is
        reliable in WPF (no dependency on how PowerShell wraps objects).
    #>
    [CmdletBinding()]
    param(
        [Parameter()][object[]]$InputObject = @(),
        [Parameter(Mandatory = $true)][string[]]$Property
    )

    $table = New-Object System.Data.DataTable
    foreach ($name in $Property) { [void]$table.Columns.Add($name, [string]) }

    foreach ($item in $InputObject) {
        $row = $table.NewRow()
        foreach ($name in $Property) {
            $value = $item.$name
            if ($null -eq $value) { $row[$name] = '' }
            elseif ($value -is [datetime]) { $row[$name] = $value.ToString('yyyy-MM-dd HH:mm:ss') }
            else { $row[$name] = ([string]$value).TrimEnd() }   # a trailing CR/LF would show as a blank second line and double the row height
        }
        $table.Rows.Add($row)
    }
    # Leading comma: stop PowerShell from unrolling the DataView into rows.
    return , $table.DefaultView
}

function New-StatusRow {
    <#
    .SYNOPSIS
        A one-line row: colored dot, text, right-aligned detail.
    #>
    [CmdletBinding()]
    param(
        [string]$Level = 'NA',
        [Parameter(Mandatory = $true)][string]$Title,
        [string]$Detail = ''
    )

    $brush = Get-LevelBrushKey -Level $Level
    $shape = Get-LevelShapeData -Level $Level
    $t = [System.Security.SecurityElement]::Escape($Title)
    $d = [System.Security.SecurityElement]::Escape($Detail)

    $xaml = @"
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="0,5,0,5">
  <Grid.ColumnDefinitions>
    <ColumnDefinition Width="Auto"/>
    <ColumnDefinition Width="*"/>
    <ColumnDefinition Width="Auto"/>
  </Grid.ColumnDefinitions>
  <Path Grid.Column="0" Width="10" Height="10" Stretch="Uniform" Data="$shape" Margin="0,0,12,0" VerticalAlignment="Center" Fill="{DynamicResource $brush}"/>
  <TextBlock Grid.Column="1" Text="$t" TextWrapping="Wrap" VerticalAlignment="Center" Foreground="{DynamicResource TextBrush}"/>
  <TextBlock Grid.Column="2" Text="$d" Margin="12,0,0,0" VerticalAlignment="Center" Foreground="{DynamicResource TextMutedBrush}"/>
</Grid>
"@
    return , (ConvertFrom-XamlText -Xaml $xaml)
}

function New-ProgressRow {
    <#
    .SYNOPSIS
        Label + detail line above a themed progress bar (value 0-100).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [string]$Detail = '',
        [double]$Value = 0,
        [string]$Level = 'OK'
    )

    $brush = Get-LevelBrushKey -Level $Level
    $l = [System.Security.SecurityElement]::Escape($Label)
    $d = [System.Security.SecurityElement]::Escape($Detail)
    $v = Format-InvariantNumber -Value ([Math]::Max(0, [Math]::Min(100, $Value)))

    $xaml = @"
<StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="0,0,0,12">
  <DockPanel LastChildFill="False" Margin="0,0,0,5">
    <TextBlock DockPanel.Dock="Right" Text="$d" Foreground="{DynamicResource TextMutedBrush}"/>
    <TextBlock Text="$l" Foreground="{DynamicResource TextBrush}"/>
  </DockPanel>
  <ProgressBar Style="{DynamicResource DarkProgress}" Foreground="{DynamicResource $brush}" Value="$v"/>
</StackPanel>
"@
    return , (ConvertFrom-XamlText -Xaml $xaml)
}

function Enable-WheelScroll {
    <#
    .SYNOPSIS
        Makes the mouse wheel scroll a page's ScrollViewer even when the pointer is over a DataGrid.
        A DataGrid that has its own vertical scrollbar keeps the wheel for itself.
    #>
    param([Parameter(Mandatory = $true)]$ScrollViewer)
    $ScrollViewer.Add_PreviewMouseWheel({
        param($sender, $e)
        try {
            $node = $e.OriginalSource
            while ($null -ne $node -and $node -ne $sender) {
                if ($node -is [System.Windows.Controls.DataGrid] -and $node.VerticalScrollBarVisibility -ne [System.Windows.Controls.ScrollBarVisibility]::Disabled) { return }
                if ($node -is [System.Windows.Media.Visual]) { $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node) }
                else { $node = [System.Windows.LogicalTreeHelper]::GetParent($node) }
            }
        }
        catch { }
        $sender.ScrollToVerticalOffset($sender.VerticalOffset - ($e.Delta / 3.0))
        $e.Handled = $true
    })
}

function Set-DarkTitleBar {
    # Optional polish: dark caption on Windows 10 1809+/11. Silently skipped if unsupported.
    param($Window)
    try {
        if (-not ('EAT.NativeMethods' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace EAT {
    public static class NativeMethods {
        [DllImport("dwmapi.dll")]
        public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    }
}
'@
        }
        $handle = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
        $value = if ($Script:ThemeName -eq 'Light') { 0 } else { 1 }
        if ([EAT.NativeMethods]::DwmSetWindowAttribute($handle, 20, [ref]$value, 4) -ne 0) {
            [void][EAT.NativeMethods]::DwmSetWindowAttribute($handle, 19, [ref]$value, 4)
        }
    }
    catch { }
}

Export-ModuleMember -Function Set-DarkTitleBar, Add-WpfAssembly, Import-XamlFile, ConvertFrom-XamlText, Find-UiElement, Set-UiTheme, Set-UiThemeName, Get-UiThemeName, Get-ThemeXamlText, Import-ConsoleTheme, Get-SystemThemeHint, Initialize-UiLanguage, Get-UiLanguage, Get-UiText, ConvertTo-LocalizedXaml, ConvertFrom-UnicodeEscape, Get-LevelShapeData, Set-LevelIndicator, Get-UiBrush, Get-LevelBrushKey, Format-InvariantNumber, ConvertTo-UiDataView, New-StatusRow, New-ProgressRow, Enable-WheelScroll
