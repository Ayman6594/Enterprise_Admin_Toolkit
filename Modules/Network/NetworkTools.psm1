<#
.SYNOPSIS
    Network Troubleshooting Toolkit (v1.0) for Enterprise Admin Toolkit.

.DESCRIPTION
    Each function here maps to one feature from the v1.0 roadmap.
    Design principles applied throughout:
      - Functions return PowerShell objects (not just text) so results can
        later be piped into Modules\Reports (v4.0) or bound to a GUI grid (v5.0).
      - Every action is logged via Write-ToolkitLog (audit trail).
      - Actions requiring elevation check Test-IsAdmin first and fail clearly
        instead of throwing a raw access-denied exception.
      - try/catch around every external call (netsh, Test-Connection, etc.)
        so one failed check doesn't crash the whole session.
#>

function Get-FullIPConfig {
    [CmdletBinding()]
    param()

    try {
        Write-ToolkitLog -Message "Retrieving full IP configuration" -Level INFO -Module Network

        $adapters = Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq "Up" }

        $result = foreach ($adapter in $adapters) {
            [PSCustomObject]@{
                InterfaceAlias = $adapter.InterfaceAlias
                IPv4Address    = ($adapter.IPv4Address.IPAddress -join ", ")
                IPv4Gateway    = $adapter.IPv4DefaultGateway.NextHop
                DNSServers     = ($adapter.DNSServer.ServerAddresses -join ", ")
                MACAddress     = (Get-NetAdapter -InterfaceAlias $adapter.InterfaceAlias).MacAddress
            }
        }

        Write-ToolkitLog -Message "IP configuration retrieved for $((Get-ItemCount $result)) adapter(s)" -Level SUCCESS -Module Network
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Failed to retrieve IP configuration: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Test-InternetConnectivity {
    [CmdletBinding()]
    param()

    $targets = @(
        @{ Name = "Cloudflare DNS"; Target = "1.1.1.1" },
        @{ Name = "Google DNS";     Target = "8.8.8.8" }
    )

    $results = foreach ($t in $targets) {
        try {
            $ping = Test-Connection -ComputerName $t.Target -Count 2 -ErrorAction Stop
            [PSCustomObject]@{
                Target       = "$($t.Name) ($($t.Target))"
                Reachable    = $true
                AvgLatencyMs = [math]::Round(($ping | Measure-Object -Property ResponseTime -Average).Average, 1)
            }
        }
        catch {
            [PSCustomObject]@{
                Target       = "$($t.Name) ($($t.Target))"
                Reachable    = $false
                AvgLatencyMs = $null
            }
        }
    }

    $allUp = -not ($results.Reachable -contains $false)
    $level = if ($allUp) { "SUCCESS" } else { "WARN" }
    Write-ToolkitLog -Message "Internet connectivity test - Reachable: $allUp" -Level $level -Module Network

    return $results
}

function Invoke-CustomPing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost,

        [Parameter()]
        [int]$Count = 4
    )

    try {
        Write-ToolkitLog -Message "Pinging $TargetHost ($Count packets)" -Level INFO -Module Network
        $result = Test-Connection -ComputerName $TargetHost -Count $Count -ErrorAction Stop |
            Select-Object Address, ResponseTime, StatusCode

        Write-ToolkitLog -Message "Ping to $TargetHost completed successfully" -Level SUCCESS -Module Network
        return $result
    }
    catch {
        Write-ToolkitLog -Message "Ping to $TargetHost failed: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Invoke-CustomTraceroute {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost
    )

    try {
        Write-ToolkitLog -Message "Running traceroute to $TargetHost" -Level INFO -Module Network
        $result = Test-NetConnection -ComputerName $TargetHost -TraceRoute -ErrorAction Stop
        Write-ToolkitLog -Message "Traceroute to $TargetHost completed" -Level SUCCESS -Module Network
        return $result | Select-Object ComputerName, RemoteAddress, TraceRoute
    }
    catch {
        Write-ToolkitLog -Message "Traceroute to $TargetHost failed: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Clear-DNSCacheCustom {
    [CmdletBinding()]
    param()

    try {
        Write-ToolkitLog -Message "Flushing DNS cache" -Level INFO -Module Network
        Clear-DnsClientCache -ErrorAction Stop
        Write-ToolkitLog -Message "DNS cache flushed successfully" -Level SUCCESS -Module Network
        return [PSCustomObject]@{ Action = "Flush DNS Cache"; Status = "Success" }
    }
    catch {
        Write-ToolkitLog -Message "Failed to flush DNS cache: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Reset-IPAddress {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not (Test-IsAdmin)) {
        Write-ToolkitLog -Message "Reset-IPAddress requires administrator privileges - aborted" -Level ERROR -Module Network
        Write-Warning "This action requires an elevated (Run as Administrator) PowerShell session."
        return
    }

    if ($PSCmdlet.ShouldProcess("All network adapters", "Release and renew IP address")) {
        try {
            Write-ToolkitLog -Message "Releasing IP address" -Level INFO -Module Network
            & ipconfig /release | Out-Null

            Write-ToolkitLog -Message "Renewing IP address" -Level INFO -Module Network
            & ipconfig /renew | Out-Null

            Write-ToolkitLog -Message "IP address released and renewed successfully" -Level SUCCESS -Module Network
            return [PSCustomObject]@{ Action = "Release/Renew IP"; Status = "Success" }
        }
        catch {
            Write-ToolkitLog -Message "Release/Renew IP failed: $($_.Exception.Message)" -Level ERROR -Module Network
            throw
        }
    }
}

