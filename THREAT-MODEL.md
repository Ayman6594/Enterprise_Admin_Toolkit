# Threat model

Scope: the Enterprise Admin Toolkit v5.0 (console menu, WPF Operations Console, `Tools\`). It is an
administration tool, so the question is not only "who attacks it" but "what can it be made to do, and what
does it leave behind".

## What is protected

| Asset | Why it matters |
|---|---|
| AD accounts, groups, passwords the console can change | Account takeover, privilege escalation, outage |
| `Logs\audit.chain`, `Logs\toolkit.log` | Evidence of who did what |
| `Config\` (roles, thresholds, profiles) | Decides what the console allows |
| Reports and exports | Describe the security posture of machines |
| The SYSTEM scheduled task (optional) | Runs toolkit code with the highest rights |

## Trust boundaries

1. **The Windows account that starts the console.** Everything the toolkit does is done as that account.
   The toolkit adds checks; it cannot grant or remove rights.
2. **Active Directory permissions.** The real authority for AD actions.
3. **File-system permissions** on the toolkit folder, `Config\` and `Logs\`.
4. **The network** to a domain controller, WinRM or SSH hosts (remote paths are largely untested).

## Threats and what the toolkit does about them

| # | Threat | In the toolkit | Residual risk |
|---|---|---|---|
| 1 | A user raises their own role by editing `Config\` | Roles come from Windows group membership; the action is re-checked at click time | **Guard rail only.** A local admin can edit the config. Use NTFS permissions and AD delegation for real enforcement |
| 2 | Tampering with the audit trail | SHA-256 hash chain; *Verify the audit chain* detects an edited or removed line in the middle; a write is refused when its audit entry cannot be written | Removing the last lines is not detectable from the file. Keep the last hash elsewhere, or forward logs (JSON/CEF export) to a SIEM |
| 3 | Password exposure | `SecureString` end to end, never logged; a test checks the password is absent from the log and the AD call log | A process memory dump of the running console could still reveal it |
| 4 | Accidental destructive AD action | Confirmation (default No), protected accounts (`krbtgt`, own account, built-in Administrator), written justification for sensitive actions, simulation mode | An authorized admin can still confirm a bad action |
| 5 | Injection through the AD search box | The text is a `-like` pattern held in a variable, never concatenated into a filter | Tested against a fake AD only |
| 6 | Hostile content on a USB drive | A scan never opens or runs a file; only a plugged-in removable drive can be scanned (re-checked in the background runspace); needs the Operator role; audited; simulation skips Defender | BadUSB devices are invisible to file scans; Defender may still quarantine in a real scan |
| 7 | Privilege escalation through the SYSTEM scheduled task | `-Register` refuses when ordinary users can write to the code folders; `-AllowWritableFolder` overrides for a lab and logs a warning | Only checks the main code folders at registration time; a later permission change is not noticed |
| 8 | A tampered copy of the toolkit | `Tools\Sign-Toolkit.ps1` signs and verifies (Authenticode) | Scripts are **unsigned by default**; verification only means something with a certificate you trust |
| 9 | Disclosure through exports and reports | HTML output is encoded; `Reports\`, `Logs\` and local config are git-ignored; exports are saved where the user chooses | Exports contain host and user names; handling them is the user's job |
| 10 | Log injection (a message containing a newline) | JSON and CEF exports escape newlines and special characters; the log viewer joins continuation lines to the previous row | A SIEM parser with different rules may still misread a crafted message |
| 11 | Logging as a denial of service | Writers are serialized with a named mutex; the viewer reads only the newest lines | A very large log is only truncated in the viewer, not rotated |

## Not covered (out of scope)

- A compromised administrator account or a compromised machine: the toolkit inherits its rights.
- Entra ID / Microsoft 365 / cloud administration.
- Four-eyes approval (a written justification is required instead).
- Remote-host compliance, fleet trends.
- Protection against a malicious local administrator.

## Not yet verified

Real AD write actions against a live domain, domain-controller event queries, remote Windows monitoring,
Linux over SSH. See `Documentation\LAB-TEST-CHECKLIST.md`.
