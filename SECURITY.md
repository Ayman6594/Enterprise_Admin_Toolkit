# Security policy

## Reporting a vulnerability

Please do **not** open a public issue for a security problem. Use GitHub's private reporting:
**Security > Report a vulnerability** on https://github.com/Ayman6594/Enterprise_Admin_Toolkit
(maintainer: enable *Private vulnerability reporting* in the repository settings first).

Include the version, what you did, what you expected and what happened. Do not include real
credentials, hostnames or log files from a production domain.

This is a personal learning and portfolio project, maintained on a best-effort basis: expect an
answer within a few days, not an SLA.

## Supported versions

Only the latest release receives fixes.

## What the toolkit does and does not protect

Read [THREAT-MODEL.md](THREAT-MODEL.md) before using it on a real domain. The short version:

- The console **never has more rights than the Windows account that started it**. Roles
  (Viewer / Operator / Admin) are a guard rail against mistakes, **not a security boundary**: a local
  administrator can edit `Config\`.
- Every write action goes through an audit chain (`Logs\audit.chain`). Editing a line in the middle is
  detected; removing the **last** lines is not (keep the last hash elsewhere or forward the log to a SIEM).
- Passwords travel as `SecureString` and are not written to logs (covered by a test against a fake AD).
- A USB scan never opens or runs a file. A clean scan is a control, not a guarantee.

## Using it safely

1. **Do not run it as a domain administrator.** Delegate the few AD rights it needs to a dedicated account
   and start the console as that account.
2. **Install it where ordinary users cannot write** (for example `C:\Program Files\EnterpriseAdminToolkit`).
   `Tools\New-ScheduledReport.ps1 -Register` refuses to create a SYSTEM task otherwise, because anyone who can
   change the code could run it as SYSTEM.
3. **Protect `Config\`** with NTFS permissions: it holds the role mapping.
4. **Do not commit** `Config\config.local.psd1`, `Config\state.local.psd1`, `Logs\` or `Reports\` (the
   `.gitignore` already excludes them). Logs contain user names, host names and targeted accounts.
5. **Sign the scripts** (`Tools\Sign-Toolkit.ps1`) if you use the execution policy `AllSigned`, with a certificate
   from your own CA. A self-signed certificate is for a lab only.
6. Treat exported files (CSV, HTML, JSON, CEF, compliance reports) as sensitive: they describe the security
   posture of the machine.

## Known limits

- Real Active Directory **write** actions have only been exercised against a fake AD in tests, not yet against a
  live domain (see `Documentation\LAB-TEST-CHECKLIST.md`).
- Remote Windows monitoring and Linux monitoring over SSH are untested.
- The endpoint checks read the **local** computer only.
