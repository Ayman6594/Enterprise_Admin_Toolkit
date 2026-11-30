<#
.SYNOPSIS
    Background task engine for the Operations Console (v5.0).

.DESCRIPTION
    WPF has one UI thread. Anything slow that runs on it (CIM queries, the
    Security event log, AD) freezes the window. This module runs work in a
    RunspacePool and hands results back to the UI thread:

        UI thread                         pool runspace (other thread)
        ---------                         ----------------------------
        Start-ConsoleTask  -------------> imports toolkit modules once,
              |                           runs the script block
              |   (returns immediately)           |
        DispatcherTimer tick                      |
              |                                   v
        Update-ConsoleTasks <---- finished? EndInvoke -> output/errors/warnings
              |
        OnComplete callback (runs on the UI thread, so it may touch controls)

    No UI code lives here, so the engine can be tested without WPF.
    Task script blocks run in a separate runspace: they cannot see variables
    of the caller. Pass data through -ArgumentList.
#>

$Script:Engine = $null

# Executed inside every pool runspace before the task itself.
# Modules are imported once per runspace (runspaces are reused by the pool).
$Script:TaskWrapper = @'
param($ModulePaths, $ExtraModules, $TaskScript, $TaskArgs)
$loadedPaths = @(Get-Module | ForEach-Object { $_.Path })
foreach ($path in $ModulePaths) {
    if ($loadedPaths -notcontains $path) {
        Import-Module -Name $path -Global -DisableNameChecking -ErrorAction Stop
    }
}
foreach ($name in $ExtraModules) {
    if (-not (Get-Module -Name $name)) {
        Import-Module -Name $name -DisableNameChecking -ErrorAction Stop
    }
}
$taskBlock = [scriptblock]::Create($TaskScript)
& $taskBlock @TaskArgs
'@

function Get-CleanErrorText {
    # When a toolkit function runs with -ErrorAction Stop, PowerShell wraps the real
    # message in a long generic sentence that hides the cause in narrow columns.
    param([string]$Text)
    $t = [string]$Text
    $t = $t -replace '^The running command stopped because the preference variable "ErrorActionPreference" or common parameter is set to Stop:\s*', ''
    $t = $t -replace '^La commande en cours.*?\bStop\s*:\s*', ''
    return $t.Trim()
}

function Get-RootMessage {
    param([System.Exception]$Exception)
    $ex = $Exception
    while ($null -ne $ex.InnerException) { $ex = $ex.InnerException }
    return $ex.Message
}

function Get-ToolkitModulePath {
    <#
    .SYNOPSIS
        Full paths of the toolkit modules a background runspace must import (order matters: Logging first).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RootPath,
        [switch]$IncludeActiveDirectory
    )

    $layout = @(
        @('Core', 'Logging.psm1'),
        @('Core', 'Prerequisites.psm1'),
        @('Modules', 'Network', 'NetworkTools.psm1'),
        @('Modules', 'System', 'SystemTools.psm1'),
        @('Modules', 'Security', 'EventLogMonitoring.psm1'),
        @('Modules', 'Security', 'SecurityAuditing.psm1'),
        @('Modules', 'Security', 'IncidentResponse.psm1'),
        @('Modules', 'Monitoring', 'HealthMonitoring.psm1'),
        @('Modules', 'Monitoring', 'InfrastructureMonitoring.psm1'),
        @('Modules', 'Reports', 'ReportGeneration.psm1'),
        @('Modules', 'Endpoint', 'EndpointSecurity.psm1')
    )
    if ($IncludeActiveDirectory) {
        $layout += , @('Modules', 'ActiveDirectory', 'ADTools.psm1')
    }

    $paths = @()
    foreach ($parts in $layout) {
        $paths += [System.IO.Path]::Combine([string[]](@($RootPath) + $parts))
    }
    return $paths
}

function Initialize-TaskEngine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$ModulePaths,
        [Parameter()][int]$MaxConcurrent = 4
    )

    Stop-TaskEngine

    $pool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, $MaxConcurrent)
    $pool.Open()

    $Script:Engine = @{
        Pool        = $pool
        Jobs        = New-Object System.Collections.ArrayList
        ModulePaths = $ModulePaths
    }
}

