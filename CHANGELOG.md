# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/). No dates are given for v1.0-v4.0 because they were
not recorded at the time.

## [5.0.0] - 2026-11-30

### Added
- **Enterprise Operations Console** (WPF): dark/light/high-contrast themes, English and French, status
  shapes (never color alone), keyboard shortcuts (`Ctrl+1..9`, `F5`, `Ctrl+F`), window state memory.
- Pages: Dashboard, Network, System, Security, Monitoring, Active Directory, Endpoint security, Reports, Logs, Settings.
- **Settings page** generated from a schema, validated, saved to the git-ignored `Config\config.local.psd1`;
  profiles (Lab, Production, Demo-Simulation).
- **Roles** (Viewer / Operator / Admin) from Windows groups, **simulation mode**, written justification for
  sensitive actions, **hash-chained audit log** with verification.
- **Endpoint security**: compliance score, USB drive scan (Defender + file checks), USB history, device/AutoRun policy.
- **Logs page** exports: CSV, HTML, **JSON lines and CEF for a SIEM**.
- `Tools\New-ScheduledReport.ps1`: daily HTML compliance report, optional SYSTEM scheduled task (refuses to
  register when ordinary users can write to the code folders).
- `Tools\Sign-Toolkit.ps1`: Authenticode signing and verification.
- Tests: `Tests\Test-ConsoleLogic.ps1` and `Tests\Test-AdIntegration.ps1` (real AD code against a fake AD).
- GitHub Actions CI (Windows PowerShell 5.1 and PowerShell 7, PSScriptAnalyzer report).
- `LICENSE` (MIT), `SECURITY.md`, `THREAT-MODEL.md`, lab test checklist.

### Fixed (found by testing on a real PC)
- French: the side navigation was not translated (a line overwrote the translated title); "Updated" and "Uptime" labels are now translated.
- Windows in French: the guest account was not found by name; it is now found by its well-known RID (501).
- USB drive watch no longer writes a log line every 5 seconds or makes the status bar flicker.
- Small partitions no longer show as "0 GB".
- A one-table CSV export no longer starts with a `# heading` line.

### Known limits
- Real AD write actions are not yet exercised against a live domain.
- Runtime messages (errors, query results) stay in English.
- Remote Windows and Linux/SSH monitoring untested.

## [4.0.0] - Monitoring and Reporting
Health monitoring (CPU, memory, disk, uptime, services, connectivity) for local or remote Windows hosts; Linux
monitoring over SSH (untested); process monitoring; critical service sweep; daily health, security and server
audit reports; HTML dashboard.

## [3.0.0] - Security Operations
Event log monitoring (failed, successful and privileged logons; account creation and deletion; group membership
changes); security auditing (domain admins, lockouts, disabled accounts, password policy, local administrators);
incident response (event search, per-user investigation, consolidated timeline).

## [2.0.0] - System Administration and Active Directory
Active Directory user and group administration (create, disable, enable, unlock, reset password, group
membership, disabled and locked lists) with optional `-Credential`; system administration (disk usage, services,
installed software, system information).

## [1.0.0] - Network Troubleshooting
IP configuration, connectivity, ping and traceroute, DNS and port tests, DNS cache flush, IP release/renew,
Winsock and TCP/IP reset, extended ping statistics.
