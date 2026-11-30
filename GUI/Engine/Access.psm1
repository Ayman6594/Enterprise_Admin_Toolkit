<#
.SYNOPSIS
    Roles, action gating and the justification dialog of the Operations Console.

.DESCRIPTION
    Three roles, from Windows group membership (see the Access section of config.psd1):

        Viewer    reads everything, changes nothing
        Operator  low-risk changes: flush DNS, restart a service, unlock or enable an account
        Admin     everything else: disable or reset accounts, group changes, new users, settings

    Every write action has an id in Get-ActionCatalog. A page asks Get-ActionGate before it
    does anything: the gate says whether the role allows it, whether Simulation mode is on
    (record only, change nothing) and whether a written justification is required.

    This is a guard rail, not a security boundary: the console cannot grant rights the
    Windows account does not already have, and a local admin can edit Config\. Use NTFS
    permissions on Config\ and AD delegation for real enforcement.
#>

$Script:RoleRank = @{ Viewer = 1; Operator = 2; Admin = 3 }

function Get-ActionCatalog {
    # Id -> minimum role, label, and whether the action is "sensitive" (justification required).
    return @{
        'Network.Flush'       = @{ Role = 'Operator'; Label = 'Flush DNS cache';          Sensitive = $false }
        'Network.Renew'       = @{ Role = 'Operator'; Label = 'Release / renew IP';       Sensitive = $false }
        'Network.Winsock'     = @{ Role = 'Admin';    Label = 'Reset Winsock';            Sensitive = $false }
        'Network.Tcpip'       = @{ Role = 'Admin';    Label = 'Reset TCP/IP stack';       Sensitive = $false }
        'System.RestartService' = @{ Role = 'Operator'; Label = 'Restart a service';      Sensitive = $false }
        'AD.unlock'           = @{ Role = 'Operator'; Label = 'Unlock account';           Sensitive = $false }
        'AD.enable'           = @{ Role = 'Operator'; Label = 'Enable account';           Sensitive = $false }
        'AD.disable'          = @{ Role = 'Admin';    Label = 'Disable account';          Sensitive = $true }
        'AD.reset'            = @{ Role = 'Admin';    Label = 'Reset password';           Sensitive = $true }
        'AD.addgroup'         = @{ Role = 'Admin';    Label = 'Add to group';             Sensitive = $true }
        'AD.removegroup'      = @{ Role = 'Admin';    Label = 'Remove from group';        Sensitive = $true }
        'AD.create'           = @{ Role = 'Admin';    Label = 'Create user';              Sensitive = $true }
        'Monitoring.EditHosts' = @{ Role = 'Operator'; Label = 'Change the watch list';   Sensitive = $false }
        'Endpoint.ScanDrive'  = @{ Role = 'Operator'; Label = 'Scan a USB drive';        Sensitive = $false }
        'Endpoint.UpdateDefender' = @{ Role = 'Operator'; Label = 'Update Defender definitions'; Sensitive = $false }
        'Settings.Edit'       = @{ Role = 'Admin';    Label = 'Change console settings';  Sensitive = $false }
    }
}

function Test-GroupMatch {
    # 'CORP\Helpdesk' matches 'CORP\Helpdesk' and 'Helpdesk'; a bare configured name matches any domain.
    param([string]$Group, [string]$Configured)
    $g = $Group.Trim(); $c = $Configured.Trim()
    if ($g.Length -eq 0 -or $c.Length -eq 0) { return $false }
    if ($g -ieq $c) { return $true }
    if ($c -notmatch '\\') { return (($g -replace '^.*\\', '') -ieq $c) }
    return $false
}

function Resolve-ConsoleRole {
    <#
    .SYNOPSIS
        Highest role whose group list contains one of the user's groups. Returns Role and Source (shown in the UI).
    #>
    [CmdletBinding()]
    param([string[]]$GroupName = @(), [Parameter(Mandatory = $true)]$Access)

    $lists = @(
        @{ Role = 'Admin';    Groups = @($Access.AdminGroups) },
        @{ Role = 'Operator'; Groups = @($Access.OperatorGroups) },
        @{ Role = 'Viewer';   Groups = @($Access.ViewerGroups) }
    )
    $configured = @($lists | ForEach-Object { $_.Groups } | Where-Object { $_ })
    if ($configured.Count -eq 0) {
        return @{ Role = [string]$Access.DefaultRole; Source = "default role - no group mapping configured" }
    }
    foreach ($entry in $lists) {            # highest first
        foreach ($configuredGroup in @($entry.Groups | Where-Object { $_ })) {
            foreach ($g in @($GroupName)) {
                if (Test-GroupMatch -Group $g -Configured $configuredGroup) {
                    return @{ Role = $entry.Role; Source = "member of $configuredGroup" }
                }
            }
        }
    }
    return @{ Role = [string]$Access.NoMatchRole; Source = 'not in any configured group' }
}

