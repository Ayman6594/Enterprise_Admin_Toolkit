<#
.SYNOPSIS
    Logic tests for the v5.0 console (no window needed): config loading,
    alert rules, tile models and the background task engine.

.DESCRIPTION
    Run:  .\Tests\Test-ConsoleLogic.ps1
    Works in Windows PowerShell 5.1 and PowerShell 7. It does NOT test XAML
    or WPF behaviour - that needs the real window.
#>

[CmdletBinding()]
param()

$root = Split-Path -Path $PSScriptRoot -Parent
$script:pass = 0
$script:fail = 0

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ("$Actual" -eq "$Expected") { $script:pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  FAIL  $Name  (expected '$Expected', got '$Actual')" -ForegroundColor Red }
}

Import-Module ([System.IO.Path]::Combine($root, 'Core', 'Logging.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'Core', 'Audit.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'Core', 'Prerequisites.psm1')) -Force -DisableNameChecking
foreach ($m in 'ConsoleConfig', 'SettingsStore', 'AsyncTasks', 'UiHelpers', 'DetailWindow', 'Access', 'Shell') {
    Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Engine', "$m.psm1")) -Force -DisableNameChecking
}
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'DashboardPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'NetworkPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'SystemPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'SecurityPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'MonitoringPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'ActiveDirectoryPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'ReportsPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'LogsPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'SettingsPage.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'EndpointPage.psm1')) -Force -DisableNameChecking

