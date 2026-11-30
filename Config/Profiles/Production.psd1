# Console settings profile 'Production' - gentle on servers, justification required.
@{
    GUI = @{
        AutoRefreshEnabled = $true
        AutoRefreshSeconds = 120
        MaxConcurrentTasks = 2
    }
    Dashboard = @{
        FailedLogonSampleSize = 300
    }
    Monitoring = @{
        RefreshSeconds = 120
        MaxHosts       = 50
    }
    Safety = @{
        RequireReason  = $true
        SimulationMode = $false
    }
}