function Reset-WinsockCatalog {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not (Test-IsAdmin)) {
        Write-ToolkitLog -Message "Reset-WinsockCatalog requires administrator privileges - aborted" -Level ERROR -Module Network
        Write-Warning "This action requires an elevated (Run as Administrator) PowerShell session."
        return
    }

    if ($PSCmdlet.ShouldProcess("Winsock catalog", "Reset")) {
        try {
            Write-ToolkitLog -Message "Resetting Winsock catalog" -Level INFO -Module Network
            & netsh winsock reset | Out-Null
            Write-ToolkitLog -Message "Winsock reset completed - reboot required" -Level SUCCESS -Module Network
            Write-Warning "Winsock reset complete. A reboot is required for changes to take effect."
            return [PSCustomObject]@{ Action = "Reset Winsock"; Status = "Success - Reboot Required" }
        }
        catch {
            Write-ToolkitLog -Message "Winsock reset failed: $($_.Exception.Message)" -Level ERROR -Module Network
            throw
        }
    }
}

function Reset-TCPIPStack {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not (Test-IsAdmin)) {
        Write-ToolkitLog -Message "Reset-TCPIPStack requires administrator privileges - aborted" -Level ERROR -Module Network
        Write-Warning "This action requires an elevated (Run as Administrator) PowerShell session."
        return
    }

    if ($PSCmdlet.ShouldProcess("TCP/IP stack", "Reset")) {
        try {
            Write-ToolkitLog -Message "Resetting TCP/IP stack" -Level INFO -Module Network
            & netsh int ip reset | Out-Null
            Write-ToolkitLog -Message "TCP/IP stack reset completed - reboot required" -Level SUCCESS -Module Network
            Write-Warning "TCP/IP stack reset complete. A reboot is required for changes to take effect."
            return [PSCustomObject]@{ Action = "Reset TCP/IP Stack"; Status = "Success - Reboot Required" }
        }
        catch {
            Write-ToolkitLog -Message "TCP/IP stack reset failed: $($_.Exception.Message)" -Level ERROR -Module Network
            throw
        }
    }
}

function Open-DeviceManagerTool  { Write-ToolkitLog -Message "Opening Device Manager" -Level INFO -Module Network; Start-Process devmgmt.msc }
function Open-NetworkSettingsTool { Write-ToolkitLog -Message "Opening Network Settings" -Level INFO -Module Network; Start-Process ms-settings:network-status }
function Open-NetworkTroubleshooterTool { Write-ToolkitLog -Message "Opening Network Troubleshooter" -Level INFO -Module Network; Start-Process msdt.exe -ArgumentList "/id NetworkDiagnosticsNetworkAdapter" }