# ---------------------------------------------------------------- config
Write-Host "`nConfig" -ForegroundColor Cyan
$cfg = Get-ConsoleConfig -RootPath $root
Assert-Equal $cfg.GUI.AutoRefreshSeconds 60 'AutoRefreshSeconds comes from config.psd1'
Assert-Equal $cfg.Dashboard.FailedLogonCritical 20 'Dashboard thresholds loaded'
Assert-Equal $cfg.Network.DefaultPingCount 4 'existing config keys are preserved'
Assert-Equal $cfg.Security.ScanSampleSize 500 'Security defaults loaded'
Assert-Equal $cfg.Monitoring.MaxHosts 30 'Monitoring defaults loaded'
Assert-Equal $cfg.Logs.MaxLines 5000 'Logs defaults loaded'

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("eat-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($tmp, 'Config')) -Force | Out-Null
Set-Content -Path ([System.IO.Path]::Combine($tmp, 'Config', 'config.psd1')) -Value '@{ GUI = @{ AutoRefreshSeconds = 2; MaxConcurrentTasks = 99 } }'
$low = Get-ConsoleConfig -RootPath $tmp
Assert-Equal $low.GUI.AutoRefreshSeconds 15 'refresh interval is clamped to 15 s minimum'
Assert-Equal $low.GUI.MaxConcurrentTasks 8 'concurrency is clamped to 8'
Assert-Equal $low.Dashboard.RecentFailedLogonRows 8 'missing sections fall back to defaults'
Assert-Equal $low.Security.DefaultHours 24 'missing Security section falls back to defaults'
Assert-Equal $low.Monitoring.RefreshSeconds 60 'missing Monitoring section falls back to defaults'
Set-Content -Path ([System.IO.Path]::Combine($tmp, 'Config', 'config.local.psd1')) -Value '@{ Logs = @{ MaxLines = 5; LiveRefreshSeconds = 0 } }'
$logClamp = Get-ConsoleConfig -RootPath $tmp
Assert-Equal $logClamp.Logs.MaxLines 100 'log MaxLines is clamped to 100 minimum'
Assert-Equal $logClamp.Logs.LiveRefreshSeconds 1 'log live refresh is at least 1 s'
Set-Content -Path ([System.IO.Path]::Combine($tmp, 'Config', 'config.local.psd1')) -Value '@{ Dashboard = @{ FailedLogonWarning = 1 } }'
$local = Get-ConsoleConfig -RootPath $tmp
Assert-Equal $local.Dashboard.FailedLogonWarning 1 'config.local.psd1 overrides'
Assert-Equal $local.Dashboard.FailedLogonCritical 20 'local override keeps sibling keys'
Set-Content -Path ([System.IO.Path]::Combine($tmp, 'Config', 'config.psd1')) -Value '@{ broken'
$broken = Get-ConsoleConfig -RootPath $tmp
Assert-Equal $broken.GUI.AutoRefreshSeconds 60 'a broken config file falls back to defaults'
Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- dashboard models
Write-Host "`nDashboard alert rules and tiles" -ForegroundColor Cyan
$th = $cfg.Dashboard
$state = New-DashboardState
$tiles = Get-DashboardTileModel -State $state -Thresholds $th
Assert-Equal $tiles.Health.Value '...' 'idle state shows loading'
Assert-Equal $tiles.Alerts.Value '...' 'alerts tile waits for first data'

$disk = @(
    [PSCustomObject]@{ Drive = 'C:'; TotalGB = 476; UsedGB = 440; FreeGB = 36; PercentUsed = 92.4; Status = 'CRITICAL' },
    [PSCustomObject]@{ Drive = 'D:'; TotalGB = 100; UsedGB = 20;  FreeGB = 80; PercentUsed = 20;   Status = 'OK' })
$svc = @(
    [PSCustomObject]@{ ServiceName = 'Spooler'; DisplayName = 'Print Spooler'; State = 'Stopped'; Status = 'DOWN' },
    [PSCustomObject]@{ ServiceName = 'EventLog'; DisplayName = 'Windows Event Log'; State = 'Running'; Status = 'OK' })
$health = [PSCustomObject]@{
    OverallStatus = 'ATTENTION NEEDED'; CPULoad = 82; MemoryPercent = 45; UptimeDays = 3.2
    Disks = $disk; Services = $svc
    Issues = @('CPU: WARNING', 'Disk C:: CRITICAL', 'Service Spooler: DOWN')
}
$state.Health.Status = 'Ok'; $state.Health.Data = $health
$state.Services.Status = 'Ok'
$state.Services.Data = @(
    [PSCustomObject]@{ ServiceName = 'Spooler'; DisplayName = 'Print Spooler'; State = 'Stopped'; Status = 'DOWN' },
    [PSCustomObject]@{ ServiceName = 'Dhcp'; DisplayName = 'N/A'; State = 'Not Found'; Status = 'NOT FOUND' })
$state.Failed.Status = 'Ok'
$state.Failed.Data = @(1..25 | ForEach-Object { [PSCustomObject]@{ TargetUserName = if ($_ -le 15) { 'bob' } else { 'amy' }; TimeCreated = Get-Date } })
$state.AD.Status = 'Unavailable'; $state.AD.Message = 'Active Directory module (RSAT) not installed'

$alerts = @(Get-DashboardAlerts -State $state -Thresholds $th)
Assert-Equal @($alerts | Where-Object { $_.Severity -eq 'CRITICAL' }).Count 3 'critical: disk, Spooler (deduplicated), failed logons'
Assert-Equal @($alerts | Where-Object { $_.Severity -eq 'WARNING' }).Count 2 'warning: CPU, Dhcp not found'
Assert-Equal $alerts[0].Severity 'CRITICAL' 'critical alerts sort first'
Assert-Equal @($alerts | Where-Object { $_.Message -like '*Spooler*' }).Count 1 'a service seen by two queries alerts once'

$tiles = Get-DashboardTileModel -State $state -Thresholds $th
Assert-Equal $tiles.Health.Value 'Attention' 'health tile'
Assert-Equal $tiles.Health.Level 'CRITICAL' 'health level follows worst issue'
Assert-Equal $tiles.Storage.Value '92.4%' 'storage tile shows the fullest drive'
Assert-Equal $tiles.Failed.Value '25' 'failed logon count'
Assert-Equal $tiles.Failed.Level 'CRITICAL' 'failed logons >= critical threshold'
Assert-Equal ($tiles.Failed.Sub -like '*bob (15)*') $true 'top offender is named'
Assert-Equal $tiles.Users.Level 'NA' 'AD unavailable is neutral, not red'
Assert-Equal $tiles.Alerts.Value '3' 'alerts tile counts criticals'

$state.AD.Status = 'Ok'
$state.AD.Data = [PSCustomObject]@{ DomainName = 'corp.local'; TotalUsers = 12; EnabledUsers = 10; DisabledUsers = 2; LockedOutUsers = 1 }
$tiles = Get-DashboardTileModel -State $state -Thresholds $th
Assert-Equal $tiles.Users.Value '12' 'domain users'
Assert-Equal $tiles.Locked.Level 'WARNING' 'locked accounts warn'
Assert-Equal @(Get-DashboardAlerts -State $state -Thresholds $th | Where-Object { $_.Source -eq 'Active Directory' }).Count 1 'locked accounts raise an alert'

$state.Failed.Status = 'Ok'; $state.Failed.Data = @()
Assert-Equal (Get-DashboardTileModel -State $state -Thresholds $th).Failed.Value '0' 'no failed logons shows 0, not 1 (empty array)'
$state.Failed.Status = 'Unavailable'; $state.Failed.Message = 'Reading the Security log requires Administrator rights.'
Assert-Equal (Get-DashboardTileModel -State $state -Thresholds $th).Failed.Level 'NA' 'access denied is neutral'
$state.Health.Status = 'Error'; $state.Health.Message = 'RPC server unavailable'
Assert-Equal (Get-DashboardTileModel -State $state -Thresholds $th).Health.Value '!' 'query error is visible'
Assert-Equal @(Get-DashboardAlerts -State $state -Thresholds $th | Where-Object { $_.Source -eq 'Dashboard' }).Count 1 'query error raises a warning'

Assert-Equal (Format-InvariantNumber -Value 43.5) '43.5' 'XAML numbers use a dot'


# ---------------------------------------------------------------- detail views
Write-Host "`nDetail views" -ForegroundColor Cyan
$extra = New-DashboardExtraState
$memModel = Get-DashboardDetail -Key 'Memory' -State $state -Extra $extra -Thresholds $th -ComputerName 'PC1'
Assert-Equal ($memModel.Sections[1].Note -like 'Loading*') $true 'memory slots show Loading before data arrives'

$extra.Memory.Status = 'Ok'
$extra.Memory.Data = [PSCustomObject]@{ TotalGB = 32; SlotsTotal = 4; SlotsUsed = 2; MaxCapacityGB = 64; Slots = @(
    [PSCustomObject]@{ Slot = 'DIMM A1'; Bank = 'BANK 0'; CapacityGB = 16; SpeedMHz = 3200; Type = 'DDR4'; Manufacturer = 'Kingston'; PartNumber = 'KF3200'; Status = 'Installed' },
    [PSCustomObject]@{ Slot = 'DIMM B1'; Bank = 'BANK 2'; CapacityGB = 16; SpeedMHz = 3200; Type = 'DDR4'; Manufacturer = 'Kingston'; PartNumber = 'KF3200'; Status = 'Installed' },
    [PSCustomObject]@{ Slot = '(empty slot 1)'; Bank = ''; CapacityGB = 0; SpeedMHz = $null; Type = ''; Manufacturer = ''; PartNumber = ''; Status = 'Empty' },
    [PSCustomObject]@{ Slot = '(empty slot 2)'; Bank = ''; CapacityGB = 0; SpeedMHz = $null; Type = ''; Manufacturer = ''; PartNumber = ''; Status = 'Empty' }) }
$extra.TopMem.Status = 'Ok'; $extra.TopMem.Data = @([PSCustomObject]@{ Name = 'chrome'; CPU = 10; MemoryMB = 900 })
$memModel = Get-DashboardDetail -Key 'Memory' -State $state -Extra $extra -Thresholds $th -ComputerName 'PC1'
$slotSection = $memModel.Sections | Where-Object { $_.Heading -like 'Memory modules*' }
Assert-Equal @($slotSection.Rows).Count 4 'memory detail lists 2 installed + 2 empty slots'
Assert-Equal $slotSection.Rows[0].Capacity_GB 16 'slot 1 capacity'
Assert-Equal $slotSection.Rows[2].Capacity_GB '-' 'empty slot has no capacity'
Assert-Equal (($memModel.Sections[0].Pairs | Where-Object { $_.Label -eq 'Memory slots' }).Value) '2 of 4 used' 'slot summary'
Assert-Equal (($memModel.Sections[0].Pairs | Where-Object { $_.Label -eq 'Installed' }).Value) '32 GB' 'installed total'

$text = Format-DetailText -Model $memModel
Assert-Equal ($text -match "DIMM A1\s+BANK 0\s+16\s+3200") $true 'copy text is tab-separated per slot'
$csv = ConvertTo-DetailCsvText -Model $memModel
Assert-Equal ($csv -match '"DIMM B1","BANK 2","16","3200","DDR4"') $true 'CSV contains the slot rows'
$csvOne = ConvertTo-DetailCsvText -Model (Get-LogDetailModel -Row @([PSCustomObject]@{ Time = 't'; Level = 'INFO'; Module = 'm'; User = 'u'; Message = 'x' }))
Assert-Equal ($csvOne.StartsWith('"Time","Level"')) $true 'one-table CSV starts with its header row'
Assert-Equal ($csv.Contains('# ')) $true 'multi-section CSV keeps section headings'

$state.Health.Status = 'Ok'
foreach ($k in 'Health', 'Storage', 'Cpu', 'Failed', 'Users', 'Locked', 'Services', 'Alerts') {
    $m = Get-DashboardDetail -Key $k -State $state -Extra $extra -Thresholds $th -ComputerName 'PC1'
    Assert-Equal (@($m.Sections).Count -ge 1) $true "detail model builds for '$k'"
}
$state.AD.Status = 'Unavailable'; $state.AD.Message = 'Active Directory module (RSAT) not installed'
$u = Get-DashboardDetail -Key 'Users' -State $state -Extra $extra -Thresholds $th
Assert-Equal ($u.Sections[0].Note -like '*Add-WindowsCapability*') $true 'AD unavailable detail explains how to install RSAT'
$state.Failed.Status = 'Ok'
$state.Failed.Data = @(1..3 | ForEach-Object { [PSCustomObject]@{ TargetUserName = 'bob'; WorkstationName = 'PC9'; IpAddress = '10.0.0.5'; FailureReason = 'bad password'; TimeCreated = Get-Date } })
$f = Get-DashboardDetail -Key 'Failed' -State $state -Extra $extra -Thresholds $th
Assert-Equal (($f.Sections | Where-Object { $_.Heading -eq 'By account' }).Rows[0].Attempts) 3 'failed logons grouped by account'
Assert-Equal @(Get-DashboardDetailFetcher -Key 'Memory' -ADAvailable $false).Count 2 'memory needs two background queries'
Assert-Equal @(Get-DashboardDetailFetcher -Key 'Locked' -ADAvailable $false).Count 0 'locked-user query is skipped without AD'

# physical memory function with mocked CIM data
function global:Get-CimInstance {
    param($ClassName, $ErrorAction, $ComputerName)
    if ($ClassName -eq 'Win32_PhysicalMemory') {
        1, 2 | ForEach-Object { [PSCustomObject]@{ DeviceLocator = "DIMM $_"; BankLabel = "BANK $_"; Capacity = 16GB; ConfiguredClockSpeed = 3200; Speed = 3200; SMBIOSMemoryType = 26; MemoryType = 0; Manufacturer = 'Kingston '; PartNumber = 'KF3200 ' } }
    }
    else { [PSCustomObject]@{ MemoryDevices = 4; MaxCapacity = 67108864 } }
}
Import-Module ([System.IO.Path]::Combine($root, 'Modules', 'Monitoring', 'HealthMonitoring.psm1')) -Force -DisableNameChecking
Import-Module ([System.IO.Path]::Combine($root, 'Modules', 'Endpoint', 'EndpointSecurity.psm1')) -Force -DisableNameChecking
$pm = Get-PhysicalMemoryInfo
Remove-Item -Path Function:\Get-CimInstance -ErrorAction SilentlyContinue
Assert-Equal $pm.TotalGB 32 'Get-PhysicalMemoryInfo total'
Assert-Equal "$($pm.SlotsUsed)/$($pm.SlotsTotal)" '2/4' 'Get-PhysicalMemoryInfo slot counts'
Assert-Equal $pm.Slots[0].Type 'DDR4' 'SMBIOS type 26 is DDR4'
Assert-Equal $pm.Slots[0].Manufacturer 'Kingston' 'text fields are trimmed'
Assert-Equal @($pm.Slots | Where-Object { $_.Status -eq 'Empty' }).Count 2 'empty slots are reported'
Assert-Equal $pm.MaxCapacityGB 64 'maximum capacity in GB'


# ---------------------------------------------------------------- network page
Write-Host "`nNetwork page" -ForegroundColor Cyan
foreach ($ok in '8.8.8.8', 'example.com', 'srv-01.corp.local', '::1', '[fe80::1]') { Assert-Equal (Test-NetworkHostInput -Value $ok) $true "host accepted: $ok" }
foreach ($bad in '', '   ', 'a b', 'host;calc', 'x|y', 'a&b', '$(whoami)', ('a' * 300)) { Assert-Equal (Test-NetworkHostInput -Value $bad) $false "host rejected: '$bad'".Substring(0, [Math]::Min(40, "host rejected: '$bad'".Length)) }
Assert-Equal (ConvertTo-NetworkPort -Value ' 443 ') 443 'port parsed'
Assert-Equal (ConvertTo-NetworkPort -Value '0') $null 'port 0 rejected'
Assert-Equal (ConvertTo-NetworkPort -Value '70000') $null 'port 70000 rejected'
Assert-Equal (ConvertTo-NetworkPort -Value 'abc') $null 'non-numeric port rejected'

function New-FakeResult { param($Output = @(), [bool]$Success = $true, $Errors = @(), $Warnings = @()) [PSCustomObject]@{ Success = $Success; Output = $Output; Errors = $Errors; Warnings = $Warnings } }

$ping = New-FakeResult -Output @([PSCustomObject]@{ TargetHost = '8.8.8.8'; Sent = 10; Received = 8; PacketLossPercent = 20; MinMs = 10; AvgMs = 12.5; MaxMs = 20; JitterMs = 2 })
$m = Get-NetworkResultModel -Tool Ping -Target '8.8.8.8' -Result $ping
Assert-Equal (($m.Sections[0].Pairs | Where-Object { $_.Label -eq 'Packet loss' }).Level) 'CRITICAL' '20% loss is critical'
Assert-Equal (($m.Sections[0].Pairs | Where-Object { $_.Label -like 'Latency*' }).Value) '10 / 12.5 / 20 ms' 'latency summary'
$ping0 = New-FakeResult -Output @([PSCustomObject]@{ TargetHost = 'x'; Sent = 10; Received = 0; PacketLossPercent = 100; MinMs = $null; AvgMs = $null; MaxMs = $null; JitterMs = $null })
Assert-Equal ((Get-NetworkResultModel -Tool Ping -Target 'x' -Result $ping0).Sections[0].Note -like 'No replies*') $true '100% loss explains itself'
$failedResult = New-FakeResult -Success $false -Errors @('No such host is known')
Assert-Equal ((Get-NetworkResultModel -Tool Dns -Target 'nope' -Result $failedResult).Sections[0].Note -like '*No such host*DNS servers*') $true 'DNS failure shows the error and a hint'

$trace = New-FakeResult -Output @([PSCustomObject]@{ ComputerName = 'example.com'; RemoteAddress = '93.184.216.34'; TraceRoute = @('192.168.1.1', '10.0.0.1', '93.184.216.34') })
$m = Get-NetworkResultModel -Tool Trace -Target 'example.com' -Result $trace
Assert-Equal @($m.Sections[1].Rows).Count 3 'traceroute lists every hop'
Assert-Equal $m.Sections[1].Rows[2].Hop 3 'hops are numbered from 1'

$dns = New-FakeResult -Output @([PSCustomObject]@{ Name = 'example.com'; Type = 'A'; IPAddress = '93.184.216.34' })
Assert-Equal (Get-NetworkResultModel -Tool Dns -Target 'example.com' -Result $dns).Sections[0].Rows[0].Address '93.184.216.34' 'DNS record address'
Assert-Equal ((Get-NetworkResultModel -Tool Dns -Target 'x' -Result (New-FakeResult)).Sections[0].Note) 'No records returned.' 'empty DNS answer'

$portOpen = New-FakeResult -Output @([PSCustomObject]@{ TargetHost = 'srv'; Port = 3389; TcpTestSucceeded = $true; RemoteAddress = '10.0.0.5' })
$m = Get-NetworkResultModel -Tool Port -Target 'srv' -Port 3389 -Result $portOpen
Assert-Equal (($m.Sections[0].Pairs | Where-Object { $_.Label -eq 'Result' }).Level) 'OK' 'open port is OK'
Assert-Equal (($m.Sections[0].Pairs | Where-Object { $_.Label -like 'Port is normally*' }).Value) 'Remote Desktop (RDP)' 'well-known port is named'
$portClosed = New-FakeResult -Output @([PSCustomObject]@{ TargetHost = 'srv'; Port = 12345; TcpTestSucceeded = $false; RemoteAddress = '10.0.0.5' })
$m = Get-NetworkResultModel -Tool Port -Target 'srv' -Port 12345 -Result $portClosed
Assert-Equal (($m.Sections[0].Pairs | Where-Object { $_.Label -eq 'Result' }).Level) 'CRITICAL' 'closed port is critical'
Assert-Equal @($m.Sections[0].Pairs | Where-Object { $_.Label -like 'Port is normally*' }).Count 0 'unknown port has no description'

$up   = [PSCustomObject]@{ Target = 'Cloudflare DNS (1.1.1.1)'; Reachable = $true;  AvgLatencyMs = 12 }
$down = [PSCustomObject]@{ Target = 'Google DNS (8.8.8.8)';     Reachable = $false; AvgLatencyMs = $null }
Assert-Equal (Get-InternetStatusRow -Result (New-FakeResult -Output @($up, $up)))[0].Level 'OK' 'all targets up'
Assert-Equal (Get-InternetStatusRow -Result (New-FakeResult -Output @($up, $down)))[0].Level 'WARNING' 'one target down'
Assert-Equal (Get-InternetStatusRow -Result (New-FakeResult -Output @($down, $down)))[0].Level 'CRITICAL' 'all targets down'
Assert-Equal @(Get-InternetStatusRow -Result (New-FakeResult -Output @($up, $down))).Count 3 'summary row plus one row per target'
Assert-Equal @(Get-InternetStatusRow -Result $failedResult)[0].Level 'CRITICAL' 'failed test is critical'

foreach ($id in 'renew', 'winsock', 'tcpip') {
    $def = Get-NetworkActionDefinition -Id $id
    Assert-Equal "$($def.Admin)/$([bool]$def.Confirm)" 'True/True' "'$id' needs admin and a confirmation"
}
foreach ($id in 'flush', 'settings', 'troubleshooter', 'devmgr') { Assert-Equal (Get-NetworkActionDefinition -Id $id).Admin $false "'$id' does not need admin" }
Assert-Equal ((Get-NetworkActionDefinition -Id 'tcpip').Confirm -like '*reboot*') $true 'TCP/IP reset warns about reboot'


# ---------------------------------------------------------------- system page
Write-Host "`nSystem page" -ForegroundColor Cyan
foreach ($p in 'RpcSs', 'DcomLaunch', 'LSM', 'SamSs', 'rpcss') { Assert-Equal (Test-ProtectedService -Name $p) $true "'$p' is protected" }
foreach ($p in 'Spooler', 'Dnscache', 'wuauserv', 'W32Time') { Assert-Equal (Test-ProtectedService -Name $p) $false "'$p' can be restarted" }

Assert-Equal (ConvertTo-RowFilter -Text '') '' 'empty filter is no filter'
Assert-Equal (ConvertTo-RowFilter -Text 'spool') "Service LIKE '%spool%' OR Display_name LIKE '%spool%'" 'plain filter'
$rows = @(
    [PSCustomObject]@{ Service = 'Spooler';  Display_name = 'Print Spooler';  Start_type = 'Automatic' },
    [PSCustomObject]@{ Service = 'Dnscache'; Display_name = 'DNS Client';     Start_type = 'Automatic' },
    [PSCustomObject]@{ Service = 'odd';      Display_name = "O'Reilly [x] 100%*"; Start_type = 'Manual' })
$view = ConvertTo-UiDataView -InputObject $rows -Property 'Service', 'Display_name', 'Start_type'
$view.RowFilter = ConvertTo-RowFilter -Text 'spool';  Assert-Equal $view.Count 1 'filter matches service name (case-insensitive)'
$view.RowFilter = ConvertTo-RowFilter -Text 'dns cl'; Assert-Equal $view.Count 1 'filter matches display name'
$view.RowFilter = ConvertTo-RowFilter -Text "O'Re";   Assert-Equal $view.Count 1 'a quote in the filter does not break it'
$view.RowFilter = ConvertTo-RowFilter -Text '[x]';    Assert-Equal $view.Count 1 'brackets are matched literally'
$view.RowFilter = ConvertTo-RowFilter -Text '100%*';  Assert-Equal $view.Count 1 'wildcards are matched literally'
$view.RowFilter = ConvertTo-RowFilter -Text 'zzz';    Assert-Equal $view.Count 0 'no match gives an empty list'

$info = [PSCustomObject]@{ ComputerName = 'PC1'; OS = 'Windows 10 Pro'; OSVersion = '10.0.19045'; Manufacturer = 'Dell'; Model = 'Latitude'; CPU = 'Intel i7'; TotalRAMGB = 32; LastBoot = [datetime]'2026-10-20 08:30'; UptimeDays = 5.2 }
$pairs = @(Get-SystemInfoPair -Info $info)
Assert-Equal $pairs.Count 7 'seven system info lines'
Assert-Equal ($pairs | Where-Object { $_.Label -eq 'Installed RAM' }).Value '32 GB' 'RAM line'
Assert-Equal ($pairs | Where-Object { $_.Label -eq 'Last boot' }).Value '2026-10-20 08:30' 'boot time is formatted'
$disks = @([PSCustomObject]@{ Drive = 'C:'; TotalGB = 100; UsedGB = 95; FreeGB = 5; PercentUsed = 95; Status = 'CRITICAL' })
$dm = Get-SystemDetailModel -Info $info -Disks $disks -ComputerName 'PC1'
Assert-Equal @($dm.Sections).Count 2 'system detail has system + disks'
Assert-Equal $dm.Sections[1].Rows[0].Percent_Used 95 'disk row'
Assert-Equal @((Get-SystemDetailModel -Info $null -Disks @() -ComputerName 'PC1').Sections).Count 0 'no data gives no sections'
Assert-Equal (ConvertTo-DiskLevel -Status 'WARNING') 'WARNING' 'disk level mapping'

Assert-Equal ((Get-SoftwareModel -Result $null).Sections[0].Note -like 'Reading*') $true 'software model shows loading first'
$sw = New-FakeResult -Output @(
    [PSCustomObject]@{ DisplayName = '7-Zip'; DisplayVersion = '23.01'; Publisher = 'Igor Pavlov'; InstallDate = '20260115' },
    [PSCustomObject]@{ DisplayName = 'Tool'; DisplayVersion = '1.0'; Publisher = ''; InstallDate = $null })
$sm = Get-SoftwareModel -Result $sw
Assert-Equal @($sm.Sections[0].Rows).Count 2 'software rows'
Assert-Equal $sm.Sections[0].Rows[0].Installed '2026-01-15' 'install date is formatted'
Assert-Equal ((Get-SoftwareModel -Result (New-FakeResult -Success $false -Errors @('Access denied'))).Sections[0].Note -like '*Access denied*') $true 'software failure is explained'



# security log access (found on a standard-user run: the tile showed a red error instead of "needs admin")
Write-Host "`nSecurity log access" -ForegroundColor Cyan
$denied = [PSCustomObject]@{ Success = $false; Errors = @('Could not retrieve information about the Security log. Error: Attempted to perform an unauthorized operation.'); Warnings = @() }
Assert-Equal (Test-SecurityLogDenied -Result $denied -IsAdmin $true) $true 'unauthorized exception is "needs admin" even for an admin session'
$frDenied = [PSCustomObject]@{ Success = $false; Errors = @("L'acc$([char]0xE8)s est refus$([char]0xE9)"); Warnings = @() }
Assert-Equal (Test-SecurityLogDenied -Result $frDenied -IsAdmin $true) $true 'French access-denied message is recognised'
$warnDenied = [PSCustomObject]@{ Success = $true; Errors = @(); Warnings = @('Access denied. Re-launch PowerShell as Administrator.') }
Assert-Equal (Test-SecurityLogDenied -Result $warnDenied -IsAdmin $true) $true 'module warning is recognised'
$rpc = [PSCustomObject]@{ Success = $false; Errors = @('The RPC server is unavailable'); Warnings = @() }
Assert-Equal (Test-SecurityLogDenied -Result $rpc -IsAdmin $true) $false 'an unrelated failure as admin stays an error'
Assert-Equal (Test-SecurityLogDenied -Result $rpc -IsAdmin $false) $true 'any failed read as a standard user means needs admin'
Assert-Equal (Test-SecurityLogDenied -Result ([PSCustomObject]@{ Success = $true; Errors = @(); Warnings = @() }) -IsAdmin $false) $false 'a successful read is never "denied"'


# ---------------------------------------------------------------- security page
Write-Host "`nSecurity page" -ForegroundColor Cyan
Assert-Equal (ConvertTo-LookbackHours -Value '24') 24 'look-back parsed'
Assert-Equal (ConvertTo-LookbackHours -Value '720') 720 'look-back upper bound'
Assert-Equal (ConvertTo-LookbackHours -Value '721') $null 'look-back above 720 rejected'
Assert-Equal (ConvertTo-LookbackHours -Value '0') $null 'look-back 0 rejected'
Assert-Equal (ConvertTo-LookbackHours -Value 'abc') $null 'look-back text rejected'
foreach ($ok in 'ayman', 'CORP\ayman', 'ayman@corp.local', 'jean-luc.picard', 'svc_backup') { Assert-Equal (Test-UserNameInput -Value $ok) $true "user name accepted: $ok" }
foreach ($bad in '', '  ', 'a*', 'a?b', '[a-z]', 'x;y', ('a' * 101)) { Assert-Equal (Test-UserNameInput -Value $bad) $false ("user name rejected: " + $bad.Substring(0, [Math]::Min(12, $bad.Length))) }
Assert-Equal (ConvertTo-LogonTypeText -Type 10) '10 - Remote desktop (RDP)' 'logon type 10 is RDP'
Assert-Equal (ConvertTo-LogonTypeText -Type 3) '3 - Network' 'logon type 3'
Assert-Equal (ConvertTo-LogonTypeText -Type 99) '99' 'unknown logon type is shown as is'

$scan = New-SecurityScanState
Assert-Equal $scan.Failed.Status 'Idle' 'scan state starts idle'
Assert-Equal (Get-SecurityTileModel -Kind Failed -Entry $scan.Failed).Sub 'Not scanned yet' 'idle tile'
$scan.Failed.Status = 'Unavailable'; $scan.Failed.Message = 'Requires Administrator rights'
Assert-Equal (Get-SecurityTileModel -Kind Failed -Entry $scan.Failed).Level 'NA' 'unavailable tile is neutral'
$scan.Failed.Status = 'Error'; $scan.Failed.Message = 'boom'
Assert-Equal (Get-SecurityTileModel -Kind Failed -Entry $scan.Failed).Value '!' 'error tile'

function New-FakeEvents { param([int]$Count, [string]$User = 'bob') 1..$Count | ForEach-Object { [PSCustomObject]@{ TimeCreated = (Get-Date).AddMinutes(-$_); TargetUserName = $User; TargetDomain = 'CORP'; LogonType = 3; WorkstationName = 'PC9'; IpAddress = '10.0.0.9'; FailureReason = 'bad password'; SubjectUserName = $User; SubjectDomain = 'CORP'; PrivilegeList = "SeDebugPrivilege`r`n  SeTcb"; NewAccountName = 'new1'; NewAccountDomain = 'CORP'; CreatedBy = 'admin'; DeletedAccount = 'old1'; AccountDomain = 'CORP'; DeletedBy = 'admin'; Action = 'Added'; MemberName = 'bob'; GroupName = 'Administrators'; ChangedBy = 'admin' } } }
$scan.Failed.Status = 'Ok'; $scan.Failed.Data = @(New-FakeEvents -Count 25)
$t = Get-SecurityTileModel -Kind Failed -Entry $scan.Failed -Hours 24 -SampleSize 500 -Thresholds $cfg.Dashboard
Assert-Equal "$($t.Value)/$($t.Level)" '25/CRITICAL' 'failed logons 25 is critical'
Assert-Equal ($t.Sub -like '*most: bob (25)*') $true 'tile names the top account'
$scan.Failed.Data = @(New-FakeEvents -Count 500)
Assert-Equal (Get-SecurityTileModel -Kind Failed -Entry $scan.Failed -SampleSize 500 -Thresholds $cfg.Dashboard).Value '500+' 'capped sample shows 500+'
$scan.Failed.Data = @()
Assert-Equal (Get-SecurityTileModel -Kind Failed -Entry $scan.Failed -Thresholds $cfg.Dashboard).Value '0' 'no events shows 0'
$scan.Created.Status = 'Ok'; $scan.Created.Data = @(New-FakeEvents -Count 1)
Assert-Equal (Get-SecurityTileModel -Kind Created -Entry $scan.Created).Level 'WARNING' 'an account creation is worth a look'
$scan.Success.Status = 'Ok'; $scan.Success.Data = @(New-FakeEvents -Count 40)
Assert-Equal (Get-SecurityTileModel -Kind Success -Entry $scan.Success).Level 'NA' 'successful logons are informational'

$entry = @{ Status = 'Ok'; Data = @(New-FakeEvents -Count 3); Message = '' }
foreach ($k in 'Failed', 'Success', 'Privileged', 'Created', 'Deleted', 'Group') {
    $m = Get-SecurityEventModel -Kind $k -Entry $entry -Hours 24 -ComputerName 'PC1'
    $last = $m.Sections[-1]
    Assert-Equal "$(@($last.Rows).Count)" '3' "event list for '$k' has one row per event"
}
$fm = Get-SecurityEventModel -Kind Failed -Entry $entry -Hours 24
Assert-Equal ($fm.Sections | Where-Object { $_.Heading -eq 'By account' }).Rows[0].Attempts 3 'failed logons are grouped by account'
Assert-Equal $fm.Sections[-1].Rows[0].Logon_type '3 - Network' 'logon type is explained in the event list'
$pm = Get-SecurityEventModel -Kind Privileged -Entry $entry -Hours 24
Assert-Equal ($pm.Sections[-1].Rows[0].Privileges -notmatch "`n") $true 'privilege list is flattened to one line'
$empty = Get-SecurityEventModel -Kind Deleted -Entry @{ Status = 'Ok'; Data = @(); Message = '' } -Hours 6
Assert-Equal ($empty.Sections[0].Note -like 'No accounts deleted*') $true 'empty category explains itself'
$rdp = Get-SecurityEventModel -Kind Success -Entry @{ Status = 'Ok'; Message = ''; Data = @([PSCustomObject]@{ TimeCreated = Get-Date; TargetUserName = 'bob'; TargetDomain = 'C'; LogonType = 10; WorkstationName = 'W'; IpAddress = '1.1.1.1' }) } -Hours 24
Assert-Equal (@($rdp.Sections[0].Pairs | Where-Object { $_.Label -eq 'Remote desktop logons' }).Count) 1 'RDP logons are called out'
Assert-Equal ((Get-SecurityEventModel -Kind Failed -Entry @{ Status = 'Unavailable'; Message = 'Requires Administrator rights'; Data = $null } -Hours 24).Sections[0].Note) 'Requires Administrator rights' 'unavailable list shows the reason'

$admins = New-FakeResult -Output @(1..4 | ForEach-Object { [PSCustomObject]@{ Name = "u$_"; PrincipalSource = 'Local'; ObjectClass = 'User' } })
$am = Get-LocalAdminModel -Result $admins
Assert-Equal $am.Sections[0].Pairs[0].Level 'WARNING' 'more than 3 local admins is a warning'
Assert-Equal @($am.Sections[1].Rows).Count 4 'local admin rows'
Assert-Equal (Get-LocalAdminModel -Result (New-FakeResult -Output @([PSCustomObject]@{ Name = 'a'; PrincipalSource = 'Local'; ObjectClass = 'User' }))).Sections[0].Pairs[0].Level 'OK' 'up to 3 local admins is fine'

$inv = New-FakeResult -Output @(
    [PSCustomObject]@{ TimeCreated = Get-Date; EventType = 'Failed Logon'; Detail = 'x' }, [PSCustomObject]@{ TimeCreated = Get-Date; EventType = 'Failed Logon'; Detail = 'x' },
    [PSCustomObject]@{ TimeCreated = Get-Date; EventType = 'Failed Logon'; Detail = 'x' }, [PSCustomObject]@{ TimeCreated = Get-Date; EventType = 'Failed Logon'; Detail = 'x' },
    [PSCustomObject]@{ TimeCreated = Get-Date; EventType = 'Successful Logon'; Detail = 'y' })
$im = Get-InvestigationModel -Result $inv -UserName 'bob' -Hours 24
Assert-Equal (($im.Sections[0].Pairs | Where-Object { $_.Label -eq 'Failed logons' }).Level) 'WARNING' 'more than 3 failed logons for a user is a warning'
Assert-Equal @($im.Sections[1].Rows).Count 5 'investigation lists every event'
Assert-Equal ((Get-InvestigationModel -Result (New-FakeResult) -UserName 'nobody' -Hours 24).Sections[0].Note -like '*No activity found*') $true 'unknown user explains itself'

$tm = Get-TimelineModel -Result (New-FakeResult -Output @([PSCustomObject]@{ TimeCreated = Get-Date; Category = 'Failed Logon'; Detail = 'x' }, [PSCustomObject]@{ TimeCreated = Get-Date; Category = 'Account Created'; Detail = 'y' })) -Hours 24
Assert-Equal @($tm.Sections[1].Rows).Count 2 'timeline groups by category'
$sm2 = Get-SearchModel -Result (New-FakeResult -Output @([PSCustomObject]@{ TimeCreated = Get-Date; Id = 4625; LevelDisplayName = 'Information'; Summary = 'An account failed to log on.' })) -Keyword 'failed' -Hours 24
Assert-Equal $sm2.Sections[0].Rows[0].Id 4625 'search result row'
Assert-Equal ((Get-SearchModel -Result (New-FakeResult) -Hours 24).Sections[0].Note) 'No matching events.' 'empty search result'

$noDc = New-FakeResult -Success $false -Errors @('Unable to find a default server with Active Directory Web Services running.')
Assert-Equal ((Get-AuditModel -Kind DomainAdmins -Result $noDc).Sections[0].Note -like '*cannot find a domain controller*') $true 'audit failure explains the missing domain controller'
$pol = New-FakeResult -Output @([PSCustomObject]@{ MinPasswordLength = 6; ComplexityEnabled = $false; MaxPasswordAgeDays = 42; MinPasswordAgeDays = 1; PasswordHistoryCount = 24; LockoutThreshold = 0; LockoutDurationMin = 30; LockoutObservationMin = 30 })
$pm2 = Get-AuditModel -Kind Policy -Result $pol
Assert-Equal (($pm2.Sections[0].Pairs | Where-Object { $_.Label -eq 'Minimum length' }).Level) 'CRITICAL' 'a 6-character minimum is critical'
Assert-Equal (($pm2.Sections[0].Pairs | Where-Object { $_.Label -eq 'Lockout threshold' }).Level) 'WARNING' 'no lockout threshold is a warning'
Assert-Equal @((Get-AuditModel -Kind Disabled -Result (New-FakeResult -Output @([PSCustomObject]@{ SamAccountName = 'x'; Name = 'X'; Created = Get-Date; LastLogonDate = $null; Description = ''; AccountAgeDays = 5 }))).Sections[0].Rows).Count 1 'disabled account row'


# rows too tall in the Security search results: Windows ends the first message line with a CR
$crView = ConvertTo-UiDataView -InputObject @([PSCustomObject]@{ Summary = "An account was successfully logged on.`r"; Multi = "a`nb`r`n" }) -Property 'Summary', 'Multi'
Assert-Equal $crView[0]['Summary'] 'An account was successfully logged on.' 'trailing CR is removed from grid cells'
Assert-Equal ($crView[0]['Multi'] -replace "`r", '') "a`nb" 'inner line breaks are kept (one DNS server per line)'
$crSearch = Get-SearchModel -Result (New-FakeResult -Output @([PSCustomObject]@{ TimeCreated = Get-Date; Id = 4624; LevelDisplayName = 'Information'; Summary = "An account was successfully logged on.`r" })) -Hours 24
Assert-Equal $crSearch.Sections[0].Rows[0].Summary 'An account was successfully logged on.' 'search summary is trimmed'


# ---------------------------------------------------------------- monitoring page
Write-Host "`nMonitoring page" -ForegroundColor Cyan
if (-not $env:COMPUTERNAME) { $env:COMPUTERNAME = 'TESTPC' }   # not set on Linux
foreach ($ok in 'SRV-FILE01', 'srv1.corp.local', '10.0.0.5', 'fe80::1') { Assert-Equal (Test-MonitoringHostName -Value $ok) $true "host accepted: $ok" }
foreach ($bad in '', ' ', 'a b', "x'; calc; '", 'a|b', '$(calc)', 'a;b') { Assert-Equal (Test-MonitoringHostName -Value $bad) $false "host rejected: $bad" }
Assert-Equal (ConvertTo-MonitoringHostName -Value 'localhost') $env:COMPUTERNAME 'localhost means this PC'
Assert-Equal (ConvertTo-MonitoringHostName -Value '127.0.0.1') $env:COMPUTERNAME 'loopback means this PC'
Assert-Equal (ConvertTo-MonitoringHostName -Value ' SRV1 ') 'SRV1' 'host names are trimmed'

$monTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("eat-mon-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($monTmp, 'Config')) -Force | Out-Null
$psd1 = ConvertTo-HostsPsd1 -HostName @('SRV1', "evil'; calc; '", 'srv2.corp.local')
Set-Content -Path ([System.IO.Path]::Combine($monTmp, 'Config', 'monitoring.local.psd1')) -Value $psd1
$stored = @(Get-StoredHostList -RootPath $monTmp)
Assert-Equal ($stored -join ',') 'SRV1,srv2.corp.local' 'host list round-trips through the psd1 and drops unsafe names'
Assert-Equal @(Get-StoredHostList -RootPath ([System.IO.Path]::Combine($monTmp, 'missing'))).Count 0 'no file means an empty list'
Set-Content -Path ([System.IO.Path]::Combine($monTmp, 'Config', 'monitoring.local.psd1')) -Value '@{ broken'
Assert-Equal @(Get-StoredHostList -RootPath $monTmp).Count 0 'a broken file means an empty list'
Remove-Item -Path $monTmp -Recurse -Force -ErrorAction SilentlyContinue

Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Idle' }).Status 'Not checked' 'idle row'
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Loading' }).Status 'Checking...' 'loading row'
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Error'; Message = 'The RPC server is unavailable' }).Status 'Unreachable' 'RPC failure means unreachable'
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Error'; Message = 'Access is denied.' }).Status 'Access denied' 'access denied is named'
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Error'; Message = 'something odd' }).Status 'Check failed' 'other failures'
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Error'; Message = 'x' }).Level 'CRITICAL' 'a failed check is critical'
$healthy = [PSCustomObject]@{ CPULoad = 12; MemoryPercent = 40; UptimeDays = 3.5; Issues = @(); Disks = @([PSCustomObject]@{ Drive = 'C:'; PercentUsed = 50 }, [PSCustomObject]@{ Drive = 'D:'; PercentUsed = 71 }) }
$r = Get-HostRowModel -Entry @{ Status = 'Ok'; Data = $healthy }
Assert-Equal "$($r.Status)/$($r.Level)/$($r.Cpu)/$($r.Disk)" 'Healthy/OK/12%/D: 71%' 'healthy row shows the fullest disk'
$warn = [PSCustomObject]@{ CPULoad = 80; MemoryPercent = 40; UptimeDays = 1; Issues = @('CPU: WARNING'); Disks = @() }
Assert-Equal (Get-HostRowModel -Entry @{ Status = 'Ok'; Data = $warn }).Level 'WARNING' 'a warning issue gives Attention'
$crit = [PSCustomObject]@{ CPULoad = 99; MemoryPercent = 40; UptimeDays = 1; Issues = @('CPU: CRITICAL', 'Service Spooler: DOWN'); Disks = @() }
$cr = Get-HostRowModel -Entry @{ Status = 'Ok'; Data = $crit }
Assert-Equal "$($cr.Level)/$($cr.Issues)" 'CRITICAL/CPU: CRITICAL (+1)' 'critical row names the first issue and counts the rest'
$entries = [ordered]@{ a = @{ Status = 'Ok'; Data = $healthy }; b = @{ Status = 'Ok'; Data = $warn }; c = @{ Status = 'Error'; Message = 'x' }; d = @{ Status = 'Idle' } }
$sum = Get-FleetSummary -Entries $entries
Assert-Equal "$($sum.Healthy)/$($sum.Attention)/$($sum.Failed)" '1/1/1' 'fleet summary ignores unchecked hosts'

$hm = Get-HostHealthModel -HostName 'SRV1' -Entry @{ Status = 'Ok'; Data = $crit; Message = '' } -Thresholds $cfg.Dashboard
Assert-Equal $hm.Key 'Monitoring.Health.SRV1' 'host health model has its own key'
Assert-Equal ($hm.Title -like '*SRV1') $true 'host health title names the host'
Assert-Equal (@($hm.Sections).Count -ge 2) $true 'host health reuses the dashboard sections'

$procs = New-FakeResult -Output @([PSCustomObject]@{ Name = 'sqlservr'; CPU = 50000000; MemoryMB = 900 })
Assert-Equal (Get-ProcessesModel -Result $procs -SortBy CPU -HostName 'SRV1' -Remote $true).Sections[0].Rows[0].CPU_time_sec 5 'remote CPU (100 ns units) is converted to seconds'
$localProcs = New-FakeResult -Output @([PSCustomObject]@{ Name = 'chrome'; CPU = 12.5; MemoryMB = 300 })
Assert-Equal (Get-ProcessesModel -Result $localProcs -SortBy Memory -HostName 'PC' -Remote $false).Sections[0].Rows[0].CPU_time_sec 12.5 'local CPU time is kept as is'
Assert-Equal ((Get-ProcessesModel -Result $null -SortBy CPU -HostName 'PC').Sections[0].Note -like 'Reading*') $true 'processes loading state'

$svcRows = New-FakeResult -Output @(
    [PSCustomObject]@{ DisplayName = 'DNS Client'; ServiceName = 'Dnscache'; State = 'Running'; StartMode = 'Auto'; Status = 'OK' },
    [PSCustomObject]@{ DisplayName = 'Defender'; ServiceName = 'WinDefend'; State = 'Stopped'; StartMode = 'Auto'; Status = 'DOWN' })
$sv = Get-HostServicesModel -Result $svcRows -HostName 'SRV1'
Assert-Equal ($sv.Sections[0].Pairs[0].Value) 1 'one service not running'
Assert-Equal ($sv.Sections[0].Pairs[0].Level) 'CRITICAL' 'a stopped critical service is critical'

Assert-Equal (Get-ReachabilityModel -Result (New-FakeResult -Success $false -Errors @('timed out')) -HostName 'X').Sections[0].Pairs[0].Level 'CRITICAL' 'unreachable host is critical'
$pingOk = New-FakeResult -Output @([PSCustomObject]@{ ComputerName = 'X'; Reachable = $true; PacketsSent = 4; PacketsGot = 4; AvgLatencyMs = 2.5 })
Assert-Equal (Get-ReachabilityModel -Result $pingOk -HostName 'X').Sections[0].Pairs[0].Level 'OK' 'reachable host is OK'

$df = @('Filesystem     Use% Mounted on', '/dev/sda1        45% /', '/dev/mapper/vg-var 91% /var/lib/my data', 'tmpfs  oops')
$disksParsed = @(ConvertFrom-DfOutput -Lines $df)
Assert-Equal $disksParsed.Count 2 'df header and junk lines are skipped'
Assert-Equal $disksParsed[1].Mounted_on '/var/lib/my data' 'mount points with spaces are kept'
Assert-Equal $disksParsed[1].Used_percent 91 'percent parsed'
$lx = New-FakeResult -Output @([PSCustomObject]@{ HostName = 'lnx1'; Uptime = 'up 3 days'; MemoryPercent = 92; DiskUsageRaw = $df })
$lm = Get-LinuxHealthModel -Result $lx -HostName 'lnx1'
Assert-Equal (($lm.Sections[0].Pairs | Where-Object { $_.Label -eq 'Memory in use' }).Level) 'CRITICAL' '92% memory on Linux is critical'
Assert-Equal @($lm.Sections[1].Rows).Count 2 'Linux disks are listed'
Assert-Equal ($lm.Sections[0].Note -like '*not been tested*') $true 'the untested warning is always shown'
$noSsh = New-FakeResult -Output @() -Warnings @('Requires the Posh-SSH module. Install with: Install-Module -Name Posh-SSH -Scope CurrentUser')
Assert-Equal ((Get-LinuxHealthModel -Result $noSsh -HostName 'lnx1').Sections[0].Note -like '*Posh-SSH*') $true 'missing Posh-SSH is explained'
Assert-Equal ((Get-LinuxHealthModel -Result (New-FakeResult -Success $false -Errors @('Permission denied')) -HostName 'lnx1').Sections[0].Heading) 'SSH check failed' 'SSH failure'


# error text shown in narrow columns (found on the Monitoring page: the cause was cut off)
$wrapped = 'The running command stopped because the preference variable "ErrorActionPreference" or common parameter is set to Stop: Could not retrieve information about the Security log. Error: Attempted to perform an unauthorized operation..'
Assert-Equal (Get-CleanErrorText -Text $wrapped) 'Could not retrieve information about the Security log. Error: Attempted to perform an unauthorized operation..' 'the generic PowerShell prefix is removed'
Assert-Equal (Get-CleanErrorText -Text 'The RPC server is unavailable') 'The RPC server is unavailable' 'other messages are left alone'
Assert-Equal (Get-CleanErrorText -Text 'La commande en cours a ete arretee car la variable de preference est definie sur Stop : Serveur RPC indisponible') 'Serveur RPC indisponible' 'the French wrapper is removed too'
Assert-Equal (Test-SecurityLogDenied -Result ([PSCustomObject]@{ Success = $false; Errors = @((Get-CleanErrorText -Text $wrapped)); Warnings = @() }) -IsAdmin $true) $true 'cleaned messages are still recognised as access denied'


# ---------------------------------------------------------------- active directory page
Write-Host "`nActive Directory page" -ForegroundColor Cyan
foreach ($ok in 'jdoe', 'j.doe', 'svc_backup', 'a-b') { Assert-Equal (Test-AdSamName -Value $ok) $true "logon name accepted: $ok" }
foreach ($bad in '', 'has space', 'a;b', 'x*', ('a' * 21), "o'neil", 'a@b') { Assert-Equal (Test-AdSamName -Value $bad) $false "logon name rejected: $bad" }
foreach ($ok in 'Jean', "O'Brien", 'Anne-Marie', "Zo$([char]0xEB)") { Assert-Equal (Test-AdPersonName -Value $ok) $true "name accepted: $ok" }
foreach ($bad in '', '1abc', 'a;b', 'a*', '<x>') { Assert-Equal (Test-AdPersonName -Value $bad) $false "name rejected: $bad" }
foreach ($ok in 'Accounting', 'IT Support', 'Admins-du-domaine') { Assert-Equal (Test-AdGroupName -Value $ok) $true "group accepted: $ok" }
foreach ($bad in '', 'a*b', 'x;y', 'a|b', '$(calc)', 'g)(cn=*') { Assert-Equal (Test-AdGroupName -Value $bad) $false "group rejected: $bad" }
Assert-Equal (Test-AdSearchText -Value "o'neil") $true 'search text with an apostrophe'
Assert-Equal (Test-AdSearchText -Value 'a*') $false 'wildcard search text rejected'
Assert-Equal (Test-AdOuPath -Value '') $true 'empty OU is allowed'
Assert-Equal (Test-AdOuPath -Value 'OU=Staff,DC=corp,DC=local') $true 'OU path accepted'
Assert-Equal (Test-AdOuPath -Value 'OU=IT,OU=Staff,DC=corp,DC=local') $true 'nested OU path accepted'
Assert-Equal (Test-AdOuPath -Value 'corp.local') $false 'a DNS name is not a distinguished name'
Assert-Equal (Test-AdOuPath -Value 'OU=x;DC=y') $false 'unsafe OU rejected'
Assert-Equal (Test-AdNoController -Text 'Unable to find a default server with Active Directory Web Services running.') $true 'missing domain controller recognised'
Assert-Equal (Test-AdNoController -Text 'The user name or password is incorrect') $false 'other errors are not "no controller"'

foreach ($g in 'Domain Admins', 'Administrators', 'Admins du domaine', 'Administrateurs', "Administrateurs de l'entreprise") { Assert-Equal (Test-PrivilegedGroup -Name $g) $true "privileged group: $g" }
foreach ($g in 'Accounting', 'Domain Users', 'IT Support') { Assert-Equal (Test-PrivilegedGroup -Name $g) $false "ordinary group: $g" }

$pol = Get-AdActionPolicy -Action disable -Account 'krbtgt' -CurrentUser 'ayman'
Assert-Equal $pol.Allowed $false 'krbtgt is never touched'
Assert-Equal (Get-AdActionPolicy -Action reset -Account 'KRBTGT' -CurrentUser 'ayman').Allowed $false 'krbtgt reset refused (any case)'
Assert-Equal (Get-AdActionPolicy -Action disable -Account 'Ayman' -CurrentUser 'ayman').Allowed $false 'you cannot disable yourself'
Assert-Equal (Get-AdActionPolicy -Action disable -Account 'Administrateur' -CurrentUser 'ayman').Allowed $false 'the French built-in Administrator cannot be disabled'
Assert-Equal (Get-AdActionPolicy -Action disable -Account 'Administrator' -CurrentUser 'ayman').Allowed $false 'the built-in Administrator cannot be disabled'
Assert-Equal (Get-AdActionPolicy -Action disable -Account 'jdoe' -CurrentUser 'ayman').Allowed $true 'an ordinary user can be disabled'
Assert-Equal (Get-AdActionPolicy -Action unlock -Account 'Ayman' -CurrentUser 'ayman').Allowed $true 'unlocking yourself is fine'
Assert-Equal ([bool](Get-AdActionPolicy -Action reset -Account 'Administrator').Warning) $true 'resetting the built-in Administrator warns'
$add = Get-AdActionPolicy -Action addgroup -Account 'jdoe' -Group 'Domain Admins' -CurrentUser 'ayman'
Assert-Equal "$($add.Allowed)/$([bool]$add.Warning)" 'True/True' 'adding to Domain Admins is allowed but warned'
Assert-Equal (Get-AdActionPolicy -Action removegroup -Account 'ayman' -Group 'Administrators' -CurrentUser 'ayman').Allowed $false 'you cannot remove yourself from a privileged group'
Assert-Equal ([bool](Get-AdActionPolicy -Action addgroup -Account 'jdoe' -Group 'Accounting').Warning) $false 'an ordinary group needs no warning'

Assert-Equal ((Get-AdActionConfirmText -Action disable -Account 'jdoe') -like "*'jdoe'*no longer be able*") $true 'disable confirmation names the account and the effect'
Assert-Equal ((Get-AdActionConfirmText -Action addgroup -Account 'jdoe' -Group 'Domain Admins' -Policy $add) -like '*privileged group*') $true 'privileged warning is appended'

Assert-Equal (Get-AdActionResultText -Action unlock -Result (New-FakeResult -Output @([PSCustomObject]@{ Status = 'Account unlocked' })) -Account 'jdoe') "Unlock account: Account unlocked - 'jdoe'" 'success text'
Assert-Equal ((Get-AdActionResultText -Action reset -Result (New-FakeResult -Output @([PSCustomObject]@{ Status = 'Password reset'; ChangeAtLogon = $true })) -Account 'jdoe') -like '*must change the password*') $true 'reset text mentions change at logon'
Assert-Equal ((Get-AdActionResultText -Action create -Result (New-FakeResult -Output @([PSCustomObject]@{ Status = 'User created' })) -Account 'jdoe') -like '*Reset password*') $true 'create text points to Reset password'
Assert-Equal ((Get-AdActionResultText -Action disable -Result (New-FakeResult -Success $false -Errors @('Access is denied')) -Account 'jdoe') -like '*failed*Access is denied*') $true 'failure text'
Assert-Equal ((Get-AdActionResultText -Action unlock -Result (New-FakeResult -Output @() -Warnings @('The ActiveDirectory module (RSAT) is not installed')) -Account 'jdoe') -like '*did not run*RSAT*') $true 'a silent no-op is reported, not shown as success'

foreach ($a in 'unlock', 'enable', 'disable', 'reset', 'addgroup', 'removegroup', 'create') { Assert-Equal ($null -ne (Get-AdActionDefinition -Action $a).Script) $true "action defined: $a" }
$resetText = (Get-AdActionDefinition -Action reset).Script.ToString()
Assert-Equal ($resetText -match '-NewPassword \$pw' -and $resetText -match '-Confirm:\$false') $true 'reset passes the SecureString and skips the console confirmation'
foreach ($a in 'unlock', 'enable', 'disable', 'addgroup', 'removegroup', 'create') { Assert-Equal ((Get-AdActionDefinition -Action $a).Script.ToString() -match '-Confirm:\$false') $true "'$a' skips the console confirmation (the GUI already asked)" }

$rows = @(ConvertTo-AdUserRow -Items @([PSCustomObject]@{ SamAccountName = 'a'; Name = 'A'; Enabled = $true; LockedOut = $false; LastLogonDate = $null; PasswordLastSet = $null; Description = 'x' }) -Kind Search)
Assert-Equal "$($rows[0].Enabled)/$($rows[0].Locked)" 'Yes/No' 'search rows show Yes/No'
Assert-Equal @(ConvertTo-AdUserRow -Items @([PSCustomObject]@{ SamAccountName = 'a'; Name = 'A' }) -Kind Locked)[0].Locked 'Yes' 'locked list marks accounts as locked'
Assert-Equal @(ConvertTo-AdUserRow -Items @([PSCustomObject]@{ SamAccountName = 'a'; Name = 'A' }) -Kind Disabled)[0].Enabled 'No' 'disabled list marks accounts as disabled'
Assert-Equal @(ConvertTo-AdUserRow -Items $null -Kind Search).Count 0 'no items gives no rows'

Assert-Equal @(Get-AdDomainModel -Entry @{ Status = 'Unavailable'; Message = 'No domain controller reachable from this PC' })[0].Note 'No domain controller reachable from this PC' 'domain card explains unavailability'
$dm = @(Get-AdDomainModel -Entry @{ Status = 'Ok'; Data = [PSCustomObject]@{ DomainName = 'corp.local'; TotalUsers = 12; EnabledUsers = 10; DisabledUsers = 2; LockedOutUsers = 1 } })
Assert-Equal ($dm[0].Pairs | Where-Object { $_.Label -eq 'Locked out' }).Level 'WARNING' 'locked accounts warn in the domain card'

$ud = New-FakeResult -Output @([PSCustomObject]@{ SamAccountName = 'jdoe'; Name = 'John Doe'; UserPrincipalName = 'jdoe@corp.local'; Enabled = $true; LockedOut = $false; PasswordLastSet = Get-Date; PasswordExpired = $false; PasswordNeverExpires = $true; LastLogonDate = Get-Date; Created = Get-Date; EmailAddress = ''; Description = ''; DistinguishedName = 'CN=John Doe,OU=Staff,DC=corp,DC=local'; Groups = @('Accounting', 'Domain Admins') })
$um = Get-AdUserDetailModel -Result $ud -Account 'jdoe'
Assert-Equal $um.Title 'User - John Doe' 'user detail title uses the display name'
Assert-Equal (($um.Sections[0].Pairs | Where-Object { $_.Label -eq 'Password never expires' }).Level) 'WARNING' 'a never-expiring password is flagged'
Assert-Equal (@($um.Sections[1].Rows | Where-Object { $_.Privileged -eq 'Yes' }).Count) 1 'privileged group is flagged in the group list'
Assert-Equal ((Get-AdUserDetailModel -Result (New-FakeResult -Success $false -Errors @('Cannot find an object with identity')) -Account 'x').Sections[0].Note -like '*Cannot find*') $true 'detail failure is explained'
Assert-Equal ((Get-AdUserDetailModel -Result $null -Account 'x').Sections[0].Note -like 'Reading*') $true 'detail loading state'

# ADTools read functions and the -NewPassword path, with the AD cmdlets replaced by stand-ins
function global:Test-ADModuleAvailable { $true }
function global:Get-ADUser {
    param($Filter, $Properties, $ResultSetSize, $Identity, $Credential, $ErrorAction)
    if ($Identity) {
        [PSCustomObject]@{ SamAccountName = $Identity; Name = 'John Doe'; UserPrincipalName = 'jdoe@corp.local'; Enabled = $true; LockedOut = $false; PasswordLastSet = $null; PasswordExpired = $false; PasswordNeverExpires = $false
            LastLogonDate = $null; Created = $null; EmailAddress = ''; Description = ''; DistinguishedName = 'CN=John Doe,OU=Staff,DC=corp,DC=local'
            MemberOf = @('CN=Accounting,OU=Groups,DC=corp,DC=local', 'CN=Smith\, Jones Team,OU=Groups,DC=corp,DC=local', 'CN=Domain Admins,CN=Users,DC=corp,DC=local') }
    }
    else { 1..3 | ForEach-Object { [PSCustomObject]@{ SamAccountName = "u$_"; Name = "User $_"; Enabled = $true; LockedOut = $false; LastLogonDate = $null; PasswordLastSet = $null; Description = ''; Extra = 'x' } } }
}
$script:resetCalls = @()
function global:Set-ADAccountPassword { param($Identity, $NewPassword, $Reset, $ErrorAction, $Credential) $script:resetCalls += $Identity; $script:resetPassword = $NewPassword }
function global:Set-ADUser { param($Identity, $ChangePasswordAtLogon, $ErrorAction, $Credential) }
function global:Read-Host { param($Prompt, [switch]$AsSecureString) throw 'Read-Host must not be called when -NewPassword is given' }
Import-Module ([System.IO.Path]::Combine($root, 'Modules', 'ActiveDirectory', 'ADTools.psm1')) -Force -DisableNameChecking

$found = @(Search-ADUserAccount -SearchText 'user')
Assert-Equal $found.Count 3 'Search-ADUserAccount returns the matches'
Assert-Equal ($found[0].PSObject.Properties.Name -contains 'Extra') $false 'Search-ADUserAccount returns only the documented columns'
$detail = Get-ADUserDetail -SamAccountName 'jdoe'
Assert-Equal ($detail.Groups -join '|') 'Accounting|Domain Admins|Smith, Jones Team' 'group names are extracted from the distinguished names (escaped comma handled)'
Assert-Equal $detail.Name 'John Doe' 'user detail'
$secure = ConvertTo-SecureString 'Correct-Horse-9' -AsPlainText -Force
$rp = Reset-ADUserPassword -SamAccountName 'jdoe' -NewPassword $secure -ForceChangeAtLogon $false -Confirm:$false
Assert-Equal $rp.Status 'Password reset' 'reset with -NewPassword succeeds without a console prompt'
Assert-Equal ($script:resetCalls -join ',') 'jdoe' 'the directory call received the account'
Assert-Equal ([object]::ReferenceEquals($script:resetPassword, $secure)) $true 'the SecureString is passed through unchanged'
Assert-Equal $rp.ChangeAtLogon $false 'ForceChangeAtLogon is honoured'
foreach ($fn in 'Test-ADModuleAvailable', 'Get-ADUser', 'Set-ADAccountPassword', 'Set-ADUser', 'Read-Host') { Remove-Item -Path "Function:\$fn" -ErrorAction SilentlyContinue }

# ---------------------------------------------------------------- reports page
Write-Host "`nReports page" -ForegroundColor Cyan
Assert-Equal (ConvertTo-ReportHours -Value '') 24 'empty hours = default'
Assert-Equal (ConvertTo-ReportHours -Value ' 48 ') 48 'hours are trimmed'
Assert-Equal ($null -eq (ConvertTo-ReportHours -Value '0')) $true '0 hours is refused'
Assert-Equal ($null -eq (ConvertTo-ReportHours -Value '721')) $true '721 hours is refused'
Assert-Equal ($null -eq (ConvertTo-ReportHours -Value 'abc')) $true 'non-numeric hours are refused'
Assert-Equal (Test-ReportHostName -Value '') $true 'empty host = this computer'
Assert-Equal (Test-ReportHostName -Value 'srv-01.corp.local') $true 'FQDN is accepted'
Assert-Equal (Test-ReportHostName -Value 'a; calc') $false 'host with shell characters is refused'

$health = [PSCustomObject]@{ ComputerName = 'PC1'; GeneratedAt = '2026-11-20'; OverallStatus = 'WARNING'; CPULoad = 12; MemoryPercent = 80; UptimeDays = 3; DiskSummary = @('C: 80% (WARNING)'); Issues = @('Disk C: high') }
$hm = Get-HealthReportModel -Report $health
Assert-Equal (($hm.Sections[0].Pairs | Where-Object { $_.Label -eq 'Overall status' }).Level) 'WARNING' 'health status level'
Assert-Equal $hm.Sections[1].Rows[0].Disk 'C: 80% (WARNING)' 'disk summary row'
Assert-Equal $hm.Sections[2].Rows[0].Issue 'Disk C: high' 'issue row'
$hm2 = Get-HealthReportModel -Report ([PSCustomObject]@{ ComputerName = 'PC1'; OverallStatus = 'OK'; Issues = $null; DiskSummary = $null })
Assert-Equal $hm2.Sections[-1].Note 'No issue detected.' 'no issue says so'
Assert-Equal @($hm2.Sections).Count 2 'no disks = no disk section'

$sec = [PSCustomObject]@{ WindowHours = 24; TotalEvents = 40; FailedLogonCount = 30; EventsByCategory = @([PSCustomObject]@{ Name = 'Logon'; Count = 40 }); MostRecentFailure = [PSCustomObject]@{ TimeCreated = '10:00'; TargetUserName = 'bob'; IpAddress = '10.0.0.5' } }
$sm2 = Get-SecurityReportModel -Report $sec -Hours 24
Assert-Equal (($sm2.Sections[0].Pairs | Where-Object { $_.Label -eq 'Failed logons' }).Level) 'CRITICAL' '30 failed logons is critical'
Assert-Equal $sm2.Sections[1].Rows[0].Category 'Logon' 'category row'
Assert-Equal (($sm2.Sections[2].Pairs | Where-Object { $_.Label -eq 'Account' }).Value) 'bob' 'most recent failure shown'
Assert-Equal ((Get-SecurityReportModel -Report $null -Denied $true).Sections[0].Note -like '*Administrator*') $true 'denied security report explains itself'

$audit = [PSCustomObject]@{ GeneratedAt = '2026-11-20'; SystemInfo = [PSCustomObject]@{ ComputerName = 'PC1'; OS = 'Win'; OSVersion = '10'; Manufacturer = 'Dell'; Model = 'L'; CPU = 'i5'; TotalRAMGB = 32; LastBoot = $null; UptimeDays = 1 }
    InstalledSoftwareCount = 120; LocalAdministrators = @([PSCustomObject]@{ Name = 'PC1\a'; PrincipalSource = 'Local'; ObjectClass = 'User' }); Disks = @([PSCustomObject]@{ Drive = 'C:'; UsedGB = 1; FreeGB = 2; TotalGB = 3; PercentUsed = 33; Status = 'OK' }) }
$am2 = Get-AuditReportModel -Report $audit
Assert-Equal @($am2.Sections).Count 3 'audit has system, admins and disks'
Assert-Equal (($am2.Sections[0].Pairs | Where-Object { $_.Label -eq 'Installed programs' }).Value) 120 'software count shown'
Assert-Equal $am2.Sections[1].Rows[0].Name 'PC1\a' 'admin row'

$ok = Get-DashboardFileModel -Result (New-FakeResult -Output @([PSCustomObject]@{ Action = 'x'; Path = 'C:\r\d.html'; Status = 'Success' }))
Assert-Equal $ok.Ok $true 'dashboard success'
Assert-Equal $ok.Path 'C:\r\d.html' 'dashboard path returned'
Assert-Equal (Get-DashboardFileModel -Result (New-FakeResult -Success $false -Errors @('disk full'))).Text 'Dashboard failed: disk full' 'dashboard failure text'
Assert-Equal (Get-DashboardFileModel -Result (New-FakeResult)).Ok $false 'no output = failure'

# ---------------------------------------------------------------- export (html / csv)
Write-Host "`nExport" -ForegroundColor Cyan
$evil = @{ Key = 'T'; Title = 'A <b>title</b>'; Subtitle = 's'; Sections = @(
    @{ Heading = 'H & H'; Pairs = @(@{ Label = 'L'; Value = '<script>alert(1)</script>'; Level = 'CRITICAL' }) },
    @{ Heading = 'Rows'; Columns = @('Col_a'); Rows = @([PSCustomObject]@{ Col_a = 'x"y' }) }) }
$html = ConvertTo-DetailHtmlText -Model $evil
Assert-Equal ($html -notmatch '<script>') $true 'html export encodes script tags'
Assert-Equal ($html -match '&lt;script&gt;') $true 'html export keeps the text, encoded'
Assert-Equal ($html -match 'class="crit"') $true 'critical level gets the crit class'
Assert-Equal ($html -match '<th>Col a</th>') $true 'underscore in column name becomes a space'
Assert-Equal ($html -match 'H &amp; H') $true 'headings are encoded'
Assert-Equal ($html -match '<script') $false 'no script element at all'

# ---------------------------------------------------------------- logs page
Write-Host "`nLogs page" -ForegroundColor Cyan
$r = ConvertFrom-LogLine -Line '[2026-11-20 10:00:01] [ERROR] [Reports] [CORP\ayman] Failed: x [y] z'
Assert-Equal $r.Level 'ERROR' 'log level parsed'
Assert-Equal $r.Module 'Reports' 'log module parsed'
Assert-Equal $r.User 'CORP\ayman' 'log user parsed'
Assert-Equal $r.Message 'Failed: x [y] z' 'message keeps brackets'
Assert-Equal ($null -eq (ConvertFrom-LogLine -Line 'garbage')) $true 'unknown format gives null'
Assert-Equal (ConvertFrom-LogLine -Line ('[t] [INFO] [m] [u] ' + ('a' * 5000))).Message.Length 2004 'very long message is truncated'

$lines = @('[2026-11-20 10:00:00] [INFO] [Core] [u] start', 'continued text', '[2026-11-20 10:00:02] [WARN] [Net] [u] slow', '[2026-11-20 10:00:03] [ERROR] [Net] [u] down')
$rows = ConvertTo-LogRow -Line $lines
Assert-Equal @($rows).Count 3 'continuation line does not create a row'
Assert-Equal $rows[0].Message 'start | continued text' 'continuation is appended to the previous row'
$orphan = ConvertTo-LogRow -Line @('orphan')
Assert-Equal @($orphan).Count 1 'orphan line is kept as a row'
Assert-Equal $orphan[0].Message 'orphan' 'orphan row keeps its text'
Assert-Equal @(Select-LogRow -Row $rows -Level @('ERROR', 'WARN') -Text '').Count 2 'level filter'
Assert-Equal @(Select-LogRow -Row $rows -Level @('INFO', 'WARN', 'ERROR') -Text 'NET').Count 2 'text filter is case-insensitive and covers the module'
Assert-Equal @(Select-LogRow -Row $rows -Level @() -Text '').Count 0 'no level ticked shows nothing'
Assert-Equal @(Select-LogRow -Row @() -Level @('INFO') -Text 'x').Count 0 'empty log filters to nothing'
Assert-Equal @((Get-LogDetailModel -Row $rows).Sections[0].Rows).Count 3 'log detail model lists the rows'

# SIEM export: NDJSON and CEF
$siemRows = @(
    [PSCustomObject]@{ Time = '2026-11-20 10:00:02'; Level = 'WARN'; Module = 'Net|work'; User = 'ayman'; Message = 'a=b \ c' },
    [PSCustomObject]@{ Time = '2026-11-20 10:00:03'; Level = 'ERROR'; Module = 'AD'; User = 'ayman'; Message = "line1`nline2" },
    [PSCustomObject]@{ Time = ''; Level = ''; Module = ''; User = ''; Message = 'orphan' },
    [PSCustomObject]@{ Time = 'garbage'; Level = 'INFO'; Module = 'X'; User = 'u'; Message = 'bad time' }
)
$jsonLines = @((ConvertTo-SiemText -Row $siemRows -Format Json -HostName 'PC1') -split "`n")
Assert-Equal $jsonLines.Count 2 'JSON export skips rows without a usable time or level'
$j0 = $jsonLines[0] | ConvertFrom-Json
Assert-Equal $j0.level 'WARN' 'JSON level'
Assert-Equal $j0.host 'PC1' 'JSON host'
Assert-Equal $j0.message 'a=b \ c' 'JSON message round-trips'
Assert-Equal ($jsonLines[0] -match '"timestamp":"2026-11-20T10:00:02[+-]\d\d:\d\d"') $true 'JSON timestamp is ISO 8601 with offset'
Assert-Equal (($jsonLines[1] | ConvertFrom-Json).message) "line1`nline2" 'JSON keeps a multi-line message in one record'
$cefLines = @((ConvertTo-SiemText -Row $siemRows -Format Cef -HostName 'PC1') -split "`n")
Assert-Equal $cefLines.Count 2 'CEF export: one line per usable row'
Assert-Equal ($cefLines[0].StartsWith('CEF:0|EnterpriseAdminToolkit|OperationsConsole|5.0|TK-Net\|work|Toolkit WARN|6|')) $true 'CEF header escapes the pipe and maps WARN to severity 6'
Assert-Equal ($cefLines[0].Contains('msg=a\=b \\ c')) $true 'CEF extension escapes = and backslash'
Assert-Equal ($cefLines[1].Contains('msg=line1\nline2')) $true 'CEF keeps a multi-line message on one line'
Assert-Equal ($cefLines[1].Contains('|Toolkit ERROR|8|')) $true 'CEF ERROR is severity 8'
Assert-Equal (ConvertTo-SiemText -Row @() -Format Cef) '' 'empty input gives empty text'

$logFile = Join-Path ([System.IO.Path]::GetTempPath()) ("eat-log-" + [guid]::NewGuid().ToString('N') + '.log')
$big = 1..300 | ForEach-Object { "[2026-11-20 10:00:00] [INFO] [T] [u] line $_" }
Set-Content -Path $logFile -Value $big -Encoding UTF8
$tail = Read-LogTail -Path $logFile -MaxLines 100
Assert-Equal @($tail).Count 100 'tail keeps MaxLines'
Assert-Equal $tail[-1] '[2026-11-20 10:00:00] [INFO] [T] [u] line 300' 'tail ends with the newest line'
Assert-Equal $tail[0] '[2026-11-20 10:00:00] [INFO] [T] [u] line 201' 'tail starts at the right line'
# the toolkit may be writing while the viewer reads
$writer = New-Object System.IO.FileStream($logFile, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
try { $shared = Read-LogTail -Path $logFile -MaxLines 5; Assert-Equal @($shared).Count 5 'file can be read while another process holds it open for writing' } finally { $writer.Dispose() }
Remove-Item $logFile -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- audit chain
Write-Host "`nAudit chain" -ForegroundColor Cyan
$auditFile = Join-Path ([System.IO.Path]::GetTempPath()) ("eat-audit-" + [guid]::NewGuid().ToString('N') + '.chain')
$none = Test-AuditChain -Path $auditFile
Assert-Equal $none.Valid $true 'no file = valid, empty chain'
Assert-Equal $none.Entries 0 'no file = 0 entries'
$e1 = Write-AuditEntry -Action 'AD.disable' -Target 'jdoe' -Detail 'ticket 42' -Result 'STARTED' -Path $auditFile
$e2 = Write-AuditEntry -Action 'AD.disable' -Target 'jdoe' -Detail 'a|b\c' -Result 'SUCCESS' -Path $auditFile
$e3 = Write-AuditEntry -Action 'Network.Flush' -Target 'PC1' -Detail "line1`nline2" -Result 'SIMULATED' -Simulated -Path $auditFile
Assert-Equal $e1.prev ('0' * 64) 'first entry starts from the genesis hash'
Assert-Equal $e2.prev $e1.hash 'entries are linked'
Assert-Equal $e3.sim $true 'simulated flag is recorded'
$ok = Test-AuditChain -Path $auditFile
Assert-Equal $ok.Valid $true 'an untouched chain is valid'
Assert-Equal $ok.Entries 3 'three entries counted'
Assert-Equal $ok.LastHash $e3.hash 'last hash is reported'
$audLines = [System.IO.File]::ReadAllLines($auditFile)
Assert-Equal @($audLines).Count 3 'one line per entry (newline in detail did not split it)'

$bak = $audLines.Clone()
$mod = $bak.Clone(); $mod[1] = $mod[1].Replace('SUCCESS', 'FAILED')
[System.IO.File]::WriteAllLines($auditFile, $mod)
$t = Test-AuditChain -Path $auditFile
Assert-Equal $t.Valid $false 'editing a value is detected'
Assert-Equal $t.BadLine 2 'the edited line is named'
$del = @($bak[0], $bak[2])
[System.IO.File]::WriteAllLines($auditFile, $del)
$t = Test-AuditChain -Path $auditFile
Assert-Equal $t.Valid $false 'removing a middle line is detected'
Assert-Equal $t.BadLine 2 'the line after the gap is named'
[System.IO.File]::WriteAllLines($auditFile, @($bak[0], 'not json', $bak[2]))
Assert-Equal (Test-AuditChain -Path $auditFile).Valid $false 'garbage line is detected'
[System.IO.File]::WriteAllLines($auditFile, @($bak[0], $bak[1]))
Assert-Equal (Test-AuditChain -Path $auditFile).Valid $true 'removing the LAST line is NOT detectable (documented limit)'
Remove-Item $auditFile -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- roles and gates
Write-Host "`nRoles and gates" -ForegroundColor Cyan
Assert-Equal (Test-GroupMatch -Group 'CORP\Helpdesk' -Configured 'CORP\Helpdesk') $true 'exact group match'
Assert-Equal (Test-GroupMatch -Group 'CORP\Helpdesk' -Configured 'helpdesk') $true 'bare name matches any domain, case-insensitive'
Assert-Equal (Test-GroupMatch -Group 'OTHER\Helpdesk' -Configured 'CORP\Helpdesk') $false 'a different domain does not match a qualified name'
Assert-Equal (Test-GroupMatch -Group '' -Configured 'x') $false 'empty group never matches'
$accessEmpty = @{ DefaultRole = 'Operator'; NoMatchRole = 'Viewer'; AdminGroups = @(); OperatorGroups = @(); ViewerGroups = @() }
$r = Resolve-ConsoleRole -GroupName @('CORP\Anyone') -Access $accessEmpty
Assert-Equal $r.Role 'Operator' 'no mapping = default role'
Assert-Equal ($r.Source -like '*no group mapping*') $true 'source explains the default'
$accessMap = @{ DefaultRole = 'Admin'; NoMatchRole = 'Viewer'; AdminGroups = @('CORP\Domain Admins'); OperatorGroups = @('Helpdesk'); ViewerGroups = @('Auditors') }
Assert-Equal (Resolve-ConsoleRole -GroupName @('CORP\Helpdesk', 'CORP\Auditors') -Access $accessMap).Role 'Operator' 'highest matching role wins over a lower one'
Assert-Equal (Resolve-ConsoleRole -GroupName @('CORP\Helpdesk', 'CORP\Domain Admins') -Access $accessMap).Role 'Admin' 'admin group wins'
Assert-Equal (Resolve-ConsoleRole -GroupName @('CORP\Auditors') -Access $accessMap).Role 'Viewer' 'viewer group'
$nm = Resolve-ConsoleRole -GroupName @('CORP\Cooks') -Access $accessMap
Assert-Equal $nm.Role 'Viewer' 'configured groups but no match = NoMatchRole (default deny)'
Assert-Equal (Resolve-ConsoleRole -GroupName @() -Access $accessMap).Role 'Viewer' 'no groups at all = NoMatchRole'

Assert-Equal (Test-RoleAllows -Role 'Viewer' -ActionId 'AD.unlock') $false 'viewer cannot unlock'
Assert-Equal (Test-RoleAllows -Role 'Operator' -ActionId 'AD.unlock') $true 'operator can unlock'
Assert-Equal (Test-RoleAllows -Role 'Operator' -ActionId 'AD.disable') $false 'operator cannot disable'
Assert-Equal (Test-RoleAllows -Role 'Admin' -ActionId 'AD.disable') $true 'admin can disable'
Assert-Equal (Test-RoleAllows -Role 'Admin' -ActionId 'Nope.Nothing') $false 'unknown action is refused'
Assert-Equal (Test-RoleAllows -Role 'Root' -ActionId 'AD.unlock') $false 'unknown role is refused'
Assert-Equal (Test-RoleAllows -Role 'Operator' -ActionId 'Settings.Edit') $false 'settings need Admin'

$safetyOn  = @{ SimulationMode = $true;  RequireReason = $true }
$safetyOff = @{ SimulationMode = $false; RequireReason = $false }
$g = Get-ActionGate -Role 'Viewer' -Safety $safetyOff -ActionId 'AD.disable'
Assert-Equal $g.Allowed $false 'viewer gate denies'
Assert-Equal ($g.DenyText -like '*Viewer*Admin role*') $true 'deny text names both roles'
$g = Get-ActionGate -Role 'Admin' -Safety $safetyOn -ActionId 'AD.disable'
Assert-Equal $g.Simulate $true 'simulation flag passes through'
Assert-Equal $g.NeedReason $true 'sensitive action needs a reason'
Assert-Equal (Get-ActionGate -Role 'Admin' -Safety $safetyOff -ActionId 'AD.disable').NeedReason $false 'reason can be switched off'
Assert-Equal (Get-ActionGate -Role 'Admin' -Safety $safetyOn -ActionId 'Network.Flush').NeedReason $false 'non-sensitive action needs no reason'
Assert-Equal (Get-ActionGate -Role 'Admin' -Safety $safetyOn -ActionId 'Bogus').Allowed $false 'unknown action gate is closed'
Assert-Equal $null (ConvertTo-ReasonText -Text 'abc') 'reason shorter than 5 is refused'
Assert-Equal $null (ConvertTo-ReasonText -Text ('x' * 201)) 'reason longer than 200 is refused'
Assert-Equal (ConvertTo-ReasonText -Text "  INC0042   user left  ") 'INC0042 user left' 'reason is trimmed and spaces collapsed'
Assert-Equal $null (ConvertTo-ReasonText -Text "bad`0text") 'control characters are refused'

# every action id used in a page must exist in the catalog
$catalog = Get-ActionCatalog
$usedIds = @(Get-ChildItem -Path ([System.IO.Path]::Combine($root, 'GUI', 'Pages')) -Filter *.psm1 | ForEach-Object { [regex]::Matches((Get-Content $_.FullName -Raw), "-ActionId '([A-Za-z]+\.[A-Za-z]+)'") } | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
Assert-Equal (@($usedIds | Where-Object { -not $catalog.ContainsKey($_) }).Count) 0 'every ActionId used by a page exists in the catalog'
foreach ($id in @('flush', 'renew', 'winsock', 'tcpip')) { }
$auditIds = @([regex]::Matches((Get-Content ([System.IO.Path]::Combine($root, 'GUI', 'Pages', 'NetworkPage.psm1')) -Raw), "= '(Network\.[A-Za-z]+)'") | ForEach-Object { $_.Groups[1].Value })
Assert-Equal (@($auditIds | Where-Object { -not $catalog.ContainsKey($_) }).Count) 0 'network audit ids exist in the catalog'
foreach ($a in 'unlock', 'enable', 'disable', 'reset', 'addgroup', 'removegroup', 'create') { Assert-Equal $catalog.ContainsKey("AD.$a") $true "catalog has AD.$a" }

# ---------------------------------------------------------------- settings schema
Write-Host "`nSettings schema" -ForegroundColor Cyan
$defaults = Get-ConsoleDefaultConfig
$defs = @(Get-SettingDefinition)
Assert-Equal ($defs.Count -ge 20) $true 'schema has the settings'
Assert-Equal (@($defs | Group-Object { Get-SettingId -Definition $_ } | Where-Object Count -gt 1).Count) 0 'setting ids are unique'
foreach ($d in $defs) {
    $id = Get-SettingId -Definition $d
    $val = Get-SettingValueFromConfig -Config $defaults -Definition $d
    $chk = Test-SettingValue -Definition $d -Value $val
    Assert-Equal $chk.Valid $true "default of $id passes its own validation"
    if ($d.Section -eq 'Access') { Assert-Equal $d.InProfile $false "$id is kept out of profiles" }
}
$ws = $defs | Where-Object { $_.Key -eq 'FailedLogonWarning' }
$int = $defs | Where-Object { $_.Key -eq 'RefreshSeconds' -and $_.Section -eq 'Monitoring' }
Assert-Equal (Test-SettingValue -Definition $int -Value '14').Valid $false 'below minimum refused'
Assert-Equal (Test-SettingValue -Definition $int -Value '15').Valid $true 'minimum accepted'
Assert-Equal (Test-SettingValue -Definition $int -Value '3601').Valid $false 'above maximum refused'
Assert-Equal (Test-SettingValue -Definition $int -Value '12x').Valid $false 'non-numeric refused'
Assert-Equal (Test-SettingValue -Definition $int -Value ' 60 ').Value 60 'integer is trimmed and typed'
Assert-Equal (Test-SettingValue -Definition $int -Value '1e3').Valid $false 'exponent notation refused'
$bool = $defs | Where-Object { $_.Key -eq 'SimulationMode' }
Assert-Equal (Test-SettingValue -Definition $bool -Value 'yes').Value $true 'yes = true'
Assert-Equal (Test-SettingValue -Definition $bool -Value $false).Value $false 'bool passes through'
Assert-Equal (Test-SettingValue -Definition $bool -Value 'maybe').Valid $false 'bad bool refused'
$choice = $defs | Where-Object { $_.Key -eq 'DefaultRole' }
Assert-Equal (Test-SettingValue -Definition $choice -Value 'operator').Value 'Operator' 'choice is canonicalised'
Assert-Equal (Test-SettingValue -Definition $choice -Value 'Root').Valid $false 'unknown choice refused'
$list = $defs | Where-Object { $_.Key -eq 'AdminGroups' }
$lv = Test-SettingValue -Definition $list -Value 'CORP\Domain Admins, Helpdesk;  BUILTIN\Administrators'
Assert-Equal @($lv.Value).Count 3 'list is split on comma and semicolon'
Assert-Equal $lv.Value[0] 'CORP\Domain Admins' 'list entries are trimmed'
Assert-Equal (Test-SettingValue -Definition $list -Value "a'; Remove-Item x").Valid $false 'quote and semicolon payload refused'
Assert-Equal (Test-SettingValue -Definition $list -Value 'ok<script>').Valid $false 'angle brackets refused'
Assert-Equal @((Test-SettingValue -Definition $list -Value '').Value).Count 0 'empty list is valid and empty'
Assert-Equal (Test-SettingValue -Definition $list -Value ((1..51 | ForEach-Object { "g$_" }) -join ',')).Valid $false 'more than 50 entries refused'
Assert-Equal @(Test-SettingSet -Flat @{ 'Dashboard.FailedLogonWarning' = 10; 'Dashboard.FailedLogonCritical' = 5 }).Count 1 'critical below warning is refused'
Assert-Equal @(Test-SettingSet -Flat @{ 'Dashboard.FailedLogonWarning' = 5; 'Dashboard.FailedLogonCritical' = 5 }).Count 0 'equal levels are fine'

# ---------------------------------------------------------------- config writing
Write-Host "`nConfig writing" -ForegroundColor Cyan
$wr = Join-Path ([System.IO.Path]::GetTempPath()) ("eat-cfg-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($wr, 'Config')) -Force | Out-Null
$table = @{ GUI = @{ AutoRefreshSeconds = 90; AutoRefreshEnabled = $false }; Access = @{ AdminGroups = @("CORP\O'Brien", 'Helpdesk'); ViewerGroups = @() }; Name = "it's" }
$txt = ConvertTo-Psd1Text -Table $table
$tmpPsd = Join-Path $wr 'rt.psd1'
Set-Content -Path $tmpPsd -Value $txt
$back = Import-PowerShellDataFile -Path $tmpPsd
Assert-Equal $back.GUI.AutoRefreshSeconds 90 'int survives a psd1 round trip'
Assert-Equal $back.GUI.AutoRefreshEnabled $false 'bool survives'
Assert-Equal $back.Access.AdminGroups[0] "CORP\O'Brien" 'apostrophe and backslash survive'
Assert-Equal @($back.Access.ViewerGroups).Count 0 'empty array survives'
Assert-Equal $back.Name "it's" 'string with apostrophe survives'
Assert-Equal ($txt -match '\$\(|`') $false 'no expandable characters leak into the file'

[void](Update-LocalSettingsFile -RootPath $wr -Set @{ GUI = @{ AutoRefreshSeconds = 120 }; Logs = @{ MaxLines = 777 } })
$c1 = Get-ConsoleConfig -RootPath $wr
Assert-Equal $c1.GUI.AutoRefreshSeconds 120 'written override is read back by Get-ConsoleConfig'
Assert-Equal $c1.Logs.MaxLines 777 'second section written'
[void](Update-LocalSettingsFile -RootPath $wr -Set @{ GUI = @{ MaxConcurrentTasks = 2 } })
$c2 = Get-ConsoleConfig -RootPath $wr
Assert-Equal $c2.GUI.AutoRefreshSeconds 120 'a later save keeps the earlier overrides'
Assert-Equal $c2.GUI.MaxConcurrentTasks 2 'and adds the new one'
[void](Update-LocalSettingsFile -RootPath $wr -Remove @('GUI.AutoRefreshSeconds', 'Logs.MaxLines'))
$c3 = Get-ConsoleConfig -RootPath $wr
Assert-Equal $c3.GUI.AutoRefreshSeconds 60 'removed override falls back to the default'
Assert-Equal $c3.Logs.MaxLines 5000 'empty section disappears and default returns'
Assert-Equal (Test-Path (Join-Path $wr 'Config\config.local.psd1.tmp')) $false 'no temp file left behind'
Set-Content -Path ([System.IO.Path]::Combine($wr, 'Config', 'config.local.psd1')) -Value '@{ broken'
$res = Update-LocalSettingsFile -RootPath $wr -Set @{ GUI = @{ MaxConcurrentTasks = 3 } }
Assert-Equal ($res.Note -like '*could not be read*') $true 'a broken local file is reported'
Assert-Equal @(Get-ChildItem (Join-Path $wr 'Config') -Filter 'config.local.psd1.broken-*').Count 1 'and kept as a backup'
Assert-Equal (Get-ConsoleConfig -RootPath $wr).GUI.MaxConcurrentTasks 3 'and the new value is written'

$cfgBad = Join-Path $wr 'bad'
New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($cfgBad, 'Config')) -Force | Out-Null
Set-Content -Path ([System.IO.Path]::Combine($cfgBad, 'Config', 'config.psd1')) -Value "@{ Access = @{ DefaultRole = 'Root'; NoMatchRole = 'Nobody'; AdminGroups = @('a', `$null, 'b') }; Safety = @{ SimulationMode = 'yes' } }"
$cb = Get-ConsoleConfig -RootPath $cfgBad
Assert-Equal $cb.Access.DefaultRole 'Admin' 'invalid DefaultRole falls back'
Assert-Equal $cb.Access.NoMatchRole 'Viewer' 'invalid NoMatchRole falls back to the safe one'
Assert-Equal @($cb.Access.AdminGroups).Count 2 'null group entries are dropped'
Assert-Equal $cb.Safety.SimulationMode $true 'simulation flag is coerced to bool'
Assert-Equal $cfg.Safety.SimulationMode $false 'simulation is off by default'
Assert-Equal $cfg.Safety.RequireReason $true 'justification is required by default'

# window placement and state
Assert-Equal ($null -eq (Get-WindowPlacement -Saved @{} -AreaLeft 0 -AreaTop 0 -AreaWidth 1920 -AreaHeight 1040)) $true 'nothing saved = no placement'
Assert-Equal ($null -eq (Get-WindowPlacement -Saved @{ Width = 'x'; Height = 1; Left = 1; Top = 1 } -AreaLeft 0 -AreaTop 0 -AreaWidth 1920 -AreaHeight 1040)) $true 'garbage size = no placement'
$pl = Get-WindowPlacement -Saved @{ Width = 1300; Height = 800; Left = 100; Top = 50; Maximized = $true } -AreaLeft 0 -AreaTop 0 -AreaWidth 1920 -AreaHeight 1040
Assert-Equal $pl.Left 100 'valid placement is kept'
Assert-Equal $pl.Maximized $true 'maximized flag is kept'
$off = Get-WindowPlacement -Saved @{ Width = 1300; Height = 800; Left = 4000; Top = -900 } -AreaLeft 0 -AreaTop 0 -AreaWidth 1920 -AreaHeight 1040
Assert-Equal $off.Left 620 'a window saved on a missing monitor is pulled back inside'
Assert-Equal $off.Top 0 'also vertically'
$big = Get-WindowPlacement -Saved @{ Width = 5000; Height = 5000; Left = 0; Top = 0 } -AreaLeft 0 -AreaTop 0 -AreaWidth 1366 -AreaHeight 728
Assert-Equal $big.Width 1366 'oversized window is shrunk to the work area'
$small = Get-WindowPlacement -Saved @{ Width = 200; Height = 100; Left = 0; Top = 0 } -AreaLeft 0 -AreaTop 0 -AreaWidth 1920 -AreaHeight 1040 -MinWidth 1000 -MinHeight 640
Assert-Equal $small.Width 1000 'tiny window is raised to the minimum'
Assert-Equal (Read-ConsoleState -RootPath $wr).Count 0 'no state file = empty state'
Save-ConsoleState -RootPath $wr -State @{ Left = 10; Top = 20; Width = 1200; Height = 700; Maximized = $false; LastPage = 'Logs' }
Assert-Equal (Read-ConsoleState -RootPath $wr).LastPage 'Logs' 'window state round trip'
Set-Content -Path ([System.IO.Path]::Combine($wr, 'Config', 'state.local.psd1')) -Value '@{ oops'
Assert-Equal (Read-ConsoleState -RootPath $wr).Count 0 'a broken state file is ignored'

# ---------------------------------------------------------------- profiles
Write-Host "`nProfiles" -ForegroundColor Cyan
Assert-Equal (Test-ProfileName -Name 'Lab') $true 'simple name'
Assert-Equal (Test-ProfileName -Name 'Prod 2026-A_b') $true 'name with space, dash, underscore'
foreach ($bad in '', ' x', 'x ', '..\evil', 'a/b', 'CON', 'nul', 'COM1', '-start', ('x' * 41), 'a.b', 'a:b') { Assert-Equal (Test-ProfileName -Name $bad) $false "profile name '$bad' refused" }
$flat = ConvertTo-SettingFlat -Config $defaults
$pp = Save-SettingsProfile -RootPath $wr -Name 'Mine' -Flat $flat
Assert-Equal (Test-Path $pp) $true 'profile file written'
$pt = Import-PowerShellDataFile -Path $pp
Assert-Equal ($pt.ContainsKey('Access')) $false 'role mapping is never written into a profile'
Assert-Equal @(Get-SettingsProfileList -RootPath $wr | Where-Object { $_.Name -eq 'Mine' }).Count 1 'profile is listed'
$rd = Read-SettingsProfile -RootPath $wr -Name 'Mine'
Assert-Equal $rd.Errors.Count 0 'own profile reads back clean'
Assert-Equal $rd.Values['GUI.AutoRefreshSeconds'] 60 'value read back'
Assert-Equal ($rd.Values.ContainsKey('Access.AdminGroups')) $false 'no access keys in the read values'
$hostile = [System.IO.Path]::Combine($wr, 'Config', 'Profiles', 'Hostile.psd1')
Set-Content -Path $hostile -Value "@{ GUI = @{ AutoRefreshSeconds = 5; Evil = 'x' }; Access = @{ AdminGroups = @('Everyone') }; Safety = @{ SimulationMode = 'maybe' }; Logs = @{ MaxLines = 999 } }"
$hr = Read-SettingsProfile -RootPath $wr -Name 'Hostile'
Assert-Equal ($hr.Errors.Count -ge 2) $true 'out-of-range and bad values are reported'
Assert-Equal (@($hr.Ignored) -contains 'Access.AdminGroups') $true 'role mapping in a shared profile is ignored'
Assert-Equal (@($hr.Ignored) -contains 'GUI.Evil') $true 'unknown key is ignored'
Assert-Equal $hr.Values['Logs.MaxLines'] 999 'the valid value is still returned'
Set-Content -Path ([System.IO.Path]::Combine($wr, 'Config', 'Profiles', 'Broken.psd1')) -Value '@{ nope'
Assert-Equal ((Read-SettingsProfile -RootPath $wr -Name 'Broken').Errors.Count) 1 'unparseable profile is an error, not a crash'
Assert-Equal ((Read-SettingsProfile -RootPath $wr -Name 'Missing').Errors.Count) 1 'missing profile is an error'
Assert-Equal ((Read-SettingsProfile -RootPath $wr -Name '..\x').Errors.Count) 1 'path trick is refused'
Remove-SettingsProfile -RootPath $wr -Name 'Mine'
Assert-Equal (Test-Path $pp) $false 'profile deleted'
foreach ($shipped in 'Lab', 'Production', 'Demo-Simulation') {
    $sp = Read-SettingsProfile -RootPath $root -Name $shipped
    Assert-Equal $sp.Errors.Count 0 "shipped profile '$shipped' is valid"
    Assert-Equal $sp.Ignored.Count 0 "shipped profile '$shipped' has no unknown key"
}
Remove-Item $wr -Recurse -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- settings page logic
Write-Host "`nSettings page" -ForegroundColor Cyan
$before = @{ 'GUI.AutoRefreshSeconds' = 60; 'Access.AdminGroups' = @('a'); 'Safety.SimulationMode' = $false }
$after  = @{ 'GUI.AutoRefreshSeconds' = 90; 'Access.AdminGroups' = @('a', 'b'); 'Safety.SimulationMode' = $false }
$chg = @(Get-SettingChange -Before $before -After $after)
Assert-Equal $chg.Count 2 'only changed values are reported'
Assert-Equal (($chg | Where-Object Id -eq 'GUI.AutoRefreshSeconds').Restart) $true 'refresh interval needs a restart'
Assert-Equal (($chg | Where-Object Id -eq 'Access.AdminGroups').New) 'a, b' 'list change is shown readably'
Assert-Equal @(Get-SettingChange -Before $before -After $before).Count 0 'no change = empty'
Assert-Equal ((Format-ChangeDetail -Change $chg) -like 'GUI.AutoRefreshSeconds: 60 -> 90*') $true 'detail text format'
Assert-Equal ((Format-ChangeDetail -Change $chg -MaxLength 20).Length) 20 'detail text is capped'
$diagCtx = @{ Version = '5.0'; ComputerName = 'PC1'; UserName = 'ayman'; IsAdmin = $true; ADAvailable = $false; Role = 'Admin'; RoleSource = 'member of X'; Config = @{ Safety = @{ SimulationMode = $true; RequireReason = $true }; Access = @{ AdminGroups = @('SECRET\Group') } } }
foreach ($def in Get-SettingDefinition) { if (-not $diagCtx.Config.ContainsKey($def.Section)) { $diagCtx.Config[$def.Section] = @{} }; if (-not $diagCtx.Config[$def.Section].ContainsKey($def.Key)) { $diagCtx.Config[$def.Section][$def.Key] = 1 } }
$diag = Get-DiagnosticText -Context $diagCtx -AuditStatus ([PSCustomObject]@{ Message = '3 entries, chain intact.'; LastHash = 'abc' }) -RecentIssue @('x WARN y')
Assert-Equal ($diag -like '*Role        : Admin (member of X)*') $true 'diagnostics show the role'
Assert-Equal ($diag -like '*Simulation  : True*') $true 'diagnostics show simulation mode'
Assert-Equal ($diag -like '*Last hash: abc*') $true 'diagnostics carry the audit hash'
Assert-Equal ($diag -like '*SECRET*') $false 'role mapping is not in the diagnostics'
Assert-Equal ($diag -like '*x WARN y*') $true 'recent issues are included'

# ---------------------------------------------------------------- module integrity
Write-Host "`nModule integrity" -ForegroundColor Cyan
# A function listed in Export-ModuleMember but missing from the file is silent at import
# and only fails when a window calls it. Check every GUI module.
foreach ($file in Get-ChildItem -Path ([System.IO.Path]::Combine($root, 'GUI')) -Recurse -Filter *.psm1) {
    $tokens = $null; $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errs)
    $defined = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
    $missing = @()
    foreach ($cmd in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Export-ModuleMember' }, $true)) {
        foreach ($el in ($cmd.CommandElements | Select-Object -Skip 1)) {
            $names = if ($el -is [System.Management.Automation.Language.ArrayLiteralAst]) { $el.Elements | ForEach-Object { $_.Extent.Text } }
                     elseif ($el -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $el.Value } else { @() }
            foreach ($n in $names) { if ($n -and $n -ne '*' -and $defined -notcontains $n) { $missing += $n } }
        }
    }
    Assert-Equal ($missing -join ',') '' "$($file.Name): every exported function is defined"
}
# Functions that pages call across modules must resolve.
foreach ($name in 'Set-DarkTitleBar', 'Add-DetailSection', 'Show-DetailWindow', 'Update-DetailWindow', 'Test-DetailWindowOpen', 'New-StatusRow', 'New-ProgressRow', 'ConvertTo-UiDataView', 'Enable-WheelScroll', 'Get-UiBrush', 'Start-ConsoleTask') {
    Assert-Equal ([bool](Get-Command -Name $name -ErrorAction SilentlyContinue)) $true "cross-module function resolves: $name"
}

# Every toolkit function a module calls from ANOTHER file must be exported by that file
# (a missing export is silent at import and only fails when the window calls it).
$defIn = @{}; $exportOf = @{}; $callsOf = @{}
foreach ($file in Get-ChildItem -Path $root -Recurse -Filter *.psm1 | Where-Object { $_.FullName -notmatch '[\\/]Tests[\\/]' }) {
    $t = $null; $e = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$t, [ref]$e)
    foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        if (-not $defIn.ContainsKey($f.Name)) { $defIn[$f.Name] = New-Object System.Collections.ArrayList }
        [void]$defIn[$f.Name].Add($file.FullName)
    }
    $ex = @()
    foreach ($cmd in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Export-ModuleMember' }, $true)) {
        foreach ($el in ($cmd.CommandElements | Select-Object -Skip 1)) {
            if ($el -is [System.Management.Automation.Language.ArrayLiteralAst]) { $ex += @($el.Elements | ForEach-Object { $_.Extent.Text }) }
            elseif ($el -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $ex += $el.Value }
        }
    }
    $exportOf[$file.FullName] = $ex
    $callsOf[$file.FullName] = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
}
$unexported = @()
foreach ($file in $callsOf.Keys) {
    foreach ($name in $callsOf[$file]) {
        if (-not $defIn.ContainsKey($name)) { continue }
        if ($defIn[$name] -contains $file) { continue }
        if (@($defIn[$name] | Where-Object { ($exportOf[$_] -contains $name) -or ($exportOf[$_] -contains '*') }).Count -eq 0) { $unexported += "$(Split-Path -Leaf $file) calls $name" }
    }
}
Assert-Equal ($unexported -join '; ') '' 'every function called across files is exported by the file that defines it'

# ---------------------------------------------------------------- task engine
# ---------------------------------------------------------------- themes, language, shortcuts
Write-Host "`nThemes" -ForegroundColor Cyan
function Get-Luminance { param([string]$Hex)
    $h = $Hex.TrimStart('#'); $c = @(0, 2, 4 | ForEach-Object { [Convert]::ToInt32($h.Substring($_, 2), 16) / 255.0 })
    $l = @($c | ForEach-Object { if ($_ -le 0.03928) { $_ / 12.92 } else { [math]::Pow(($_ + 0.055) / 1.055, 2.4) } })
    return 0.2126 * $l[0] + 0.7152 * $l[1] + 0.0722 * $l[2]
}
function Get-ContrastRatio { param([string]$A, [string]$B)
    $x = Get-Luminance $A; $y = Get-Luminance $B
    return ([math]::Max($x, $y) + 0.05) / ([math]::Min($x, $y) + 0.05)
}
$palettes = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($root, 'GUI', 'Themes', 'Palettes.psd1'))
Assert-Equal (($palettes.Keys | Sort-Object) -join ',') 'Dark,HighContrast,Light' 'three palettes exist'
$keysDark = ($palettes.Dark.Keys | Sort-Object) -join ','
foreach ($tn in 'Dark', 'Light', 'HighContrast') {
    $pal = $palettes[$tn]
    $hc = ($tn -eq 'HighContrast')
    Assert-Equal (($pal.Keys | Sort-Object) -join ',') $keysDark "$tn palette has the same keys as Dark"
    $fails = New-Object System.Collections.ArrayList
    foreach ($surf in 'WindowBg', 'SidebarBg', 'Card', 'CardAlt', 'Hover', 'Selected') {
        if ((Get-ContrastRatio $pal.Text $pal[$surf]) -lt 7) { [void]$fails.Add("Text/$surf") }
    }
    foreach ($surf in 'WindowBg', 'SidebarBg', 'Card', 'CardAlt') {
        $need = if ($hc) { 7 } else { 4.5 }
        if ((Get-ContrastRatio $pal.TextMuted $pal[$surf]) -lt $need) { [void]$fails.Add("TextMuted/$surf") }
        foreach ($k in 'Ok', 'Warn', 'Crit') { if ((Get-ContrastRatio $pal[$k] $pal[$surf]) -lt 4.5) { [void]$fails.Add("$k/$surf") } }
        if ((Get-ContrastRatio $pal.Na $pal[$surf]) -lt 3) { [void]$fails.Add("Na/$surf") }
        if ((Get-ContrastRatio $pal.Accent $pal[$surf]) -lt 3) { [void]$fails.Add("Accent/$surf") }
    }
    foreach ($a in 'Accent', 'AccentHover') { if ((Get-ContrastRatio $pal.OnAccent $pal[$a]) -lt 4.5) { [void]$fails.Add("OnAccent/$a") } }
    if ($hc -and (Get-ContrastRatio $pal.Line $pal.WindowBg) -lt 4.5) { [void]$fails.Add('Line') }
    Assert-Equal ($fails -join ' ') '' "$tn palette meets the contrast rules"
}

