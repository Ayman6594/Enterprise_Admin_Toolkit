<#
.SYNOPSIS
    Active Directory page of the Operations Console (v5.0, phase 2).

.DESCRIPTION
    Search and list user accounts, see their state and groups, and run the account
    actions of the toolkit (unlock, enable, disable, reset password, add/remove from a
    group, create a user). It calls the existing ADTools functions in the background and
    only decides how to display and guard them.

    Safety rules of this page:
      - every write asks for a confirmation that names the account (default answer: No);
      - a few actions are refused outright (krbtgt, disabling your own account or the
        built-in Administrator) and privileged groups get an extra warning;
      - passwords are typed in a secure box, travel as a SecureString and are never logged;
      - actions run as the Windows account that started the console, so Active Directory
        itself decides what is allowed.
#>

$Script:Ad = $null
$Script:PwDialog = $null

# ---------------------------------------------------------------------------
# Pure logic (no WPF) - covered by Tests\Test-ConsoleLogic.ps1
# ---------------------------------------------------------------------------

function Test-AdSamName {
    # sAMAccountName: at most 20 characters, no spaces or special characters.
    param([string]$Value)
    return (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Trim() -match '^[A-Za-z0-9\._\-]{1,20}$')
}

function Test-AdPersonName {
    param([string]$Value)
    return (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Trim() -match '^[\p{L}][\p{L}\.\-'' ]{0,63}$')
}

function Test-AdGroupName {
    param([string]$Value)
    return (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Trim() -match '^[\w\.\-\$ ]{1,64}$')
}

function Test-AdSearchText {
    param([string]$Value)
    return (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Trim() -match '^[\w\.\-@'' ]{1,64}$')
}

function Test-AdOuPath {
    # Optional. A plain distinguished name: OU=...,DC=...,DC=...
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $true }
    return ($Value.Trim() -match '^(?:(?:OU|CN)=[^,=]+,)*(?:DC=[^,=]+)(?:,DC=[^,=]+)*$')
}

function Test-AdNoController {
    # RSAT is installed but there is no domain controller to talk to.
    param([string]$Text)
    return ([string]$Text -match 'Unable to find a default server|Cannot contact|server is not operational|no domain controller|ADWS')
}

function Test-PrivilegedGroup {
    param([string]$Name)
    $pattern = '^(Domain Admins|Enterprise Admins|Schema Admins|Administrators|Account Operators|Backup Operators|Server Operators|DnsAdmins|Group Policy Creator Owners|Admins du domaine|Administrateurs de l.entreprise|Administrateurs du sch.ma|Administrateurs|Op.rateurs de compte|Op.rateurs de sauvegarde|Op.rateurs de serveur)$'
    return ([string]$Name).Trim() -match $pattern
}

function Get-AdActionPolicy {
    <#
    .SYNOPSIS
        Decides whether an action may run (Allowed/Reason) and whether it needs an extra warning.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('unlock', 'enable', 'disable', 'reset', 'addgroup', 'removegroup', 'create')][string]$Action,
        [string]$Account = '',
        [string]$Group = '',
        [string]$CurrentUser = ''
    )

    $p = @{ Allowed = $true; Reason = ''; Warning = '' }
    $acct = ([string]$Account).Trim()
    $isBuiltInAdmin = ($acct -match '^(Administrator|Administrateur)$')

    if ($acct -ieq 'krbtgt') {
        $p.Allowed = $false
        $p.Reason = 'krbtgt is the Kerberos ticket account. It has its own documented reset procedure and must never be changed from here.'
        return $p
    }
    if ($Action -eq 'disable') {
        if ($CurrentUser -and $acct -ieq $CurrentUser) {
            $p.Allowed = $false
            $p.Reason = 'This is the account you are signed in with: disabling it would lock you out.'
            return $p
        }
        if ($isBuiltInAdmin) {
            $p.Allowed = $false
            $p.Reason = 'Disabling the built-in Administrator account can lock everyone out of the domain. Do it deliberately from a console session, not from here.'
            return $p
        }
    }
    if ($Action -eq 'reset' -and $isBuiltInAdmin) {
        $p.Warning = 'This is the built-in Administrator account: its password gives full control of the domain.'
    }
    if ($Action -in 'addgroup', 'removegroup' -and (Test-PrivilegedGroup -Name $Group)) {
        if ($Action -eq 'removegroup' -and $CurrentUser -and $acct -ieq $CurrentUser) {
            $p.Allowed = $false
            $p.Reason = 'You cannot remove your own account from a privileged group from here.'
            return $p
        }
        $p.Warning = "'$Group' is a privileged group. Membership gives wide control over the domain - make sure this change is approved."
    }
    return $p
}

