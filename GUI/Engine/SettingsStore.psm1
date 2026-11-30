<#
.SYNOPSIS
    What can be changed from the Settings page: the schema, validation, and configuration profiles.

.DESCRIPTION
    The Settings page is generated from Get-SettingDefinition, so adding an option means adding
    one entry here (and a default in ConsoleConfig). Nothing here touches WPF.

    A profile is a named .psd1 under Config\Profiles that holds values for the settings marked
    InProfile. Loading one validates every value against the schema first: an unknown key or an
    out-of-range value is ignored and reported, so a shared profile cannot smuggle in anything else.
    Role mappings (Access.*) are deliberately NOT part of profiles.
#>

function Get-SettingDefinition {
    # Section/Key address the value in the config; Restart = needs a console restart to take effect.
    $roles = @('Viewer', 'Operator', 'Admin')
    return @(
        @{ Section = 'GUI'; Key = 'AutoRefreshEnabled'; Group = 'Dashboard'; Type = 'Bool'; Label = 'Refresh the dashboard automatically'; Help = 'Queries run in the background while the Dashboard is open.'; Restart = $false; InProfile = $true }
        @{ Section = 'GUI'; Key = 'AutoRefreshSeconds'; Group = 'Dashboard'; Type = 'Int'; Min = 15; Max = 3600; Label = 'Dashboard refresh interval (seconds)'; Help = 'Minimum 15: each refresh queries CIM and the Security log.'; Restart = $true; InProfile = $true }
        @{ Section = 'GUI'; Key = 'MaxConcurrentTasks'; Group = 'Dashboard'; Type = 'Int'; Min = 1; Max = 8; Label = 'Parallel background queries'; Help = 'Higher is faster but heavier on the machine.'; Restart = $true; InProfile = $true }
        @{ Section = 'Dashboard'; Key = 'SecurityLookbackHours'; Group = 'Thresholds'; Type = 'Int'; Min = 1; Max = 720; Label = 'Failed-logon look-back (hours)'; Help = 'Window used by the dashboard tile.'; Restart = $false; InProfile = $true }
        @{ Section = 'Dashboard'; Key = 'FailedLogonSampleSize'; Group = 'Thresholds'; Type = 'Int'; Min = 10; Max = 5000; Label = 'Failed-logon events read per refresh'; Help = 'The tile shows "N+" when this cap is reached.'; Restart = $false; InProfile = $true }
        @{ Section = 'Dashboard'; Key = 'FailedLogonWarning'; Group = 'Thresholds'; Type = 'Int'; Min = 1; Max = 100000; Label = 'Failed logons: warning at'; Help = 'Orange from this count.'; Restart = $false; InProfile = $true }
        @{ Section = 'Dashboard'; Key = 'FailedLogonCritical'; Group = 'Thresholds'; Type = 'Int'; Min = 1; Max = 100000; Label = 'Failed logons: critical at'; Help = 'Red from this count. Must not be lower than the warning level.'; Restart = $false; InProfile = $true }
        @{ Section = 'Dashboard'; Key = 'RecentFailedLogonRows'; Group = 'Thresholds'; Type = 'Int'; Min = 1; Max = 50; Label = 'Recent failed logons shown'; Help = 'Rows in the dashboard panel.'; Restart = $false; InProfile = $true }
        @{ Section = 'Security'; Key = 'DefaultHours'; Group = 'Security'; Type = 'Int'; Min = 1; Max = 720; Label = 'Default look-back (hours)'; Help = 'Starting value on the Security and Reports pages.'; Restart = $false; InProfile = $true }
        @{ Section = 'Security'; Key = 'ScanSampleSize'; Group = 'Security'; Type = 'Int'; Min = 10; Max = 2000; Label = 'Events read per category'; Help = 'Caps each scan; tiles show "N+" when reached.'; Restart = $false; InProfile = $true }
        @{ Section = 'Monitoring'; Key = 'AutoRefreshEnabled'; Group = 'Monitoring'; Type = 'Bool'; Label = 'Refresh the watch list automatically'; Help = 'Every host is queried over CIM at each refresh.'; Restart = $false; InProfile = $true }
        @{ Section = 'Monitoring'; Key = 'RefreshSeconds'; Group = 'Monitoring'; Type = 'Int'; Min = 15; Max = 3600; Label = 'Watch list refresh interval (seconds)'; Help = 'Minimum 15.'; Restart = $true; InProfile = $true }
        @{ Section = 'Monitoring'; Key = 'MaxHosts'; Group = 'Monitoring'; Type = 'Int'; Min = 1; Max = 100; Label = 'Maximum hosts in the watch list'; Help = 'Protects the network from a huge list.'; Restart = $false; InProfile = $true }
        @{ Section = 'Logs'; Key = 'MaxLines'; Group = 'Logs'; Type = 'Int'; Min = 100; Max = 50000; Label = 'Log lines loaded'; Help = 'Newest lines of toolkit.log shown in the viewer.'; Restart = $false; InProfile = $true }
        @{ Section = 'Logs'; Key = 'LiveRefreshSeconds'; Group = 'Logs'; Type = 'Int'; Min = 1; Max = 60; Label = 'Live mode interval (seconds)'; Help = 'How often the viewer checks the file while "Live" is ticked.'; Restart = $true; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'ScanMaxFiles'; Group = 'Endpoint'; Type = 'Int'; Min = 100; Max = 200000; Label = 'Files checked per USB drive'; Help = 'Caps the file check of one drive; the result says when it was truncated.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'ScanHashMaxMB'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 2048; Label = 'Largest file to hash (MB)'; Help = 'SHA-256 is computed only for suspicious files up to this size.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'UsbWatch'; Group = 'Endpoint'; Type = 'Bool'; Label = 'Tell me when a USB drive is plugged in'; Help = 'Checked while the Endpoint page is open. Nothing is scanned automatically.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'UsbWatchSeconds'; Group = 'Endpoint'; Type = 'Int'; Min = 2; Max = 60; Label = 'USB check interval (seconds)'; Help = 'How often the page looks for new drives.'; Restart = $true; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'SignatureWarnDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 60; Label = 'Virus definitions: warning after (days)'; Help = 'Older definitions do not know recent threats.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'SignatureCriticalDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 120; Label = 'Virus definitions: critical after (days)'; Help = 'Must not be lower than the warning level.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'QuickScanWarnDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 90; Label = 'Last quick scan: warning after (days)'; Help = 'Age of the last Defender quick scan.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'PatchWarnDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 365; Label = 'Last update: warning after (days)'; Help = 'Age of the most recent installed update.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'PatchCriticalDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 730; Label = 'Last update: critical after (days)'; Help = 'Must not be lower than the warning level.'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'CertWarnDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 365; Label = 'Certificates: warn this many days before expiry'; Help = 'Certificates of the computer store (Personal).'; Restart = $false; InProfile = $true }
        @{ Section = 'Endpoint'; Key = 'UptimeWarnDays'; Group = 'Endpoint'; Type = 'Int'; Min = 1; Max = 365; Label = 'Time since restart: warning after (days)'; Help = 'A PC that never restarts keeps pending updates.'; Restart = $false; InProfile = $true }
        @{ Section = 'Appearance'; Key = 'Theme'; Group = 'Appearance'; Type = 'Choice'; Choices = @('Auto', 'Dark', 'Light', 'HighContrast'); Label = 'Theme'; Help = 'Auto follows Windows (dark or light, and high contrast).'; Restart = $true; InProfile = $true }
        @{ Section = 'Appearance'; Key = 'Language'; Group = 'Appearance'; Type = 'Choice'; Choices = @('Auto', 'en', 'fr'); Label = 'Language'; Help = 'Auto follows the Windows display language. Interface labels are translated; messages produced at run time stay in English.'; Restart = $true; InProfile = $true }
        @{ Section = 'Safety'; Key = 'SimulationMode'; Group = 'Safety'; Type = 'Bool'; Label = 'Simulation mode'; Help = 'Write actions go through every check and are recorded in the audit chain, but nothing is changed.'; Restart = $false; InProfile = $true }
        @{ Section = 'Safety'; Key = 'RequireReason'; Group = 'Safety'; Type = 'Bool'; Label = 'Ask for a justification on sensitive actions'; Help = 'Disable / reset / group / create actions record why they were done.'; Restart = $false; InProfile = $true }
        @{ Section = 'Access'; Key = 'DefaultRole'; Group = 'Access'; Type = 'Choice'; Choices = $roles; Label = 'Role when no group is configured'; Help = 'Applies to everyone while the three group lists below are empty.'; Restart = $true; InProfile = $false }
        @{ Section = 'Access'; Key = 'NoMatchRole'; Group = 'Access'; Type = 'Choice'; Choices = $roles; Label = 'Role when in none of the groups'; Help = 'Applies once a group list is configured and the user is in none of them.'; Restart = $true; InProfile = $false }
        @{ Section = 'Access'; Key = 'AdminGroups'; Group = 'Access'; Type = 'List'; Label = 'Admin groups'; Help = 'Comma-separated. DOMAIN\Group, Group or BUILTIN\Administrators.'; Restart = $true; InProfile = $false }
        @{ Section = 'Access'; Key = 'OperatorGroups'; Group = 'Access'; Type = 'List'; Label = 'Operator groups'; Help = 'Comma-separated.'; Restart = $true; InProfile = $false }
        @{ Section = 'Access'; Key = 'ViewerGroups'; Group = 'Access'; Type = 'List'; Label = 'Viewer groups'; Help = 'Comma-separated.'; Restart = $true; InProfile = $false }
    )
}

function Get-SettingId { param($Definition) return "$($Definition.Section).$($Definition.Key)" }

function Test-SettingValue {
    # Returns @{ Valid; Value; Message } with Value converted to the right type.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Definition, $Value)

    $r = @{ Valid = $false; Value = $null; Message = '' }
    switch ($Definition.Type) {
        'Bool' {
            if ($Value -is [bool]) { $r.Valid = $true; $r.Value = $Value }
            elseif ("$Value" -match '^(true|yes|1|on)$') { $r.Valid = $true; $r.Value = $true }
            elseif ("$Value" -match '^(false|no|0|off)$') { $r.Valid = $true; $r.Value = $false }
            else { $r.Message = 'Must be on or off.' }
        }
        'Int' {
            $n = 0
            $text = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $Value).Trim()
            if (-not [int]::TryParse($text, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $r.Message = 'Must be a whole number.' }
            elseif ($n -lt $Definition.Min -or $n -gt $Definition.Max) { $r.Message = "Must be between $($Definition.Min) and $($Definition.Max)." }
            else { $r.Valid = $true; $r.Value = $n }
        }
        'Choice' {
            $match = @($Definition.Choices | Where-Object { $_ -ieq ([string]$Value).Trim() }) | Select-Object -First 1
            if ($match) { $r.Valid = $true; $r.Value = [string]$match } else { $r.Message = 'Must be one of: ' + ($Definition.Choices -join ', ') + '.' }
        }
        'List' {
            $items = @(([string]($Value -join ',')) -split '[,;\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            $bad = @($items | Where-Object { $_ -notmatch '^[\w .\\$@-]{1,128}$' })
            if ($items.Count -gt 50) { $r.Message = 'At most 50 entries.' }
            elseif ($bad.Count -gt 0) { $r.Message = "Invalid entry: $($bad[0]) (letters, digits, spaces and . _ - \ `$ @ only)." }
            else { $r.Valid = $true; $r.Value = [string[]]$items }
        }
        default { $r.Message = "Unknown setting type '$($Definition.Type)'." }
    }
    return $r
}

function Test-SettingSet {
    # Rules that involve more than one setting. $Flat = 'Section.Key' -> already validated value.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Flat)

    $errors = New-Object System.Collections.Generic.List[string]
    if ($Flat.ContainsKey('Dashboard.FailedLogonWarning') -and $Flat.ContainsKey('Dashboard.FailedLogonCritical')) {
        if ([int]$Flat['Dashboard.FailedLogonCritical'] -lt [int]$Flat['Dashboard.FailedLogonWarning']) { $errors.Add('Failed logons: the critical level cannot be lower than the warning level.') }
    }
    foreach ($pair in @(@('Endpoint.SignatureWarnDays', 'Endpoint.SignatureCriticalDays', 'Virus definitions'), @('Endpoint.PatchWarnDays', 'Endpoint.PatchCriticalDays', 'Last update'))) {
        if ($Flat.ContainsKey($pair[0]) -and $Flat.ContainsKey($pair[1]) -and ([int]$Flat[$pair[1]] -lt [int]$Flat[$pair[0]])) {
            $errors.Add($pair[2] + ': the critical level cannot be lower than the warning level.')
        }
    }
    return @($errors)
}

function Get-SettingValueFromConfig {
    param($Config, $Definition)
    $section = $Config[$Definition.Section]
    if ($null -eq $section) { return $null }
    return $section[$Definition.Key]
}

function ConvertTo-SettingFlat {
    # Effective config -> 'Section.Key' -> value, for every schema entry (optionally only profile ones).
    param($Config, [switch]$ProfileOnly)
    $flat = @{}
    foreach ($def in @(Get-SettingDefinition)) {
        if ($ProfileOnly -and -not $def.InProfile) { continue }
        $flat[(Get-SettingId -Definition $def)] = Get-SettingValueFromConfig -Config $Config -Definition $def
    }
    return $flat
}

function ConvertTo-SettingTree {
    param([hashtable]$Flat)
    $tree = @{}
    foreach ($id in @($Flat.Keys)) {
        $parts = $id.Split('.', 2)
        if (-not $tree.ContainsKey($parts[0])) { $tree[$parts[0]] = @{} }
        $tree[$parts[0]][$parts[1]] = $Flat[$id]
    }
    return $tree
}

function Format-SettingValue {
    param($Value)
    if ($Value -is [System.Array]) { return (@($Value) -join ', ') }
    if ($Value -is [bool]) { return $(if ($Value) { 'on' } else { 'off' }) }
    return [string]$Value
}

# ---------------------------------------------------------------------------
# Profiles
# ---------------------------------------------------------------------------

function Test-ProfileName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9 _-]{0,39}$') { return $false }
    if ($Name.Trim() -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') { return $false }   # Windows device names
    return ($Name -eq $Name.TrimEnd())
}

function Get-ProfileDirectory { param([string]$RootPath) return [System.IO.Path]::Combine($RootPath, 'Config', 'Profiles') }

function Get-SettingsProfileList {
    param([Parameter(Mandatory = $true)][string]$RootPath)
    $dir = Get-ProfileDirectory -RootPath $RootPath
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -Filter '*.psd1' -File | Where-Object { Test-ProfileName -Name $_.BaseName } |
        Sort-Object Name | ForEach-Object { [PSCustomObject]@{ Name = $_.BaseName; Path = $_.FullName; Modified = $_.LastWriteTime } })
}