$guiRoot = [System.IO.Path]::Combine($root, 'GUI')
$darkXaml = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($guiRoot, 'Themes', 'Dark.xaml'))
$mismatch = New-Object System.Collections.ArrayList
foreach ($k in $palettes.Dark.Keys) {
    if ($darkXaml -notmatch ('x:Key="' + $k + 'Brush"\s+Color="' + [regex]::Escape($palettes.Dark[$k]) + '"')) { [void]$mismatch.Add($k) }
}
Assert-Equal ($mismatch -join ',') '' 'Dark.xaml colors equal the Dark palette'

$lightText = Get-ThemeXamlText -GuiRoot $guiRoot -Name 'Light'
Assert-Equal ($lightText -match 'x:Key="WindowBgBrush"\s+Color="#F3F5F8"') $true 'Light theme swaps the window color'
Assert-Equal ($lightText -match 'Color="#0E1217"') $false 'no Dark window color is left in the Light theme'
$hcText = Get-ThemeXamlText -GuiRoot $guiRoot -Name 'HighContrast'
Assert-Equal ($hcText -match 'x:Key="OnAccentBrush"\s+Color="#000000"') $true 'HighContrast uses black text on the yellow accent'
Assert-Equal (([xml]$lightText).DocumentElement.LocalName) 'ResourceDictionary' 'Light theme stays valid XML'
Assert-Equal (([xml]$hcText).DocumentElement.LocalName) 'ResourceDictionary' 'HighContrast theme stays valid XML'

