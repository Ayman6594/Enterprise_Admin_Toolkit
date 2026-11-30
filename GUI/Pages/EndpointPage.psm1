<#
.SYNOPSIS
    Endpoint security page of the Operations Console (v5.0): compliance of this
    computer, USB drives (scan), USB history and device policy.

.DESCRIPTION
    All reading and scanning is done by Modules\Endpoint\EndpointSecurity.psm1 in
    background runspaces; this file decides how to show the results. The only
    action is a drive scan (role Operator, audited). In simulation mode the scan
    does the read-only file check but does not call Defender, because Defender
    may quarantine what it finds.
#>

$Script:Ep = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Get-LevelGlyph {
    # Shape character in front of a status word, so the level does not depend on color.
    param([string]$Level)
    switch ($Level) {
        'OK'       { return [string][char]0x25CF }   # circle
        'WARNING'  { return [string][char]0x25B2 }   # triangle
        'CRITICAL' { return [string][char]0x25A0 }   # square
        default    { return [string][char]0x25CB }   # small open circle
    }
}

function Get-LevelWord {
    param([string]$Level)
    switch ($Level) {
        'OK' { return 'OK' } 'WARNING' { return 'Warning' } 'CRITICAL' { return 'Critical' } 'INFO' { return 'Info' } default { return 'Unknown' }
    }
}

function ConvertTo-CheckRow {
    param([Parameter(Mandatory = $true)]$Check)
    return [PSCustomObject]@{
        Status = (Get-LevelGlyph -Level $Check.Level) + ' ' + (Get-UiText -Text (Get-LevelWord -Level $Check.Level))
        Level = [string]$Check.Level; Category = (Get-UiText -Text ([string]$Check.Category)); Check = (Get-UiText -Text ([string]$Check.Name))
        Value = [string]$Check.Value; Details = [string]$Check.Detail; Fix = [string]$Check.Remedy }
}

function Get-CheckExplanation {
    # Text under the grid for the selected check.
    param($Row)
    if ($null -eq $Row) { return '' }
    $parts = @()
    if ($Row.Details) { $parts += $Row.Details }
    if ($Row.Fix) { $parts += ((Get-UiText -Text 'How to fix:') + ' ' + $Row.Fix) }
    if ($parts.Count -eq 0) { return (Get-UiText -Text 'Nothing to do.') }
    return ($parts -join "`r`n")
}

function ConvertTo-DriveRow {
    param([Parameter(Mandatory = $true)]$Drive)
    $device = ([string]$Drive.Model).Trim()
    if (-not $device) { $device = [string]$Drive.Bus }
    return [PSCustomObject]@{
        Drive = [string]$Drive.Drive; Label = [string]$Drive.Label; Device = $device; File_system = [string]$Drive.FileSystem
        Size_GB = $Drive.SizeGB; Free_GB = $Drive.FreeGB; Encryption = [string]$Drive.Encryption }
}

function Get-NewDrive {
    # Drives in $Current whose letter is not in $Known (array of 'E:' strings).
    param([string[]]$Known = @(), $Current = @())
    $set = @{}
    foreach ($k in @($Known)) { $set[([string]$k).ToUpperInvariant()] = $true }
    return @(@($Current) | Where-Object { $null -ne $_ -and -not $set.ContainsKey(([string]$_.Drive).ToUpperInvariant()) })
}

