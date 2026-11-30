<#
.SYNOPSIS
    Configuration loader for the Operations Console (v5.0).

.DESCRIPTION
    Layers: built-in defaults  <  Config\config.psd1  <  Config\config.local.psd1.
    The local file is git-ignored (see .gitignore) so each machine can tune
    refresh rates or thresholds without touching tracked files. A broken or
    missing file never stops the console - defaults are used and the problem
    is logged.
#>

function Get-ConsoleDefaultConfig {
    return @{
        GUI = @{
            AutoRefreshEnabled = $true
            AutoRefreshSeconds = 60
            MaxConcurrentTasks = 4
        }
        Dashboard = @{
            SecurityLookbackHours = 24
            FailedLogonSampleSize = 500
            FailedLogonWarning    = 5
            FailedLogonCritical   = 20
            RecentFailedLogonRows = 8
        }
        Security = @{
            DefaultHours   = 24
            ScanSampleSize = 500
        }
        Monitoring = @{
            AutoRefreshEnabled = $true
            RefreshSeconds     = 60
            MaxHosts           = 30
        }
        Logs = @{
            MaxLines           = 5000
            LiveRefreshSeconds = 3
        }
        Endpoint = @{
            ScanMaxFiles          = 20000   # files looked at per removable drive
            ScanHashMaxMB         = 100     # SHA-256 only for suspicious files up to this size
            UsbWatch              = $true   # tell me when a USB drive is plugged in (page open)
            UsbWatchSeconds       = 5
            SignatureWarnDays     = 3       # Defender definitions older than this = warning
            SignatureCriticalDays = 7
            QuickScanWarnDays     = 7
            PatchWarnDays         = 30      # last installed update older than this = warning
            PatchCriticalDays     = 60
            CertWarnDays          = 30      # certificate expires within this = warning
            UptimeWarnDays        = 30
        }
        Access = @{
            DefaultRole    = 'Admin'     # used while no group below is configured
            NoMatchRole    = 'Viewer'    # used when groups are configured but the user is in none of them
            AdminGroups    = @()
            OperatorGroups = @()
            ViewerGroups   = @()
        }
        Appearance = @{
            Theme    = 'Auto'            # Auto (follow Windows) | Dark | Light | HighContrast
            Language = 'Auto'            # Auto (follow Windows) | en | fr
        }
        Safety = @{
            SimulationMode = $false      # $true: write actions are recorded but never executed
            RequireReason  = $true       # sensitive actions ask for a justification, written to the audit chain
        }
    }
}

function Merge-ConfigTable {
    param([hashtable]$Base, [hashtable]$Override)

    foreach ($key in @($Override.Keys)) {
        if ($Base.ContainsKey($key) -and ($Base[$key] -is [hashtable]) -and ($Override[$key] -is [hashtable])) {
            $Base[$key] = Merge-ConfigTable -Base $Base[$key] -Override $Override[$key]
        }
        else {
            $Base[$key] = $Override[$key]
        }
    }
    return $Base
}