Assert-Equal (Resolve-ThemeName -Setting 'Auto') 'Dark' 'Auto theme defaults to Dark'
Assert-Equal (Resolve-ThemeName -Setting 'Auto' -SystemLight $true) 'Light' 'Auto follows a light Windows'
Assert-Equal (Resolve-ThemeName -Setting 'Auto' -SystemLight $true -HighContrast $true) 'HighContrast' 'Auto: high contrast wins'
Assert-Equal (Resolve-ThemeName -Setting 'Dark' -SystemLight $true -HighContrast $true) 'Dark' 'an explicit theme wins over Windows'
Assert-Equal (Resolve-ThemeName -Setting 'Pink') 'Dark' 'unknown theme falls back'
Assert-Equal (Resolve-LanguageName -Setting 'Auto' -UiCulture 'fr-FR') 'fr' 'Auto language follows a French Windows'
Assert-Equal (Resolve-LanguageName -Setting 'Auto' -UiCulture 'de-DE') 'en' 'Auto language falls back to English'
Assert-Equal (Resolve-LanguageName -Setting 'en' -UiCulture 'fr-FR') 'en' 'explicit language wins'
$cfgBad = Get-ConsoleConfig -RootPath $tmp
Assert-Equal $cfgBad.Appearance.Theme 'Auto' 'Appearance defaults are present'

