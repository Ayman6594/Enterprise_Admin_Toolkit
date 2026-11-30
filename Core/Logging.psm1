<#
.SYNOPSIS
    Centralized logging for the Enterprise Admin Toolkit.

.DESCRIPTION
    Every module calls Write-ToolkitLog instead of Write-Host, so every
    action taken by the toolkit (network reset, AD change, security query...)
    leaves an audit trail in Logs\toolkit.log.

    This is a proper PowerShell MODULE (not a dot-sourced .ps1) so that its
    functions are registered globally in the session - dot-sourcing only
    shares functions with the specific script that did the dot-sourcing,
    which is NOT visible to other imported modules (NetworkTools.psm1,
    ADTools.psm1, etc.) running in their own isolated module scope.
    Import-Module registers functions globally, so every other module can
    call Write-ToolkitLog / Test-IsAdmin regardless of which file defines them.
#>

$Script:LogPath = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath "Logs\toolkit.log"

function Write-ToolkitLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter()]
        [ValidateSet("INFO", "WARN", "ERROR", "SUCCESS")]
        [string]$Level = "INFO",

        [Parameter()]
        [string]$Module = "Core"
    )

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $user      = $env:USERNAME
    $logLine   = "[$timestamp] [$Level] [$Module] [$user] $Message"

    try {
        $logDir = Split-Path -Path $Script:LogPath -Parent
        if (-not (Test-Path $logDir)) {
            New-Item -Path $logDir -ItemType Directory -Force | Out-Null
        }

        # The v5.0 GUI runs several queries in parallel background runspaces,
        # and Add-Content takes an exclusive lock on the file - two runspaces
        # logging at the same instant would make one of them fail. A named
        # mutex serializes the writers (it is shared across runspaces of the
        # same Windows session). Single-threaded callers pay almost nothing.
        $mutex   = New-Object System.Threading.Mutex($false, "Local\EnterpriseAdminToolkitLog")
        $hasLock = $false
        try {
            try { $hasLock = $mutex.WaitOne(3000) }
            catch [System.Threading.AbandonedMutexException] { $hasLock = $true }

            Add-Content -Path $Script:LogPath -Value $logLine -ErrorAction Stop
        }
        finally {
            if ($hasLock) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
    }
    catch {
        Write-Warning "Could not write to log file: $($_.Exception.Message)"
    }

    switch ($Level) {
        "INFO"    { Write-Host $logLine -ForegroundColor Gray }
        "WARN"    { Write-Host $logLine -ForegroundColor Yellow }
        "ERROR"   { Write-Host $logLine -ForegroundColor Red }
        "SUCCESS" { Write-Host $logLine -ForegroundColor Green }
    }
}

function Test-IsAdmin {
    <#
    .SYNOPSIS
        Checks if the current PowerShell session is running elevated.
    #>
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ItemCount {
    <#
    .SYNOPSIS
        Null-safe item count that behaves the same for 0, 1, or many results.
    .DESCRIPTION
        A function that returns exactly one custom object hands the caller a
        bare object, and a bare PSCustomObject has no .Count property in
        Windows PowerShell 5.1 - so "$result.Count" came out blank for a
        single result. Wrapping in @() fixes the single-object case but makes
        @($null).Count equal 1, which would turn "no results" into "1".
        This helper handles both.
    #>
    param($InputObject)

    if ($null -eq $InputObject) { return 0 }
    return @($InputObject).Count
}

Export-ModuleMember -Function Write-ToolkitLog, Test-IsAdmin, Get-ItemCount
