@{
    Network = @{
        ConnectivityTestTargets = @("1.1.1.1", "8.8.8.8")
        DefaultPingCount        = 4
    }

    Logging = @{
        LogFileName   = "toolkit.log"
        MaxLogSizeMB  = 10
    }
}
