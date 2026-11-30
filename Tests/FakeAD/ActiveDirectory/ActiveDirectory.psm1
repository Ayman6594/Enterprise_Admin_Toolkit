<#
.SYNOPSIS
    A FAKE ActiveDirectory module for tests. It never talks to a domain.

.DESCRIPTION
    Lets Tests\Test-AdIntegration.ps1 run the real Modules\ActiveDirectory\ADTools.psm1 code against an
    in-memory directory (no domain controller, no RSAT).

    What it imitates on purpose, because those are the mistakes that break the real thing:
      * Get-ADUser returns only the default properties plus the ones asked for with -Properties.
      * Get-ADUser -Filter understands only the shapes the toolkit uses and THROWS on anything else.
      * Writers fail like AD does: unknown account, unknown group, duplicate account, already a member.
      * Every call is recorded (Get-FakeADCallLog) and, when $env:FAKEAD_LOG is set, appended to that file.
        Password values are never recorded.

    It is NOT a model of AD. A passing test proves the toolkit calls the cmdlets correctly, not that a
    real domain accepts the change.
#>

$Script:Users = New-Object System.Collections.ArrayList
$Script:Groups = New-Object System.Collections.ArrayList
$Script:Calls = New-Object System.Collections.ArrayList
$Script:Domain = 'corp.test'
$Script:Base = 'DC=corp,DC=test'

$Script:DefaultProps = @('DistinguishedName', 'Enabled', 'GivenName', 'Name', 'ObjectClass', 'SamAccountName', 'Surname', 'UserPrincipalName')

function Write-FakeCall {
    param([string]$Text)
    [void]$Script:Calls.Add($Text)
    if ($env:FAKEAD_LOG) { Add-Content -Path $env:FAKEAD_LOG -Value $Text }
}

function Get-FakeCredentialText {
    param($Credential)
    if ($null -eq $Credential) { return '' }
    return " Credential=$($Credential.UserName)"
}

function New-FakeUser {
    param([string]$Sam, [string]$Given, [string]$Sur, [bool]$Enabled = $true, [bool]$Locked = $false, [string[]]$Group = @())
    $dn = "CN=$Given $Sur,OU=Users,$Script:Base"
    return [PSCustomObject]@{
        SamAccountName = $Sam; Name = "$Given $Sur"; GivenName = $Given; Surname = $Sur
        UserPrincipalName = "$Sam@$Script:Domain"; DistinguishedName = $dn; ObjectClass = 'user'
        Enabled = $Enabled; LockedOut = $Locked; ChangePasswordAtLogon = $false
        PasswordLastSet = (Get-Date).AddDays(-30); PasswordExpired = $false; PasswordNeverExpires = $false
        LastLogonDate = (Get-Date).AddDays(-2); Description = "$Given's account"; EmailAddress = "$Sam@$Script:Domain"
        Created = (Get-Date).AddDays(-400)
        Members_Of = @($Group)
    }
}

function Reset-FakeAD {
    # alice: enabled. bob: disabled. carol: locked out. dave: enabled, in Helpdesk and "IT, Ops" (a comma in a group name).
    $Script:Users.Clear(); $Script:Groups.Clear(); $Script:Calls.Clear()
    [void]$Script:Users.Add((New-FakeUser 'alice' 'Alice' 'Martin'))
    [void]$Script:Users.Add((New-FakeUser 'bob' 'Bob' 'Brown' -Enabled $false))
    [void]$Script:Users.Add((New-FakeUser 'carol' 'Carol' 'Diaz' -Locked $true))
    [void]$Script:Users.Add((New-FakeUser 'dave' 'Dave' 'Smith' -Group @('Helpdesk', 'IT, Ops')))
    foreach ($g in 'Helpdesk', 'IT, Ops', 'Finance') { [void]$Script:Groups.Add($g) }
}

function Get-FakeADCallLog { return @($Script:Calls) }

function Get-FakeADUserState {
    # The raw stored object, for assertions (never goes through the property gating).
    param([string]$Sam)
    return $Script:Users | Where-Object { $_.SamAccountName -eq $Sam } | Select-Object -First 1
}

function Find-FakeUser {
    param([string]$Identity)
    $u = $Script:Users | Where-Object { $_.SamAccountName -eq $Identity } | Select-Object -First 1
    if ($null -eq $u) { throw "Cannot find an object with identity: '$Identity' under: '$Script:Base'." }
    return $u
}

