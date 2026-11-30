#Requires -Version 5.1
<#
.SYNOPSIS
    Enterprise Operations Console (v5.0) - WPF GUI for the Enterprise Admin Toolkit.

.DESCRIPTION
    Entry point. Run from PowerShell:   .\GUI\Start-OperationsConsole.ps1
    Run it as Administrator to see Security-log data (failed logons); the
    status bar offers a "Restart as Administrator" button otherwise.

    The GUI calls the same toolkit modules as the console menu
    (Core\Start-Toolkit.ps1) - it does not re-implement their logic.
#>

[CmdletBinding()]
param()

# WPF needs a single-threaded apartment. Windows PowerShell 5.1 is STA by
# default; PowerShell 7 is not, so restart in STA mode if necessary.
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    $exe    = (Get-Process -Id $PID).Path
    $policy = (Get-ExecutionPolicy).ToString()
    & $exe -NoProfile -STA -ExecutionPolicy $policy -File $PSCommandPath
    exit $LASTEXITCODE
}

$GuiRoot  = $PSScriptRoot
$RootPath = Split-Path -Path $GuiRoot -Parent

try {
    # The UI thread only needs the logging/prerequisite helpers and the GUI
    # modules. The monitoring/security/AD modules are imported by the
    # background runspaces (see Engine\AsyncTasks.psm1).
    Import-Module -Name (Join-Path $RootPath 'Core\Logging.psm1') -Force -DisableNameChecking
    Import-Module -Name (Join-Path $RootPath 'Core\Prerequisites.psm1') -Force -DisableNameChecking
    Import-Module -Name (Join-Path $RootPath 'Core\Audit.psm1') -Force -DisableNameChecking

    foreach ($module in 'Engine\ConsoleConfig.psm1', 'Engine\SettingsStore.psm1', 'Engine\AsyncTasks.psm1', 'Engine\UiHelpers.psm1', 'Engine\DetailWindow.psm1', 'Engine\Access.psm1', 'Engine\Shell.psm1',
                         'Pages\DashboardPage.psm1', 'Pages\NetworkPage.psm1', 'Pages\SystemPage.psm1', 'Pages\SecurityPage.psm1', 'Pages\MonitoringPage.psm1', 'Pages\ActiveDirectoryPage.psm1',
                         'Pages\ReportsPage.psm1', 'Pages\LogsPage.psm1', 'Pages\EndpointPage.psm1', 'Pages\SettingsPage.psm1') {
        Import-Module -Name (Join-Path $GuiRoot $module) -Force -DisableNameChecking
    }

    $config      = Get-ConsoleConfig -RootPath $RootPath
    $adAvailable = [bool](Test-ADModuleAvailable)

    # Look and language: 'Auto' follows Windows (dark/light, high contrast, display language).
    $hint = Get-SystemThemeHint
    Set-UiThemeName -Name (Resolve-ThemeName -Setting ([string]$config.Appearance.Theme) -SystemLight ([bool]$hint.SystemLight) -HighContrast ([bool]$hint.HighContrast))
    Initialize-UiLanguage -GuiRoot $GuiRoot -Language (Resolve-LanguageName -Setting ([string]$config.Appearance.Language) -UiCulture (Get-UICulture).Name)

    $modulePaths = Get-ToolkitModulePath -RootPath $RootPath -IncludeActiveDirectory:$adAvailable
    Initialize-TaskEngine -ModulePaths $modulePaths -MaxConcurrent ([int]$config.GUI.MaxConcurrentTasks)

    $roleInfo = Resolve-ConsoleRole -GroupName (Get-CurrentGroupName) -Access $config.Access

    $context = @{
        Version      = '5.0 (phase 3 - in progress)'
        Role         = [string]$roleInfo.Role
        RoleSource   = [string]$roleInfo.Source
        RootPath     = $RootPath
        GuiRoot      = $GuiRoot
        LauncherPath = $PSCommandPath
        Config       = $config
        IsAdmin      = [bool](Test-IsAdmin)
        ADAvailable  = $adAvailable
        ComputerName = $env:COMPUTERNAME
        UserName     = $env:USERNAME
    }

    Show-OperationsConsole -Context $context
}
catch {
    $message = $_.Exception.Message
    try { Write-ToolkitLog -Message "Operations Console failed to start: $message" -Level ERROR -Module GUI } catch { }
    Write-Host "Operations Console failed to start: $message" -ForegroundColor Red
    try {
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show("The console failed to start:`n`n$message`n`nDetails are in Logs\toolkit.log.", 'Enterprise Operations Console', 'OK', 'Error') | Out-Null
    } catch { }
    exit 1
}
finally {
    Stop-TaskEngine
}