function Get-ComplianceDetailModel {
    [CmdletBinding()]
    param($Result, [string]$Subtitle = '')

    $model = @{ Key = 'Endpoint.Compliance'; Title = 'Endpoint compliance'; Subtitle = $Subtitle; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Compliance'; Note = 'Reading the computer...' }); return $model }
    $s = $Result.Score
    $scoreText = if ($null -eq $s.Percent) { 'not available' } else { "$($s.Percent) %" }
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Score'; Note = 'OK counts 1, warning 0.5, critical 0. Unknown and information lines are not scored.'
        Pairs = @(
            @{ Label = 'Compliance score'; Value = $scoreText; Level = $s.Level },
            @{ Label = 'OK'; Value = [string]$s.Ok },
            @{ Label = 'Warnings'; Value = [string]$s.Warning; Level = $(if ($s.Warning -gt 0) { 'WARNING' } else { 'OK' }) },
            @{ Label = 'Critical'; Value = [string]$s.Critical; Level = $(if ($s.Critical -gt 0) { 'CRITICAL' } else { 'OK' }) },
            @{ Label = 'Unknown'; Value = [string]$s.Unknown }) })
    $rows = @(@($Result.Checks) | Where-Object { $null -ne $_ } | ForEach-Object {
        [PSCustomObject]@{ Status = (Get-LevelGlyph -Level $_.Level) + ' ' + (Get-LevelWord -Level $_.Level); Category = $_.Category; Check = $_.Name; Value = $_.Value; Details = $_.Detail; Fix = $_.Remedy } })
    [void]$sections.Add(@{ Heading = 'Checks'; Columns = @('Status', 'Category', 'Check', 'Value', 'Details', 'Fix'); Rows = $rows })
    $prows = @(@($Result.Policy) | Where-Object { $null -ne $_ } | ForEach-Object {
        [PSCustomObject]@{ Status = (Get-LevelGlyph -Level $_.Level) + ' ' + (Get-LevelWord -Level $_.Level); Check = $_.Name; Value = $_.Value; Details = $_.Detail; Fix = $_.Remedy } })
    if ($prows.Count -gt 0) { [void]$sections.Add(@{ Heading = 'Device policy'; Columns = @('Status', 'Check', 'Value', 'Details', 'Fix'); Rows = $prows }) }
    $model.Sections = @($sections)
    return $model
}

function Get-PolicyDetailModel {
    param($Policy, [string]$Subtitle = '')
    $prows = @(@($Policy) | Where-Object { $null -ne $_ } | ForEach-Object {
        [PSCustomObject]@{ Status = (Get-LevelGlyph -Level $_.Level) + ' ' + (Get-LevelWord -Level $_.Level); Check = $_.Name; Value = $_.Value; Details = $_.Detail; Fix = $_.Remedy } })
    return @{ Key = 'Endpoint.Policy'; Title = 'Device and AutoRun policy'; Subtitle = $Subtitle; CanRefresh = $false
        Sections = @(@{ Heading = 'Policy'; Columns = @('Status', 'Check', 'Value', 'Details', 'Fix'); Rows = $prows }) }
}

function Get-HistoryDetailModel {
    param($Result, [string]$Subtitle = '')
    $model = @{ Key = 'Endpoint.UsbHistory'; Title = 'USB history'; Subtitle = $Subtitle; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'USB history'; Note = 'Reading the registry...' }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'USB history'; Note = "Could not read the USB history: $(@($Result.Errors) -join '; ')" }); return $model }
    $rows = @(@($Result.Output) | Where-Object { $null -ne $_ })
    if ($rows.Count -eq 0) { $model.Sections = @(@{ Heading = 'USB history'; Note = 'No USB storage device has been recorded on this computer.' }); return $model }
    $model.Sections = @(@{ Heading = "$($rows.Count) device(s)"; Columns = @('Device', 'Vendor', 'Product', 'Serial', 'First_connected', 'Last_connected', 'Last_removed'); Rows = $rows })
    return $model
}