function Get-FilterVariable {
    # A -Filter scriptblock refers to variables of the CALLER ({ Name -like $pattern }). Real AD resolves them
    # from the caller's frame; so does this, by looking through the call stack. Fails loudly when it cannot.
    param([string]$Name)
    $flags = [System.Reflection.BindingFlags]'Instance,NonPublic,Public'
    foreach ($frame in (Get-PSCallStack)) {
        $method = $frame.GetType().GetMethod('GetFrameVariables', $flags)
        if ($null -eq $method) { break }
        $vars = $method.Invoke($frame, @())
        if ($null -ne $vars -and $vars.ContainsKey($Name)) { return $vars[$Name].Value }
    }
    throw "FakeAD: cannot resolve the variable `$$Name used in a -Filter scriptblock."
}

function Select-FakeUserProperty {
    param($User, [string[]]$Property)
    $allowed = @($Script:DefaultProps)
    if ($Property -contains '*') { $allowed = @($User.PSObject.Properties.Name) }
    else { $allowed += $Property }
    $o = [ordered]@{}
    foreach ($p in $allowed) {
        if ($p -eq 'MemberOf') { $o['MemberOf'] = @($User.Members_Of | ForEach-Object { 'CN=' + ($_ -replace ',', '\,') + ",OU=Groups,$Script:Base" }); continue }
        if ($User.PSObject.Properties.Name -contains $p) { $o[$p] = $User.$p }
    }
    return [PSCustomObject]$o
}