function Start-ConsoleTask {
    <#
    .SYNOPSIS
        Runs a script block in the background pool. Returns $true if started, $false if skipped (same -Key already running).
    .PARAMETER OnComplete
        Called on the UI thread as: & $OnComplete $Result $State
        $Result has Success, Output, Errors, Warnings, Duration, Name.
    .PARAMETER State
        Any object handed back to OnComplete (use it instead of closures).
    .PARAMETER Modules
        Extra system modules to import in the runspace first (for example ActiveDirectory).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [Parameter()][object[]]$ArgumentList = @(),
        [Parameter()][string[]]$Modules = @(),
        [Parameter()][scriptblock]$OnComplete,
        [Parameter()][object]$State,
        [Parameter()][string]$Key
    )

    if ($null -eq $Script:Engine) {
        throw "Task engine is not initialized. Call Initialize-TaskEngine first."
    }

    if ($Key) {
        foreach ($existing in $Script:Engine.Jobs) {
            if ($existing.Key -eq $Key) { return $false }
        }
    }

    $ps = [System.Management.Automation.PowerShell]::Create()
    $ps.RunspacePool = $Script:Engine.Pool
    [void]$ps.AddScript($Script:TaskWrapper)
    [void]$ps.AddArgument($Script:Engine.ModulePaths)
    [void]$ps.AddArgument($Modules)
    [void]$ps.AddArgument($ScriptBlock.ToString())
    [void]$ps.AddArgument($ArgumentList)

    $handle = $ps.BeginInvoke()

    [void]$Script:Engine.Jobs.Add(@{
        Name       = $Name
        Key        = $Key
        PS         = $ps
        Handle     = $handle
        OnComplete = $OnComplete
        State      = $State
        Started    = [datetime]::UtcNow
    })
    return $true
}

function ConvertTo-TaskResult {
    param($Job)

    $output   = @()
    $errors   = New-Object System.Collections.Generic.List[string]
    $success  = $true

    try {
        $output = @($Job.PS.EndInvoke($Job.Handle))
    }
    catch {
        $success = $false
        $errors.Add((Get-CleanErrorText -Text (Get-RootMessage -Exception $_.Exception)))
    }

    foreach ($record in $Job.PS.Streams.Error) {
        $text = Get-CleanErrorText -Text $record.ToString()
        if (-not $errors.Contains($text)) { $errors.Add($text) }
    }

    $warnings = @()
    foreach ($w in $Job.PS.Streams.Warning) { $warnings += $w.Message }

    return [PSCustomObject]@{
        Name     = $Job.Name
        Key      = $Job.Key
        Success  = $success
        Output   = $output
        Errors   = @($errors)
        Warnings = $warnings
        Duration = ([datetime]::UtcNow - $Job.Started)
    }
}

function Update-ConsoleTasks {
    <#
    .SYNOPSIS
        Harvests finished tasks and runs their callbacks. Call from a DispatcherTimer tick on the UI thread.
    #>
    [CmdletBinding()]
    param()

    if ($null -eq $Script:Engine) { return 0 }

    $finished = @()
    foreach ($job in $Script:Engine.Jobs) {
        if ($job.Handle.IsCompleted) { $finished += , $job }
    }

    foreach ($job in $finished) {
        $Script:Engine.Jobs.Remove($job)
        $result = ConvertTo-TaskResult -Job $job
        try { $job.PS.Dispose() } catch { }

        if ($job.OnComplete) {
            try { & $job.OnComplete $result $job.State }
            catch {
                Write-ToolkitLog -Message "Callback for task '$($job.Name)' failed: $($_.Exception.Message)" -Level ERROR -Module GUI
            }
        }
    }
    return $finished.Count
}

function Get-ConsoleTaskCount {
    if ($null -eq $Script:Engine) { return 0 }
    # Background "watch" tasks (Key ending in .Watch) run every few seconds and are not shown in the status bar.
    return @($Script:Engine.Jobs | Where-Object { $_.Key -notlike '*.Watch' }).Count
}

function Stop-TaskEngine {
    if ($null -eq $Script:Engine) { return }
    $engine = $Script:Engine
    $Script:Engine = $null

    foreach ($job in $engine.Jobs) {
        # BeginStop does not wait: closing the window must never hang on a slow query.
        try { [void]$job.PS.BeginStop($null, $null) } catch { }
    }
    try { [void]$engine.Pool.BeginClose($null, $null) } catch { }
}

Export-ModuleMember -Function Get-CleanErrorText, Get-ToolkitModulePath, Initialize-TaskEngine, Start-ConsoleTask, Update-ConsoleTasks, Get-ConsoleTaskCount, Stop-TaskEngine