function Get-AdActionDefinition {
    param([string]$Action)
    switch ($Action) {
        'unlock'      { return @{ Label = 'Unlock account';  Script = { param($u) Unlock-ADUserAccount -SamAccountName $u -Confirm:$false } } }
        'enable'      { return @{ Label = 'Enable account';  Script = { param($u) Enable-ADUserAccount -SamAccountName $u -Confirm:$false } } }
        'disable'     { return @{ Label = 'Disable account'; Script = { param($u) Disable-ADUserAccount -SamAccountName $u -Confirm:$false } } }
        'reset'       { return @{ Label = 'Reset password';  Script = { param($u, $pw, $force) Reset-ADUserPassword -SamAccountName $u -NewPassword $pw -ForceChangeAtLogon ([bool]$force) -Confirm:$false } } }
        'addgroup'    { return @{ Label = 'Add to group';    Script = { param($u, $g) Add-ADUserToGroupCustom -SamAccountName $u -GroupName $g -Confirm:$false } } }
        'removegroup' { return @{ Label = 'Remove from group'; Script = { param($u, $g) Remove-ADUserFromGroupCustom -SamAccountName $u -GroupName $g -Confirm:$false } } }
        'create'      { return @{ Label = 'Create user';     Script = { param($given, $sur, $sam, $ou) if ($ou) { New-ADUserAccount -GivenName $given -Surname $sur -SamAccountName $sam -OUPath $ou -Confirm:$false } else { New-ADUserAccount -GivenName $given -Surname $sur -SamAccountName $sam -Confirm:$false } } } }
    }
}

function Get-AdActionConfirmText {
    [CmdletBinding()]
    param([string]$Action, [string]$Account, [string]$Group = '', $Policy)

    $text = switch ($Action) {
        'unlock'      { "Unlock the account '$Account'?" }
        'enable'      { "Enable the account '$Account'?`n`nThe user will be able to sign in again." }
        'disable'     { "Disable the account '$Account'?`n`nThe user will no longer be able to sign in. Sessions that are already open are not ended." }
        'addgroup'    { "Add '$Account' to the group '$Group'?" }
        'removegroup' { "Remove '$Account' from the group '$Group'?`n`nThe user loses every right that comes from that group." }
    }
    if ($Policy -and $Policy.Warning) { $text += "`n`n$($Policy.Warning)" }
    return $text
}

function Get-AdActionResultText {
    [CmdletBinding()]
    param([string]$Action, $Result, [string]$Account = '', [string]$Group = '')

    $def = Get-AdActionDefinition -Action $Action
    if (-not $Result.Success) { return "$($def.Label) failed for '$Account': $($Result.Errors -join '; ')" }
    $out = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $out) {
        $why = if (@($Result.Warnings).Count -gt 0) { @($Result.Warnings) -join ' ' } else { 'The toolkit returned no result.' }
        return "$($def.Label) did not run for '$Account'. $why"
    }
    $text = "$($def.Label): $($out.Status) - '$Account'"
    if ($Group) { $text += " / '$Group'" }
    if ($Action -eq 'reset' -and $out.ChangeAtLogon) { $text += ' (the user must change the password at next logon)' }
    if ($Action -eq 'create') { $text += '. Use "Reset password" to give the user a first password.' }
    return $text
}

function ConvertTo-YesNo {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return '' }
    if ([bool]$Value) { return 'Yes' }
    return 'No'
}

function ConvertTo-AdUserRow {
    <#
    .SYNOPSIS
        Normalises the output of the three list functions into one grid layout.
    #>
    [CmdletBinding()]
    param($Items, [ValidateSet('Search', 'Locked', 'Disabled')][string]$Kind = 'Search')

    return @(@($Items) | Where-Object { $null -ne $_ } | ForEach-Object {
        $enabled = if ($Kind -eq 'Disabled') { 'No' } else { ConvertTo-YesNo -Value $_.Enabled }
        $locked  = if ($Kind -eq 'Locked') { 'Yes' } else { ConvertTo-YesNo -Value $_.LockedOut }
        [PSCustomObject]@{
            Account      = $_.SamAccountName
            Name         = $_.Name
            Enabled      = $enabled
            Locked       = $locked
            Last_logon   = $_.LastLogonDate
            Password_set = $_.PasswordLastSet
            Description  = $_.Description
        }
    })
}

function Get-AdDomainModel {
    # Entry of the domain summary -> sections for the "Domain" card.
    param($Entry)
    switch ($Entry.Status) {
        'Ok' {
            $d = $Entry.Data
            return @(@{ Pairs = @(
                @{ Label = 'Domain'; Value = $d.DomainName },
                @{ Label = 'User accounts'; Value = $d.TotalUsers },
                @{ Label = 'Enabled'; Value = $d.EnabledUsers },
                @{ Label = 'Disabled'; Value = $d.DisabledUsers },
                @{ Label = 'Locked out'; Value = $d.LockedOutUsers; Level = $(if ([int]$d.LockedOutUsers -gt 0) { 'WARNING' } else { 'OK' }) }
            ) })
        }
        'Error'       { return @(@{ Note = "Could not read the domain: $($Entry.Message)" }) }
        'Unavailable' { return @(@{ Note = [string]$Entry.Message }) }
        default       { return @(@{ Note = 'Loading...' }) }
    }
}