$shapes = @('OK', 'WARNING', 'CRITICAL', 'UNKNOWN' | ForEach-Object { Get-LevelShapeData -Level $_ })
Assert-Equal (@($shapes | Select-Object -Unique).Count) 4 'each status level has its own shape (not color only)'

Write-Host "`nLanguage" -ForegroundColor Cyan
Assert-Equal (ConvertFrom-UnicodeEscape -Text 'M\u00e9moire \u2019') ([string]::Concat('M', [char]0xE9, 'moire ', [char]0x2019)) 'unicode escapes are decoded'
Assert-Equal (ConvertFrom-UnicodeEscape -Text 'C:\users\x') 'C:\users\x' 'other backslashes are left alone'
Initialize-UiLanguage -GuiRoot $guiRoot -Language 'xx'
Assert-Equal (Get-UiText -Text 'Refresh') 'Refresh' 'unknown language keeps English'
Initialize-UiLanguage -GuiRoot $guiRoot -Language 'fr'
Assert-Equal (Get-UiLanguage) 'fr' 'French loaded'
Assert-Equal (Get-UiText -Text 'Save') 'Enregistrer' 'a text is translated'
Assert-Equal (Get-UiText -Text 'Never translated text') 'Never translated text' 'a missing text falls back to English'
Assert-Equal (Get-UiText -Text 'Running {0} background task(s)...' -FormatArgs @(3)) ([string]::Concat('3 t', [char]0xE2, 'che(s) en cours en arri', [char]0xE8, 're-plan...')) 'placeholders are filled after translating'
Assert-Equal ((Get-UiText -Text 'MEMORY')) ([string]::Concat('M', [char]0xC9, 'MOIRE')) 'ALL-CAPS tile labels stay upper case'
$frXaml = ConvertTo-LocalizedXaml -Xaml '<Button Content="Save" ToolTip="Open &amp; go" Name="Save"/><TextBlock Text="Cancel"/>'
Assert-Equal ($frXaml -match 'Content="Enregistrer"') $true 'XAML Content is translated'
Assert-Equal ($frXaml -match 'Text="Annuler"') $true 'XAML Text is translated'
Assert-Equal ($frXaml -match 'ToolTip="Open &amp; go"') $true 'untranslated XAML text is untouched'
Assert-Equal ($frXaml -match 'Name="Save"') $true 'non-text attributes are never translated'
$frHtml = [string]::Join('|', @('<x Text="{Binding Save}"/>' | ForEach-Object { ConvertTo-LocalizedXaml -Xaml $_ }))
Assert-Equal ($frHtml -match 'Binding Save') $true 'bindings are not translated'