function Get-ScanDetailModel {
    <#
    .SYNOPSIS
        Result of a drive scan (Media, Defender, Verdict, DefenderRequested) -> detail model.
    #>
    [CmdletBinding()]
    param($Scan, [string]$Drive = '', [string]$Subtitle = '')

    $model = @{ Key = "Endpoint.Scan.$Drive"; Title = "USB drive scan $Drive".Trim(); Subtitle = $Subtitle; CanRefresh = $false; Sections = @() }
    if ($null -eq $Scan) { $model.Sections = @(@{ Heading = 'Scan'; Note = 'Scanning... a Defender scan of a large drive can take several minutes.' }); return $model }

    $m = $Scan.Media
    $d = $Scan.Defender
    $v = $Scan.Verdict
    $defenderText = if ($null -eq $d) { if ($Scan.DefenderRequested) { 'not run' } else { 'not requested' } }
                    elseif ($d.Ran) { "ran in $($d.Seconds) s - $(@($d.Detections).Count) detection(s)" }
                    else { "not run - $($d.Error)" }
    $defenderLevel = ''
    if ($null -ne $d) { if ($d.Ran) { $defenderLevel = if (@($d.Detections).Count -gt 0) { 'CRITICAL' } else { 'OK' } } else { $defenderLevel = 'WARNING' } }
    $pairs = @(
        @{ Label = 'Verdict'; Value = [string]$v.Text; Level = [string]$v.Level },
        @{ Label = 'Windows Defender'; Value = $defenderText; Level = $defenderLevel },
        @{ Label = 'Files checked'; Value = $(if ($m.Truncated) { "$($m.FilesChecked) (limit reached - the rest was not checked)" } else { [string]$m.FilesChecked }); Level = $(if ($m.Truncated) { 'WARNING' } else { '' }) },
        @{ Label = 'Findings'; Value = [string]@($m.Findings).Count })
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Result'; Note = 'A clean result is a control, not a guarantee. A drive that pretends to be a keyboard (BadUSB) is invisible to any file scan.'; Pairs = $pairs })
    if ($null -ne $d -and @($d.Detections).Count -gt 0) {
        [void]$sections.Add(@{ Heading = 'Defender detections'; Columns = @('Threat', 'Resource', 'Detected', 'Action_taken'); Rows = @($d.Detections) })
    }
    if (@($m.Findings).Count -gt 0) {
        [void]$sections.Add(@{ Heading = 'File findings'; Columns = @('Level', 'Rule', 'File', 'Size_KB', 'Hidden', 'Detail', 'SHA256'); Rows = @($m.Findings) })
    }
    $model.Sections = @($sections)
    return $model
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function Set-EndpointTab {
    param([string]$Tab)
    $s = $Script:Ep
    $map = @{ Compliance = @('tabComplianceButton', 'compliancePanel'); Drives = @('tabDrivesButton', 'drivesPanel'); History = @('tabHistoryButton', 'historyPanel'); Policy = @('tabPolicyButton', 'policyPanel') }
    foreach ($name in $map.Keys) {
        $on = ($name -eq $Tab)
        $s.C[$map[$name][1]].Visibility = if ($on) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $s.C[$map[$name][0]].Style = Get-UiBrush -Key $(if ($on) { 'PrimaryButton' } else { 'GhostButton' })
    }
    $s.Tab = $Tab
    if ($Tab -eq 'History' -and -not $s.HistoryLoaded) { Invoke-EndpointHistory }
}

function Update-EndpointBusy {
    $s = $Script:Ep
    $c = $s.C
    $hasDrive = ($null -ne $c.drivesGrid.SelectedItem)
    $role = $s.Context.Role
    $canScan = (Test-RoleAllows -Role $role -ActionId 'Endpoint.ScanDrive')
    $c.scanButton.IsEnabled = ($hasDrive -and -not $s.ScanRunning -and $canScan)
    $c.filesOnlyButton.IsEnabled = ($hasDrive -and -not $s.ScanRunning -and $canScan)
    $c.updateDefenderButton.IsEnabled = (-not $s.UpdateRunning -and (Test-RoleAllows -Role $role -ActionId 'Endpoint.UpdateDefender'))
}

function Complete-EndpointCompliance {
    param($Result)
    $s = $Script:Ep
    if ($null -eq $s) { return }
    $c = $s.C
    $s.CompliancePending = $false
    $c.refreshButton.IsEnabled = $true
    if (-not $Result.Success) {
        $c.complianceMessage.Text = "Could not read the computer: $(@($Result.Errors) -join '; ')"
        $c.complianceMessage.Visibility = [System.Windows.Visibility]::Visible
        return
    }
    $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $out) { return }
    $s.Result = $out
    $c.complianceMessage.Visibility = [System.Windows.Visibility]::Collapsed
    $score = $out.Score
    $c.scoreText.Text = if ($null -eq $score.Percent) { '-' } else { "$($score.Percent) %" }
    Set-LevelIndicator -Shape $c.scoreShape -Level $score.Level
    $c.scoreCaption.Text = switch ($score.Level) {
        'OK' { Get-UiText -Text 'This computer meets every check.' }
        'WARNING' { Get-UiText -Text 'Some checks need attention.' }
        'CRITICAL' { Get-UiText -Text 'Some checks are critical.' }
        default { Get-UiText -Text 'Not enough readable checks. Run the console as Administrator.' }
    }
    $c.scoreDetail.Text = (Get-UiText -Text '{0} OK, {1} warning(s), {2} critical, {3} unknown' -FormatArgs @($score.Ok, $score.Warning, $score.Critical, $score.Unknown))
    $c.complianceGrid.ItemsSource = ConvertTo-UiDataView -InputObject @(@($out.Checks) | ForEach-Object { ConvertTo-CheckRow -Check $_ }) -Property 'Status', 'Level', 'Category', 'Check', 'Value', 'Details', 'Fix'
    $c.policyGrid.ItemsSource = ConvertTo-UiDataView -InputObject @(@($out.Policy) | ForEach-Object { ConvertTo-CheckRow -Check $_ }) -Property 'Status', 'Level', 'Category', 'Check', 'Value', 'Details', 'Fix'
    $c.checkDetailText.Text = ''
    $c.policyDetailText.Text = ''
    $c.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
}