function Get-AdUserDetailModel {
    [CmdletBinding()]
    param($Result, [string]$Account = '')

    $model = @{ Key = "AD.User.$Account"; Title = "User - $Account"; Subtitle = 'Active Directory'; CanRefresh = $false; Sections = @() }
    if ($null -eq $Result) { $model.Sections = @(@{ Heading = 'Account'; Note = 'Reading the account...' }); return $model }
    if (-not $Result.Success) { $model.Sections = @(@{ Heading = 'Account'; Note = "Could not read the account: $($Result.Errors -join '; ')" }); return $model }
    $u = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $u) { $model.Sections = @(@{ Heading = 'Account'; Note = 'No data returned.' }); return $model }

    $model.Title = "User - $($u.Name)"
    $sections = New-Object System.Collections.ArrayList
    [void]$sections.Add(@{ Heading = 'Account'; Pairs = @(
        @{ Label = 'Logon name'; Value = $u.SamAccountName },
        @{ Label = 'Display name'; Value = $u.Name },
        @{ Label = 'User principal name'; Value = $u.UserPrincipalName },
        @{ Label = 'Enabled'; Value = (ConvertTo-YesNo -Value $u.Enabled); Level = $(if ($u.Enabled) { 'OK' } else { 'WARNING' }) },
        @{ Label = 'Locked out'; Value = (ConvertTo-YesNo -Value $u.LockedOut); Level = $(if ($u.LockedOut) { 'WARNING' } else { 'OK' }) },
        @{ Label = 'Password last set'; Value = $u.PasswordLastSet },
        @{ Label = 'Password expired'; Value = (ConvertTo-YesNo -Value $u.PasswordExpired); Level = $(if ($u.PasswordExpired) { 'WARNING' } else { 'OK' }) },
        @{ Label = 'Password never expires'; Value = (ConvertTo-YesNo -Value $u.PasswordNeverExpires); Level = $(if ($u.PasswordNeverExpires) { 'WARNING' } else { '' }) },
        @{ Label = 'Last logon'; Value = $u.LastLogonDate },
        @{ Label = 'Created'; Value = $u.Created },
        @{ Label = 'E-mail'; Value = $u.EmailAddress },
        @{ Label = 'Description'; Value = $u.Description },
        @{ Label = 'Location in the directory'; Value = $u.DistinguishedName }
    ) })
    $groups = @($u.Groups | Where-Object { $_ })
    if ($groups.Count -eq 0) { [void]$sections.Add(@{ Heading = 'Groups'; Note = 'Member of no group besides the primary group (Domain Users).' }) }
    else {
        [void]$sections.Add(@{ Heading = "$($groups.Count) group(s)"; Note = 'Privileged groups (Domain Admins, Administrators...) are flagged: they deserve a second look.'
            Columns = @('Group', 'Privileged'); Rows = @($groups | ForEach-Object { [PSCustomObject]@{ Group = $_; Privileged = $(if (Test-PrivilegedGroup -Name $_) { 'Yes' } else { '' }) } }) })
    }
    $model.Sections = @($sections)
    return $model
}

# ---------------------------------------------------------------------------
# View
# ---------------------------------------------------------------------------

function Get-AdSelectedAccount {
    $item = $Script:Ad.C.usersGrid.SelectedItem
    if ($null -eq $item) { return $null }
    return [string]$item['Account']
}

function Update-AdButtons {
    $s = $Script:Ad
    $domainOk = ($s.Domain.Status -eq 'Ok')
    $selected = [bool](Get-AdSelectedAccount)
    $listIdle = $domainOk -and -not $s.ListRunning
    $writeIdle = $domainOk -and -not $s.WriteRunning

    foreach ($name in 'searchButton', 'lockedButton', 'disabledButton') { $s.C[$name].IsEnabled = $listIdle }
    $s.C.detailsButton.IsEnabled = ($domainOk -and $selected)
    $map = @{ unlockButton = 'unlock'; enableButton = 'enable'; disableButton = 'disable'; resetButton = 'reset'; addGroupButton = 'addgroup'; removeGroupButton = 'removegroup' }
    foreach ($name in $map.Keys) { $s.C[$name].IsEnabled = ($writeIdle -and $selected -and (Test-RoleAllows -Role $s.Context.Role -ActionId "AD.$($map[$name])")) }
    $s.C.createButton.IsEnabled = ($writeIdle -and (Test-RoleAllows -Role $s.Context.Role -ActionId 'AD.create'))
}

