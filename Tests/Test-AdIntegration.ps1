<#
.SYNOPSIS
    Runs the REAL Modules\ActiveDirectory\ADTools.psm1 against a FAKE in-memory ActiveDirectory module.

.DESCRIPTION
    Run:  .\Tests\Test-AdIntegration.ps1
    No domain, no RSAT, nothing is changed anywhere: the fake lives in Tests\FakeAD\.
    It proves the toolkit calls the AD cmdlets correctly (right parameters, right properties, -WhatIf respected,
    errors surfaced, passwords never logged). It does NOT prove a real domain accepts the change: for that, use
    the lab checklist in Documentation\LAB-TEST-CHECKLIST.md.
#>

[CmdletBinding()]
param()

$root = Split-Path -Path $PSScriptRoot -Parent
$fakeRoot = [System.IO.Path]::Combine($PSScriptRoot, 'FakeAD')
$fakeModule = [System.IO.Path]::Combine($fakeRoot, 'ActiveDirectory', 'ActiveDirectory.psm1')
$script:pass = 0
$script:fail = 0

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ("$Actual" -eq "$Expected") { $script:pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  FAIL  $Name  (expected '$Expected', got '$Actual')" -ForegroundColor Red }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Contains, [string]$Name)
    $message = $null
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    if ($null -ne $message -and $message -like "*$Contains*") { $script:pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  FAIL  $Name  (expected an error containing '$Contains', got '$message')" -ForegroundColor Red }
}

# Never let this test near a real domain: refuse when the real module is already loaded.
if (Get-Module -Name ActiveDirectory) {
    Write-Host 'Refusing to run: an ActiveDirectory module is already loaded in this session. Start a fresh PowerShell.' -ForegroundColor Red
    exit 2
}

$savedModulePath = $env:PSModulePath
$env:PSModulePath = $fakeRoot + [System.IO.Path]::PathSeparator + $savedModulePath
Import-Module ([System.IO.Path]::Combine($root, 'Core', 'Logging.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'Core', 'Prerequisites.psm1')) -Force -DisableNameChecking
Import-Module $fakeModule -Global -Force -DisableNameChecking
$loaded = Get-Module -Name ActiveDirectory
if ($null -eq $loaded -or -not ([string]$loaded.Path).StartsWith($fakeRoot)) {
    Write-Host 'Refusing to run: the loaded ActiveDirectory module is not the fake one.' -ForegroundColor Red
    $env:PSModulePath = $savedModulePath
    exit 2
}
Import-Module ([System.IO.Path]::Combine($root, 'Modules', 'ActiveDirectory', 'ADTools.psm1')) -Force -DisableNameChecking

function Get-Snapshot {
    return ((Get-FakeADUserState 'alice'), (Get-FakeADUserState 'bob'), (Get-FakeADUserState 'carol'), (Get-FakeADUserState 'dave') | ForEach-Object {
        '{0}|{1}|{2}|{3}|{4}|{5}' -f $_.SamAccountName, $_.Enabled, $_.LockedOut, $_.ChangePasswordAtLogon, $_.PasswordLastSet.Ticks, ($_.Members_Of -join ';')
    }) -join "`n"
}
$logFile = [System.IO.Path]::Combine($root, 'Logs', 'toolkit.log')

Write-Host 'Environment' -ForegroundColor Cyan
Assert-Equal (Test-ADModuleAvailable) $true 'the toolkit sees the (fake) module as available'
Assert-Equal ([string]$loaded.Path).StartsWith($fakeRoot) $true 'the module in use is the fake one'

Write-Host 'Reads' -ForegroundColor Cyan
Reset-FakeAD
$sum = Get-ADUserSummary
Assert-Equal $sum.DomainName 'corp.test' 'summary: domain name'
Assert-Equal $sum.TotalUsers 4 'summary: total'
Assert-Equal $sum.EnabledUsers 3 'summary: enabled'
Assert-Equal $sum.DisabledUsers 1 'summary: disabled'
Assert-Equal $sum.LockedOutUsers 1 'summary: locked out'
Assert-Equal (@(Get-FakeADCallLog | Where-Object { $_ -like 'Search-ADAccount*UsersOnly=True*' }).Count) 1 'summary: locked count asks for users only'

$disabled = @(Get-DisabledADUsers)
Assert-Equal $disabled.Count 1 'disabled list: only one account'
Assert-Equal $disabled[0].SamAccountName 'bob' 'disabled list: the disabled account (the -Enabled filter is honoured)'
Assert-Equal ($null -ne $disabled[0].LastLogonDate) $true 'disabled list: LastLogonDate was requested'
$locked = @(Get-LockedADUsers)
Assert-Equal $locked.Count 1 'locked list: one account'
Assert-Equal $locked[0].SamAccountName 'carol' 'locked list: the locked account'

Assert-Equal (@(Search-ADUserAccount -SearchText 'ali').SamAccountName -join ',') 'alice' 'search by logon name'
Assert-Equal (@(Search-ADUserAccount -SearchText 'ALI').Count) 1 'search is case-insensitive'
Assert-Equal (@(Search-ADUserAccount -SearchText 'dave smith').SamAccountName -join ',') 'dave' 'search by display name'
Assert-Equal (@(Search-ADUserAccount -SearchText 'nobody-here').Count) 0 'search with no match is an empty list'
Assert-Equal (@(Search-ADUserAccount -SearchText 'a').Count) 3 'search: three accounts contain an a'
Assert-Equal (@(Search-ADUserAccount -SearchText 'a' -MaxResults 2).Count) 2 'search: MaxResults limits the list'
Assert-Equal (@(Search-ADUserAccount -SearchText "o'brien `"x`"").Count) 0 'search text with quotes does not break the query'
$found = Search-ADUserAccount -SearchText 'carol'
Assert-Equal $found.LockedOut $true 'search result carries LockedOut'
Assert-Equal ($null -ne $found.PasswordLastSet) $true 'search result carries PasswordLastSet'
Assert-Equal $found.Description "Carol's account" 'search result carries Description'

$detail = Get-ADUserDetail -SamAccountName 'dave'
Assert-Equal $detail.Name 'Dave Smith' 'detail: name'
Assert-Equal ($detail.Groups -join ' | ') 'Helpdesk | IT, Ops' 'detail: group names, sorted, comma kept'
Assert-Equal $detail.Enabled $true 'detail: enabled'
Assert-Equal $detail.EmailAddress 'dave@corp.test' 'detail: e-mail was requested'
Assert-Equal ($null -ne $detail.Created) $true 'detail: Created was requested'
Assert-Throws { Get-ADUserDetail -SamAccountName 'ghost' } 'Cannot find an object' 'detail of an unknown account fails'

Write-Host 'Writes' -ForegroundColor Cyan
Reset-FakeAD
$new = New-ADUserAccount -GivenName 'Erin' -Surname 'Lee' -SamAccountName 'erin' -OUPath 'OU=Staff,DC=corp,DC=test'
Assert-Equal $new.SamAccountName 'erin' 'create: result'
$erin = Get-FakeADUserState 'erin'
Assert-Equal $erin.Enabled $true 'create: account is enabled'
Assert-Equal $erin.ChangePasswordAtLogon $true 'create: must change the password at first logon'
Assert-Equal $erin.UserPrincipalName 'erin@corp.test' 'create: UPN uses the domain DNS root'
Assert-Equal $erin.DistinguishedName 'CN=Erin Lee,OU=Staff,DC=corp,DC=test' 'create: lands in the requested OU'
Assert-Equal ((Get-ADUserSummary).TotalUsers) 5 'create: the directory now has five users'
Assert-Throws { New-ADUserAccount -GivenName 'Erin' -Surname 'Lee' -SamAccountName 'erin' } 'already exists' 'create: duplicate account fails'
$before = Get-Snapshot
New-ADUserAccount -GivenName 'Zed' -Surname 'Zed' -SamAccountName 'zed' -WhatIf | Out-Null
Assert-Equal ($null -eq (Get-FakeADUserState 'zed')) $true 'create -WhatIf creates nothing'

Disable-ADUserAccount -SamAccountName 'alice' | Out-Null
Assert-Equal (Get-FakeADUserState 'alice').Enabled $false 'disable'
Enable-ADUserAccount -SamAccountName 'bob' | Out-Null
Assert-Equal (Get-FakeADUserState 'bob').Enabled $true 'enable'
Unlock-ADUserAccount -SamAccountName 'carol' | Out-Null
Assert-Equal (Get-FakeADUserState 'carol').LockedOut $false 'unlock'
Assert-Throws { Disable-ADUserAccount -SamAccountName 'ghost' } 'Cannot find an object' 'disable of an unknown account fails'
Assert-Throws { Unlock-ADUserAccount -SamAccountName 'ghost' } 'Cannot find an object' 'unlock of an unknown account fails'

$before = Get-Snapshot
Disable-ADUserAccount -SamAccountName 'dave' -WhatIf | Out-Null
Enable-ADUserAccount -SamAccountName 'alice' -WhatIf | Out-Null
Unlock-ADUserAccount -SamAccountName 'dave' -WhatIf | Out-Null
Add-ADUserToGroupCustom -SamAccountName 'alice' -GroupName 'Finance' -WhatIf | Out-Null
Remove-ADUserFromGroupCustom -SamAccountName 'dave' -GroupName 'Helpdesk' -WhatIf | Out-Null
Reset-ADUserPassword -SamAccountName 'alice' -NewPassword (ConvertTo-SecureString 'x' -AsPlainText -Force) -WhatIf | Out-Null
Assert-Equal ((Get-Snapshot) -eq $before) $true '-WhatIf on every writer changes nothing'

$secret = 'Zq9-Unique-Secret!'
$sec = ConvertTo-SecureString $secret -AsPlainText -Force
$oldStamp = (Get-FakeADUserState 'bob').PasswordLastSet
$r = Reset-ADUserPassword -SamAccountName 'bob' -NewPassword $sec
Assert-Equal $r.ChangeAtLogon $true 'reset: change at logon is the default'
Assert-Equal (Get-FakeADUserState 'bob').ChangePasswordAtLogon $true 'reset: change-at-logon flag is set in the directory'
Assert-Equal ((Get-FakeADUserState 'bob').PasswordLastSet -gt $oldStamp) $true 'reset: password time moved'
Reset-ADUserPassword -SamAccountName 'carol' -NewPassword $sec -ForceChangeAtLogon $false | Out-Null
Assert-Equal (Get-FakeADUserState 'carol').ChangePasswordAtLogon $false 'reset: change-at-logon can be turned off'
Assert-Equal (@(Get-FakeADCallLog | Where-Object { $_ -like 'Set-ADAccountPassword*Reset=True*' }).Count) 2 'reset: always an administrative reset (-Reset)'
Assert-Equal ((Get-FakeADCallLog) -join "`n").Contains($secret) $false 'reset: the password is not in the AD call log'
Assert-Equal ((Get-Content -Path $logFile -Raw).Contains($secret)) $false 'reset: the password is not in toolkit.log'
Assert-Throws { Reset-ADUserPassword -SamAccountName 'ghost' -NewPassword $sec } 'Cannot find an object' 'reset of an unknown account fails'

Add-ADUserToGroupCustom -SamAccountName 'alice' -GroupName 'Finance' | Out-Null
Assert-Equal ((Get-FakeADUserState 'alice').Members_Of -contains 'Finance') $true 'add to group'
Assert-Equal ((Get-ADUserDetail -SamAccountName 'alice').Groups -join ',') 'Finance' 'add to group: visible in the detail'
Assert-Throws { Add-ADUserToGroupCustom -SamAccountName 'alice' -GroupName 'Finance' } 'already a member' 'add: already a member fails'
Assert-Throws { Add-ADUserToGroupCustom -SamAccountName 'alice' -GroupName 'NoSuchGroup' } 'Cannot find an object' 'add: unknown group fails'
Assert-Throws { Add-ADUserToGroupCustom -SamAccountName 'ghost' -GroupName 'Finance' } 'Cannot find an object' 'add: unknown user fails'
Remove-ADUserFromGroupCustom -SamAccountName 'alice' -GroupName 'Finance' | Out-Null
Assert-Equal ((Get-FakeADUserState 'alice').Members_Of -contains 'Finance') $false 'remove from group'
Assert-Throws { Remove-ADUserFromGroupCustom -SamAccountName 'alice' -GroupName 'Finance' } 'not a member' 'remove: not a member fails'
Assert-Equal (@(Get-FakeADCallLog | Where-Object { $_ -like 'Remove-ADGroupMember*Confirm=False*' }).Count -ge 1) $true 'remove: asks AD not to prompt (-Confirm:$false)'

Write-Host 'Credential and errors' -ForegroundColor Cyan
$cred = New-Object System.Management.Automation.PSCredential('corp\svc-helpdesk', (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
Reset-FakeAD
Disable-ADUserAccount -SamAccountName 'alice' -Credential $cred | Out-Null
Get-DisabledADUsers -Credential $cred | Out-Null
Get-ADUserSummary -Credential $cred | Out-Null
Search-ADUserAccount -SearchText 'a' -Credential $cred | Out-Null
$withCred = @(Get-FakeADCallLog | Where-Object { $_ -like '*Credential=corp\svc-helpdesk*' })
Assert-Equal @(Get-FakeADCallLog).Count 6 'a -Credential run makes the six expected AD calls'
Assert-Equal $withCred.Count 6 'every AD call of a -Credential run carries the credential'
Assert-Equal ((Get-FakeADCallLog) -join "`n").Contains('not-a-real-password') $false 'the credential password is never recorded'
Assert-Equal (@(Get-FakeADCallLog | Where-Object { $_ -like 'Disable-ADAccount*' -and $_ -notlike '*Credential=*' }).Count) 0 'no AD call ran without the credential'

$beforeLog = (Get-Content -Path $logFile -Raw).Length
try { Disable-ADUserAccount -SamAccountName 'ghost' | Out-Null } catch { }
$tail = (Get-Content -Path $logFile -Raw).Substring($beforeLog)
Assert-Equal ($tail -match '\[ERROR\] \[ActiveDirectory\].*ghost') $true 'a failed change is written to toolkit.log as ERROR'

Write-Host 'Module missing' -ForegroundColor Cyan
Remove-Module ActiveDirectory -Force
$empty = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'eat-empty-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $empty -ItemType Directory | Out-Null
$env:PSModulePath = $empty
Assert-Equal (Test-ADModuleAvailable) $false 'without the module the toolkit reports it unavailable'
Assert-Equal ($null -eq (Get-DisabledADUsers -WarningAction SilentlyContinue)) $true 'read without the module returns nothing instead of crashing'
Assert-Equal ($null -eq (Disable-ADUserAccount -SamAccountName 'alice' -WarningAction SilentlyContinue)) $true 'write without the module returns nothing instead of crashing'
$env:PSModulePath = $savedModulePath
Remove-Item -Path $empty -Recurse -Force

Write-Host ''
$colour = if ($script:fail -eq 0) { 'Green' } else { 'Red' }
Write-Host ("Result: {0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $colour
if ($script:fail -gt 0) { exit 1 }