function Save-SettingsProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootPath, [Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][hashtable]$Flat)

    if (-not (Test-ProfileName -Name $Name)) { throw 'Profile name: 1 to 40 characters - letters, digits, space, - and _ (must start with a letter or digit).' }
    $allowed = @{}
    foreach ($def in @(Get-SettingDefinition | Where-Object { $_.InProfile })) {
        $id = Get-SettingId -Definition $def
        if ($Flat.ContainsKey($id)) { $allowed[$id] = $Flat[$id] }
    }
    $path = [System.IO.Path]::Combine((Get-ProfileDirectory -RootPath $RootPath), "$Name.psd1")
    Write-Psd1File -Path $path -Table (ConvertTo-SettingTree -Flat $allowed) -Header "Console settings profile '$Name'"
    return $path
}

function Read-SettingsProfile {
    # Validates every value; returns what is usable plus what was refused (never throws on bad content).
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RootPath, [Parameter(Mandatory = $true)][string]$Name)

    $result = @{ Values = @{}; Errors = @(); Ignored = @() }
    if (-not (Test-ProfileName -Name $Name)) { $result.Errors = @('Invalid profile name.'); return $result }
    $path = [System.IO.Path]::Combine((Get-ProfileDirectory -RootPath $RootPath), "$Name.psd1")
    if (-not (Test-Path -LiteralPath $path)) { $result.Errors = @("Profile '$Name' not found."); return $result }
    try { $data = Import-PowerShellDataFile -Path $path -ErrorAction Stop }
    catch { $result.Errors = @("Profile '$Name' is not a valid .psd1 file: $($_.Exception.Message)"); return $result }

    $known = @{}
    foreach ($def in @(Get-SettingDefinition | Where-Object { $_.InProfile })) { $known[(Get-SettingId -Definition $def)] = $def }
    $errors = New-Object System.Collections.Generic.List[string]
    $ignored = New-Object System.Collections.Generic.List[string]
    foreach ($section in @($data.Keys)) {
        if (-not ($data[$section] -is [hashtable])) { $ignored.Add([string]$section); continue }
        foreach ($key in @($data[$section].Keys)) {
            $id = "$section.$key"
            if (-not $known.ContainsKey($id)) { $ignored.Add($id); continue }
            $check = Test-SettingValue -Definition $known[$id] -Value $data[$section][$key]
            if ($check.Valid) { $result.Values[$id] = $check.Value } else { $errors.Add("$id : $($check.Message)") }
        }
    }
    foreach ($e in @(Test-SettingSet -Flat $result.Values)) { $errors.Add($e) }
    $result.Errors = @($errors)
    $result.Ignored = @($ignored)
    return $result
}

function Remove-SettingsProfile {
    param([Parameter(Mandatory = $true)][string]$RootPath, [Parameter(Mandatory = $true)][string]$Name)
    if (-not (Test-ProfileName -Name $Name)) { throw 'Invalid profile name.' }
    $path = [System.IO.Path]::Combine((Get-ProfileDirectory -RootPath $RootPath), "$Name.psd1")
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}

Export-ModuleMember -Function Get-SettingDefinition, Get-SettingId, Test-SettingValue, Test-SettingSet, Get-SettingValueFromConfig, ConvertTo-SettingFlat, ConvertTo-SettingTree, Format-SettingValue, Test-ProfileName, Get-SettingsProfileList, Save-SettingsProfile, Read-SettingsProfile, Remove-SettingsProfile
