<#
.SYNOPSIS
    Active Directory administration module (v2.0) for Enterprise Admin Toolkit.

.DESCRIPTION
    Wraps the built-in ActiveDirectory module (RSAT) cmdlets with the same
    conventions as Modules\Network: structured object returns, centralized
    logging, try/catch, and SupportsShouldProcess on every action that
    changes an account's state.

    Runs in the caller's current security context by default. Every function
    accepts an optional -Credential parameter to run as a dedicated
    least-privilege account instead.

.NOTES
    Requires: ActiveDirectory module (RSAT-AD-PowerShell), a domain-joined
    machine, and an account with the relevant AD permissions delegated to it.
#>

function New-ADUserAccount {
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'One-time random password generated locally, never shown or logged; the user must change it at first logon.')]
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$GivenName,
        [Parameter(Mandatory = $true)] [string]$Surname,
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [string]$OUPath,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot create user" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess($SamAccountName, "Create AD user account")) {
        try {
            Write-ToolkitLog -Message "Creating AD user '$SamAccountName' ($GivenName $Surname)" -Level INFO -Module ActiveDirectory

            $tempPassword = ConvertTo-SecureString -String ([System.Guid]::NewGuid().ToString().Substring(0, 12) + "!Aa1") -AsPlainText -Force

            $params = @{
                Name                  = "$GivenName $Surname"
                GivenName             = $GivenName
                Surname               = $Surname
                SamAccountName        = $SamAccountName
                UserPrincipalName     = "$SamAccountName@$((Get-ADDomain).DNSRoot)"
                AccountPassword       = $tempPassword
                Enabled               = $true
                ChangePasswordAtLogon = $true
                ErrorAction           = "Stop"
            }
            if ($OUPath)      { $params["Path"]       = $OUPath }
            if ($Credential)  { $params["Credential"] = $Credential }

            New-ADUser @params

            Write-ToolkitLog -Message "AD user '$SamAccountName' created successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{
                SamAccountName = $SamAccountName
                Name           = "$GivenName $Surname"
                Status         = "Created - temporary password set, ChangePasswordAtLogon enabled"
            }
        }
        catch {
            Write-ToolkitLog -Message "Failed to create AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Disable-ADUserAccount {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot disable user" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess($SamAccountName, "Disable AD user account")) {
        try {
            Write-ToolkitLog -Message "Disabling AD user '$SamAccountName'" -Level WARN -Module ActiveDirectory
            $params = @{ Identity = $SamAccountName; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Disable-ADAccount @params

            Write-ToolkitLog -Message "AD user '$SamAccountName' disabled successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Status = "Disabled" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to disable AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Enable-ADUserAccount {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot enable user" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess($SamAccountName, "Enable AD user account")) {
        try {
            Write-ToolkitLog -Message "Enabling AD user '$SamAccountName'" -Level INFO -Module ActiveDirectory
            $params = @{ Identity = $SamAccountName; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Enable-ADAccount @params

            Write-ToolkitLog -Message "AD user '$SamAccountName' enabled successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Status = "Enabled" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to enable AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Unlock-ADUserAccount {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot unlock user" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess($SamAccountName, "Unlock AD user account")) {
        try {
            Write-ToolkitLog -Message "Unlocking AD user '$SamAccountName'" -Level INFO -Module ActiveDirectory
            $params = @{ Identity = $SamAccountName; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Unlock-ADAccount @params

            Write-ToolkitLog -Message "AD user '$SamAccountName' unlocked successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Status = "Unlocked" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to unlock AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Reset-ADUserPassword {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [bool]$ForceChangeAtLogon = $true,
        [Parameter()] [System.Security.SecureString]$NewPassword,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot reset password" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess($SamAccountName, "Reset AD user password")) {
        try {
            # The console menu prompts here; callers that already hold the password (the v5.0 GUI)
            # pass it as a SecureString so nothing is ever typed into a console prompt.
            $securePassword = if ($NewPassword) { $NewPassword } else { Read-Host -Prompt "Enter new password for $SamAccountName" -AsSecureString }

            Write-ToolkitLog -Message "Resetting password for AD user '$SamAccountName' (ForceChangeAtLogon=$ForceChangeAtLogon)" -Level WARN -Module ActiveDirectory

            $params = @{ Identity = $SamAccountName; NewPassword = $securePassword; Reset = $true; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Set-ADAccountPassword @params

            if ($ForceChangeAtLogon) {
                $expireParams = @{ Identity = $SamAccountName; ChangePasswordAtLogon = $true; ErrorAction = "Stop" }
                if ($Credential) { $expireParams["Credential"] = $Credential }
                Set-ADUser @expireParams
            }

            Write-ToolkitLog -Message "Password reset for AD user '$SamAccountName' completed successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Status = "Password reset"; ChangeAtLogon = $ForceChangeAtLogon }
        }
        catch {
            Write-ToolkitLog -Message "Failed to reset password for AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Add-ADUserToGroupCustom {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter(Mandatory = $true)] [string]$GroupName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot modify group membership" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess("$SamAccountName -> $GroupName", "Add user to group")) {
        try {
            Write-ToolkitLog -Message "Adding '$SamAccountName' to group '$GroupName'" -Level INFO -Module ActiveDirectory
            $params = @{ Identity = $GroupName; Members = $SamAccountName; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Add-ADGroupMember @params

            Write-ToolkitLog -Message "'$SamAccountName' added to '$GroupName' successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Group = $GroupName; Status = "Added" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to add '$SamAccountName' to '$GroupName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Remove-ADUserFromGroupCustom {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter(Mandatory = $true)] [string]$GroupName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot modify group membership" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    if ($PSCmdlet.ShouldProcess("$SamAccountName -> $GroupName", "Remove user from group")) {
        try {
            Write-ToolkitLog -Message "Removing '$SamAccountName' from group '$GroupName'" -Level WARN -Module ActiveDirectory
            $params = @{ Identity = $GroupName; Members = $SamAccountName; Confirm = $false; ErrorAction = "Stop" }
            if ($Credential) { $params["Credential"] = $Credential }
            Remove-ADGroupMember @params

            Write-ToolkitLog -Message "'$SamAccountName' removed from '$GroupName' successfully" -Level SUCCESS -Module ActiveDirectory
            return [PSCustomObject]@{ SamAccountName = $SamAccountName; Group = $GroupName; Status = "Removed" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to remove '$SamAccountName' from '$GroupName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
            throw
        }
    }
}

function Get-DisabledADUsers {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot list disabled users" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Retrieving disabled AD user accounts" -Level INFO -Module ActiveDirectory
        $params = @{ Filter = "Enabled -eq `$false"; Properties = "LastLogonDate"; ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }

        $result = Get-ADUser @params | Select-Object SamAccountName, Name, LastLogonDate

        Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) disabled AD user(s)" -Level SUCCESS -Module ActiveDirectory
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to retrieve disabled AD users: $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
        throw
    }
}

function Get-LockedADUsers {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot list locked users" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Retrieving locked-out AD user accounts" -Level INFO -Module ActiveDirectory
        $params = @{ LockedOut = $true; ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }

        $result = Search-ADAccount @params | Select-Object SamAccountName, Name, LockedOut, LastLogonDate

        Write-ToolkitLog -Message "Found $((Get-ItemCount $result)) locked AD user(s)" -Level SUCCESS -Module ActiveDirectory
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to retrieve locked AD users: $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
        throw
    }
}

function Get-ADUserSummary {
    <#
    .SYNOPSIS
        Counts domain user accounts by state (total / enabled / disabled / locked out).
    .DESCRIPTION
        Read-only. Added in v5.0 for the console dashboard. The total includes
        built-in accounts (Administrator, Guest, krbtgt). It loads every user
        object once, which is fine for a lab or small/medium domain; a very
        large domain would want a paged or indexed count instead.
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot summarize users" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Summarizing domain user accounts" -Level INFO -Module ActiveDirectory

        $userParams   = @{ Filter = "*"; ErrorAction = "Stop" }
        $lockParams   = @{ LockedOut = $true; UsersOnly = $true; ErrorAction = "Stop" }
        $domainParams = @{ ErrorAction = "Stop" }
        if ($Credential) {
            $userParams["Credential"]   = $Credential
            $lockParams["Credential"]   = $Credential
            $domainParams["Credential"] = $Credential
        }

        $users   = @(Get-ADUser @userParams)
        $locked  = @(Search-ADAccount @lockParams)
        $domain  = (Get-ADDomain @domainParams).DNSRoot
        $enabled = @($users | Where-Object { $_.Enabled }).Count

        $result = [PSCustomObject]@{
            DomainName     = $domain
            TotalUsers     = $users.Count
            EnabledUsers   = $enabled
            DisabledUsers  = $users.Count - $enabled
            LockedOutUsers = $locked.Count
        }

        Write-ToolkitLog -Message "User summary: $($result.TotalUsers) total, $($result.DisabledUsers) disabled, $($result.LockedOutUsers) locked" -Level SUCCESS -Module ActiveDirectory
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to summarize AD users: $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
        throw
    }
}

function Search-ADUserAccount {
    <#
    .SYNOPSIS
        Finds user accounts whose logon name or display name contains the search text (read-only).
    .DESCRIPTION
        Added in v5.0 for the console. The text is used as a -like pattern through a
        variable (never built into a filter string), so it cannot alter the query.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$SearchText,
        [Parameter()] [ValidateRange(1, 1000)] [int]$MaxResults = 100,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot search users" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Searching AD users for '$SearchText'" -Level INFO -Module ActiveDirectory
        $pattern = "*$SearchText*"
        $params = @{
            Filter        = { SamAccountName -like $pattern -or Name -like $pattern }
            Properties    = "LockedOut", "LastLogonDate", "PasswordLastSet", "Description"
            ResultSetSize = $MaxResults
            ErrorAction   = "Stop"
        }
        if ($Credential) { $params["Credential"] = $Credential }

        $result = Get-ADUser @params | Select-Object SamAccountName, Name, Enabled, LockedOut, LastLogonDate, PasswordLastSet, Description

        Write-ToolkitLog -Message "Search '$SearchText' found $((Get-ItemCount $result)) user(s)" -Level SUCCESS -Module ActiveDirectory
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to search AD users for '$SearchText': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
        throw
    }
}

function Get-ADUserDetail {
    <#
    .SYNOPSIS
        One user's account state and group memberships (read-only).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$SamAccountName,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot read user details" -Level ERROR -Module ActiveDirectory
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Reading AD user details for '$SamAccountName'" -Level INFO -Module ActiveDirectory
        $params = @{
            Identity    = $SamAccountName
            Properties  = "MemberOf", "LockedOut", "LastLogonDate", "PasswordLastSet", "PasswordExpired", "PasswordNeverExpires", "Description", "EmailAddress", "Created"
            ErrorAction = "Stop"
        }
        if ($Credential) { $params["Credential"] = $Credential }
        $u = Get-ADUser @params

        # MemberOf holds distinguished names: keep the group name (the first CN; commas inside it are escaped as "\,")
        $groups = @($u.MemberOf | ForEach-Object { if ([string]$_ -match '^CN=((?:\\.|[^,])+)') { $Matches[1] -replace '\\,', ',' } } | Sort-Object)

        $result = [PSCustomObject]@{
            SamAccountName       = $u.SamAccountName
            Name                 = $u.Name
            UserPrincipalName    = $u.UserPrincipalName
            Enabled              = $u.Enabled
            LockedOut            = $u.LockedOut
            PasswordLastSet      = $u.PasswordLastSet
            PasswordExpired      = $u.PasswordExpired
            PasswordNeverExpires = $u.PasswordNeverExpires
            LastLogonDate        = $u.LastLogonDate
            Created              = $u.Created
            EmailAddress         = $u.EmailAddress
            Description          = $u.Description
            DistinguishedName    = $u.DistinguishedName
            Groups               = $groups
        }

        Write-ToolkitLog -Message "Read details of '$SamAccountName' ($($groups.Count) group(s))" -Level SUCCESS -Module ActiveDirectory
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to read AD user '$SamAccountName': $($_.Exception.Message)" -Level ERROR -Module ActiveDirectory
        throw
    }
}

Export-ModuleMember -Function *
