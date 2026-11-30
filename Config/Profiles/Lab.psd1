# Console settings profile 'Lab' - quick refresh for a test environment.
@{
    GUI = @{
        AutoRefreshEnabled = $true
        AutoRefreshSeconds = 30
    }
    Monitoring = @{
        RefreshSeconds = 30
    }
    Safety = @{
        RequireReason  = $false
        SimulationMode = $false
    }
}
