<#
.SYNOPSIS
    Logs page of the Operations Console (v5.0, phase 3): viewer for Logs\toolkit.log.

.DESCRIPTION
    Reads the newest MaxLines lines with a shared read (the toolkit keeps writing
    to the file), parses "[date] [LEVEL] [Module] [user] message", filters by level
    and free text, optionally follows the file ("Live"), and exports through the
    generic detail-model exporters (Copy / CSV / HTML). Read-only.
#>

$Script:Lg = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Read-LogTail {
    # Last $MaxLines lines of a text file, opened with FileShare.ReadWrite.
    # shortcut: reads at most the last 8 MB, so a huge log never loads whole; raise if 50000 lines need more.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [int]$MaxLines = 5000)

    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $limit = 8MB
        $start = [math]::Max(0, $stream.Length - $limit)
        [void]$stream.Seek($start, [System.IO.SeekOrigin]::Begin)
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd()
    }
    finally { $stream.Dispose() }

    $lines = @($text -split "\r?\n" | Where-Object { $_.Trim().Length -gt 0 })
    if ($start -gt 0 -and $lines.Count -gt 0) { $lines = @($lines | Select-Object -Skip 1) }   # first line may be cut in half
    if ($lines.Count -gt $MaxLines) { $lines = @($lines | Select-Object -Last $MaxLines) }
    return , $lines
}

function ConvertFrom-LogLine {
    # One log line -> row object, $null when it is not in the toolkit format.
    param([string]$Line)

    $m = [regex]::Match($Line, '^\[(?<t>[^\]]+)\] \[(?<l>[A-Z]+)\] \[(?<m>[^\]]*)\] \[(?<u>[^\]]*)\] (?<msg>.*)$')
    if (-not $m.Success) { return $null }
    $msg = $m.Groups['msg'].Value
    if ($msg.Length -gt 2000) { $msg = $msg.Substring(0, 2000) + ' ...' }
    return [PSCustomObject]@{ Time = $m.Groups['t'].Value; Level = $m.Groups['l'].Value; Module = $m.Groups['m'].Value; User = $m.Groups['u'].Value; Message = $msg }
}

function ConvertTo-LogRow {
    # Lines -> rows. A line that is not in the format (e.g. a multi-line message) is
    # appended to the previous row, or shown as its own row when nothing precedes it.
    param([string[]]$Line)

    $rows = New-Object System.Collections.ArrayList
    foreach ($l in @($Line)) {
        $row = ConvertFrom-LogLine -Line $l
        if ($null -ne $row) { [void]$rows.Add($row) }
        elseif ($rows.Count -gt 0) { $rows[$rows.Count - 1].Message += ' | ' + $l.Trim() }
        else { [void]$rows.Add([PSCustomObject]@{ Time = ''; Level = ''; Module = ''; User = ''; Message = $l.Trim() }) }
    }
    return , @($rows)
}