# Every French key must exist somewhere (XAML attribute, settings schema or a code string), and keep its placeholders.
$fr = Import-PowerShellDataFile -Path ([System.IO.Path]::Combine($guiRoot, 'Locales', 'fr.psd1'))
$corpus = New-Object System.Text.StringBuilder
foreach ($f in @(Get-ChildItem -Path $guiRoot -Recurse -Include *.xaml, *.psm1) + @(Get-ChildItem -Path ([System.IO.Path]::Combine($root, 'Modules', 'Endpoint')) -Filter *.psm1)) { [void]$corpus.Append([System.Net.WebUtility]::HtmlDecode([System.IO.File]::ReadAllText($f.FullName))) }
$corpusText = $corpus.ToString().Replace("''", "'")
$orphans = New-Object System.Collections.ArrayList
$badHolders = New-Object System.Collections.ArrayList
foreach ($k in $fr.Keys) {
    $under = ([string]$k).Replace(' ', '_')
    if ($corpusText.IndexOf([string]$k, [System.StringComparison]::OrdinalIgnoreCase) -lt 0 -and $corpusText.IndexOf($under, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { [void]$orphans.Add($k) }  # column names are written with underscores
    $a = @([regex]::Matches([string]$k, '\{\d+\}') | ForEach-Object { $_.Value } | Sort-Object) -join ''
    $b = @([regex]::Matches([string]$fr[$k], '\{\d+\}') | ForEach-Object { $_.Value } | Sort-Object) -join ''
    if ($a -ne $b) { [void]$badHolders.Add($k) }
}
Assert-Equal ($orphans -join ' | ') '' 'every French key matches a source text'
Assert-Equal ($badHolders -join ' | ') '' 'French values keep the {n} placeholders'
Initialize-UiLanguage -GuiRoot $guiRoot -Language 'en'
Assert-Equal (Get-UiText -Text 'Save') 'Save' 'English is the identity'

# Every static text of the XAML files and every setting text has a French translation.
$staticTexts = New-Object System.Collections.ArrayList
foreach ($f in (Get-ChildItem -Path ([System.IO.Path]::Combine($guiRoot, 'Views')) -Filter *.xaml)) {
    foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($f.FullName), '\b(?:Text|Content|Header|ToolTip|Title)="([^"{][^"]*)"')) {
        $t = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
        if ($t -match '[A-Za-z]{3}' -and -not $fr.ContainsKey($t)) { [void]$staticTexts.Add($t) }
    }
}
foreach ($d in @(Get-SettingDefinition)) {
    foreach ($t in @($d.Label, $d.Help, $d.Group)) { if ($t -and -not $fr.ContainsKey([string]$t)) { [void]$staticTexts.Add([string]$t) } }
}
$allowEnglish = @('Level', 'Message', 'Module', 'Port', 'INFO', 'Traceroute', 'Enterprise', 'Dashboard', 'Active Directory', 'Domain', 'CPU')
$missing = @($staticTexts | Where-Object { $allowEnglish -notcontains $_ } | Select-Object -Unique)
Assert-Equal ($missing -join ' | ') '' 'no static text is left without a French translation'