function Get-ADDomain {
    [CmdletBinding()]
    param([System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Get-ADDomain' + (Get-FakeCredentialText $Credential))
    return [PSCustomObject]@{ DNSRoot = $Script:Domain; DistinguishedName = $Script:Base }
}

function Get-ADUser {
    [CmdletBinding()]
    param(
        [Parameter()] $Filter,
        [Parameter()] [string]$Identity,
        [Parameter()] [string[]]$Properties = @(),
        [Parameter()] [int]$ResultSetSize,
        [Parameter()] [System.Management.Automation.PSCredential]$Credential
    )
    Write-FakeCall ('Get-ADUser Filter=[{0}] Identity=[{1}] Properties=[{2}]{3}' -f $Filter, $Identity, ($Properties -join ','), (Get-FakeCredentialText $Credential))

    $found = @()
    if ($Identity) { $found = @(Find-FakeUser -Identity $Identity) }
    else {
        $text = ([string]$Filter).Trim()
        if ($text -eq '*') { $found = @($Script:Users) }
        elseif ($text -match '^Enabled -eq \$(true|false)$') {
            $want = ($Matches[1] -eq 'true')
            $found = @($Script:Users | Where-Object { $_.Enabled -eq $want })
        }
        elseif ($Filter -is [scriptblock] -and $text -match '^\w+ -like \$\w+( -or \w+ -like \$\w+)*$') {
            # { SamAccountName -like $pattern -or Name -like $pattern }
            $terms = @([regex]::Matches($text, '(\w+) -like \$(\w+)') | ForEach-Object { @{ Prop = $_.Groups[1].Value; Value = (Get-FilterVariable -Name $_.Groups[2].Value) } })
            $found = @($Script:Users | Where-Object {
                $u = $_
                @($terms | Where-Object { [string]$u.($_.Prop) -like [string]$_.Value }).Count -gt 0
            })
        }
        else { throw "FakeAD: Get-ADUser -Filter [$text] is not a shape the toolkit uses. Teach the fake first." }
    }
    if ($ResultSetSize -gt 0) { $found = @($found | Select-Object -First $ResultSetSize) }
    foreach ($u in $found) { Select-FakeUserProperty -User $u -Property $Properties }
}

function Search-ADAccount {
    [CmdletBinding()]
    param([switch]$LockedOut, [switch]$UsersOnly, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Search-ADAccount LockedOut={0} UsersOnly={1}{2}' -f $LockedOut.IsPresent, $UsersOnly.IsPresent, (Get-FakeCredentialText $Credential))
    foreach ($u in @($Script:Users | Where-Object { $_.LockedOut })) {
        [PSCustomObject]@{ SamAccountName = $u.SamAccountName; Name = $u.Name; LockedOut = $u.LockedOut; LastLogonDate = $u.LastLogonDate; Enabled = $u.Enabled }
    }
}

function New-ADUser {
    [CmdletBinding()]
    param(
        [string]$Name, [string]$GivenName, [string]$Surname, [string]$SamAccountName, [string]$UserPrincipalName,
        $AccountPassword, [bool]$Enabled, [bool]$ChangePasswordAtLogon, [string]$Path,
        [System.Management.Automation.PSCredential]$Credential
    )
    Write-FakeCall ('New-ADUser Sam={0} Name=[{1}] Enabled={2} ChangePasswordAtLogon={3} Path=[{4}] AccountPassword={5}{6}' -f $SamAccountName, $Name, $Enabled, $ChangePasswordAtLogon, $Path, $(if ($AccountPassword -is [securestring]) { '<SecureString>' } else { '<NOT A SECURESTRING>' }), (Get-FakeCredentialText $Credential))
    if ($AccountPassword -isnot [securestring]) { throw 'FakeAD: -AccountPassword must be a SecureString.' }
    if ($Script:Users | Where-Object { $_.SamAccountName -eq $SamAccountName }) { throw 'The specified account already exists' }
    $container = if ($Path) { $Path } else { "CN=Users,$Script:Base" }
    $u = New-FakeUser $SamAccountName $GivenName $Surname -Enabled $Enabled
    $u.DistinguishedName = "CN=$Name,$container"
    $u.UserPrincipalName = $UserPrincipalName
    $u.ChangePasswordAtLogon = $ChangePasswordAtLogon
    [void]$Script:Users.Add($u)
}

function Disable-ADAccount {
    [CmdletBinding()]
    param([string]$Identity, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Disable-ADAccount Identity={0}{1}' -f $Identity, (Get-FakeCredentialText $Credential))
    (Find-FakeUser -Identity $Identity).Enabled = $false
}

function Enable-ADAccount {
    [CmdletBinding()]
    param([string]$Identity, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Enable-ADAccount Identity={0}{1}' -f $Identity, (Get-FakeCredentialText $Credential))
    (Find-FakeUser -Identity $Identity).Enabled = $true
}

function Unlock-ADAccount {
    [CmdletBinding()]
    param([string]$Identity, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Unlock-ADAccount Identity={0}{1}' -f $Identity, (Get-FakeCredentialText $Credential))
    (Find-FakeUser -Identity $Identity).LockedOut = $false
}

function Set-ADAccountPassword {
    [CmdletBinding()]
    param([string]$Identity, $NewPassword, [switch]$Reset, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Set-ADAccountPassword Identity={0} Reset={1} NewPassword={2}{3}' -f $Identity, $Reset.IsPresent, $(if ($NewPassword -is [securestring]) { '<SecureString>' } else { '<NOT A SECURESTRING>' }), (Get-FakeCredentialText $Credential))
    if ($NewPassword -isnot [securestring]) { throw 'FakeAD: -NewPassword must be a SecureString.' }
    if (-not $Reset) { throw 'FakeAD: the toolkit must call Set-ADAccountPassword with -Reset (an admin reset, not a change).' }
    (Find-FakeUser -Identity $Identity).PasswordLastSet = Get-Date
}

function Set-ADUser {
    [CmdletBinding()]
    param([string]$Identity, [bool]$ChangePasswordAtLogon, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Set-ADUser Identity={0} ChangePasswordAtLogon={1}{2}' -f $Identity, $ChangePasswordAtLogon, (Get-FakeCredentialText $Credential))
    (Find-FakeUser -Identity $Identity).ChangePasswordAtLogon = $ChangePasswordAtLogon
}

function Add-ADGroupMember {
    [CmdletBinding()]
    param([string]$Identity, [string[]]$Members, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Add-ADGroupMember Group=[{0}] Members=[{1}]{2}' -f $Identity, ($Members -join ','), (Get-FakeCredentialText $Credential))
    if ($Script:Groups -notcontains $Identity) { throw "Cannot find an object with identity: '$Identity' under: '$Script:Base'." }
    foreach ($m in $Members) {
        $u = Find-FakeUser -Identity $m
        if ($u.Members_Of -contains $Identity) { throw 'The specified account name is already a member of the group' }
        $u.Members_Of = @($u.Members_Of) + $Identity
    }
}

function Remove-ADGroupMember {
    [CmdletBinding()]
    param([string]$Identity, [string[]]$Members, [bool]$Confirm = $true, [System.Management.Automation.PSCredential]$Credential)
    Write-FakeCall ('Remove-ADGroupMember Group=[{0}] Members=[{1}] Confirm={2}{3}' -f $Identity, ($Members -join ','), $Confirm, (Get-FakeCredentialText $Credential))
    if ($Script:Groups -notcontains $Identity) { throw "Cannot find an object with identity: '$Identity' under: '$Script:Base'." }
    foreach ($m in $Members) {
        $u = Find-FakeUser -Identity $m
        if ($u.Members_Of -notcontains $Identity) { throw 'The specified account name is not a member of the group' }
        $u.Members_Of = @($u.Members_Of | Where-Object { $_ -ne $Identity })
    }
}

Reset-FakeAD
Export-ModuleMember -Function Get-ADDomain, Get-ADUser, Search-ADAccount, New-ADUser, Disable-ADAccount, Enable-ADAccount, Unlock-ADAccount,
    Set-ADAccountPassword, Set-ADUser, Add-ADGroupMember, Remove-ADGroupMember, Reset-FakeAD, Get-FakeADCallLog, Get-FakeADUserState