function Update-AdSelection {
    $s = $Script:Ad
    $item = $s.C.usersGrid.SelectedItem
    $s.C.selectedText.Text = if ($null -eq $item) { 'Select an account in the list to see its details or act on it.' } else { "Selected: $($item['Name']) ($($item['Account']))" }
    Update-AdButtons
}

function Update-AdBanner {
    $s = $Script:Ad
    $c = $s.C
    $entry = $s.Domain
    $c.domainHost.Children.Clear()
    foreach ($section in @(Get-AdDomainModel -Entry $entry)) { Add-DetailSection -Panel $c.domainHost -Section $section }

    if ($entry.Status -eq 'Unavailable' -or $entry.Status -eq 'Error') {
        $c.bannerTitle.Text = if ($entry.Status -eq 'Error') { 'Active Directory returned an error' } else { 'Active Directory is not available from this PC' }
        $c.bannerText.Text = if ($entry.Message -like '*RSAT*') { 'Install RSAT on Windows 10/11 (run as Administrator): Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0 - then restart the console.' }
                             elseif ($entry.Status -eq 'Unavailable') { "$($entry.Message). The ActiveDirectory module is installed, but this PC cannot find a domain controller: it may not be joined to the domain, the VPN may be off, or the DC may be down. Run the console from a domain-joined machine to use this page." }
                             else { [string]$entry.Message }
        $c.bannerCard.Visibility = [System.Windows.Visibility]::Visible
    }
    else { $c.bannerCard.Visibility = [System.Windows.Visibility]::Collapsed }
    Update-AdButtons
}

function Complete-AdSummary {
    param($Result)
    $s = $Script:Ad
    if ($null -eq $s) { return }
    $entry = $s.Domain
    $entry.Updated = Get-Date
    $entry.Message = ''
    $text = $Result.Errors -join '; '

    if (-not $Result.Success -and (Test-AdNoController -Text $text)) { $entry.Status = 'Unavailable'; $entry.Message = 'No domain controller reachable from this PC' }
    elseif (-not $Result.Success) { $entry.Status = 'Error'; $entry.Message = $text }
    else {
        $first = @($Result.Output | Where-Object { $null -ne $_ }) | Select-Object -First 1
        if ($null -eq $first) { $entry.Status = 'Error'; $entry.Message = 'The query returned no data.' } else { $entry.Status = 'Ok'; $entry.Data = $first }
    }
    $s.C.lastRefreshText.Text = (Get-UiText -Text 'Updated') + ' ' + (Get-Date).ToString('HH:mm:ss')
    $s.C.refreshButton.IsEnabled = $true
    Update-AdBanner
}

function Invoke-AdRefresh {
    $s = $Script:Ad
    if ($null -eq $s) { return }
    if (-not $s.Context.ADAvailable) { return }
    $s.C.refreshButton.IsEnabled = $false
    $s.C.lastRefreshText.Text = 'Refreshing...'
    if ($s.Domain.Status -ne 'Ok') { $s.Domain.Status = 'Loading' }
    $started = Start-ConsoleTask -Name 'AD.Summary' -Key 'AD.Summary' -ScriptBlock { Get-ADUserSummary } -Modules @('ActiveDirectory') -OnComplete {
        param($result, $state) Complete-AdSummary -Result $result }
    if (-not $started) { $s.C.refreshButton.IsEnabled = $true }
    Update-AdBanner
}

function Show-AdUsers {
    param($Rows, [string]$Message = '')
    $s = $Script:Ad
    $c = $s.C
    if (@($Rows).Count -eq 0) {
        $c.usersMessage.Text = $Message
        $c.usersMessage.Visibility = [System.Windows.Visibility]::Visible
        $c.usersGrid.Visibility = [System.Windows.Visibility]::Collapsed
        $c.usersGrid.ItemsSource = $null
    }
    else {
        $c.usersGrid.ItemsSource = ConvertTo-UiDataView -InputObject $Rows -Property 'Account', 'Name', 'Enabled', 'Locked', 'Last_logon', 'Password_set', 'Description'
        $c.usersMessage.Text = $Message
        $c.usersMessage.Visibility = $(if ($Message) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed })
        $c.usersGrid.Visibility = [System.Windows.Visibility]::Visible
    }
    Update-AdSelection
}

