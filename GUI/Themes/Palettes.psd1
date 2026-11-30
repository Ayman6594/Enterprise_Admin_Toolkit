# Colors of the three console themes. Keys are brush names without the "Brush" suffix.
# The styles in Dark.xaml are shared by every theme: Import-ConsoleTheme swaps these values in.
# Contrast (WCAG) is checked by Tests\Test-ConsoleLogic.ps1: text 7:1, muted text and status
# colors 4.5:1, text on the accent color 4.5:1. Keep it that way when you edit a color.
@{
    Dark = @{
        WindowBg    = '#0E1217'
        SidebarBg   = '#0A0D11'
        Card        = '#161C24'
        CardAlt     = '#1F2733'
        Line        = '#263040'
        Text        = '#E7ECF2'
        TextMuted   = '#8A96A8'
        Accent      = '#2F6FE0'
        AccentHover = '#2559B8'
        OnAccent    = '#FFFFFF'
        Hover       = '#1A222D'
        Selected    = '#1C2A3F'
        ScrollThumb = '#3A4657'
        Ok          = '#2DBE6C'
        Warn        = '#F0A020'
        Crit        = '#F2646A'
        Na          = '#7B879A'
    }
    Light = @{
        WindowBg    = '#F3F5F8'
        SidebarBg   = '#E9EDF2'
        Card        = '#FFFFFF'
        CardAlt     = '#EEF1F5'
        Line        = '#C5CED9'
        Text        = '#14181F'
        TextMuted   = '#4F5B6B'
        Accent      = '#1B5FD1'
        AccentHover = '#174FB0'
        OnAccent    = '#FFFFFF'
        Hover       = '#E4E9F0'
        Selected    = '#DCE8FB'
        ScrollThumb = '#A9B4C2'
        Ok          = '#1A7640'
        Warn        = '#9A5B00'
        Crit        = '#C4262B'
        Na          = '#6B7686'
    }
    HighContrast = @{
        WindowBg    = '#000000'
        SidebarBg   = '#000000'
        Card        = '#000000'
        CardAlt     = '#141414'
        Line        = '#FFFFFF'
        Text        = '#FFFFFF'
        TextMuted   = '#E0E0E0'
        Accent      = '#FFD400'
        AccentHover = '#FFEA70'
        OnAccent    = '#000000'
        Hover       = '#1F1F1F'
        Selected    = '#0B3D91'
        ScrollThumb = '#C0C0C0'
        Ok          = '#3DFF8A'
        Warn        = '#FFB000'
        Crit        = '#FF6B6B'
        Na          = '#C0C0C0'
    }
}
