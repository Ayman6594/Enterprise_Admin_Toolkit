# Lab test checklist

What the automated tests **cannot** prove. Run these on a lab domain (for example the Hyper-V `corp.local` lab)
and tick them off. Write the date and result next to each line.

Automated tests (run them first, from the repository root):

```powershell
.\Tests\Test-ConsoleLogic.ps1       # console logic, themes, languages, endpoint rules
.\Tests\Test-AdIntegration.ps1      # real AD module code against a fake AD (no domain needed)
```

## 1. Active Directory writes (domain-joined PC, delegated account)

Use a throw-away OU and accounts. Start the console as the delegated account.

- [ ] Create a user: appears in AD, enabled, "must change password at next logon" set, UPN correct
- [ ] Create the same user again: clear error, nothing duplicated
- [ ] Disable, then enable the user
- [ ] Lock the account (bad passwords), unlock it from the console
- [ ] Reset the password (secure box): old password stops working; nothing in `Logs\toolkit.log`
- [ ] Add the user to a group and remove them; a group name containing a comma
- [ ] Try the same actions with an account that has **no** rights: clear error, audited as FAILED
- [ ] Protected accounts (`krbtgt`, your own account, built-in Administrator) are refused for risky actions
- [ ] Simulation mode on: every action above is recorded SIMULATED and **nothing** changes in AD
- [ ] Each action appears in `Logs\audit.chain`; *Verify the audit chain* succeeds; edit one middle line by hand: verification fails
- [ ] A French-language domain (group names such as "Admins du domaine") behaves the same

## 2. Active Directory reads

- [ ] Dashboard AD tiles (total, disabled, locked) match `Get-ADUser -Filter *`
- [ ] User search by logon name and by display name; a name with an apostrophe
- [ ] User detail: groups list is complete
- [ ] Domain Admin audit, Account Lockout audit, Disabled Accounts report, Password Policy review

## 3. Domain controller event queries (run on or against the DC, as Administrator)

- [ ] User created / deleted (4720 / 4726)
- [ ] Group membership changes (4728 / 4729 / 4732 / 4733)
- [ ] Local Administrators audit on a DC (uses the AD built-in Administrators group)

## 4. Console features not yet seen on a real desktop

- [ ] Settings: change a value, save, restart the console, the value is kept; invalid values are refused
- [ ] Profiles: load Lab, Production, Demo-Simulation into the form; nothing changes until Save
- [ ] Themes Light and HighContrast on every page (Settings page seen and readable); language French; everything readable
- [ ] Roles: map a Windows group to Viewer, Operator and Admin; disabled buttons match the role
- [ ] Justification dialog on a sensitive AD action
- [ ] Endpoint page on a PC that is **not** the development PC
- [ ] USB: plug a drive, the new-drive banner appears; scan it; scan with the EICAR test file (Defender detects it)
- [ ] USB scan in simulation mode: file check only, no Defender scan
- [ ] Logs page: JSON and CEF export opened in a text editor (or loaded in a SIEM / Splunk / Sentinel parser)

## 5. Tools

- [ ] `Tools\New-ScheduledReport.ps1` writes a report
- [ ] `-Register` **refuses** when the folder is writable by ordinary users (for example a folder created under `C:\`)
- [ ] `-Register` works from `C:\Program Files\EnterpriseAdminToolkit`; run the task from Task Scheduler; report appears
- [ ] `-Unregister` removes the task
- [ ] `Tools\Sign-Toolkit.ps1 -Verify` before and after signing a **copy** of the toolkit; modify a signed file: not valid

## 6. Still untested anywhere

- [ ] Remote Windows monitoring over WinRM
- [ ] Linux monitoring over SSH (`Posh-SSH`)
- [ ] Windows Server (not only Windows 10)