function Invoke-EndpointCompliance {
    $s = $Script:Ep
    if ($s.CompliancePending) { return }
    $s.CompliancePending = $true
    $s.C.refreshButton.IsEnabled = $false
    $th = @{}
    foreach ($k in 'SignatureWarnDays', 'SignatureCriticalDays', 'QuickScanWarnDays', 'PatchWarnDays', 'PatchCriticalDays', 'CertWarnDays', 'UptimeWarnDays') { $th[$k] = $s.Context.Config.Endpoint[$k] }
    $started = Start-ConsoleTask -Name 'Endpoint.Compliance' -Key 'Endpoint.Compliance' -ArgumentList @($th) -ScriptBlock {
        param($threshold)
        $raw = Get-ComplianceRaw
        $checks = @(ConvertTo-ComplianceCheck -Raw $raw -Threshold $threshold)
        $policy = @(Get-DevicePolicyAssessment -Raw (Get-DevicePolicyRaw))
        [PSCustomObject]@{ Checks = $checks; Policy = $policy; Score = (Get-ComplianceScore -Check ($checks + $policy)) }
    } -OnComplete { param($result, $state) Complete-EndpointCompliance -Result $result }
    if (-not $started) { $s.CompliancePending = $false; $s.C.refreshButton.IsEnabled = $true }
}

function Show-EndpointDrives {
    param($Drives)
    $s = $Script:Ep
    $s.Drives = @($Drives)
    $s.C.drivesGrid.ItemsSource = ConvertTo-UiDataView -InputObject @(@($Drives) | ForEach-Object { ConvertTo-DriveRow -Drive $_ }) -Property 'Drive', 'Label', 'Device', 'File_system', 'Size_GB', 'Free_GB', 'Encryption'
    if (@($Drives).Count -eq 0) {
        $s.C.drivesMessage.Text = Get-UiText -Text 'No USB drive is plugged in.'
        $s.C.drivesMessage.Visibility = [System.Windows.Visibility]::Visible
    }
    else { $s.C.drivesMessage.Visibility = [System.Windows.Visibility]::Collapsed }
    Update-EndpointBusy
}

function Complete-EndpointDrives {
    param($Result, $State)
    $s = $Script:Ep
    if ($null -eq $s) { return }
    $s.DrivesPending = $false
    if (-not $Result.Success) {
        if (-not $State.Quiet) { $s.C.drivesStatus.Text = "Could not list the drives: $(@($Result.Errors) -join '; ')" }
        return
    }
    $drives = @($Result.Output | Where-Object { $null -ne $_ })
    $fresh = @()
    if ($s.Known.Count -gt 0 -or $s.KnownReady) { $fresh = @(Get-NewDrive -Known @($s.Known) -Current $drives) }
    $s.Known = @($drives | ForEach-Object { [string]$_.Drive })
    $s.KnownReady = $true
    # Redraw only when the drives changed: the watch timer must not clear the user's selection every few seconds.
    $sig = (@($drives | ForEach-Object { "$($_.Drive)|$($_.Label)|$($_.SizeGB)|$($_.Encryption)" }) -join ';')
    if ($sig -ne $s.DrivesSig) {
        $s.DrivesSig = $sig
        Write-ToolkitLog -Message ("Removable drives: $($drives.Count) (" + (@($drives | ForEach-Object { $_.Drive }) -join ', ') + ')') -Level INFO -Module GUI
    }
    if (-not $s.ScanRunning -and ($sig -ne $s.ShownSig -or -not $State.Quiet)) { $s.ShownSig = $sig; Show-EndpointDrives -Drives $drives }
    if ($fresh.Count -gt 0) {
        $names = (@($fresh | ForEach-Object { ($_.Drive + ' ' + $_.Label).Trim() }) -join ', ')
        $s.C.usbBannerText.Text = (Get-UiText -Text 'New USB drive detected: {0}. Open "USB drives" and scan it before you use it.' -FormatArgs @($names))
        $s.C.usbBanner.Visibility = [System.Windows.Visibility]::Visible
        Write-ToolkitLog -Message "USB drive plugged in: $names" -Level INFO -Module GUI
    }
    elseif ($drives.Count -eq 0) { $s.C.usbBanner.Visibility = [System.Windows.Visibility]::Collapsed }
}