function Get-CurrentGroupName {
    # Names of the groups in the current Windows token (domain and local). Windows only; empty elsewhere.
    $names = New-Object System.Collections.Generic.List[string]
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        foreach ($sid in $identity.Groups) {
            try { $names.Add($sid.Translate([System.Security.Principal.NTAccount]).Value) } catch { }   # orphaned SIDs cannot be translated
        }
    }
    catch { }
    return @($names)
}

function Test-RoleAllows {
    param([string]$Role, [string]$ActionId)
    $catalog = Get-ActionCatalog
    if (-not $catalog.ContainsKey($ActionId)) { return $false }          # unknown action: refuse
    if (-not $Script:RoleRank.ContainsKey($Role)) { return $false }
    return ($Script:RoleRank[$Role] -ge $Script:RoleRank[$catalog[$ActionId].Role])
}

function Get-ActionGate {
    <#
    .SYNOPSIS
        One decision for one action: Allowed, DenyText, Simulate, NeedReason, Label.
    #>
    [CmdletBinding()]
    param([string]$Role, $Safety, [Parameter(Mandatory = $true)][string]$ActionId)

    $catalog = Get-ActionCatalog
    $gate = @{ Allowed = $false; DenyText = ''; Simulate = $false; NeedReason = $false; Label = $ActionId; RequiredRole = '' }
    if (-not $catalog.ContainsKey($ActionId)) { $gate.DenyText = "Unknown action '$ActionId' - refused."; return $gate }

    $def = $catalog[$ActionId]
    $gate.Label = $def.Label
    $gate.RequiredRole = $def.Role
    if (-not (Test-RoleAllows -Role $Role -ActionId $ActionId)) {
        $gate.DenyText = "Your role ($Role) does not allow '$($def.Label)'. It needs the $($def.Role) role."
        return $gate
    }
    $gate.Allowed = $true
    $gate.Simulate = [bool]$Safety.SimulationMode
    $gate.NeedReason = ([bool]$Safety.RequireReason) -and [bool]$def.Sensitive
    return $gate
}

function ConvertTo-ReasonText {
    # Justification: 5-200 printable characters. Returns the trimmed text or $null.
    param([string]$Text)
    $t = ([string]$Text).Trim()
    if ($t.Length -lt 5 -or $t.Length -gt 200) { return $null }
    if ($t -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') { return $null }
    return ([regex]::Replace($t, '\s+', ' '))
}

function Read-ActionReason {
    # Modal dialog asking why. Returns the validated text, or $null when cancelled.
    param($Owner, [string]$GuiRoot, [string]$ActionLabel, [string]$Target)

    $window = Import-XamlFile -Path ([System.IO.Path]::Combine($GuiRoot, 'Views', 'ReasonDialog.xaml'))
    [void]$window.Resources.MergedDictionaries.Add((Import-ConsoleTheme -GuiRoot $GuiRoot))
    if ($Owner) { $window.Owner = $Owner }

    $c = @{}
    foreach ($name in 'dialogTitle', 'dialogHint', 'reasonBox', 'dialogError', 'cancelButton', 'okButton') { $c[$name] = Find-UiElement -Root $window -Name $name }
    $c.dialogTitle.Text = "$ActionLabel - $Target"
    $c.dialogHint.Text = 'Why is this change needed? (ticket number or a short sentence, 5 to 200 characters). It is written to the audit chain.'
    $Script:ReasonDialog = @{ Result = $null; C = $c; Window = $window }

    $c.cancelButton.Add_Click({ $Script:ReasonDialog.Window.Close() })
    $c.okButton.Add_Click({
        $d = $Script:ReasonDialog
        $text = ConvertTo-ReasonText -Text $d.C.reasonBox.Text
        if ($null -eq $text) { $d.C.dialogError.Text = 'Enter 5 to 200 characters.'; $d.C.dialogError.Visibility = [System.Windows.Visibility]::Visible; return }
        $d.Result = $text
        $d.Window.Close()
    })
    $window.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Escape') { $sender.Close() } })
    $window.Add_SourceInitialized({ param($sender, $e) Set-DarkTitleBar -Window $sender })
    $window.Add_ContentRendered({ $Script:ReasonDialog.C.reasonBox.Focus() | Out-Null })

    [void]$window.ShowDialog()
    $result = $Script:ReasonDialog.Result
    $Script:ReasonDialog = $null
    return $result
}

function Write-ActionAudit {
    # Returns $true when the entry was written. A caller that gets $false for STARTED must not run the change.
    [CmdletBinding()]
    param([string]$Action, [string]$Target = '', [string]$Detail = '', [string]$Result = 'STARTED', [switch]$Simulated)
    try {
        [void](Write-AuditEntry -Action $Action -Target $Target -Detail $Detail -Result $Result -Simulated:$Simulated)
        return $true
    }
    catch {
        Write-ToolkitLog -Message "Audit chain write failed for '$Action': $($_.Exception.Message)" -Level ERROR -Module GUI
        return $false
    }
}

Export-ModuleMember -Function Get-ActionCatalog, Test-GroupMatch, Resolve-ConsoleRole, Get-CurrentGroupName, Test-RoleAllows, Get-ActionGate, ConvertTo-ReasonText, Read-ActionReason, Write-ActionAudit
