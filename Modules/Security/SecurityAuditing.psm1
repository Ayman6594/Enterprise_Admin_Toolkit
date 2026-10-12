<#
.SYNOPSIS
    Security Auditing module (v3.0) for Enterprise Admin Toolkit.
#>

function Get-DomainAdminAudit {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot audit Domain Admins" -Level ERROR -Module Security
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Auditing Domain Admins group membership" -Level INFO -Module Security
        # Domain Admins is localized ("Admins du domaine" on French Windows), so
        # look it up by its well-known RID (512) appended to the domain SID -
        # identical on every language, same idea as the S-1-5-32-544 lookup
        # used for the local Administrators group.
        $domainParams = @{ ErrorAction = "Stop" }
        if ($Credential) { $domainParams["Credential"] = $Credential }
        $domainSid = (Get-ADDomain @domainParams).DomainSID.Value
        $params = @{ Identity = "$domainSid-512"; ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }

        $members = Get-ADGroupMember @params | Where-Object { $_.objectClass -eq "user" }

        $result = foreach ($m in $members) {
            $userParams = @{ Identity = $m.SamAccountName; Properties = "LastLogonDate", "Enabled"; ErrorAction = "Stop" }
            if ($Credential) { $userParams["Credential"] = $Credential }
            $u = Get-ADUser @userParams
            [PSCustomObject]@{
                SamAccountName = $u.SamAccountName
                Name           = $u.Name
                Enabled        = $u.Enabled
                LastLogonDate  = $u.LastLogonDate
            }
        }

        Write-ToolkitLog -Message "Domain Admins audit complete - $((Get-ItemCount $result)) member(s)" -Level $(if ((Get-ItemCount $result) -gt 5) { "WARN" } else { "SUCCESS" }) -Module Security
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to audit Domain Admins: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

function Get-AccountLockoutAudit {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot audit lockouts" -Level ERROR -Module Security
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Auditing locked-out accounts" -Level INFO -Module Security
        $params = @{ LockedOut = $true; ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }
        $locked = Search-ADAccount @params

        $result = foreach ($acct in $locked) {
            $userParams = @{ Identity = $acct.SamAccountName; Properties = "BadPwdCount", "LastBadPasswordAttempt", "LockedOut"; ErrorAction = "Stop" }
            if ($Credential) { $userParams["Credential"] = $Credential }
            $u = Get-ADUser @userParams
            [PSCustomObject]@{
                SamAccountName         = $u.SamAccountName
                Name                   = $acct.Name
                BadPasswordCount       = $u.BadPwdCount
                LastBadPasswordAttempt = $u.LastBadPasswordAttempt
            }
        }

        Write-ToolkitLog -Message "Account lockout audit complete - $((Get-ItemCount $result)) locked account(s)" -Level $(if ((Get-ItemCount $result) -gt 0) { "WARN" } else { "SUCCESS" }) -Module Security
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to audit account lockouts: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

function Get-DisabledAccountsReport {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot report disabled accounts" -Level ERROR -Module Security
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Generating disabled accounts report" -Level INFO -Module Security
        $params = @{ Filter = "Enabled -eq `$false"; Properties = "LastLogonDate", "Created", "Description"; ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }

        $result = Get-ADUser @params | ForEach-Object {
            $daysDisabled = ((Get-Date) - $_.Created).Days
            [PSCustomObject]@{
                SamAccountName = $_.SamAccountName
                Name           = $_.Name
                Created        = $_.Created
                LastLogonDate  = $_.LastLogonDate
                Description    = $_.Description
                AccountAgeDays = $daysDisabled
            }
        }

        Write-ToolkitLog -Message "Disabled accounts report generated - $((Get-ItemCount $result)) account(s)" -Level SUCCESS -Module Security
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to generate disabled accounts report: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

function Get-PasswordPolicyReview {
    [CmdletBinding()]
    param(
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )

    if (-not (Test-ADModuleAvailable)) {
        Write-ToolkitLog -Message "ActiveDirectory module not available - cannot review password policy" -Level ERROR -Module Security
        Write-Warning "The ActiveDirectory module (RSAT) is not installed on this machine."
        return
    }

    try {
        Write-ToolkitLog -Message "Reviewing default domain password policy" -Level INFO -Module Security
        $params = @{ ErrorAction = "Stop" }
        if ($Credential) { $params["Credential"] = $Credential }
        $policy = Get-ADDefaultDomainPasswordPolicy @params

        $result = [PSCustomObject]@{
            MinPasswordLength     = $policy.MinPasswordLength
            ComplexityEnabled     = $policy.ComplexityEnabled
            MaxPasswordAgeDays    = $policy.MaxPasswordAge.Days
            MinPasswordAgeDays    = $policy.MinPasswordAge.Days
            PasswordHistoryCount  = $policy.PasswordHistoryCount
            LockoutThreshold      = $policy.LockoutThreshold
            LockoutDurationMin    = $policy.LockoutDuration.TotalMinutes
            LockoutObservationMin = $policy.LockoutObservationWindow.TotalMinutes
        }

        $level = if (-not $policy.ComplexityEnabled -or $policy.MinPasswordLength -lt 8) { "WARN" } else { "SUCCESS" }
        Write-ToolkitLog -Message "Password policy review complete" -Level $level -Module Security
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to review password policy: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

function Get-LocalAdministratorsAudit {
    <#
    .DESCRIPTION
        Does NOT require the ActiveDirectory module - queries the local
        machine's own Administrators group.
    #>
    [CmdletBinding()]
    param()

    try {
        Write-ToolkitLog -Message "Auditing local Administrators group membership" -Level INFO -Module Security
        # Query by well-known SID, not by name "Administrators" - the built-in
        # Administrators group is named differently on non-English Windows
        # (e.g. "Administrateurs" on French installs). S-1-5-32-544 is the
        # well-known SID for this group and is identical on every locale.
        # Domain controllers have no local accounts database (SAM), so the
        # Get-LocalGroupMember cmdlets cannot see any group there. On a DC the
        # built-in Administrators group (same SID) lives in Active Directory
        # and is queried through the AD module instead. DomainRole 4/5 = DC.
        $domainRole = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).DomainRole
        if ($domainRole -ge 4) {
            if (-not (Test-ADModuleAvailable)) {
                throw "This machine is a domain controller but the ActiveDirectory module is not available."
            }
            Write-ToolkitLog -Message "Domain controller detected - auditing the AD built-in Administrators group" -Level INFO -Module Security
            $members = @(Get-ADGroupMember -Identity "S-1-5-32-544" -ErrorAction Stop |
                Select-Object @{N = "Name"; E = { $_.SamAccountName } },
                              @{N = "PrincipalSource"; E = { "ActiveDirectory" } },
                              @{N = "ObjectClass"; E = { $_.objectClass } })
        }
        else {
            $members = @(Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction Stop |
                Select-Object Name, PrincipalSource, ObjectClass)
        }

        Write-ToolkitLog -Message "Local Administrators audit complete - $((Get-ItemCount $members)) member(s)" -Level $(if ((Get-ItemCount $members) -gt 3) { "WARN" } else { "SUCCESS" }) -Module Security
        return $members
    }
    catch {
        Write-ToolkitLog -Message "Failed to audit local Administrators group: $($_.Exception.Message)" -Level ERROR -Module Security
        throw
    }
}

Export-ModuleMember -Function Get-DomainAdminAudit, Get-AccountLockoutAudit, Get-DisabledAccountsReport, Get-PasswordPolicyReview, Get-LocalAdministratorsAudit