function Invoke-EndpointDrives {
    param([switch]$Quiet)
    $s = $Script:Ep
    if ($s.DrivesPending) { return }
    $s.DrivesPending = $true
    $started = Start-ConsoleTask -Name 'Endpoint.Drives' -Key $(if ($Quiet) { 'Endpoint.Drives.Watch' } else { 'Endpoint.Drives' }) -State @{ Quiet = [bool]$Quiet } -ScriptBlock {
        $found = @(Get-RemovableDrive)
        foreach ($d in $found) { Add-Member -InputObject $d -NotePropertyName Encryption -NotePropertyValue (Get-DriveEncryption -Drive $d.Drive) -Force }
        $found
    } -OnComplete { param($result, $state) Complete-EndpointDrives -Result $result -State $state }
    if (-not $started) { $s.DrivesPending = $false }
}

function Complete-EndpointHistory {
    param($Result)
    $s = $Script:Ep
    if ($null -eq $s) { return }
    $s.HistoryPending = $false
    $s.HistoryResult = $Result
    $c = $s.C
    if (-not $Result.Success) {
        $c.historyMessage.Text = "Could not read the USB history: $(@($Result.Errors) -join '; ')"
        $c.historyMessage.Visibility = [System.Windows.Visibility]::Visible
        return
    }
    $s.HistoryLoaded = $true
    $rows = @($Result.Output | Where-Object { $null -ne $_ })
    $c.historyGrid.ItemsSource = ConvertTo-UiDataView -InputObject $rows -Property 'Device', 'Serial', 'First_connected', 'Last_connected', 'Last_removed'
    $c.historyMessage.Text = if ($rows.Count -eq 0) { Get-UiText -Text 'No USB storage device has been recorded on this computer.' } else { '' }
    $c.historyMessage.Visibility = if ($rows.Count -eq 0) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
}

function Invoke-EndpointHistory {
    $s = $Script:Ep
    if ($s.HistoryPending) { return }
    $s.HistoryPending = $true
    $started = Start-ConsoleTask -Name 'Endpoint.History' -Key 'Endpoint.History' -ScriptBlock { Get-UsbHistory } -OnComplete { param($result, $state) Complete-EndpointHistory -Result $result }
    if (-not $started) { $s.HistoryPending = $false }
}

