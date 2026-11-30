@{
    Network = @{
        ConnectivityTestTargets = @("1.1.1.1", "8.8.8.8")
        DefaultPingCount        = 4
    }

    Logging = @{
        LogFileName   = "toolkit.log"
        MaxLogSizeMB  = 10
    }

    # v5.0 Operations Console. Override locally in Config\config.local.psd1
    # (git-ignored) instead of editing this file.
    GUI = @{
        AutoRefreshEnabled = $true
        AutoRefreshSeconds = 60      # minimum 15 - each refresh queries CIM and the Security log
        MaxConcurrentTasks = 4
    }

    Dashboard = @{
        SecurityLookbackHours = 24
        FailedLogonSampleSize = 500  # events read per refresh; the tile shows "500+" when capped
        FailedLogonWarning    = 5
        FailedLogonCritical   = 20
        RecentFailedLogonRows = 8
    }

    Security = @{
        DefaultHours   = 24          # look-back window of the Security page (1-720)
        ScanSampleSize = 500         # events read per category and scan; tiles show "500+" when capped
    }

    Monitoring = @{
        AutoRefreshEnabled = $true
        RefreshSeconds     = 60      # minimum 15 - every host is queried over CIM on each refresh
        MaxHosts           = 30
    }

    Logs = @{
        MaxLines           = 5000    # newest lines shown in the log viewer (100-50000)
        LiveRefreshSeconds = 3       # reload interval while "Live" is ticked (minimum 1)
    }

    # Endpoint security page (removable media, device policy, compliance). Local computer only.
    Endpoint = @{
        ScanMaxFiles          = 20000   # files looked at per removable drive (100-200000)
        ScanHashMaxMB         = 100     # SHA-256 only for suspicious files up to this size
        UsbWatch              = $true   # tell me when a USB drive is plugged in while the page is open
        UsbWatchSeconds       = 5
        SignatureWarnDays     = 3       # Defender definitions older than this = warning
        SignatureCriticalDays = 7       # ... critical
        QuickScanWarnDays     = 7
        PatchWarnDays         = 30      # last installed update older than this = warning
        PatchCriticalDays     = 60
        CertWarnDays          = 30      # a machine certificate expiring within this = warning
        UptimeWarnDays        = 30
    }

    # Who may do what in the console. Roles come from Windows group membership
    # (Viewer < Operator < Admin). With no group listed, everybody gets DefaultRole.
    # Group entries are 'DOMAIN\Group' or just 'Group'; 'BUILTIN\Administrators' works without a domain.
    # NOTE: the console enforces this for convenience; the real permissions are still those of the
    # Windows account that runs it. Protect Config\ with NTFS permissions in production.
    Access = @{
        DefaultRole    = 'Admin'
        NoMatchRole    = 'Viewer'
        AdminGroups    = @()
        OperatorGroups = @()
        ViewerGroups   = @()
    }

    # Look of the console. Auto follows Windows (dark/light app mode, high contrast; display language).
    Appearance = @{
        Theme    = 'Auto'            # Auto | Dark | Light | HighContrast
        Language = 'Auto'            # Auto | en | fr
    }

    Safety = @{
        SimulationMode = $false      # $true: write actions are recorded in the audit chain but never executed
        RequireReason  = $true       # sensitive actions ask for a justification
    }
}
