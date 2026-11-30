<#
.SYNOPSIS
    Writes the endpoint compliance report to an HTML file. Can register itself as a daily scheduled task.

.DESCRIPTION
    Read-only: it collects facts, scores them with the same rules and thresholds as the console, and writes
    Reports\Compliance-<COMPUTER>-<date>.html. It never changes the system.

    Run it by hand:        .\Tools\New-ScheduledReport.ps1
    Schedule it (admin):   .\Tools\New-ScheduledReport.ps1 -Register -At 07:30
    Remove the schedule:   .\Tools\New-ScheduledReport.ps1 -Unregister

    The task runs as SYSTEM so BitLocker, TPM and Secure Boot can be read. Old reports of this script
    (Compliance-*.html in the output folder) are deleted after -KeepDays days.

.PARAMETER OutputFolder
    Where the HTML goes. Default: Reports\ in the toolkit folder.
#>
[CmdletBinding()]
param(
    [string]$OutputFolder,
    [ValidateRange(1, 3650)][int]$KeepDays = 30,
    [switch]$Register,
    [ValidatePattern('^\d{1,2}:\d{2}$')][string]$At = '07:30',
    [switch]$Unregister,
    [switch]$AllowWritableFolder,
    [string]$TaskName = 'EnterpriseAdminToolkit-ComplianceReport'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'Core\Logging.psm1') -Force
Import-Module (Join-Path $root 'Core\Prerequisites.psm1') -Force

if ($Unregister) {
    if (-not (Test-IsAdmin)) { throw 'Run this from an elevated PowerShell to remove the scheduled task.' }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-ToolkitLog -Message "Scheduled report task '$TaskName' removed" -Level INFO -Module Tools
    Write-Host "Scheduled task '$TaskName' removed."
    return
}

if ($Register) {
    if (-not (Test-IsAdmin)) { throw 'Run this from an elevated PowerShell to create the scheduled task.' }
    # The task runs this script as SYSTEM. If ordinary users can change the script or the modules it loads, they
    # can run code as SYSTEM. Refuse unless the code folders are not writable by ordinary users.
    $codeFolders = @($root, (Join-Path $root 'Core'), (Join-Path $root 'Modules'), (Join-Path $root 'Modules\Endpoint'), (Join-Path $root 'GUI\Engine'), (Join-Path $root 'Config'), (Join-Path $root 'Tools'))
    $unsafe = New-Object System.Collections.ArrayList
    foreach ($folder in $codeFolders) {
        try {
            $hits = @(Get-FolderStandardUserWriteAccess -Path $folder)
            foreach ($h in $hits) { [void]$unsafe.Add(('{0}  <-  {1}' -f $folder, $h.Who)) }
        }
        catch { [void]$unsafe.Add(('{0}  <-  ACL could not be read ({1})' -f $folder, $_.Exception.Message)) }
    }
    if ($unsafe.Count -gt 0) {
        $list = ($unsafe -join ([Environment]::NewLine + '  '))
        if (-not $AllowWritableFolder) {
            $nl = [Environment]::NewLine
            throw ("Refusing to create a SYSTEM task: ordinary users can change the code it would run:" + $nl + "  " + $list + $nl + "Install the toolkit under C:\Program Files (ordinary users cannot write there), or restrict these folders. For a lab only, add -AllowWritableFolder.")
        }
        Write-ToolkitLog -Message "Scheduled task created although ordinary users can change its code (-AllowWritableFolder): $($unsafe -join '; ')" -Level WARN -Module Tools
        Write-Warning 'Ordinary users can change the code this SYSTEM task runs. Lab use only.'
    }
    $taskArgs = '-NoProfile -ExecutionPolicy RemoteSigned -File "{0}" -KeepDays {1}' -f $PSCommandPath, $KeepDays
    if ($OutputFolder) { $taskArgs += ' -OutputFolder "{0}"' -f $OutputFolder }
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $taskArgs
    $trigger = New-ScheduledTaskTrigger -Daily -At $At
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    Write-ToolkitLog -Message "Scheduled report task '$TaskName' registered (daily at $At, as SYSTEM)" -Level SUCCESS -Module Tools
    Write-Host "Scheduled task '$TaskName' created: daily at $At as SYSTEM."
    return
}

# Everything below runs unattended (scheduled task, SYSTEM): a failure must leave a line in the log, not just exit code 1.
try {
    foreach ($path in (Get-ChildItem -Path (Join-Path $root 'Modules\Endpoint') -Filter *.psm1), (Get-Item (Join-Path $root 'GUI\Engine\ConsoleConfig.psm1'))) {
        Import-Module -Name $path.FullName -Force -DisableNameChecking
    }
    $config = Get-ConsoleConfig -RootPath $root
    $threshold = @{}
    foreach ($k in 'SignatureWarnDays', 'SignatureCriticalDays', 'QuickScanWarnDays', 'PatchWarnDays', 'PatchCriticalDays', 'CertWarnDays', 'UptimeWarnDays') { $threshold[$k] = $config.Endpoint[$k] }

    $checks = @(ConvertTo-ComplianceCheck -Raw (Get-ComplianceRaw) -Threshold $threshold)
    $policy = @(Get-DevicePolicyAssessment -Raw (Get-DevicePolicyRaw))
    $all = @($checks + $policy)
    $score = Get-ComplianceScore -Check $all

    if (-not $OutputFolder) { $OutputFolder = Join-Path $root 'Reports' }
    if (-not (Test-Path -LiteralPath $OutputFolder)) { New-Item -Path $OutputFolder -ItemType Directory -Force | Out-Null }
    $file = Join-Path $OutputFolder ('Compliance-{0}-{1}.html' -f $env:COMPUTERNAME, (Get-Date).ToString('yyyyMMdd-HHmm'))
    $html = ConvertTo-ComplianceReportHtml -Check $all -Score $score -ComputerName $env:COMPUTERNAME
    [System.IO.File]::WriteAllText($file, $html, (New-Object System.Text.UTF8Encoding($false)))

    $cutoff = (Get-Date).AddDays(-$KeepDays)
    Get-ChildItem -Path $OutputFolder -Filter 'Compliance-*.html' -File | Where-Object { $_.LastWriteTime -lt $cutoff } | Remove-Item -Force

    Write-ToolkitLog -Message "Scheduled compliance report written to $file (score $($score.Percent)%, $($score.Critical) critical)" -Level SUCCESS -Module Tools
    Write-Host "Report written: $file"
}
catch {
    Write-ToolkitLog -Message "Scheduled compliance report failed: $($_.Exception.Message)" -Level ERROR -Module Tools
    Write-Host "Report failed: $($_.Exception.Message)"
    exit 1
}