function Complete-EndpointScan {
    param($Result, $State)
    $s = $Script:Ep
    if ($null -eq $s) { return }
    $s.ScanRunning = $false
    $drive = [string]$State.Drive
    $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if (-not $Result.Success -or $null -eq $out) {
        $err = (@($Result.Errors) -join '; ')
        [void](Write-ActionAudit -Action 'Endpoint.ScanDrive' -Target $State.Target -Detail $err.Substring(0, [Math]::Min(200, $err.Length)) -Result 'FAILED')
        $s.C.drivesStatus.Text = "Scan of $drive failed: $err"
        Update-DetailWindow -Model (Get-ScanDetailModel -Scan ([PSCustomObject]@{ Media = [PSCustomObject]@{ Truncated = $false; FilesChecked = 0; Findings = @() }
            Defender = $null; DefenderRequested = $State.Defender; Verdict = @{ Level = 'WARNING'; Text = "The scan failed: $err" } }) -Drive $drive -Subtitle $s.Context.ComputerName)
        Update-EndpointBusy
        return
    }
    $out | Add-Member -NotePropertyName DefenderRequested -NotePropertyValue ([bool]$State.Defender) -Force
    $detail = "$($out.Verdict.Level); $(@($out.Media.Findings).Count) finding(s); Defender: " + $(if ($null -eq $out.Defender) { 'not run' } elseif ($out.Defender.Ran) { "$(@($out.Defender.Detections).Count) detection(s)" } else { 'failed' })
    [void](Write-ActionAudit -Action 'Endpoint.ScanDrive' -Target $State.Target -Detail $detail -Result 'SUCCESS')
    $s.C.drivesStatus.Text = "$drive - $($out.Verdict.Text)"
    Update-DetailWindow -Model (Get-ScanDetailModel -Scan $out -Drive $drive -Subtitle $s.Context.ComputerName)
    Update-EndpointBusy
}

