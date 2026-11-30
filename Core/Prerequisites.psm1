<#
.SYNOPSIS
    Environment prerequisite checks for Enterprise Admin Toolkit modules.

.DESCRIPTION
    Some modules (ActiveDirectory) depend on Windows features/RSAT tools that
    aren't present on every machine. Rather than let Import-Module throw a
    raw "module not found" error deep in the menu, we check up front and
    give the operator a clear, actionable message.
#>

function Test-ADModuleAvailable {
    <#
    .SYNOPSIS
        Checks whether the ActiveDirectory PowerShell module is installed.
    .DESCRIPTION
        The ActiveDirectory module ships with RSAT (Remote Server Administration
        Tools). It is NOT installed by default on Windows 10/11 or on a member
        server without the RSAT-AD-PowerShell feature.
    #>
    [CmdletBinding()]
    param()

    $available = [bool](Get-Module -ListAvailable -Name ActiveDirectory)
    return $available
}

function Get-StandardUserWriteRule {
    <#
    .SYNOPSIS
        Pure rule check: which allow-rules let ordinary users change what is in a folder.
    .PARAMETER Rule
        Objects with Sid (string), Allow (bool) and Rights (int, FileSystemRights).
    .DESCRIPTION
        Ordinary users = Users (S-1-5-32-545), Authenticated Users (S-1-5-11), Everyone (S-1-1-0).
        "Change" = write data, append data, delete, change permissions or take ownership.
    #>
    param($Rule)

    $standard = @('S-1-5-32-545', 'S-1-5-11', 'S-1-1-0')
    $mask = 0x2 -bor 0x4 -bor 0x10000 -bor 0x40000 -bor 0x80000
    return @(@($Rule) | Where-Object { $null -ne $_ -and $_.Allow -and ($standard -contains $_.Sid) -and (([int]$_.Rights -band $mask) -ne 0) })
}

function Get-FolderStandardUserWriteAccess {
    <#
    .SYNOPSIS
        The rules on a folder that let ordinary users change it (empty = safe). Throws when the ACL cannot be read.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $rules = New-Object System.Collections.ArrayList
    foreach ($r in $acl.Access) {
        $sid = $null
        try { $sid = $r.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { continue }
        [void]$rules.Add([PSCustomObject]@{ Sid = $sid; Allow = ($r.AccessControlType -eq 'Allow'); Rights = [int]$r.FileSystemRights; Who = [string]$r.IdentityReference })
    }
    return @(Get-StandardUserWriteRule -Rule @($rules))
}

Export-ModuleMember -Function Test-ADModuleAvailable, Get-StandardUserWriteRule, Get-FolderStandardUserWriteAccess