function Test-DNSResolution {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost
    )

    try {
        Write-ToolkitLog -Message "Resolving DNS for $TargetHost" -Level INFO -Module Network
        $result = Resolve-DnsName -Name $TargetHost -ErrorAction Stop |
            Select-Object Name, Type, IPAddress

        Write-ToolkitLog -Message "DNS resolution for $TargetHost succeeded" -Level SUCCESS -Module Network
        return $result
    }
    catch {
        Write-ToolkitLog -Message "DNS resolution for $TargetHost failed: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Test-PortConnectivity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost,

        [Parameter(Mandatory = $true)]
        [int]$Port
    )

    try {
        Write-ToolkitLog -Message "Testing TCP port $Port on $TargetHost" -Level INFO -Module Network
        $result = Test-NetConnection -ComputerName $TargetHost -Port $Port -ErrorAction Stop

        $level = if ($result.TcpTestSucceeded) { "SUCCESS" } else { "WARN" }
        Write-ToolkitLog -Message "Port $Port on $TargetHost - Reachable: $($result.TcpTestSucceeded)" -Level $level -Module Network

        return [PSCustomObject]@{
            TargetHost      = $TargetHost
            Port            = $Port
            TcpTestSucceeded = $result.TcpTestSucceeded
            RemoteAddress   = $result.RemoteAddress
        }
    }
    catch {
        Write-ToolkitLog -Message "Port test for $($TargetHost):$Port failed: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Get-PingStatistics {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int]$Count = 20
    )

    try {
        Write-ToolkitLog -Message "Running extended ping test to $TargetHost ($Count packets)" -Level INFO -Module Network

        $replies  = Test-Connection -ComputerName $TargetHost -Count $Count -ErrorAction SilentlyContinue
        $received = $replies.Count
        $lost     = $Count - $received
        $lossPct  = [math]::Round(($lost / $Count) * 100, 1)

        if ($received -eq 0) {
            Write-ToolkitLog -Message "Extended ping to $TargetHost - 100% packet loss" -Level ERROR -Module Network
            return [PSCustomObject]@{
                TargetHost        = $TargetHost
                Sent              = $Count
                Received          = 0
                PacketLossPercent = 100
                MinMs             = $null
                AvgMs             = $null
                MaxMs             = $null
                JitterMs          = $null
            }
        }

        $times = $replies.ResponseTime
        $minMs = ($times | Measure-Object -Minimum).Minimum
        $maxMs = ($times | Measure-Object -Maximum).Maximum
        $avgMs = [math]::Round(($times | Measure-Object -Average).Average, 1)

        $diffs = for ($i = 1; $i -lt $times.Count; $i++) { [math]::Abs($times[$i] - $times[$i - 1]) }
        $jitterMs = if ($diffs) { [math]::Round(($diffs | Measure-Object -Average).Average, 1) } else { 0 }

        $level = if ($lossPct -eq 0) { "SUCCESS" } elseif ($lossPct -lt 20) { "WARN" } else { "ERROR" }
        Write-ToolkitLog -Message "Extended ping to $TargetHost complete - Loss: $lossPct% Avg: ${avgMs}ms Jitter: ${jitterMs}ms" -Level $level -Module Network

        return [PSCustomObject]@{
            TargetHost        = $TargetHost
            Sent              = $Count
            Received          = $received
            PacketLossPercent = $lossPct
            MinMs             = $minMs
            AvgMs             = $avgMs
            MaxMs             = $maxMs
            JitterMs          = $jitterMs
        }
    }
    catch {
        Write-ToolkitLog -Message "Extended ping test to $TargetHost failed: $($_.Exception.Message)" -Level ERROR -Module Network
        throw
    }
}

function Restart-ExplorerShell {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if ($PSCmdlet.ShouldProcess("Windows Explorer (explorer.exe)", "Force restart - closes all open Explorer windows")) {
        try {
            Write-ToolkitLog -Message "Restarting Windows Explorer shell" -Level WARN -Module Network
            Stop-Process -Name explorer -Force -ErrorAction Stop
            Start-Sleep -Seconds 1
            Start-Process explorer.exe
            Write-ToolkitLog -Message "Windows Explorer restarted successfully" -Level SUCCESS -Module Network
            return [PSCustomObject]@{ Action = "Restart Explorer"; Status = "Success" }
        }
        catch {
            Write-ToolkitLog -Message "Failed to restart Explorer: $($_.Exception.Message)" -Level ERROR -Module Network
            throw
        }
    }
}

Export-ModuleMember -Function *