function Invoke-EndpointScan {
    param([bool]$UseDefender)
    $s = $Script:Ep
    $item = $s.C.drivesGrid.SelectedItem
    if ($s.ScanRunning -or $null -eq $item) { return }
    $drive = [string]$item['Drive']
    $row = @($s.Drives | Where-Object { [string]$_.Drive -eq $drive }) | Select-Object -First 1
    $target = if ($row -and $row.Model) { "$drive ($($row.Model))" } else { $drive }

    $gate = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'Endpoint.ScanDrive'
    if (-not $gate.Allowed) {
        $s.C.drivesStatus.Text = $gate.DenyText
        [void](Write-ActionAudit -Action 'Endpoint.ScanDrive' -Target $target -Detail 'refused by role' -Result 'DENIED')
        return
    }
    if ($UseDefender -and $gate.Simulate) {
        $UseDefender = $false
        $s.C.drivesStatus.Text = 'SIMULATION - Defender is not called (it could quarantine files); only the read-only file check runs.'
    }
    if (-not (Write-ActionAudit -Action 'Endpoint.ScanDrive' -Target $target -Detail $(if ($UseDefender) { 'Defender + file check' } else { 'file check only' }) -Result 'STARTED' -Simulated:$gate.Simulate)) {
        $s.C.drivesStatus.Text = 'Not scanned: the audit chain could not be written (see Logs\toolkit.log).'
        return
    }

    $s.ScanRunning = $true
    Update-EndpointBusy
    $cfg = $s.Context.Config.Endpoint
    if (-not $gate.Simulate) { $s.C.drivesStatus.Text = "Scanning $drive ..." }
    Show-DetailWindow -Model (Get-ScanDetailModel -Scan $null -Drive $drive -Subtitle $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
    Write-ToolkitLog -Message "USB scan requested from the GUI: $target (Defender=$UseDefender)" -Level INFO -Module GUI
    $started = Start-ConsoleTask -Name "Endpoint.Scan.$drive" -Key 'Endpoint.Scan' -State @{ Drive = $drive; Target = $target; Defender = $UseDefender } `
        -ArgumentList @($drive, [int]$cfg.ScanMaxFiles, [int]$cfg.ScanHashMaxMB, $UseDefender) -ScriptBlock {
            param($d, $max, $hashMB, $useDefender)
            # Re-check in the runspace that the path is a plugged-in USB drive: a scan can never target C:\ or a folder.
            $allowed = @(Get-RemovableDrive | ForEach-Object { $_.Drive })
            $path = Resolve-ScanPath -Path $d -AllowedLetters $allowed
            if (-not $path) { throw "Refused: $d is not a removable drive that is plugged in." }
            $media = Invoke-RemovableMediaCheck -Path $path -MaxFiles $max -HashMaxMB $hashMB
            $def = $null
            if ($useDefender) { $def = Invoke-DefenderScan -Path $path }
            $detections = @(); if ($null -ne $def) { $detections = @($def.Detections) }
            $ran = ($null -ne $def -and $def.Ran)
            [PSCustomObject]@{ Media = $media; Defender = $def; Verdict = (Get-ScanVerdict -Findings $media.Findings -Detections $detections -DefenderRan $ran) }
        } -OnComplete { param($result, $state) Complete-EndpointScan -Result $result -State $state }
    if (-not $started) { $s.ScanRunning = $false; Update-EndpointBusy }
}

function Complete-EndpointUpdate {
    param($Result)
    $s = $Script:Ep
    if ($null -eq $s) { return }
    $s.UpdateRunning = $false
    $err = (@($Result.Errors) -join '; ')
    [void](Write-ActionAudit -Action 'Endpoint.UpdateDefender' -Target $s.Context.ComputerName -Detail $err.Substring(0, [Math]::Min(200, $err.Length)) -Result $(if ($Result.Success) { 'SUCCESS' } else { 'FAILED' }))
    $s.C.complianceStatus.Text = if ($Result.Success) { Get-UiText -Text 'Virus definitions updated.' } else { "Could not update the definitions: $err" }
    Update-EndpointBusy
    if ($Result.Success) { Invoke-EndpointCompliance }
}

function Invoke-EndpointUpdate {
    $s = $Script:Ep
    if ($s.UpdateRunning) { return }
    $gate = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'Endpoint.UpdateDefender'
    if (-not $gate.Allowed) {
        $s.C.complianceStatus.Text = $gate.DenyText
        [void](Write-ActionAudit -Action 'Endpoint.UpdateDefender' -Target $s.Context.ComputerName -Detail 'refused by role' -Result 'DENIED')
        return
    }
    if ($gate.Simulate) {
        [void](Write-ActionAudit -Action 'Endpoint.UpdateDefender' -Target $s.Context.ComputerName -Detail 'simulation' -Result 'SIMULATED' -Simulated)
        $s.C.complianceStatus.Text = 'SIMULATION - nothing was changed: the definitions would have been updated.'
        return
    }
    if (-not (Write-ActionAudit -Action 'Endpoint.UpdateDefender' -Target $s.Context.ComputerName -Result 'STARTED')) {
        $s.C.complianceStatus.Text = 'Not updated: the audit chain could not be written (see Logs\toolkit.log).'
        return
    }
    $s.UpdateRunning = $true
    $s.C.complianceStatus.Text = Get-UiText -Text 'Updating the virus definitions...'
    Update-EndpointBusy
    $started = Start-ConsoleTask -Name 'Endpoint.UpdateDefender' -Key 'Endpoint.UpdateDefender' -ScriptBlock { Update-DefenderSignatures } -OnComplete { param($result, $state) Complete-EndpointUpdate -Result $result }
    if (-not $started) { $s.UpdateRunning = $false; Update-EndpointBusy }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-EndpointPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'EndpointPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'refreshButton',
               'tabComplianceButton', 'tabDrivesButton', 'tabHistoryButton', 'tabPolicyButton',
               'compliancePanel', 'drivesPanel', 'historyPanel', 'policyPanel',
               'scoreShape', 'scoreText', 'scoreCaption', 'scoreDetail', 'complianceMessage', 'complianceGrid', 'checkDetailText',
               'complianceDetailsButton', 'updateDefenderButton', 'complianceStatus',
               'usbBanner', 'usbBannerText', 'usbNote', 'drivesMessage', 'drivesGrid', 'scanButton', 'filesOnlyButton', 'drivesRefreshButton', 'drivesStatus',
               'historyMessage', 'historyGrid', 'historyDetailsButton', 'historyRefreshButton',
               'policyGrid', 'policyDetailText', 'policyDetailsButton')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:Ep = @{
        Context = $Context; View = $view; C = $controls; Tab = 'Compliance'
        Result = $null; Drives = @(); DrivesSig = $null; ShownSig = $null; Known = @(); KnownReady = $false; HistoryResult = $null; HistoryLoaded = $false
        CompliancePending = $false; DrivesPending = $false; HistoryPending = $false; ScanRunning = $false; UpdateRunning = $false
        Timer = $null; Loaded = $false
    }

    $controls.subtitleText.Text = "$($Context.ComputerName) - " + (Get-UiText -Text 'this computer only')
    $controls.usbNote.Text = Get-UiText -Text 'Select a drive, then scan it. Windows Defender does the virus scan; the file check looks for programs disguised as documents, autorun files, hidden programs and dangerous shortcuts. Nothing on the drive is ever opened or run by the console.'

    $interval = [int]$Context.Config.Endpoint.UsbWatchSeconds
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds($interval)
    $timer.Add_Tick({ try { Invoke-EndpointDrives -Quiet } catch { Write-ToolkitLog -Message "USB watch failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $Script:Ep.Timer = $timer

    foreach ($pair in @(@('tabComplianceButton', 'Compliance'), @('tabDrivesButton', 'Drives'), @('tabHistoryButton', 'History'), @('tabPolicyButton', 'Policy'))) {
        $controls[$pair[0]].Tag = $pair[1]
        $controls[$pair[0]].Add_Click({ param($sender, $e) try { Set-EndpointTab -Tab $sender.Tag } catch { Write-ToolkitLog -Message "Tab switch failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    }
    $controls.refreshButton.Add_Click({ try { Invoke-EndpointCompliance; Invoke-EndpointDrives; if ($Script:Ep.HistoryLoaded) { Invoke-EndpointHistory } } catch { Write-ToolkitLog -Message "Endpoint refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.drivesRefreshButton.Add_Click({ try { Invoke-EndpointDrives } catch { Write-ToolkitLog -Message "Drive refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.historyRefreshButton.Add_Click({ try { Invoke-EndpointHistory } catch { Write-ToolkitLog -Message "History refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.drivesGrid.Add_SelectionChanged({ try { Update-EndpointBusy } catch { } })
    $controls.complianceGrid.Add_SelectionChanged({ try { $Script:Ep.C.checkDetailText.Text = Get-CheckExplanation -Row $Script:Ep.C.complianceGrid.SelectedItem } catch { } })
    $controls.policyGrid.Add_SelectionChanged({ try { $Script:Ep.C.policyDetailText.Text = Get-CheckExplanation -Row $Script:Ep.C.policyGrid.SelectedItem } catch { } })
    $controls.scanButton.Add_Click({ try { Invoke-EndpointScan -UseDefender $true } catch { Write-ToolkitLog -Message "USB scan failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.filesOnlyButton.Add_Click({ try { Invoke-EndpointScan -UseDefender $false } catch { Write-ToolkitLog -Message "USB check failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.updateDefenderButton.Add_Click({ try { Invoke-EndpointUpdate } catch { Write-ToolkitLog -Message "Defender update failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.complianceDetailsButton.Add_Click({
        try {
            $s = $Script:Ep
            Show-DetailWindow -Model (Get-ComplianceDetailModel -Result $s.Result -Subtitle $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
        } catch { Write-ToolkitLog -Message "Compliance details failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.policyDetailsButton.Add_Click({
        try {
            $s = $Script:Ep
            $policy = if ($null -ne $s.Result) { $s.Result.Policy } else { @() }
            Show-DetailWindow -Model (Get-PolicyDetailModel -Policy $policy -Subtitle $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
        } catch { Write-ToolkitLog -Message "Policy details failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })
    $controls.historyDetailsButton.Add_Click({
        try {
            $s = $Script:Ep
            Show-DetailWindow -Model (Get-HistoryDetailModel -Result $s.HistoryResult -Subtitle $s.Context.ComputerName) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
        } catch { Write-ToolkitLog -Message "History details failed: $($_.Exception.Message)" -Level ERROR -Module GUI }
    })

    return [PSCustomObject]@{
        Id     = 'Endpoint'
        View   = $view
        OnShow = {
            $s = $Script:Ep
            Update-EndpointBusy
            if (-not $s.Loaded) { $s.Loaded = $true; Invoke-EndpointCompliance }
            Invoke-EndpointDrives -Quiet
            if ([bool]$s.Context.Config.Endpoint.UsbWatch) { $s.Timer.Start() }
        }
        OnHide = { $Script:Ep.Timer.Stop() }
    }
}

Export-ModuleMember -Function New-EndpointPage, Get-LevelGlyph, Get-LevelWord, ConvertTo-CheckRow, Get-CheckExplanation, ConvertTo-DriveRow, Get-NewDrive,
    Get-ComplianceDetailModel, Get-PolicyDetailModel, Get-HistoryDetailModel, Get-ScanDetailModel