function Complete-AdList {
    param($Result, $State)
    $s = $Script:Ad
    if ($null -eq $s) { return }
    $s.ListRunning = $false

    if (-not $Result.Success) {
        Show-AdUsers -Rows @() -Message "The query failed: $($Result.Errors -join '; ')"
        return
    }
    $rows = @(ConvertTo-AdUserRow -Items $Result.Output -Kind $State.Kind)
    $empty = switch ($State.Kind) { 'Locked' { 'No locked accounts.' } 'Disabled' { 'No disabled accounts.' } default { "No account matches '$($State.Text)'." } }
    $note = if ($State.Kind -eq 'Search' -and $rows.Count -ge 100) { 'Showing the first 100 matches - refine the search to narrow it down.' } else { '' }
    Show-AdUsers -Rows $rows -Message $(if ($rows.Count -eq 0) { $empty } else { $note })
}

function Start-AdList {
    param([ValidateSet('Search', 'Locked', 'Disabled')][string]$Kind, [string]$Text = '')

    $s = $Script:Ad
    if ($s.ListRunning) { return }
    switch ($Kind) {
        'Search' {
            if (-not (Test-AdSearchText -Value $Text)) { $s.C.actionStatus.Text = 'Enter a name to search for (letters, digits and . - _ @ only, 64 characters at most).'; return }
            $listScript = { param($t) Search-ADUserAccount -SearchText $t -MaxResults 100 }
            $arguments = @($Text.Trim())
        }
        'Locked'   { $listScript = { Get-LockedADUsers };   $arguments = @() }
        'Disabled' { $listScript = { Get-DisabledADUsers }; $arguments = @() }
    }
    $s.ListRunning = $true
    $s.LastList = @{ Kind = $Kind; Text = $Text.Trim() }
    $s.C.actionStatus.Text = ''
    Update-AdButtons
    Write-ToolkitLog -Message "AD list: $Kind $($Text.Trim())" -Level INFO -Module GUI
    $started = Start-ConsoleTask -Name "AD.List.$Kind" -Key 'AD.List' -ScriptBlock $listScript -ArgumentList $arguments -Modules @('ActiveDirectory') `
        -State @{ Kind = $Kind; Text = $Text.Trim() } -OnComplete { param($result, $state) Complete-AdList -Result $result -State $state }
    if (-not $started) { $s.ListRunning = $false; Update-AdButtons }
}

function Complete-AdDetails {
    param($Result, [string]$Account)
    Update-DetailWindow -Model (Get-AdUserDetailModel -Result $Result -Account $Account)
}

function Invoke-AdDetails {
    $s = $Script:Ad
    $account = Get-AdSelectedAccount
    if (-not $account) { return }
    Show-DetailWindow -Model (Get-AdUserDetailModel -Result $null -Account $account) -GuiRoot $s.Context.GuiRoot -Owner $s.Context.Window
    [void](Start-ConsoleTask -Name "AD.Details.$account" -Key "AD.Details.$account" -ScriptBlock { param($u) Get-ADUserDetail -SamAccountName $u } -ArgumentList @($account) -Modules @('ActiveDirectory') `
        -State $account -OnComplete { param($result, $state) Complete-AdDetails -Result $result -Account $state })
}

function Complete-AdAction {
    param($Result, $State)
    $s = $Script:Ad
    if ($null -eq $s) { return }
    $s.WriteRunning = $false
    $adOk = ($Result.Success -and @($Result.Output | Where-Object { $null -ne $_ }).Count -gt 0)
    $adErr = (@($Result.Errors) -join '; ')
    [void](Write-ActionAudit -Action "AD.$($State.Action)" -Target $State.Account -Detail $(if ($adOk) { [string]$State.Detail } else { $adErr.Substring(0, [Math]::Min(200, $adErr.Length)) }) -Result $(if ($adOk) { 'SUCCESS' } else { 'FAILED' }))
    $s.C.actionStatus.Text = Get-AdActionResultText -Action $State.Action -Result $Result -Account $State.Account -Group $State.Group
    Update-AdButtons

    if ($Result.Success -and @($Result.Output | Where-Object { $null -ne $_ }).Count -gt 0) {
        Invoke-AdRefresh
        if ($State.Action -eq 'create') {
            $s.C.searchBox.Text = $State.Account
            Start-AdList -Kind 'Search' -Text $State.Account
        }
        elseif ($s.LastList) { Start-AdList -Kind $s.LastList.Kind -Text $s.LastList.Text }
    }
}