Write-Host "`nShortcuts" -ForegroundColor Cyan
Assert-Equal (Get-ShortcutAction -Key 'F5').Action 'Refresh' 'F5 refreshes'
Assert-Equal (Get-ShortcutAction -Key 'F' -Control $true).Action 'Find' 'Ctrl+F focuses the search box'
Assert-Equal (Get-ShortcutAction -Key 'F') $null 'a bare F does nothing'
Assert-Equal (Get-ShortcutAction -Key 'F5' -Control $true) $null 'Ctrl+F5 is not a shortcut'
Assert-Equal (Get-ShortcutAction -Key 'D3' -Control $true -PageCount 9).Index 2 'Ctrl+3 opens the third page'
Assert-Equal (Get-ShortcutAction -Key 'NumPad1' -Control $true -PageCount 9).Action 'Page' 'Ctrl+NumPad1 opens the first page'
Assert-Equal (Get-ShortcutAction -Key 'D9' -Control $true -PageCount 5) $null 'a page number past the last page is ignored'
Assert-Equal (Get-ShortcutAction -Key 'D0' -Control $true -PageCount 9) $null 'Ctrl+0 needs a tenth page'
Assert-Equal (Get-ShortcutAction -Key 'D0' -Control $true -PageCount 10).Index 9 'Ctrl+0 opens the tenth page'


# ---------------------------------------------------------------- endpoint security
Write-Host "`nEndpoint security" -ForegroundColor Cyan
function Get-RuleNames { param($Findings) return (@($Findings | ForEach-Object { $_.Rule } | Sort-Object) -join ',') }
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'holiday.jpg')) '' 'a plain picture raises nothing'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'invoice.pdf.exe')) 'DoubleExtension' 'document.exe double extension'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'photo.JPG   .scr')) 'DoubleExtension' 'double extension with spaces and capitals'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'autorun.inf' -IsRoot $true)) 'Autorun' 'autorun.inf at the root'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'autorun.inf' -IsRoot $false)) '' 'autorun.inf in a sub folder is only a file'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'holiday.jpg' -ExecutableHeader $true)) 'DisguisedExecutable' 'program saved as .jpg'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'setup.exe' -ExecutableHeader $true)) '' 'a real .exe in a sub folder is not flagged by itself'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'setup.exe' -IsRoot $true -ExecutableHeader $true)) 'ProgramAtRoot' 'program at the root'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'Docs.lnk' -IsRoot $true)) 'ShortcutAtRoot' 'shortcut at the root'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'run.ps1')) 'ScriptOrInstaller' 'PowerShell script'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'budget.xlsm')) 'MacroDocument' 'macro workbook'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'x.vbs' -Hidden $true)) 'HiddenProgram,ScriptOrInstaller' 'hidden script'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name ('report' + [char]0x202E + 'fdp.exe'))) 'DirectionOverride' 'right-to-left override in the name'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'notes.txt ')) 'OddName' 'name ending with a space'
Assert-Equal (Get-RuleNames (Get-FileRisk -Name 'readme.txt')) '' 'a text file raises nothing'
Assert-Equal (Test-ExecutableHeader -Bytes ([byte[]](0x4D, 0x5A, 0x90))) $true 'MZ header'
Assert-Equal (Test-ExecutableHeader -Bytes ([byte[]](0x50, 0x4B))) $false 'PK (zip) is not a program'
Assert-Equal (Test-ExecutableHeader -Bytes ([byte[]](0x4D))) $false 'one byte is not enough'
Assert-Equal (Test-ExecutableHeader -Bytes $null) $false 'no bytes'

Assert-Equal (Get-ShortcutRisk -Target 'C:\Windows\System32\cmd.exe' -Arguments '/c start x.exe').Level 'CRITICAL' 'shortcut to cmd.exe'
Assert-Equal (Get-ShortcutRisk -Target 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -Arguments '').Level 'CRITICAL' 'shortcut to powershell.exe'
Assert-Equal (Get-ShortcutRisk -Target 'E:\Docs' -Arguments '-enc AAAA').Level 'CRITICAL' 'encoded command in the arguments'
Assert-Equal (Get-ShortcutRisk -Target 'E:\setup.exe' -Arguments '').Level 'WARNING' 'shortcut to a program'
Assert-Equal (Get-ShortcutRisk -Target 'E:\Photos' -Arguments '') $null 'shortcut to a folder is fine'

$crit = @(@{ Rule = 'Autorun'; Level = 'CRITICAL' }); $warn = @(@{ Rule = 'x'; Level = 'WARNING' })
Assert-Equal (Get-ScanVerdict -Findings @() -Detections @() -DefenderRan $true).Level 'OK' 'clean drive, Defender ran'
Assert-Equal (Get-ScanVerdict -Findings @() -Detections @() -DefenderRan $false).Level 'WARNING' 'clean names but no Defender scan is not "OK"'
Assert-Equal (Get-ScanVerdict -Findings $warn -Detections @() -DefenderRan $true).Level 'WARNING' 'warnings only'
Assert-Equal (Get-ScanVerdict -Findings $crit -Detections @() -DefenderRan $true).Level 'CRITICAL' 'critical rule'
Assert-Equal (Get-ScanVerdict -Findings @() -Detections @([PSCustomObject]@{ Threat = 'EICAR' }) -DefenderRan $true).Level 'CRITICAL' 'a Defender detection is critical'

