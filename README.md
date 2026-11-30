# Enterprise Admin Toolkit

[![CI](https://github.com/Ayman6594/Enterprise_Admin_Toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/Ayman6594/Enterprise_Admin_Toolkit/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)
![Windows](https://img.shields.io/badge/platform-Windows-0078D6)

A PowerShell-based administration, monitoring, and security toolkit built to automate common IT Operations, System Administration, Security Monitoring, and Infrastructure Support tasks.

## Purpose

This project simulates a real-world enterprise administration console used by IT Support, System Administrators, NOC Engineers, and Security Analysts.

It evolves through multiple versions, gradually adding advanced enterprise features: from basic network troubleshooting up to a full WPF GUI console with Active Directory, security monitoring, and reporting.

## Screenshots

The v5.0 Operations Console (Dark theme), captured on a Windows 10 lab client.

| | |
|---|---|
| ![Dashboard](Screenshots/01-dashboard.png)<br>**Dashboard**: live tiles, resources, critical services | ![Endpoint compliance](Screenshots/07-endpoint-compliance.png)<br>**Endpoint security**: compliance score and checks |
| ![Security](Screenshots/04-security.png)<br>**Security**: logons, accounts, local administrators, timeline | ![Monitoring](Screenshots/05-monitoring.png)<br>**Monitoring**: watch list of Windows hosts |
| ![Server health details](Screenshots/06-monitoring-health.png)<br>**Detail window**: Copy, Save CSV, Save HTML | ![USB drives](Screenshots/08-endpoint-usb.png)<br>**USB drives**: new-drive alert, Defender scan and file check |
| ![Logs with SIEM export](Screenshots/10-logs-siem.png)<br>**Logs**: filters, CSV, HTML, JSON and CEF for a SIEM | ![Settings](Screenshots/11-settings.png)<br>**Settings**: profiles, thresholds, validation |
| ![Network](Screenshots/02-network.png)<br>**Network**: adapters, connectivity, diagnostics (addresses blurred) | ![System](Screenshots/03-system.png)<br>**System**: hardware, disks, services |
| ![Reports](Screenshots/09-reports.png)<br>**Reports**: health, security, audit, HTML dashboard | ![Safety and access](Screenshots/12-settings-safety.png)<br>**Safety and access**: simulation mode, roles, audit chain |
| ![Dashboard alert](Screenshots/14-dashboard-alert.png)<br>**Alerts**: a critical CPU load turns the tile red and raises an alert | ![Themes](Screenshots/13-themes.png)<br>**Themes**: Dark, Light and HighContrast (Settings page) |

## Status

| Version | Focus | Status |
|---|---|---|
| v1.0 | Network Troubleshooting Toolkit | ✅ Complete |
| v2.0 | System Administration Toolkit (Active Directory) | ✅ Built (System Administration fully tested; AD menu partially tested on a lab domain, see Testing status) |
| v3.0 | Security Operations Toolkit (Blue Team) | ✅ Built (workstation features fully tested; Domain Admin audit and password policy review tested on a lab DC) |
| v4.0 | Monitoring & Reporting Platform | ✅ Built (local monitoring and reports tested; remote Windows and Linux/SSH monitoring not yet tested) |
| v5.0 | Enterprise Operations Console (WPF GUI) | ✅ Complete: verified on two Windows 10 PCs (Dark theme, English and French, all pages, exports, scheduled report, signing); CI green on Windows PowerShell 5.1 and PowerShell 7. AD writes are covered by a fake-AD test but **not yet run against a live domain**; Light and HighContrast themes seen on the Settings page only, other pages still to be checked (see `Documentation\LAB-TEST-CHECKLIST.md`) |

## Quick start on a new PC

Windows 10/11 or Windows Server with PowerShell 5.1 or later. No installation. Open PowerShell in the toolkit folder:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass   # allows scripts in this window only, nothing is changed permanently
Get-ChildItem -Recurse -File | Unblock-File                  # removes the "downloaded from the Internet" mark
.\GUI\Start-OperationsConsole.ps1                            # the console (run as Administrator for failed-logon and endpoint data)
```

- Run it from a folder you can write to: it writes `Logs\` and `Config\*.local.psd1` next to the scripts.
- On a company PC the execution policy may be set by Group Policy (`Get-ExecutionPolicy -List`); ask IT rather than bypassing it, or sign the scripts with `Tools\Sign-Toolkit.ps1`.
- No domain or RSAT? The Active Directory page says "not available" and everything else works.

## Testing status

Tested on two environments:
- **Windows 10 Pro workstation** (not domain-joined, French display language): all Network and System Administration features, the local Security Operations features (logon, privileged-logon and timeline queries, Local Administrators audit, event search, user investigation), local health monitoring, process monitoring and every report including the HTML dashboard.
- **Hyper-V lab domain** (`corp.local`, Windows Server 2022 domain controller, French edition): *List Disabled Users*, *List Locked Users*, *Domain Admin Audit* and *Password Policy Review* verified against the live domain. Testing there found and fixed three bugs (see the design notes under v3.0).

**Implemented but not yet exercised against a domain:** the AD write actions (create, disable, enable, unlock, reset password, group membership), the domain-controller event queries (user created/deleted, group membership changes), the Account Lockout and Disabled Accounts audits, and the domain-controller branch of the Local Administrators audit.

**Not tested:** monitoring a remote Windows machine across the network (the remote code path was only exercised through a local WinRM failure that was found and fixed), and Linux monitoring over SSH.

**v5.0 GUI:** the logic is covered by `Tests\Test-ConsoleLogic.ps1` (config, rules, models, themes, languages, endpoint checks, task engine) and `Tests\Test-AdIntegration.ps1` (the real AD module code against an in-memory fake AD: parameters, properties, `-WhatIf`, errors, no password in logs). Both are run by the CI workflow on Windows PowerShell 5.1 and PowerShell 7 (the workflow passes on GitHub). The window itself was checked by hand on two Windows 10 PCs, a lab client and a second laptop (Dark theme, English and French labels, Reports, Logs, Settings, Endpoint, the scheduled report and the signing tool). **Not yet verified:** AD write actions on a live domain, Light/HighContrast themes on every page (seen on the Settings page), some Settings and USB-scan flows. A fake AD proves the toolkit calls the cmdlets correctly, not that a real domain accepts the change.

## Getting Started

**Requirements:** Windows 10/11 or Windows Server with PowerShell 5.1+. The Active Directory menu requires the RSAT ActiveDirectory PowerShell module and a domain-joined machine; if it's not installed, the toolkit detects this at launch and disables that menu instead of crashing. The **Security Operations menu requires running PowerShell as Administrator**: reading the Security event log is blocked for standard users by Windows itself, not by this toolkit. **Linux Server Monitoring (v4.0)** additionally requires the `Posh-SSH` module (`Install-Module -Name Posh-SSH`) and SSH access to a Linux host.

**Language/locale:** developed and tested on a French-display-language Windows install. Most of the toolkit is locale-independent by design (e.g. `Get-LocalAdministratorsAudit` queries the built-in Administrators group by its well-known SID, `S-1-5-32-544`, rather than by the English name; it differs per language, e.g. "Administrateurs" on French Windows). The one exception: `Get-FailedLogonEvents`' `FailureReason` field is extracted via a regex matching the English phrase `"Failure Reason:"` in the raw Security log message. This worked during testing because Security log message text was in English even on a French-UI machine, but is not guaranteed on every install: a system with a full French language pack applied to the Security event provider could log this in French instead, which would cause that one field to silently fall back to an unresolved code rather than readable text. **For guaranteed correct behavior, run on a machine where Security log message text is in English** (the default on most installs unless a non-English language pack was explicitly applied).

```powershell
git clone https://github.com/Ayman6594/Enterprise_Admin_Toolkit.git
cd Enterprise_Admin_Toolkit
.\Core\Start-Toolkit.ps1              # console menu
.\GUI\Start-OperationsConsole.ps1      # v5.0 GUI - run as Administrator to see failed-logon data
.\Tests\Test-ConsoleLogic.ps1          # logic tests (no window needed)
.\Tests\Test-AdIntegration.ps1        # AD code against a fake AD (no domain needed)
.\Tools\New-ScheduledReport.ps1       # write a compliance report (add -Register -At 07:30 for a daily SYSTEM task)
.\Tools\Sign-Toolkit.ps1 -Verify      # check script signatures
```

## v1.0: Network Troubleshooting Toolkit

- Display Full IP Configuration
- Test Internet Connectivity
- Ping Custom Host
- Traceroute
- Flush DNS Cache
- Release/Renew IP Address *(admin)*
- Reset Winsock *(admin)*
- Reset TCP/IP Stack *(admin)*
- Open Device Manager
- Open Network Settings
- Open Network Troubleshooter
- DNS Resolution Test
- Port Connectivity Test
- Extended Ping Statistics (packet loss / min-avg-max latency / jitter)
- Restart Windows Explorer *(confirmation required)*

**Design principles:**
- Every module function returns structured PowerShell objects, not raw console text; so results can later feed into the Reports module (v4.0) or a GUI grid (v5.0) without rewriting logic.
- Every action is logged to `Logs\toolkit.log` via a centralized logging function (`Write-ToolkitLog`): full audit trail of who ran what, when.
- Destructive/system-changing actions implement `SupportsShouldProcess` (`-WhatIf` / `-Confirm`) and check for administrator privileges before running.

## v2.0: System Administration Toolkit

**Active Directory** *(requires RSAT-AD-PowerShell + domain-joined machine)*
- Create User · Disable User · Enable User · Unlock User · Reset Password
- Add User To Group · Remove User From Group
- List Disabled Users · List Locked Users

**System Administration** *(local machine, no domain required)*
- Check Disk Usage (flags drives ≥90% used)
- Restart Service
- View Running Services
- Installed Software Report (reads registry directly, not `Win32_Product`; avoids its known MSI-repair side effect)
- System Information Report

**Design notes:**
- Every AD action accepts an optional `-Credential` parameter for least-privilege execution.
- The console menu is category-based (Network / Active Directory / System Administration / Security Operations / Monitoring & Reporting), each with its own submenu.
- Shared utilities (`Write-ToolkitLog`, `Test-IsAdmin`, `Test-ADModuleAvailable`) are implemented as proper PowerShell modules (`.psm1`, `Import-Module`), not dot-sourced scripts: dot-sourcing only shares functions with one script's own scope, which breaks visibility for other imported modules that need to call them.

## v3.0: Security Operations Toolkit

**Event Log Monitoring:** Failed Logons (4625) · Successful Logons (4624) · Privileged Logons (4672) · User Creation (4720) · User Deletion (4726) · Group Membership Changes (4728/4729/4732/4733)

**Security Auditing:** Domain Admin Audit · Account Lockout Audit · Disabled Accounts Report · Password Policy Review · Local Administrators Audit

**Incident Response:** Search Event Logs · Investigate User Activity (per-user timeline) · Generate Security Timeline (consolidated, all categories)

**Design notes:**
- Uses `Get-WinEvent -FilterHashtable`, not `Get-EventLog`: filters at the query-engine level before events are pulled into PowerShell.
- `FailureReason` is parsed from the event's full message text rather than its indexed property: `Get-WinEvent`'s `.Properties[n]` can return an unresolved message-table reference (e.g. `%%2304`) on this specific field.
- `Get-LocalAdministratorsAudit` queries by the well-known SID (`S-1-5-32-544`), not by the English name "Administrators": the built-in group is named differently on non-English Windows installs (e.g. "Administrateurs" on French Windows).
- `Get-DomainAdminAudit` looks the group up by its well-known RID (512) on the domain SID, not by the English name "Domain Admins" ("Admins du domaine" on a French domain) - found while testing against a French Windows Server 2022 lab domain controller.
- `Get-LocalAdministratorsAudit` detects domain controllers (no local accounts database there, so the `Get-LocalGroupMember` cmdlets cannot see any group) and audits the AD built-in Administrators group through the AD module instead.
- `Get-UserActivityInvestigation` matches usernames by substring, not exact equality: the same account can appear under different logged formats (SamAccountName, UPN, or a full email address for Microsoft-account sign-ins).
- Incident Response functions compose the Event Log Monitoring functions rather than re-querying the log directly.
- Account-management events and most Security Auditing functions require the AD module and, for meaningful results, running against the Domain Controller.

## v4.0: Monitoring & Reporting Platform

**Health Monitoring** *(local or remote via `-ComputerName`, remote requires WinRM on the target)*
- CPU Utilization · Memory Usage · Disk Usage · Uptime · Service Health Check · Network Connectivity Health

**Infrastructure Monitoring**
- Windows Server Monitoring (consolidated CPU/Memory/Disk/Uptime/Services in one call)
- Linux Server Monitoring via SSH *(requires `Posh-SSH` + a Linux target: untested, no target available during development)*
- Process Monitoring (top processes by CPU or memory)
- Critical Service Sweep (checks a fixed baseline of commonly critical services)

**Reporting**
- Daily Health Report
- Security Report (summarizes v3.0's Security module output)
- Server Audit Report (combines System, Security, and Monitoring data)
- HTML Dashboard Generation: dark-themed, with colored progress bars (CPU/memory/disk), status badges, a real recent-events security timeline (not just category counts), named local administrators, a critical-services table, and top-5 processes by CPU

**Design notes:**
- `Get-CimInstance` is only called with `-ComputerName` for genuinely remote targets: passing it even for the local machine forces the WinRM/WS-Management path instead of the fast local one, which fails outright if WinRM isn't configured (a real bug found and fixed during testing).
- Uses `Get-CimInstance` rather than `Get-Counter` for cross-machine metrics: one code path works identically for local and remote targets, where `Get-Counter`'s remoting behavior is inconsistent.
- The Reports module composes functions from System (v2.0), Security (v3.0), and Monitoring (v4.0): the clearest payoff of the "always return objects, never just print text" rule followed since v1.0.
- Remote Windows monitoring requires WinRM enabled on the target (`Enable-PSRemoting`); Linux monitoring requires the `Posh-SSH` module and SSH access.

## v5.0: Enterprise Operations Console

WPF GUI that calls the same module functions as the console menu; it never re-implements their logic.

| Phase | Scope | State |
|---|---|---|
| 1 | Dark main window, side navigation, live dashboard (domain users, locked accounts, failed logons, server health, storage, critical alerts), background queries | Built; display verified on a lab client without RSAT (AD tiles untested) |
| 2 | One page per module: Network, System, Security, Monitoring, Active Directory (last) | Done: Network and System pages verified on a lab client; Security page verified; Monitoring page verified (Linux over SSH untested); Active Directory page written (user search, details with groups, unlock/enable/disable, secure password reset, group add/remove, create user, all with confirmations and protected accounts), **untested against a real domain controller** |
| 3 | Reports, Logs, Settings, roles, simulation, audit chain, export, themes, French, Endpoint security, SIEM export, tools | Built and covered by tests; Reports, Logs, Settings, Endpoint and French labels seen on a real desktop; Light/HighContrast seen on the Settings page only; roles with real groups, simulation and the justification dialog still to check |

**Design notes:**
- **The UI thread never runs a query.** A `RunspacePool` executes toolkit functions in the background (`GUI\Engine\AsyncTasks.psm1`); a `DispatcherTimer` on the UI thread harvests finished tasks and runs their callbacks, so a slow Security-log read cannot freeze the window.
- **Pages are plug-ins.** A page is a XAML file plus a factory function returning `{ View; OnShow; OnHide }`; the shell builds each page on first visit. Adding a page means adding two files and one line in the page list.
- **Display logic is separated from controls.** `Get-DashboardAlerts` and `Get-DashboardTileModel` are pure functions over a state object, which is what makes them testable without a window.
- **Drill-down everywhere.** Every tile and panel opens a generic detail window (one model format -> sections of key/value pairs and tables) with Copy (tab-separated, ready for a ticket), Save CSV and Save HTML (standalone page, values HTML-encoded, no script). Slow extras (RAM modules per slot via `Get-PhysicalMemoryInfo`, top processes, locked accounts) are fetched only when a detail view asks for them.
- **Guarded write actions (Active Directory page).** Every change names the account in a confirmation whose default answer is No; `krbtgt`, your own account and the built-in Administrator are refused for risky actions; privileged groups get an extra warning; passwords are typed in a secure box and travel as a `SecureString` that is never logged. The GUI never bypasses AD permissions: it runs as the Windows account that started the console.
- **Graceful degradation, not blank tiles.** No RSAT → the AD tiles say so; no Administrator rights → the failed-logon tile says so; a failed query shows `!` and raises a warning instead of a misleading `0`.
- **Settings are generated from a schema** (`GUI\Engine\SettingsStore.psm1`): one entry per option, validated (type, range, cross-rules such as critical >= warning), saved as overrides in the git-ignored `Config\config.local.psd1`, and applied to the running console (the few that need a restart say so and offer a restart button). Profiles (`Config\Profiles\*.psd1`: Lab, Production, Demo-Simulation) load into the form first, are validated like manual input, and never carry role mappings.
- **Roles (Viewer / Operator / Admin)** come from Windows group membership (`Access` section of the config); with no group configured, `Access.DefaultRole` applies, and once groups are configured, anyone in none of them gets `NoMatchRole` (default Viewer). Buttons the role does not allow are disabled and the action is refused again at click time. **This is a guard rail, not a security boundary** - the console never has more rights than the Windows account running it, and a local admin can edit `Config\`. Protect `Config\` with NTFS permissions and delegate in AD for real enforcement.
- **Simulation mode** runs a write action through every check (role, confirmation, justification) and records it as SIMULATED, but changes nothing. Sensitive AD actions (disable, reset, group changes, create) ask for a written justification.
- **Audit chain** (`Logs\audit.chain`, `Core\Audit.psm1`): every write action is recorded (requested, then success/failure) in a hash-linked file; editing or removing a line in the middle is detected by *Verify the audit chain* in Settings. Removing the last lines cannot be detected from the file itself - keep the last hash elsewhere. A write is refused when its audit entry cannot be written.
- **Reports reuse the detail window.** Health, security and audit reports are shown (and exported) through the same detail model as everything else; only the HTML dashboard writes a file directly, to a path you choose. The log viewer reads `Logs\toolkit.log` with a shared read (the toolkit keeps writing), newest `Logs.MaxLines` lines only.
- **Three themes, one set of styles.** `GUI\Themes\Dark.xaml` holds every style; `Themes\Palettes.psd1` holds the Dark, Light and HighContrast colors, swapped in when the console starts. A test enforces WCAG contrast (text 7:1, muted text and status colors 4.5:1, text on the accent color 4.5:1), so a bad color change fails the build. `Appearance.Theme = Auto` follows Windows (light/dark, high contrast).
- **Status is never color alone.** Circle = OK, triangle = warning, square = critical, small dot = unknown (tiles, host list, detail windows).
- **English / French.** English text in the code is the source; `GUI\Locales\fr.psd1` maps it to French (accents written as `\uXXXX`, so files stay ASCII). Add a language by adding a file. Interface labels, settings and navigation are translated; messages produced at run time (errors, query results) stay in English.
- **Keyboard:** `Ctrl+1..9` pages, `F5` refresh, `Ctrl+F` search/filter box of the current page.
- **Endpoint security page** (`Modules\Endpoint\EndpointSecurity.psm1`, local computer only): a compliance score (Defender, BitLocker, firewall, patch age, pending restart, Secure Boot, TPM, SMBv1, RDP, UAC, certificate expiry), USB drives (Defender scan plus a file check: autorun.inf, programs disguised as documents, double extensions, hidden programs, dangerous shortcuts, SHA-256 of suspicious files), USB history (USBSTOR) and device/AutoRun policy. Pure functions decide what a value means (unit-tested); collectors read Windows and report *unknown* rather than guess when a right is missing. A scan never opens or runs a file, can only target a plugged-in removable drive (re-checked in the background runspace), needs the Operator role and is audited; in simulation mode only the read-only file check runs, because Defender may quarantine. A clean scan is a control, not a guarantee, and a BadUSB device is invisible to file scans.
- **SIEM export.** The Logs page saves the visible lines as JSON lines or CEF (ArcSight format, special characters escaped, severities mapped from the log level). UTF-8 without BOM.
- **Scheduled report.** `Tools\New-ScheduledReport.ps1` writes the endpoint compliance report to `Reports\` and can register itself as a daily task running as SYSTEM. It **refuses** to do so when ordinary users can write to the code folders (otherwise anyone able to edit the script could run code as SYSTEM). Install under `C:\Program Files` or pass `-AllowWritableFolder` for a lab.
- **Signing.** `Tools\Sign-Toolkit.ps1` signs and verifies every script (Authenticode). Scripts are unsigned by default; a self-signed certificate is for a lab only.
- **Tests that can fail.** The AD test replaces the ActiveDirectory module with a fake that behaves like AD on the points that break real code (only default properties unless asked, strict filters, duplicate/unknown/already-member errors) and never lets a test run when the real module is loaded.
- **Concurrent logging.** Several runspaces write to `Logs\toolkit.log` at once, so `Write-ToolkitLog` serializes writers with a named mutex.
- **Config layering:** built-in defaults, then `Config\config.psd1`, then the git-ignored `Config\config.local.psd1`; a broken file falls back to defaults and is logged.
- Dashboard thresholds (failed logons) are in the `Dashboard` section of `config.psd1`; CPU/memory/disk thresholds stay in the Monitoring module, the single source of truth.

## Roadmap

### Future Ideas
- **Cloud Integration:** Azure authentication, VM monitoring, resource inventory, user management
- **M365 Integration:** Entra ID, Intune, Exchange Online, licensing reports
- **Security Enhancements:** MITRE ATT&CK mapping, SIEM export, IOC search, threat hunting module

## Project Structure

```
Enterprise-Admin-Toolkit/
├── Core/               # Entry point + shared logging/prerequisites
├── Modules/
│   ├── Network/        # v1.0
│   ├── ActiveDirectory/# v2.0
│   ├── System/         # v2.0
│   ├── Security/       # v3.0
│   ├── Endpoint/       # v5.0 (USB, device policy, compliance)
│   ├── Monitoring/     # v4.0
│   └── Reports/        # v4.0
├── GUI/                # v5.0 (Engine/, Views/, Pages/, Themes/, Locales/)
├── Tools/              # New-ScheduledReport.ps1 (daily compliance HTML), Sign-Toolkit.ps1 (Authenticode)
├── Tests/              # Logic tests + fake-AD integration test (Tests\FakeAD)
├── Config/             # Central configuration (config.psd1)
├── Logs/                # Runtime logs (git-ignored)
├── Documentation/      # LAB-TEST-CHECKLIST.md
├── .github/workflows/  # CI (Windows PowerShell 5.1 + PowerShell 7, PSScriptAnalyzer)
├── Screenshots/
└── Releases/
```

## Technologies

PowerShell · Active Directory · Windows Server · Event Viewer · WPF · HTML/CSS Reporting · Microsoft Entra ID (future) · Microsoft Azure (future)

## Security and license

See [SECURITY.md](SECURITY.md), [THREAT-MODEL.md](THREAT-MODEL.md) and [CHANGELOG.md](CHANGELOG.md). Released under the [MIT License](LICENSE).

## Author

**Ayman Ibnousoufyane**
IT Support | Systems | Networks | Cloud | Security
[GitHub](https://github.com/Ayman6594)