function Get-ConsoleConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootPath)

    $config = Get-ConsoleDefaultConfig

    foreach ($name in @('config.psd1', 'config.local.psd1')) {
        $path = [System.IO.Path]::Combine($RootPath, 'Config', $name)
        if (-not (Test-Path -LiteralPath $path)) { continue }
        try {
            $loaded = Import-PowerShellDataFile -Path $path -ErrorAction Stop
            $config = Merge-ConfigTable -Base $config -Override $loaded
        }
        catch {
            Write-ToolkitLog -Message "Could not read $name - using defaults for it: $($_.Exception.Message)" -Level WARN -Module GUI
        }
    }

    # Guard rails: a typo must not turn the dashboard into a query flood.
    if ([int]$config.GUI.AutoRefreshSeconds -lt 15) { $config.GUI.AutoRefreshSeconds = 15 }
    if ([int]$config.GUI.MaxConcurrentTasks -lt 1)  { $config.GUI.MaxConcurrentTasks = 1 }
    if ([int]$config.GUI.MaxConcurrentTasks -gt 8)  { $config.GUI.MaxConcurrentTasks = 8 }
    if ([int]$config.Dashboard.SecurityLookbackHours -lt 1) { $config.Dashboard.SecurityLookbackHours = 1 }
    if ([int]$config.Dashboard.FailedLogonSampleSize -lt 10) { $config.Dashboard.FailedLogonSampleSize = 10 }
    if ([int]$config.Dashboard.RecentFailedLogonRows -lt 1)  { $config.Dashboard.RecentFailedLogonRows = 1 }
    if ([int]$config.Security.DefaultHours -lt 1)     { $config.Security.DefaultHours = 1 }
    if ([int]$config.Security.DefaultHours -gt 720)   { $config.Security.DefaultHours = 720 }
    if ([int]$config.Security.ScanSampleSize -lt 10)  { $config.Security.ScanSampleSize = 10 }
    if ([int]$config.Security.ScanSampleSize -gt 2000){ $config.Security.ScanSampleSize = 2000 }
    if ([int]$config.Monitoring.RefreshSeconds -lt 15) { $config.Monitoring.RefreshSeconds = 15 }
    if ([int]$config.Monitoring.MaxHosts -lt 1)        { $config.Monitoring.MaxHosts = 1 }
    if ([int]$config.Monitoring.MaxHosts -gt 100)      { $config.Monitoring.MaxHosts = 100 }

    if ([int]$config.Logs.MaxLines -lt 100)            { $config.Logs.MaxLines = 100 }
    if ([int]$config.Logs.MaxLines -gt 50000)          { $config.Logs.MaxLines = 50000 }
    if ([int]$config.Logs.LiveRefreshSeconds -lt 1)    { $config.Logs.LiveRefreshSeconds = 1 }

    $ep = $config.Endpoint
    foreach ($spec in @(@('ScanMaxFiles', 100, 200000), @('ScanHashMaxMB', 1, 2048), @('UsbWatchSeconds', 2, 60), @('SignatureWarnDays', 1, 60), @('SignatureCriticalDays', 1, 120),
                        @('QuickScanWarnDays', 1, 90), @('PatchWarnDays', 1, 365), @('PatchCriticalDays', 1, 730), @('CertWarnDays', 1, 365), @('UptimeWarnDays', 1, 365))) {
        $v = 0
        if (-not [int]::TryParse([string]$ep[$spec[0]], [ref]$v)) { $v = [int](Get-ConsoleDefaultConfig).Endpoint[$spec[0]] }
        $ep[$spec[0]] = [Math]::Min($spec[2], [Math]::Max($spec[1], $v))
    }
    $ep.UsbWatch = [bool]$ep.UsbWatch
    if ([int]$ep.SignatureCriticalDays -lt [int]$ep.SignatureWarnDays) { $ep.SignatureCriticalDays = $ep.SignatureWarnDays }
    if ([int]$ep.PatchCriticalDays -lt [int]$ep.PatchWarnDays) { $ep.PatchCriticalDays = $ep.PatchWarnDays }

    foreach ($key in 'DefaultRole', 'NoMatchRole') {
        if (@('Viewer', 'Operator', 'Admin') -notcontains [string]$config.Access[$key]) { $config.Access[$key] = if ($key -eq 'DefaultRole') { 'Admin' } else { 'Viewer' } }
    }
    foreach ($key in 'AdminGroups', 'OperatorGroups', 'ViewerGroups') { $config.Access[$key] = @($config.Access[$key] | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
    if (@('Auto', 'Dark', 'Light', 'HighContrast') -notcontains [string]$config.Appearance.Theme) { $config.Appearance.Theme = 'Auto' }
    if (@('Auto', 'en', 'fr') -notcontains [string]$config.Appearance.Language) { $config.Appearance.Language = 'Auto' }
    $config.Safety.SimulationMode = [bool]$config.Safety.SimulationMode
    $config.Safety.RequireReason  = [bool]$config.Safety.RequireReason

    return $config
}

function Resolve-ThemeName {
    # 'Auto' follows Windows: high contrast first, then the light/dark app setting.
    param([string]$Setting, [bool]$SystemLight = $false, [bool]$HighContrast = $false)
    if (@('Dark', 'Light', 'HighContrast') -contains $Setting) { return $Setting }
    if ($HighContrast) { return 'HighContrast' }
    if ($SystemLight) { return 'Light' }
    return 'Dark'
}

function Resolve-LanguageName {
    param([string]$Setting, [string]$UiCulture = '')
    if (@('en', 'fr') -contains $Setting) { return $Setting }
    if ($UiCulture -match '^fr') { return 'fr' }
    return 'en'
}

# ---------------------------------------------------------------------------
# Writing config.local.psd1 and the window state
# ---------------------------------------------------------------------------

function ConvertTo-Psd1Text {
    # Hashtable of bool / int / string / string[] / hashtable -> .psd1 text (sorted keys, single-quoted strings).
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Table, [int]$Indent = 0)

    $pad = ' ' * ($Indent + 4)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('@{')
    foreach ($key in @($Table.Keys | Sort-Object)) {
        $v = $Table[$key]
        if ($v -is [hashtable]) {
            $lines.Add("$pad$key = " + (ConvertTo-Psd1Text -Table $v -Indent ($Indent + 4)))
        }
        elseif ($v -is [bool]) { $lines.Add("$pad$key = " + $(if ($v) { '$true' } else { '$false' })) }
        elseif ($v -is [int] -or $v -is [long] -or $v -is [double]) { $lines.Add("$pad$key = " + [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $v)) }
        elseif ($v -is [System.Array]) {
            $items = @($v | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" })
            $lines.Add("$pad$key = @(" + ($items -join ', ') + ')')
        }
        else { $lines.Add("$pad$key = '" + ([string]$v).Replace("'", "''") + "'") }
    }
    $lines.Add((' ' * $Indent) + '}')
    return ($lines -join "`r`n")
}

function Write-Psd1File {
    # Write to a temp file in the same folder, then swap, so a crash never leaves a half-written file.
    param([string]$Path, [hashtable]$Table, [string]$Header = '')

    $dir = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
    $text = $(if ($Header) { "# $Header`r`n" } else { '' }) + (ConvertTo-Psd1Text -Table $Table) + "`r`n"
    $tmp = "$Path.tmp"
    Set-Content -LiteralPath $tmp -Value $text -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Update-LocalSettingsFile {
    <#
    .SYNOPSIS
        Merges changes into Config\config.local.psd1 (git-ignored). -Set is a hashtable of sections,
        -Remove lists 'Section.Key' overrides to delete (back to the default).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootPath, [hashtable]$Set = @{}, [string[]]$Remove = @())

    $path = [System.IO.Path]::Combine($RootPath, 'Config', 'config.local.psd1')
    $current = @{}
    $note = ''
    if (Test-Path -LiteralPath $path) {
        try { $current = Import-PowerShellDataFile -Path $path -ErrorAction Stop }
        catch {
            $backup = "$path.broken-" + (Get-Date).ToString('yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $path -Destination $backup -Force
            $current = @{}
            $note = "The previous config.local.psd1 could not be read; a copy was kept as $(Split-Path -Leaf $backup)."
        }
    }
    foreach ($item in $Remove) {
        $parts = $item.Split('.', 2)
        if ($parts.Count -eq 2 -and $current.ContainsKey($parts[0]) -and $current[$parts[0]] -is [hashtable]) { $current[$parts[0]].Remove($parts[1]) }
    }
    foreach ($section in @($Set.Keys)) {
        if (-not ($current[$section] -is [hashtable])) { $current[$section] = @{} }
        foreach ($key in @($Set[$section].Keys)) { $current[$section][$key] = $Set[$section][$key] }
    }
    foreach ($section in @($current.Keys)) { if ($current[$section] -is [hashtable] -and $current[$section].Count -eq 0) { $current.Remove($section) } }

    Write-Psd1File -Path $path -Table $current -Header 'Local overrides written by the Operations Console (git-ignored). Safe to edit by hand.'
    return [PSCustomObject]@{ Path = $path; Note = $note }
}

function Read-ConsoleState {
    # Window size/position and last page, from Config\state.local.psd1. Never throws.
    param([string]$RootPath)
    $path = [System.IO.Path]::Combine($RootPath, 'Config', 'state.local.psd1')
    if (-not (Test-Path -LiteralPath $path)) { return @{} }
    try { return (Import-PowerShellDataFile -Path $path -ErrorAction Stop) } catch { return @{} }
}

function Save-ConsoleState {
    param([string]$RootPath, [hashtable]$State)
    try { Write-Psd1File -Path ([System.IO.Path]::Combine($RootPath, 'Config', 'state.local.psd1')) -Table $State -Header 'Window state (git-ignored).' }
    catch { Write-ToolkitLog -Message "Could not save the window state: $($_.Exception.Message)" -Level WARN -Module GUI }
}

function Get-WindowPlacement {
    # Saved window bounds -> bounds that fit the work area, or $null when nothing usable was saved.
    [CmdletBinding()]
    param($Saved, [double]$AreaLeft, [double]$AreaTop, [double]$AreaWidth, [double]$AreaHeight, [double]$MinWidth = 1000, [double]$MinHeight = 640)

    if ($null -eq $Saved -or -not ($Saved -is [hashtable])) { return $null }
    foreach ($k in 'Width', 'Height', 'Left', 'Top') {
        $probe = 0.0
        if (-not $Saved.ContainsKey($k) -or -not [double]::TryParse([string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $Saved[$k]), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$probe)) { return $null }
    }
    $w = [math]::Min([math]::Max([double]$Saved.Width, [math]::Min($MinWidth, $AreaWidth)), $AreaWidth)
    $h = [math]::Min([math]::Max([double]$Saved.Height, [math]::Min($MinHeight, $AreaHeight)), $AreaHeight)
    $l = [math]::Min([math]::Max([double]$Saved.Left, $AreaLeft), $AreaLeft + $AreaWidth - $w)
    $t = [math]::Min([math]::Max([double]$Saved.Top, $AreaTop), $AreaTop + $AreaHeight - $h)
    return @{ Left = $l; Top = $t; Width = $w; Height = $h; Maximized = [bool]$Saved.Maximized }
}

Export-ModuleMember -Function Resolve-ThemeName, Resolve-LanguageName, Get-ConsoleConfig, Get-ConsoleDefaultConfig, ConvertTo-Psd1Text, Write-Psd1File, Update-LocalSettingsFile, Read-ConsoleState, Save-ConsoleState, Get-WindowPlacement