Assert-Equal (Resolve-ScanPath -Path 'e:' -AllowedLetters @('E:', 'F:')) 'E:\' 'drive letter is normalised'
Assert-Equal (Resolve-ScanPath -Path 'E:\' -AllowedLetters @('E')) 'E:\' 'drive root accepted'
Assert-Equal (Resolve-ScanPath -Path 'C:\' -AllowedLetters @('E:')) $null 'a drive that is not in the list is refused'
Assert-Equal (Resolve-ScanPath -Path 'E:\Windows' -AllowedLetters @('E:')) $null 'a sub folder is refused'
Assert-Equal (Resolve-ScanPath -Path '\\server\share' -AllowedLetters @('E:')) $null 'a UNC path is refused'
Assert-Equal (Resolve-ScanPath -Path 'E:\*' -AllowedLetters @('E:')) $null 'a wildcard is refused'
Assert-Equal (Resolve-ScanPath -Path '' -AllowedLetters @('E:')) $null 'an empty path is refused'
Assert-Equal (Resolve-ScanPath -Path 'E:\' -AllowedLetters @('', $null)) $null 'empty allowed letters never match'

$u = ConvertFrom-UsbstorKey -KeyName 'Disk&Ven_SanDisk&Prod_Ultra_Fit&Rev_1.00'
Assert-Equal "$($u.Vendor)|$($u.Product)|$($u.Revision)|$($u.Class)" 'SanDisk|Ultra Fit|1.00|Disk' 'USBSTOR key is parsed'

# compliance checks
$good = @{
    Defender = @{ ServiceEnabled = $true; RealTime = $true; SignatureAgeDays = 1; QuickScanAgeDays = 2; TamperProtected = $true }
    BitLocker = @{ SystemDrive = 'C:'; SystemProtected = $true }
    Firewall = @{ Domain = $true; Private = $true; Public = $true }
    Updates = @{ LastPatchAgeDays = 10; RebootPending = $false }
    SecureBoot = $true; Tpm = @{ Present = $true; Ready = $true }
    Smb1 = $false; Rdp = @{ Enabled = $false; Nla = $true }; Uac = $true; GuestEnabled = $false; UptimeDays = 5
    Certificates = @(@{ Subject = 'CN=pc'; DaysLeft = 300 })
}
$checks = @(ConvertTo-ComplianceCheck -Raw $good)
$byId = @{}; foreach ($ck in $checks) { $byId[$ck.Id] = $ck }
Assert-Equal @($checks | Where-Object { $_.Level -ne 'OK' }).Count 0 'a healthy PC has only OK checks'
Assert-Equal @($checks | Select-Object -ExpandProperty Id -Unique).Count $checks.Count 'check ids are unique'
Assert-Equal (Get-ComplianceScore -Check $checks).Percent 100 'healthy PC scores 100'

$bad = @{
    Defender = @{ ServiceEnabled = $true; RealTime = $false; SignatureAgeDays = 9; QuickScanAgeDays = 4294967295; TamperProtected = $false }
    BitLocker = @{ SystemDrive = 'C:'; SystemProtected = $false }
    Firewall = @{ Domain = $true; Private = $true; Public = $false }
    Updates = @{ LastPatchAgeDays = 75; RebootPending = $true }
    SecureBoot = $false; Tpm = @{ Present = $true; Ready = $false }
    Smb1 = $true; Rdp = @{ Enabled = $true; Nla = $false }; Uac = $false; GuestEnabled = $true; UptimeDays = 45
    Certificates = @(@{ Subject = 'CN=old'; DaysLeft = -3 }, @{ Subject = 'CN=soon'; DaysLeft = 10 })
}
$badChecks = @(ConvertTo-ComplianceCheck -Raw $bad)
$bb = @{}; foreach ($ck in $badChecks) { $bb[$ck.Id] = $ck }
Assert-Equal $bb['Defender.Realtime'].Level 'CRITICAL' 'real-time off is critical'
Assert-Equal $bb['Defender.Signatures'].Level 'CRITICAL' 'definitions 9 days old are critical'
Assert-Equal $bb['Defender.QuickScan'].Level 'WARNING' 'never scanned is a warning'
Assert-Equal $bb['Defender.Tamper'].Level 'WARNING' 'tamper protection off'
Assert-Equal $bb['BitLocker.System'].Level 'CRITICAL' 'unencrypted system drive'
Assert-Equal $bb['Firewall.Profiles'].Value 'Off: Public' 'firewall off names the profile'
Assert-Equal $bb['Updates.LastPatch'].Level 'CRITICAL' 'last patch 75 days ago'
Assert-Equal $bb['Updates.Reboot'].Level 'WARNING' 'restart pending'
Assert-Equal $bb['System.Uptime'].Level 'WARNING' '45 days without restart'
Assert-Equal $bb['Exposure.Smb1'].Level 'CRITICAL' 'SMBv1 enabled'
Assert-Equal $bb['Exposure.Rdp'].Level 'CRITICAL' 'RDP without NLA'
Assert-Equal $bb['Exposure.Uac'].Level 'CRITICAL' 'UAC off'
Assert-Equal $bb['Exposure.Guest'].Level 'WARNING' 'guest enabled'
Assert-Equal $bb['Certificates.Expiry'].Level 'CRITICAL' 'an expired certificate wins over one expiring soon'
Assert-Equal @($badChecks | Where-Object { $_.Level -in 'WARNING', 'CRITICAL' -and -not $_.Remedy }).Count 0 'every problem comes with a fix'
$sc = Get-ComplianceScore -Check $badChecks
Assert-Equal $sc.Level 'CRITICAL' 'score level follows the worst check'
Assert-Equal ($sc.Percent -lt 30) $true 'a bad PC scores low'

$edge = @(ConvertTo-ComplianceCheck -Raw @{ Defender = @{ ServiceEnabled = $true; RealTime = $true; SignatureAgeDays = 3; QuickScanAgeDays = 7; TamperProtected = $true }; Updates = @{ LastPatchAgeDays = 30; RebootPending = $false }; Certificates = @(@{ Subject = 'CN=a'; DaysLeft = 30 }, @{ Subject = 'CN=b'; DaysLeft = 29 }) })
$ee = @{}; foreach ($ck in $edge) { $ee[$ck.Id] = $ck }
Assert-Equal $ee['Defender.Signatures'].Level 'WARNING' 'definitions exactly 3 days old are a warning'
Assert-Equal $ee['Defender.QuickScan'].Level 'WARNING' 'quick scan exactly 7 days ago is a warning'
Assert-Equal $ee['Updates.LastPatch'].Level 'WARNING' 'last patch exactly 30 days ago is a warning'
Assert-Equal $ee['Certificates.Expiry'].Level 'WARNING' 'a certificate at 29 days is a warning'
$custom = @(ConvertTo-ComplianceCheck -Raw @{ Defender = @{ ServiceEnabled = $true; RealTime = $true; SignatureAgeDays = 5; QuickScanAgeDays = 1; TamperProtected = $true } } -Threshold @{ SignatureWarnDays = 10 })
Assert-Equal (@($custom | Where-Object { $_.Id -eq 'Defender.Signatures' })[0].Level) 'OK' 'thresholds come from the configuration'

$unk = @(ConvertTo-ComplianceCheck -Raw @{})
Assert-Equal @($unk | Where-Object { $_.Level -ne 'UNKNOWN' }).Count 0 'nothing readable = every check is UNKNOWN, never a guess'
$us = Get-ComplianceScore -Check $unk
Assert-Equal $us.Percent $null 'no readable check = no percentage'
Assert-Equal $us.Level 'UNKNOWN' 'no readable check = UNKNOWN level'

# SYSTEM task safety: who may change the code folders
function New-AclRule { param([string]$Sid, [bool]$Allow, [int]$Rights) return [PSCustomObject]@{ Sid = $Sid; Allow = $Allow; Rights = $Rights } }
$readExec = 0x1200A9
$modify = 0x1301BF
$full = 0x1F01FF
$safeRules = @((New-AclRule 'S-1-5-18' $true $full), (New-AclRule 'S-1-5-32-544' $true $full), (New-AclRule 'S-1-5-32-545' $true $readExec))
Assert-Equal @(Get-StandardUserWriteRule -Rule $safeRules).Count 0 'ACL: SYSTEM and Administrators full, Users read-only is safe'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-11' $true $modify))).Count 1 'ACL: Authenticated Users Modify is flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-32-545' $true $full))).Count 1 'ACL: Users FullControl is flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-1-0' $true 0x2))).Count 1 'ACL: Everyone WriteData is flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-32-545' $true 0x10000))).Count 1 'ACL: Users Delete is flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-32-545' $true 0x40000))).Count 1 'ACL: Users ChangePermissions is flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-11' $false $modify))).Count 0 'ACL: a Deny rule is not a write grant'
Assert-Equal @(Get-StandardUserWriteRule -Rule @((New-AclRule 'S-1-5-32-544' $true $modify))).Count 0 'ACL: Administrators Modify is fine'
Assert-Equal @(Get-StandardUserWriteRule -Rule @()).Count 0 'ACL: no rules, nothing flagged'
Assert-Equal @(Get-StandardUserWriteRule -Rule $null).Count 0 'ACL: null rules, nothing flagged'

# Scheduled report HTML
$rep = @(
    [PSCustomObject]@{ Id = 'a'; Category = 'Disk'; Name = 'Encrypt <b>'; Level = 'OK'; Value = 'On'; Detail = ''; Remedy = '' },
    [PSCustomObject]@{ Id = 'b'; Category = 'Update'; Name = 'Patches'; Level = 'CRITICAL'; Value = '67 days'; Detail = ''; Remedy = 'Run <script>x</script>' }
)
$repHtml = ConvertTo-ComplianceReportHtml -Check $rep -Score (Get-ComplianceScore -Check $rep) -ComputerName 'PC<1>' -GeneratedAt ([datetime]'2026-11-21 08:00')
Assert-Equal ($repHtml.Contains('<script>x</script>')) $false 'report HTML encodes the fix text'
Assert-Equal ($repHtml.Contains('Encrypt &lt;b&gt;')) $true 'report HTML encodes the check name'
Assert-Equal ($repHtml.Contains('PC&lt;1&gt;')) $true 'report HTML encodes the computer name'
Assert-Equal ($repHtml.Contains('&#9632; CRITICAL')) $true 'critical row has a shape and a word'
Assert-Equal ($repHtml.IndexOf('CRITICAL') -lt $repHtml.IndexOf('>&#9679; OK')) $true 'worst checks come first'
Assert-Equal ($repHtml.Contains('score <b>50%</b>')) $true 'report shows the score'
Assert-Equal ($repHtml.Contains('2026-11-21 08:00')) $true 'report shows the generation time'
$chk = @(
    [PSCustomObject]@{ Level = 'OK'; Category = 'c'; Name = 'ok1'; Value = 'v'; Remedy = 'SHOULD-NOT-SHOW' },
    [PSCustomObject]@{ Level = 'UNKNOWN'; Category = 'c'; Name = 'unk1'; Value = 'v'; Remedy = '' },
    [PSCustomObject]@{ Level = 'WARNING'; Category = 'c'; Name = 'warn1'; Value = 'v'; Remedy = 'FIX-WARN' },
    [PSCustomObject]@{ Level = 'CRITICAL'; Category = 'c'; Name = 'crit1'; Value = 'v'; Remedy = 'FIX-CRIT' }
)
$h = ConvertTo-ComplianceReportHtml -Check $chk -Score (Get-ComplianceScore -Check $chk) -ComputerName 'PC'
Assert-Equal ($h.Contains('SHOULD-NOT-SHOW')) $false 'report shows no fix for a passing check'
Assert-Equal ($h.Contains('FIX-WARN') -and $h.Contains('FIX-CRIT')) $true 'report shows the fix for warning and critical checks'
$pos = @('crit1', 'warn1', 'unk1', 'ok1') | ForEach-Object { $h.IndexOf($_) }
Assert-Equal (($pos -join ',') -eq (($pos | Sort-Object) -join ',')) $true 'report order: critical, warning, unknown, then OK'

$policyOpen = @(Get-DevicePolicyAssessment -Raw @{})
Assert-Equal @($policyOpen | Where-Object { $_.Level -eq 'CRITICAL' }).Count 0 'missing policy is never critical'
Assert-Equal (@($policyOpen | Where-Object { $_.Id -eq 'Device.AutoRun' })[0].Level) 'WARNING' 'AutoRun not disabled'
$policyLocked = @(Get-DevicePolicyAssessment -Raw @{ NoDriveTypeAutoRun = 255; DisableAutoplay = 1; DenyWrite = 1; UsbstorStart = 4; BitLockerToGoRequired = 1 })
Assert-Equal @($policyLocked | Where-Object { $_.Level -ne 'OK' }).Count 0 'a locked-down PC has only OK policy checks'
Assert-Equal (@($policyLocked | Where-Object { $_.Id -eq 'Device.Storage' })[0].Value) 'Restricted: write denied' 'storage policy value'
Assert-Equal (@(Get-DevicePolicyAssessment -Raw @{ DenyAll = 1 } | Where-Object { $_.Id -eq 'Device.Storage' })[0].Level) 'OK' 'Deny_All counts as restricted'
$mix = Get-ComplianceScore -Check (@($policyOpen) + @($checks))
Assert-Equal ($mix.Info -gt 0) $true 'INFO checks are counted apart'
Assert-Equal $mix.Scored ($mix.Ok + $mix.Warning + $mix.Critical) 'INFO and UNKNOWN are not scored'

# a real folder tree
$usb = Join-Path ([System.IO.Path]::GetTempPath()) ('eat-usb-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $usb 'Docs') -Force | Out-Null
[System.IO.File]::WriteAllBytes((Join-Path $usb 'holiday.jpg'), [byte[]](0x4D, 0x5A, 0x00, 0x01))
[System.IO.File]::WriteAllBytes((Join-Path $usb 'real.jpg'), [byte[]](0xFF, 0xD8, 0xFF, 0xE0))
[System.IO.File]::WriteAllText((Join-Path $usb 'autorun.inf'), '[autorun]')
[System.IO.File]::WriteAllText((Join-Path $usb 'invoice.pdf.exe'), 'x')
[System.IO.File]::WriteAllText((Join-Path $usb 'Docs\notes.txt'), 'hello')
[System.IO.File]::WriteAllText((Join-Path $usb 'Docs\setup.ps1'), 'Write-Host hi')
$scan = Invoke-RemovableMediaCheck -Path $usb -ResolveShortcuts $false
$scanRules = (@($scan.Findings | ForEach-Object { $_.Rule + ':' + $_.File.Replace('\', '/') } | Sort-Object) -join ' ')
Assert-Equal $scan.FilesChecked 6 'all six files were looked at'
Assert-Equal $scan.Truncated $false 'small drive is not truncated'
Assert-Equal $scanRules 'Autorun:autorun.inf DisguisedExecutable:holiday.jpg DoubleExtension:invoice.pdf.exe ProgramAtRoot:invoice.pdf.exe ScriptOrInstaller:Docs/setup.ps1' 'the folder scan finds exactly the suspicious files'
Assert-Equal (@($scan.Findings)[0].Level) 'CRITICAL' 'findings are sorted worst first'
Assert-Equal ((@($scan.Findings | Where-Object { $_.Rule -eq 'Autorun' })[0]).SHA256.Length) 64 'a critical file gets a SHA-256'
$capped = Invoke-RemovableMediaCheck -Path $usb -MaxFiles 2 -ResolveShortcuts $false
Assert-Equal $capped.Truncated $true 'the file limit is reported'
Assert-Equal $capped.FilesChecked 2 'the file limit is respected'
Remove-Item -LiteralPath $usb -Recurse -Force -ErrorAction SilentlyContinue
$emptyScan = Invoke-RemovableMediaCheck -Path ([System.IO.Path]::GetTempPath() + 'eat-no-such-' + [guid]::NewGuid().ToString('N')) -ResolveShortcuts $false
Assert-Equal @($emptyScan.Findings).Count 0 'a missing path gives an empty result, not a crash'

# Every text the endpoint checks can show (name, category, explanation) has a French translation.
$allChecks = New-Object System.Collections.ArrayList
foreach ($rawSet in @($good, $bad, @{ Rdp = @{ Enabled = $true; Nla = $true }; Tpm = @{ Present = $false; Ready = $false }; Certificates = @(@{ Subject = 'CN=s'; DaysLeft = 10 }) }, @{})) {
    foreach ($ck in @(ConvertTo-ComplianceCheck -Raw $rawSet)) { [void]$allChecks.Add($ck) }
}
foreach ($pset in @(@{}, @{ NoDriveTypeAutoRun = 255; DisableAutoplay = 1; DenyWrite = 1; UsbstorStart = 4; BitLockerToGoRequired = 1 }, @{ DenyAll = 1 })) {
    foreach ($ck in @(Get-DevicePolicyAssessment -Raw $pset)) { [void]$allChecks.Add($ck) }
}
$untranslated = New-Object System.Collections.ArrayList
foreach ($ck in $allChecks) {
    foreach ($t in @($ck.Name, $ck.Category, $ck.Detail)) {
        if ($t -and $t -notmatch '^Expired: |CN=' -and -not $fr.ContainsKey([string]$t)) { [void]$untranslated.Add([string]$t) }
    }
    if ($ck.Value -and $ck.Value -notmatch '\d|^(Off|Restricted): |\(C:\)|CN=' -and -not $fr.ContainsKey([string]$ck.Value)) { [void]$untranslated.Add([string]$ck.Value) }
}
Assert-Equal ((@($untranslated | Select-Object -Unique)) -join ' | ') '' 'every endpoint check text has a French translation'

# Endpoint page logic
Assert-Equal (Get-LevelGlyph -Level 'OK') ([string][char]0x25CF) 'OK = circle'
Assert-Equal (Get-LevelGlyph -Level 'WARNING') ([string][char]0x25B2) 'WARNING = triangle'
Assert-Equal (Get-LevelGlyph -Level 'CRITICAL') ([string][char]0x25A0) 'CRITICAL = square'
Assert-Equal (@('OK', 'WARNING', 'CRITICAL', 'INFO' | ForEach-Object { Get-LevelGlyph -Level $_ } | Select-Object -Unique).Count) 4 'four levels, four glyphs'
$row = ConvertTo-CheckRow -Check $bb['Defender.Realtime']
Assert-Equal $row.Level 'CRITICAL' 'check row keeps the level'
Assert-Equal ($row.Status.StartsWith([string][char]0x25A0)) $true 'check row starts with the shape'
Assert-Equal (Get-CheckExplanation -Row $null) '' 'no selection = no explanation'
Assert-Equal ((Get-CheckExplanation -Row $row) -match 'How to fix') $true 'explanation includes the fix'
$dr = ConvertTo-DriveRow -Drive ([PSCustomObject]@{ Drive = 'E:'; Label = 'DATA'; FileSystem = 'FAT32'; SizeGB = 14.5; FreeGB = 3.2; Model = ' SanDisk Ultra '; Bus = 'USB'; Encryption = 'Not encrypted' })
Assert-Equal "$($dr.Drive)|$($dr.Device)|$($dr.Encryption)" 'E:|SanDisk Ultra|Not encrypted' 'drive row'
Assert-Equal (ConvertTo-DriveRow -Drive ([PSCustomObject]@{ Drive = 'F:'; Label = ''; FileSystem = 'NTFS'; SizeGB = 1; FreeGB = 1; Model = ''; Bus = 'Removable'; Encryption = '' })).Device 'Removable' 'drive without a model shows its bus'
$cur = @([PSCustomObject]@{ Drive = 'E:' }, [PSCustomObject]@{ Drive = 'F:' })
Assert-Equal (@(Get-NewDrive -Known @('E:') -Current $cur).Count) 1 'one new drive'
Assert-Equal (@(Get-NewDrive -Known @('E:') -Current $cur)[0].Drive) 'F:' 'the new drive is F:'
Assert-Equal (@(Get-NewDrive -Known @('e:', 'f:') -Current $cur).Count) 0 'drive letters compare ignoring case'
Assert-Equal (@(Get-NewDrive -Known @() -Current @()).Count) 0 'nothing plugged in'
$cm = Get-ComplianceDetailModel -Result ([PSCustomObject]@{ Checks = $badChecks; Policy = $policyOpen; Score = (Get-ComplianceScore -Check ($badChecks + $policyOpen)) }) -Subtitle 'PC1'
Assert-Equal (@($cm.Sections | ForEach-Object { $_.Heading }) -join ',') 'Score,Checks,Device policy' 'compliance model sections'
Assert-Equal (@($cm.Sections[1].Rows).Count) $badChecks.Count 'compliance model has one row per check'
Assert-Equal ($cm.Sections[0].Pairs[0].Level) 'CRITICAL' 'score pair carries the level'
Assert-Equal (Get-ComplianceDetailModel -Result $null).Sections[0].Note 'Reading the computer...' 'compliance model while loading'
Assert-Equal ((Format-DetailText -Model $cm).Length -gt 100) $true 'compliance model can be formatted for copy'
$scanModel = Get-ScanDetailModel -Drive 'E:' -Scan ([PSCustomObject]@{
    Media = [PSCustomObject]@{ Truncated = $true; FilesChecked = 20000; Findings = @([PSCustomObject]@{ Level = 'CRITICAL'; Rule = 'Autorun'; File = 'autorun.inf'; Size_KB = 1; Hidden = $false; Detail = 'x'; SHA256 = 'AA' }) }
    Defender = [PSCustomObject]@{ Ran = $true; Error = ''; Seconds = 12; Detections = @([PSCustomObject]@{ Threat = 'EICAR'; Resource = 'file:_E:\eicar.com'; Detected = (Get-Date); Action_taken = $true }) }
    DefenderRequested = $true; Verdict = @{ Level = 'CRITICAL'; Text = 'Defender found 1 threat(s).' } })
Assert-Equal (@($scanModel.Sections | ForEach-Object { $_.Heading }) -join ',') 'Result,Defender detections,File findings' 'scan model sections'
Assert-Equal ($scanModel.Sections[0].Pairs[2].Value -match 'limit reached') $true 'truncation is stated in the scan model'
Assert-Equal $scanModel.Key 'Endpoint.Scan.E:' 'scan model key is per drive'
$noDefender = Get-ScanDetailModel -Drive 'F:' -Scan ([PSCustomObject]@{ Media = [PSCustomObject]@{ Truncated = $false; FilesChecked = 3; Findings = @() }; Defender = $null; DefenderRequested = $true; Verdict = @{ Level = 'WARNING'; Text = 'x' } })
Assert-Equal ($noDefender.Sections[0].Pairs[1].Value) 'not run' 'Defender skipped is shown as "not run"'
Assert-Equal (@($noDefender.Sections).Count) 1 'a clean scan has no findings section'
Assert-Equal (Get-HistoryDetailModel -Result ([PSCustomObject]@{ Success = $true; Output = @(); Errors = @() })).Sections[0].Note 'No USB storage device has been recorded on this computer.' 'empty history is explained'
Assert-Equal ((Get-HistoryDetailModel -Result ([PSCustomObject]@{ Success = $false; Output = @(); Errors = @('denied') })).Sections[0].Note -match 'denied') $true 'history error is shown'
Assert-Equal (@(Get-ActionCatalog).Count -ge 1) $true 'catalog loads'
Assert-Equal ((Get-ActionGate -Role 'Viewer' -Safety @{ SimulationMode = $false; RequireReason = $true } -ActionId 'Endpoint.ScanDrive').Allowed) $false 'a Viewer cannot scan a drive'
Assert-Equal ((Get-ActionGate -Role 'Operator' -Safety @{ SimulationMode = $false; RequireReason = $true } -ActionId 'Endpoint.ScanDrive').Allowed) $true 'an Operator can scan a drive'
Assert-Equal ((Get-ActionGate -Role 'Operator' -Safety @{ SimulationMode = $true; RequireReason = $true } -ActionId 'Endpoint.UpdateDefender').Simulate) $true 'simulation applies to the Defender update'
$cfgE = Get-ConsoleConfig -RootPath $root
Assert-Equal "$($cfgE.Endpoint.ScanMaxFiles)|$($cfgE.Endpoint.SignatureWarnDays)|$($cfgE.Endpoint.UsbWatch)" '20000|3|True' 'Endpoint defaults are loaded'
$tmpEp = Join-Path ([System.IO.Path]::GetTempPath()) ('eat-ep-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($tmpEp, 'Config')) -Force | Out-Null
Set-Content -Path ([System.IO.Path]::Combine($tmpEp, 'Config', 'config.local.psd1')) -Value '@{ Endpoint = @{ ScanMaxFiles = 5; SignatureWarnDays = 9; SignatureCriticalDays = 2; PatchWarnDays = ''x''; UsbWatchSeconds = 999 } }'
$epClamp = Get-ConsoleConfig -RootPath $tmpEp
Remove-Item -LiteralPath $tmpEp -Recurse -Force -ErrorAction SilentlyContinue
Assert-Equal "$($epClamp.Endpoint.ScanMaxFiles)|$($epClamp.Endpoint.SignatureCriticalDays)|$($epClamp.Endpoint.PatchWarnDays)|$($epClamp.Endpoint.UsbWatchSeconds)" '100|9|30|60' 'Endpoint values are clamped; critical never below warning; text falls back'
Assert-Equal (@(Test-SettingSet -Flat @{ 'Endpoint.SignatureWarnDays' = 5; 'Endpoint.SignatureCriticalDays' = 2 }).Count) 1 'settings: critical below warning is refused'
Assert-Equal (@(Test-SettingSet -Flat @{ 'Endpoint.PatchWarnDays' = 30; 'Endpoint.PatchCriticalDays' = 60 }).Count) 0 'settings: valid pair is accepted'


Write-Host "`nTask engine" -ForegroundColor Cyan
$paths = Get-ToolkitModulePath -RootPath $root
Assert-Equal @($paths | Where-Object { -not (Test-Path -LiteralPath $_) }).Count 0 'all toolkit module paths exist'
Initialize-TaskEngine -ModulePaths $paths -MaxConcurrent 3
$script:results = @{}
$collect = { param($r, $s) $script:results[$s] = $r }

[void](Start-ConsoleTask -Name t-ok -ScriptBlock { param($a, $b) Write-Warning 'careful'; $a + $b } -ArgumentList @(2, 3) -OnComplete $collect -State 'ok' -Key 'k1')
Assert-Equal (Start-ConsoleTask -Name t-dup -ScriptBlock { 1 } -Key 'k1') $false 'a running key is not started twice'
[void](Start-ConsoleTask -Name t-fail -ScriptBlock { throw 'kaboom' } -OnComplete $collect -State 'fail')
[void](Start-ConsoleTask -Name t-log -ScriptBlock { Write-ToolkitLog -Message 'engine test' -Level INFO -Module Test; 'logged' } -OnComplete $collect -State 'log')
[void](Start-ConsoleTask -Name t-empty -ScriptBlock { } -OnComplete $collect -State 'empty')

$deadline = (Get-Date).AddSeconds(20)
while ($script:results.Count -lt 4 -and (Get-Date) -lt $deadline) { [void](Update-ConsoleTasks); Start-Sleep -Milliseconds 100 }

Assert-Equal $script:results.Count 4 'all four tasks completed'
Assert-Equal $script:results['ok'].Output[0] 5 'arguments reach the runspace and output returns'
Assert-Equal $script:results['ok'].Warnings[0] 'careful' 'warnings are captured'
Assert-Equal $script:results['fail'].Success $false 'a thrown error marks the task failed'
Assert-Equal $script:results['fail'].Errors[0] 'kaboom' 'the real error message is returned'
Assert-Equal $script:results['log'].Output[0] 'logged' 'toolkit modules are imported in the runspace'
Assert-Equal @($script:results['empty'].Output).Count 0 'empty output is an empty array'
Assert-Equal (Get-ConsoleTaskCount) 0 'no task left running'
Stop-TaskEngine

Write-Host ""
$colour = if ($script:fail -eq 0) { 'Green' } else { 'Red' }
Write-Host ("Result: {0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $colour
if ($script:fail -gt 0) { exit 1 }