function Select-LogRow {
    # Level checkboxes + free text on every column. Rows without a level always pass the level test.
    param($Row, [string[]]$Level, [string]$Text)

    $needle = ([string]$Text).Trim()
    return @(@($Row) | Where-Object {
        $r = $_
        if ($null -eq $r) { return $false }
        if ($r.Level -and ($Level -notcontains $r.Level)) { return $false }
        if ($needle.Length -eq 0) { return $true }
        return ("$($r.Time) $($r.Level) $($r.Module) $($r.User) $($r.Message)").IndexOf($needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    })
}

function ConvertTo-SiemText {
    # Rows -> text for a SIEM. Json = one compact JSON object per line (NDJSON); Cef = one ArcSight CEF line per row.
    # Rows that are not in the toolkit format (no time or level) cannot be mapped and are skipped.
    param($Row, [ValidateSet('Json', 'Cef')][string]$Format, [string]$HostName = $env:COMPUTERNAME)

    $severity = @{ INFO = 3; SUCCESS = 1; WARN = 6; ERROR = 8 }
    $lines = New-Object System.Collections.ArrayList
    foreach ($r in @($Row)) {
        if ($null -eq $r -or -not $r.Time -or -not $r.Level) { continue }
        $local = [datetime]::MinValue
        if (-not [datetime]::TryParseExact([string]$r.Time, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$local)) { continue }
        $stamp = New-Object System.DateTimeOffset -ArgumentList $local
        if ($Format -eq 'Json') {
            $obj = [ordered]@{
                timestamp = $stamp.ToString('yyyy-MM-ddTHH:mm:sszzz'); level = [string]$r.Level; module = [string]$r.Module
                user = [string]$r.User; host = $HostName; message = [string]$r.Message
            }
            [void]$lines.Add((ConvertTo-Json -InputObject $obj -Compress))
        }
        else {
            $head = { param($t) ([string]$t).Replace('\', '\\').Replace('|', '\|') }
            $ext = { param($t) ([string]$t).Replace('\', '\\').Replace('=', '\=').Replace("`r", '').Replace("`n", '\n') }
            $sev = $severity[[string]$r.Level]
            if ($null -eq $sev) { $sev = 3 }
            $extension = 'rt={0} dvchost={1} suser={2} cs1Label=module cs1={3} cat={4} msg={5}' -f $stamp.ToUnixTimeMilliseconds(), (& $ext $HostName), (& $ext $r.User), (& $ext $r.Module), (& $ext $r.Level), (& $ext $r.Message)
            [void]$lines.Add(('CEF:0|EnterpriseAdminToolkit|OperationsConsole|5.0|{0}|{1}|{2}|{3}' -f (& $head ('TK-' + $r.Module)), (& $head ('Toolkit ' + $r.Level)), $sev, $extension))
        }
    }
    return ($lines -join "`n")
}

function Save-LogSiem {
    # Save dialog + UTF-8 file without BOM (some collectors reject a BOM). Returns the path, or $null when cancelled.
    param($Row, [ValidateSet('Json', 'Cef')][string]$Format, $Owner)

    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $ext = if ($Format -eq 'Json') { 'json' } else { 'cef' }
    $dialog.Filter = if ($Format -eq 'Json') { 'JSON lines (*.json)|*.json' } else { 'CEF file (*.cef)|*.cef' }
    $dialog.FileName = 'toolkit-log-{0}.{1}' -f (Get-Date).ToString('yyyyMMdd-HHmm'), $ext
    $dialog.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
    $chosen = if ($Owner) { $dialog.ShowDialog($Owner) } else { $dialog.ShowDialog() }
    if (-not $chosen) { return $null }
    $text = ConvertTo-SiemText -Row $Row -Format $Format
    [System.IO.File]::WriteAllText($dialog.FileName, $text + "`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-ToolkitLog -Message "Log exported ($Format, SIEM) to $($dialog.FileName)" -Level INFO -Module GUI
    return $dialog.FileName
}

function Get-LogDetailModel {
    param($Row, [string]$Subtitle = '')
    return @{
        Key = 'Logs.View'; Title = 'Toolkit log'; Subtitle = $Subtitle; CanRefresh = $false
        Sections = @(@{ Heading = "$(@($Row).Count) line(s)"; Columns = @('Time', 'Level', 'Module', 'User', 'Message'); Rows = @($Row) })
    }
}

# ---------------------------------------------------------------------------
# Page
# ---------------------------------------------------------------------------

function Get-LogSelectedLevel {
    $c = $Script:Lg.C
    $l = @()
    if ($c.infoCheck.IsChecked)    { $l += 'INFO' }
    if ($c.successCheck.IsChecked) { $l += 'SUCCESS' }
    if ($c.warnCheck.IsChecked)    { $l += 'WARN' }
    if ($c.errorCheck.IsChecked)   { $l += 'ERROR' }
    return $l
}

function Update-LogView {
    $s = $Script:Lg
    $c = $s.C
    $shown = @(Select-LogRow -Row $s.Rows -Level (Get-LogSelectedLevel) -Text $c.filterBox.Text)
    $s.Shown = $shown
    $c.logGrid.ItemsSource = ConvertTo-UiDataView -InputObject $shown -Property 'Time', 'Level', 'Module', 'User', 'Message'
    $c.countText.Text = "$($shown.Count) of $(@($s.Rows).Count) line(s)"
    if ($shown.Count -gt 0 -and $s.Follow) { $c.logGrid.ScrollIntoView($c.logGrid.Items[$c.logGrid.Items.Count - 1]) }
}

function Invoke-LogReload {
    param([switch]$OnlyIfChanged)

    $s = $Script:Lg
    $c = $s.C
    if (-not (Test-Path -LiteralPath $s.Path)) {
        $s.Rows = @()
        $s.Stamp = ''
        $c.logMessage.Text = "No log file yet ($($s.Path)). It is created the first time the toolkit writes a message."
        $c.logMessage.Visibility = [System.Windows.Visibility]::Visible
        Update-LogView
        return
    }
    $item = Get-Item -LiteralPath $s.Path
    $stamp = "$($item.Length)|$($item.LastWriteTimeUtc.Ticks)"
    if ($OnlyIfChanged -and $stamp -eq $s.Stamp) { return }

    try {
        $lines = Read-LogTail -Path $s.Path -MaxLines ([int]$s.Context.Config.Logs.MaxLines)
        $s.Rows = ConvertTo-LogRow -Line $lines
        $s.Stamp = $stamp
        $c.logMessage.Visibility = [System.Windows.Visibility]::Collapsed
    }
    catch {
        $c.logMessage.Text = "Could not read the log: $($_.Exception.Message)"
        $c.logMessage.Visibility = [System.Windows.Visibility]::Visible
        return
    }
    Update-LogView
}

function New-LogsPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'LogsPage.xaml'))
    $names = @('fileText', 'liveCheck', 'refreshButton', 'infoCheck', 'successCheck', 'warnCheck', 'errorCheck', 'countText', 'filterBox',
               'logMessage', 'logGrid', 'copyButton', 'csvButton', 'htmlButton', 'jsonButton', 'cefButton', 'folderButton', 'detailText')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $path = [System.IO.Path]::Combine($Context.RootPath, 'Logs', 'toolkit.log')
    $Script:Lg = @{ Context = $Context; View = $view; C = $controls; Path = $path; Rows = @(); Shown = @(); Stamp = ''; Follow = $true; Timer = $null }
    $controls.fileText.Text = $path

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds([int]$Context.Config.Logs.LiveRefreshSeconds)
    $timer.Add_Tick({ try { Invoke-LogReload -OnlyIfChanged } catch { Write-ToolkitLog -Message "Log live refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $Script:Lg.Timer = $timer

    $controls.refreshButton.Add_Click({ try { Invoke-LogReload } catch { Write-ToolkitLog -Message "Log reload failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    foreach ($box in 'infoCheck', 'successCheck', 'warnCheck', 'errorCheck') {
        $controls[$box].Add_Click({ try { Update-LogView } catch { } })
    }
    $controls.filterBox.Add_TextChanged({ try { Update-LogView } catch { } })
    $controls.liveCheck.Add_Click({
        $s = $Script:Lg
        if ($s.C.liveCheck.IsChecked) { $s.Timer.Start() } else { $s.Timer.Stop() }
    })
    $controls.logGrid.Add_SelectionChanged({
        $s = $Script:Lg
        $item = $s.C.logGrid.SelectedItem
        $s.C.detailText.Text = if ($null -eq $item) { '' } else { "$($item['Time'])  $($item['Level'])  $($item['Module'])  $($item['User'])`r`n$($item['Message'])" }
    })
    $controls.copyButton.Add_Click({
        try {
            $s = $Script:Lg
            [System.Windows.Clipboard]::SetText((Format-DetailText -Model (Get-LogDetailModel -Row $s.Shown -Subtitle $s.Path)))
            $s.C.countText.Text = 'Copied to the clipboard'
        }
        catch { $Script:Lg.C.countText.Text = "Copy failed: $($_.Exception.Message)" }
    })
    foreach ($format in 'Json', 'Cef') {
        $controls["$($format.ToLower())Button"].Tag = $format
        $controls["$($format.ToLower())Button"].Add_Click({
            param($sender, $e)
            try {
                $s = $Script:Lg
                $saved = Save-LogSiem -Row $s.Shown -Format $sender.Tag -Owner $s.Context.Window
                if ($saved) { $s.C.countText.Text = "Saved: $saved" }
            }
            catch { $Script:Lg.C.countText.Text = "Save failed: $($_.Exception.Message)" }
        })
    }
    foreach ($format in 'Csv', 'Html') {
        $controls["$($format.ToLower())Button"].Tag = $format
        $controls["$($format.ToLower())Button"].Add_Click({
            param($sender, $e)
            try {
                $s = $Script:Lg
                $saved = Export-DetailModel -Model (Get-LogDetailModel -Row $s.Shown -Subtitle $s.Path) -Format $sender.Tag -Owner $s.Context.Window
                if ($saved) { $s.C.countText.Text = "Saved: $saved" }
            }
            catch { $Script:Lg.C.countText.Text = "Save failed: $($_.Exception.Message)" }
        })
    }
    $controls.folderButton.Add_Click({
        try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f (Split-Path -Path $Script:Lg.Path -Parent)) }
        catch { $Script:Lg.C.countText.Text = "Could not open the folder: $($_.Exception.Message)" }
    })

    return [PSCustomObject]@{
        Id     = 'Logs'
        View   = $view
        OnShow = {
            try { Invoke-LogReload } catch { Write-ToolkitLog -Message "Log load failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
            if ($Script:Lg.C.liveCheck.IsChecked) { $Script:Lg.Timer.Start() }
        }
        OnHide = { $Script:Lg.Timer.Stop() }
    }
}

Export-ModuleMember -Function New-LogsPage, Read-LogTail, ConvertFrom-LogLine, ConvertTo-LogRow, Select-LogRow, Get-LogDetailModel, ConvertTo-SiemText