function Start-AdWrite {
    param([string]$Action, [string]$Account, [string]$Group = '', [string]$Reason = '', [object[]]$Arguments = @())
    $s = $Script:Ad
    $def = Get-AdActionDefinition -Action $Action
    $auditDetail = $(if ($Group) { "group '$Group'; " } else { '' }) + $Reason
    if (-not (Write-ActionAudit -Action "AD.$Action" -Target $Account -Detail $auditDetail -Result 'STARTED')) {
        $s.C.actionStatus.Text = 'Not done: the audit chain could not be written (see Logs\toolkit.log).'
        return
    }
    $s.WriteRunning = $true
    $s.C.actionStatus.Text = "$($def.Label): $Account ..."
    Update-AdButtons
    # The log records who/what/when - never a password.
    $groupText = if ($Group) { " group '$Group'" } else { '' }
    Write-ToolkitLog -Message "AD action from the GUI: $($def.Label) on '$Account'$groupText" -Level WARN -Module GUI
    $started = Start-ConsoleTask -Name "AD.Write.$Action" -Key 'AD.Write' -ScriptBlock $def.Script -ArgumentList $Arguments -Modules @('ActiveDirectory') `
        -State @{ Action = $Action; Account = $Account; Group = $Group; Detail = $auditDetail } -OnComplete { param($result, $state) Complete-AdAction -Result $result -State $state }
    if (-not $started) { $s.WriteRunning = $false; Update-AdButtons }
}

function Read-AdNewPassword {
    # Modal dialog with two password boxes. Returns @{ Password = <SecureString>; ForceChange = <bool> } or $null.
    param($Owner, [string]$Account, [string]$GuiRoot)

    $theme  = Import-ConsoleTheme -GuiRoot $GuiRoot
    $window = Import-XamlFile -Path ([System.IO.Path]::Combine($GuiRoot, 'Views', 'PasswordDialog.xaml'))
    [void]$window.Resources.MergedDictionaries.Add($theme)
    if ($Owner) { $window.Owner = $Owner }

    $c = @{}
    foreach ($name in 'dialogTitle', 'dialogHint', 'passwordBox', 'confirmBox', 'forceChangeCheck', 'dialogError', 'cancelButton', 'okButton') {
        $c[$name] = Find-UiElement -Root $window -Name $name
    }
    $c.dialogTitle.Text = "Reset the password of $Account"
    $c.dialogHint.Text = 'The password must meet the domain policy. It is handed to Active Directory as a SecureString and is never stored or logged.'
    $Script:PwDialog = @{ Result = $null; C = $c; Window = $window }

    $c.cancelButton.Add_Click({ $Script:PwDialog.Window.Close() })
    $c.okButton.Add_Click({
        $d = $Script:PwDialog
        $first = $d.C.passwordBox.Password
        $second = $d.C.confirmBox.Password
        if ($first.Length -eq 0) { $d.C.dialogError.Text = 'Enter a password.'; $d.C.dialogError.Visibility = [System.Windows.Visibility]::Visible; return }
        if ($first -ne $second) { $d.C.dialogError.Text = 'The two passwords do not match.'; $d.C.dialogError.Visibility = [System.Windows.Visibility]::Visible; return }
        $d.Result = @{ Password = $d.C.passwordBox.SecurePassword; ForceChange = [bool]$d.C.forceChangeCheck.IsChecked }
        $d.C.passwordBox.Clear(); $d.C.confirmBox.Clear()
        $d.Window.Close()
    })
    $window.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Escape') { $sender.Close() } })
    $window.Add_SourceInitialized({ param($sender, $e) Set-DarkTitleBar -Window $sender })
    $window.Add_ContentRendered({ $Script:PwDialog.C.passwordBox.Focus() | Out-Null })

    [void]$window.ShowDialog()
    $result = $Script:PwDialog.Result
    $Script:PwDialog = $null
    return $result
}

function Test-AdGate {
    # Role -> justification -> simulation. Returns $null to stop (status already set) or @{ Reason } to continue.
    param([string]$Action, [string]$Account, [string]$Group = '')

    $s = $Script:Ad
    $id = "AD.$Action"
    $gate = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId $id
    if (-not $gate.Allowed) {
        $s.C.actionStatus.Text = $gate.DenyText
        [void](Write-ActionAudit -Action $id -Target $Account -Detail 'refused by role' -Result 'DENIED')
        return $null
    }
    $reason = ''
    if ($gate.NeedReason) {
        $reason = Read-ActionReason -Owner $s.Context.Window -GuiRoot $s.Context.GuiRoot -ActionLabel $gate.Label -Target $Account
        if (-not $reason) { $s.C.actionStatus.Text = "$($gate.Label) cancelled - a justification is required."; return $null }
    }
    if ($gate.Simulate) {
        $detail = $(if ($Group) { "group '$Group'; " } else { '' }) + $reason
        [void](Write-ActionAudit -Action $id -Target $Account -Detail $detail -Result 'SIMULATED' -Simulated)
        $s.C.actionStatus.Text = "SIMULATION - nothing was changed: '$($gate.Label)' would have run on $Account."
        return $null
    }
    return @{ Reason = $reason }
}

function Invoke-AdAction {
    param([ValidateSet('unlock', 'enable', 'disable', 'reset', 'addgroup', 'removegroup')][string]$Action)

    $s = $Script:Ad
    $account = Get-AdSelectedAccount
    if (-not $account -or $s.WriteRunning) { return }

    $group = ''
    if ($Action -in 'addgroup', 'removegroup') {
        $group = $s.C.groupBox.Text.Trim()
        if (-not (Test-AdGroupName -Value $group)) { $s.C.actionStatus.Text = 'Enter a valid group name first (letters, digits, spaces and . - _ only).'; return }
    }

    $policy = Get-AdActionPolicy -Action $Action -Account $account -Group $group -CurrentUser $env:USERNAME
    if (-not $policy.Allowed) {
        [void][System.Windows.MessageBox]::Show($s.Context.Window, $policy.Reason, 'Action not allowed', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
        $s.C.actionStatus.Text = "Not done: $($policy.Reason)"
        return
    }

    $early = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId "AD.$Action"
    if (-not $early.Allowed) {
        $s.C.actionStatus.Text = $early.DenyText
        [void](Write-ActionAudit -Action "AD.$Action" -Target $account -Detail 'refused by role' -Result 'DENIED')
        return
    }

    if ($Action -eq 'reset') {
        if ($policy.Warning) {
            $go = [System.Windows.MessageBox]::Show($s.Context.Window, "$($policy.Warning)`n`nContinue?", 'Reset password', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($go -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.actionStatus.Text = 'Reset cancelled.'; return }
        }
        $pass = Test-AdGate -Action 'reset' -Account $account
        if ($null -eq $pass) { return }
        $entered = Read-AdNewPassword -Owner $s.Context.Window -Account $account -GuiRoot $s.Context.GuiRoot
        if ($null -eq $entered) { $s.C.actionStatus.Text = 'Reset cancelled.'; return }
        Start-AdWrite -Action 'reset' -Account $account -Reason $pass.Reason -Arguments @($account, $entered.Password, $entered.ForceChange)
        return
    }

    $def = Get-AdActionDefinition -Action $Action
    $answer = [System.Windows.MessageBox]::Show($s.Context.Window, (Get-AdActionConfirmText -Action $Action -Account $account -Group $group -Policy $policy), $def.Label,
        [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.actionStatus.Text = "$($def.Label) cancelled."; return }

    $pass = Test-AdGate -Action $Action -Account $account -Group $group
    if ($null -eq $pass) { return }
    $arguments = if ($group) { @($account, $group) } else { @($account) }
    Start-AdWrite -Action $Action -Account $account -Group $group -Reason $pass.Reason -Arguments $arguments
}

function Invoke-AdCreate {
    $s = $Script:Ad
    if ($s.WriteRunning) { return }
    $given = $s.C.givenBox.Text.Trim(); $sur = $s.C.surnameBox.Text.Trim(); $sam = $s.C.samBox.Text.Trim(); $ou = $s.C.ouBox.Text.Trim()

    if (-not (Test-AdPersonName -Value $given)) { $s.C.actionStatus.Text = 'First name: letters, spaces, hyphens and apostrophes only.'; return }
    if (-not (Test-AdPersonName -Value $sur))   { $s.C.actionStatus.Text = 'Last name: letters, spaces, hyphens and apostrophes only.'; return }
    if (-not (Test-AdSamName -Value $sam))      { $s.C.actionStatus.Text = 'Logon name: 1 to 20 characters - letters, digits and . _ - only.'; return }
    if (-not (Test-AdOuPath -Value $ou))        { $s.C.actionStatus.Text = 'Organizational unit must look like OU=Staff,DC=corp,DC=local (or stay empty for the default container).'; return }

    $early = Get-ActionGate -Role $s.Context.Role -Safety $s.Context.Config.Safety -ActionId 'AD.create'
    if (-not $early.Allowed) {
        $s.C.actionStatus.Text = $early.DenyText
        [void](Write-ActionAudit -Action 'AD.create' -Target $sam -Detail 'refused by role' -Result 'DENIED')
        return
    }

    $where = if ($ou) { $ou } else { 'the default Users container' }
    $answer = [System.Windows.MessageBox]::Show($s.Context.Window,
        "Create this account?`n`nName: $given $sur`nLogon name: $sam`nLocation: $where`n`nThe account is enabled with a random temporary password and must change it at first logon. Use 'Reset password' afterwards to give the user a first password.",
        'Create user', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::No)
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $s.C.actionStatus.Text = 'Create user cancelled.'; return }

    $pass = Test-AdGate -Action 'create' -Account $sam
    if ($null -eq $pass) { return }
    Start-AdWrite -Action 'create' -Account $sam -Reason $pass.Reason -Arguments @($given, $sur, $sam, $ou)
    foreach ($name in 'givenBox', 'surnameBox', 'samBox', 'ouBox') { $s.C[$name].Text = '' }
}

# ---------------------------------------------------------------------------
# Page factory
# ---------------------------------------------------------------------------

function New-ActiveDirectoryPage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Context)

    $view = Import-XamlFile -Path ([System.IO.Path]::Combine($Context.GuiRoot, 'Views', 'ActiveDirectoryPage.xaml'))
    $names = @('pageScroll', 'subtitleText', 'lastRefreshText', 'refreshButton', 'bannerCard', 'bannerTitle', 'bannerText', 'domainHost',
               'searchBox', 'searchButton', 'lockedButton', 'disabledButton', 'usersMessage', 'usersGrid', 'selectedText',
               'detailsButton', 'unlockButton', 'enableButton', 'disableButton', 'resetButton', 'groupBox', 'addGroupButton', 'removeGroupButton', 'actionStatus',
               'newUserNote', 'givenBox', 'surnameBox', 'samBox', 'ouBox', 'createButton')
    $controls = @{}
    foreach ($name in $names) { $controls[$name] = Find-UiElement -Root $view -Name $name }

    $Script:Ad = @{
        Context = $Context; View = $view; C = $controls
        Domain = @{ Status = 'Idle'; Data = $null; Message = ''; Updated = $null }
        ListRunning = $false; WriteRunning = $false; LastList = $null
    }

    $controls.subtitleText.Text = "Users and groups of the domain - actions run as $($env:USERDOMAIN)\$($env:USERNAME)"
    $controls.newUserNote.Text = 'Creates a user with a random temporary password; the user must change it at first logon. Give a first password afterwards with Reset password.'
    $controls.usersGrid.Add_AutoGeneratingColumn({ param($s, $e) $e.Column.Header = Get-UiText -Text (([string]$e.PropertyName).Replace('_', ' ')) })
    $controls.usersGrid.Add_SelectionChanged({ try { Update-AdSelection } catch { } })

    if (-not $Context.ADAvailable) {
        $Script:Ad.Domain.Status = 'Unavailable'
        $Script:Ad.Domain.Message = 'Active Directory module (RSAT) not installed'
    }

    $controls.refreshButton.Add_Click({ try { Invoke-AdRefresh } catch { Write-ToolkitLog -Message "AD refresh failed: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.searchButton.Add_Click({ try { Start-AdList -Kind 'Search' -Text $Script:Ad.C.searchBox.Text } catch { Write-ToolkitLog -Message "AD search failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.searchBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { try { Start-AdList -Kind 'Search' -Text $Script:Ad.C.searchBox.Text } catch { } } })
    $controls.lockedButton.Add_Click({ try { Start-AdList -Kind 'Locked' } catch { Write-ToolkitLog -Message "AD list failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.disabledButton.Add_Click({ try { Start-AdList -Kind 'Disabled' } catch { Write-ToolkitLog -Message "AD list failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.detailsButton.Add_Click({ try { Invoke-AdDetails } catch { Write-ToolkitLog -Message "AD details failed to open: $($_.Exception.Message)" -Level ERROR -Module GUI } })
    $controls.createButton.Add_Click({ try { Invoke-AdCreate } catch { $Script:Ad.WriteRunning = $false; Write-ToolkitLog -Message "AD create failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI } })

    $actions = @{ unlockButton = 'unlock'; enableButton = 'enable'; disableButton = 'disable'; resetButton = 'reset'; addGroupButton = 'addgroup'; removeGroupButton = 'removegroup' }
    foreach ($buttonName in $actions.Keys) {
        $controls[$buttonName].Tag = $actions[$buttonName]
        $controls[$buttonName].Add_Click({
            param($sender, $e)
            try { Invoke-AdAction -Action ([string]$sender.Tag) }
            catch { $Script:Ad.WriteRunning = $false; Update-AdButtons; Write-ToolkitLog -Message "AD action failed to start: $($_.Exception.Message)" -Level ERROR -Module GUI }
        })
    }

    Enable-WheelScroll -ScrollViewer $controls.pageScroll
    Show-AdUsers -Rows @() -Message 'Search for an account, or list the locked or disabled ones.'
    Update-AdBanner

    return [PSCustomObject]@{
        Id     = 'Directory'
        View   = $view
        OnShow = {
            $s = $Script:Ad
            if ($s.Context.ADAvailable -and ($null -eq $s.Domain.Updated -or ((Get-Date) - $s.Domain.Updated).TotalSeconds -gt 120)) { Invoke-AdRefresh }
        }
        OnHide = { }
    }
}

Export-ModuleMember -Function New-ActiveDirectoryPage, Test-AdSamName, Test-AdPersonName, Test-AdGroupName, Test-AdSearchText, Test-AdOuPath, Test-AdNoController, Test-PrivilegedGroup, Get-AdActionPolicy, Get-AdActionDefinition, Get-AdActionConfirmText, Get-AdActionResultText, ConvertTo-AdUserRow, Get-AdDomainModel, Get-AdUserDetailModel
