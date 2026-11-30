<#
.SYNOPSIS
    Endpoint Security module (v5.0) for Enterprise Admin Toolkit: removable media,
    USB history, device policy and a compliance score for THIS computer.

.DESCRIPTION
    Two kinds of functions:

    * Pure functions (Get-FileRisk, ConvertTo-ComplianceCheck, ...): decide what a
      value means. They touch no system state, so Tests\Test-ConsoleLogic.ps1
      covers them on any machine.
    * Collectors (Get-RemovableDrive, Invoke-DefenderScan, Get-ComplianceRaw, ...):
      read Windows. Each one catches its own errors and reports "unknown" rather
      than guessing, because a missing right (not Administrator) is not a failure
      of the computer.

    This module never changes the computer. The only action is a Defender scan,
    which reads files; Defender itself decides what to quarantine.

.NOTES
    Local computer only. A removable drive is, by definition, local, and the
    compliance reads (Defender, BitLocker, TPM) need local rights anyway.
    "Clean" never means "safe": a scan is a control, not a guarantee, and a
    BadUSB device (a keyboard in disguise) is invisible to any file scan.
#>

# ---------------------------------------------------------------------------
# Pure logic
# ---------------------------------------------------------------------------

$Script:DocumentExtensions = 'doc|docx|xls|xlsx|ppt|pptx|pdf|txt|rtf|jpg|jpeg|png|gif|bmp|zip|rar|7z|mp3|mp4|avi|mkv'
$Script:RunnableExtensions = 'exe|scr|com|bat|cmd|vbs|vbe|js|jse|wsf|wsh|hta|pif|lnk|ps1|jar|cpl|msi|reg'
$Script:ProgramExtensions  = @('.exe', '.scr', '.com', '.pif', '.dll', '.sys', '.ocx', '.cpl', '.drv', '.efi', '.msi')
$Script:ScriptExtensions   = @('.vbs', '.vbe', '.js', '.jse', '.wsf', '.wsh', '.hta', '.ps1', '.psm1', '.bat', '.cmd', '.reg', '.jar')
$Script:MacroExtensions    = @('.docm', '.xlsm', '.pptm', '.dotm', '.xlam', '.xltm')

function Test-ExecutableHeader {
    # True when the first bytes are "MZ": a Windows program, whatever the file is called.
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 2) { return $false }
    return ($Bytes[0] -eq 0x4D -and $Bytes[1] -eq 0x5A)
}

function Get-ShortcutRisk {
    # A .lnk that starts a command interpreter is how most "USB shortcut virus" infections work.
    param([string]$Target, [string]$Arguments)
    $t = ([string]$Target).ToLowerInvariant()
    $a = ([string]$Arguments).ToLowerInvariant()
    if ($t -match '(^|[\\/])(cmd|powershell|pwsh|wscript|cscript|mshta|rundll32|regsvr32|msiexec|bitsadmin|certutil)\.exe$') {
        return @{ Level = 'CRITICAL'; Detail = "Shortcut starts $([System.IO.Path]::GetFileName($t)) $a".Trim() }
    }
    if ($a -match '(-enc|-encodedcommand|-w\s+hidden|-windowstyle\s+hidden|downloadstring|invoke-expression|iex\s)') {
        return @{ Level = 'CRITICAL'; Detail = 'Shortcut arguments hide or encode a command' }
    }
    if ($t -match '\.(exe|scr|com|pif|bat|cmd|vbs|js|hta|ps1)$') {
        return @{ Level = 'WARNING'; Detail = "Shortcut starts a program: $t" }
    }
    return $null
}

function Get-FileRisk {
    <#
    .SYNOPSIS
        Rules for one file name found on a removable drive. Returns zero or more findings (Rule, Level, Detail).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [bool]$IsRoot = $false,
        [bool]$Hidden = $false,
        [bool]$ExecutableHeader = $false
    )

    $findings = New-Object System.Collections.ArrayList
    $lower = $Name.ToLowerInvariant()
    $ext = [System.IO.Path]::GetExtension($lower)

    if ($Name -match '[\u202A-\u202E\u2066-\u2069]') {
        [void]$findings.Add(@{ Rule = 'DirectionOverride'; Level = 'CRITICAL'; Detail = 'The name contains a hidden right-to-left character: it shows a different extension than the real one.' })
    }
    if ($IsRoot -and $lower -eq 'autorun.inf') {
        [void]$findings.Add(@{ Rule = 'Autorun'; Level = 'CRITICAL'; Detail = 'autorun.inf at the root: used to start a program when the drive is opened.' })
    }
    if ($lower -match ('\.(' + $Script:DocumentExtensions + ')\s*\.(' + $Script:RunnableExtensions + ')$')) {
        [void]$findings.Add(@{ Rule = 'DoubleExtension'; Level = 'CRITICAL'; Detail = 'Looks like a document or picture but is a program or script.' })
    }
    if ($ExecutableHeader -and ($Script:ProgramExtensions -notcontains $ext)) {
        [void]$findings.Add(@{ Rule = 'DisguisedExecutable'; Level = 'CRITICAL'; Detail = "A Windows program saved as '$ext'." })
    }
    if ($ext -eq '.lnk') {
        if ($IsRoot) { [void]$findings.Add(@{ Rule = 'ShortcutAtRoot'; Level = 'WARNING'; Detail = 'Shortcut at the root of the drive (check where it points).' }) }
    }
    elseif ($ext -in '.exe', '.scr', '.com', '.pif') {
        if ($IsRoot -or $Hidden) { [void]$findings.Add(@{ Rule = 'ProgramAtRoot'; Level = 'WARNING'; Detail = 'Program at the root or hidden.' }) }
    }
    elseif ($Script:ScriptExtensions -contains $ext) {
        [void]$findings.Add(@{ Rule = 'ScriptOrInstaller'; Level = 'WARNING'; Detail = "Script or installer ($ext)." })
    }
    elseif ($Script:MacroExtensions -contains $ext) {
        [void]$findings.Add(@{ Rule = 'MacroDocument'; Level = 'INFO'; Detail = 'Office document that can contain macros.' })
    }
    if ($Hidden -and ($Script:ProgramExtensions -contains $ext -or $Script:ScriptExtensions -contains $ext -or $ExecutableHeader)) {
        [void]$findings.Add(@{ Rule = 'HiddenProgram'; Level = 'WARNING'; Detail = 'Hidden file that can run code.' })
    }
    if ($Name -match '[\s.]$' -or $Name.Length -gt 200) {
        [void]$findings.Add(@{ Rule = 'OddName'; Level = 'WARNING'; Detail = 'Name ends with a space or a dot, or is very long: a trick to hide the real extension.' })
    }
    return @($findings)
}

function Get-LevelRank {
    param([string]$Level)
    switch ($Level) { 'CRITICAL' { return 3 } 'WARNING' { return 2 } 'INFO' { return 1 } default { return 0 } }
}

function Get-ScanVerdict {
    # One overall answer for a drive: any Defender detection or critical rule = CRITICAL.
    [CmdletBinding()]
    param($Findings = @(), $Detections = @(), [bool]$DefenderRan = $false)

    $f = @($Findings | Where-Object { $null -ne $_ })
    $d = @($Detections | Where-Object { $null -ne $_ })
    $level = 'OK'
    $text = 'No problem found.'
    if ($d.Count -gt 0) { $level = 'CRITICAL'; $text = "Defender found $($d.Count) threat(s)." }
    elseif (@($f | Where-Object { $_.Level -eq 'CRITICAL' }).Count -gt 0) { $level = 'CRITICAL'; $text = 'Suspicious files found (see the list).' }
    elseif (@($f | Where-Object { $_.Level -eq 'WARNING' }).Count -gt 0) { $level = 'WARNING'; $text = 'Files worth a look (scripts, programs at the root, shortcuts).' }
    if (-not $DefenderRan) {
        $text += ' Defender did not scan this drive, so this is only a check of file names and types.'
        if ($level -eq 'OK') { $level = 'WARNING' }
    }
    elseif ($level -eq 'OK') { $text = 'Defender found nothing and no suspicious file was seen. This is a control, not a guarantee.' }
    return @{ Level = $level; Text = $text }
}

function Resolve-ScanPath {
    # Accepts only a drive root of one of the allowed drive letters ('E', 'F'); returns 'E:\' or $null.
    param([string]$Path, [string[]]$AllowedLetters = @())
    $p = ([string]$Path).Trim()
    if ($p -notmatch '^([A-Za-z]):\\?$') { return $null }
    $letter = $Matches[1].ToUpperInvariant()
    if (@($AllowedLetters | Where-Object { $_ } | ForEach-Object { ([string]$_).Substring(0, 1).ToUpperInvariant() }) -notcontains $letter) { return $null }
    return ($letter + ':\')
}

function ConvertFrom-UsbstorKey {
    # 'Disk&Ven_SanDisk&Prod_Ultra_Fit&Rev_1.00' -> Vendor / Product / Revision.
    param([string]$KeyName)
    $r = @{ Class = ''; Vendor = ''; Product = ''; Revision = '' }
    foreach ($part in ([string]$KeyName -split '&')) {
        if ($part -match '^Ven_(.*)$') { $r.Vendor = $Matches[1].Replace('_', ' ').Trim() }
        elseif ($part -match '^Prod_(.*)$') { $r.Product = $Matches[1].Replace('_', ' ').Trim() }
        elseif ($part -match '^Rev_(.*)$') { $r.Revision = $Matches[1].Trim() }
        elseif ($r.Class -eq '' -and $part -match '^[A-Za-z]+$') { $r.Class = $part }
    }
    return $r
}

function New-Check {
    param([string]$Id, [string]$Category, [string]$Name, [string]$Level, [string]$Value, [string]$Detail = '', [string]$Remedy = '')
    return [PSCustomObject]@{ Id = $Id; Category = $Category; Name = $Name; Level = $Level; Value = $Value; Detail = $Detail; Remedy = $Remedy }
}

function Get-AgeLevel {
    # OK below Warn, WARNING below Critical, else CRITICAL. $null Age = UNKNOWN.
    param($Age, [double]$Warn, [double]$Critical)
    if ($null -eq $Age) { return 'UNKNOWN' }
    if ([double]$Age -lt $Warn) { return 'OK' }
    if ([double]$Age -lt $Critical) { return 'WARNING' }
    return 'CRITICAL'
}

function ConvertTo-ComplianceCheck {
    <#
    .SYNOPSIS
        Raw facts (Get-ComplianceRaw) -> list of checks with a level, a value, an explanation and a fix.
    .PARAMETER Raw
        Hashtable of sections; a section that could not be read is $null (-> UNKNOWN).
    .PARAMETER Threshold
        SignatureWarnDays, SignatureCriticalDays, QuickScanWarnDays, PatchWarnDays, PatchCriticalDays, CertWarnDays, UptimeWarnDays.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Raw, [hashtable]$Threshold = @{})

    function Th { param($n, $d) if ($Threshold.ContainsKey($n) -and $null -ne $Threshold[$n]) { return [double]$Threshold[$n] } return [double]$d }
    $c = New-Object System.Collections.ArrayList
    $unknownNeedsAdmin = 'Could not be read (needs Administrator or is not supported on this PC).'

    # --- Defender
    $d = $Raw.Defender
    if ($null -eq $d) {
        foreach ($i in @(@('Defender.Realtime', 'Real-time protection'), @('Defender.Signatures', 'Virus definitions'), @('Defender.QuickScan', 'Last quick scan'), @('Defender.Tamper', 'Tamper protection'))) {
            [void]$c.Add((New-Check $i[0] 'Antivirus' $i[1] 'UNKNOWN' 'unknown' 'Windows Defender is not available (another antivirus may manage this PC).' 'Check the installed antivirus product.'))
        }
    }
    else {
        if ($d.ServiceEnabled -and $d.RealTime) { [void]$c.Add((New-Check 'Defender.Realtime' 'Antivirus' 'Real-time protection' 'OK' 'On')) }
        else { [void]$c.Add((New-Check 'Defender.Realtime' 'Antivirus' 'Real-time protection' 'CRITICAL' 'Off' 'Files are not scanned when opened.' 'Turn on real-time protection in Windows Security (or check the policy that turns it off).')) }

        $sigLevel = Get-AgeLevel -Age $d.SignatureAgeDays -Warn (Th 'SignatureWarnDays' 3) -Critical (Th 'SignatureCriticalDays' 7)
        $sigValue = if ($null -eq $d.SignatureAgeDays) { 'unknown' } else { "$($d.SignatureAgeDays) day(s) old" }
        [void]$c.Add((New-Check 'Defender.Signatures' 'Antivirus' 'Virus definitions' $sigLevel $sigValue 'Old definitions do not know recent threats.' 'Update-MpSignature, or check Windows Update / WSUS access.'))

        $q = $d.QuickScanAgeDays
        if ($null -ne $q -and [double]$q -ge 100000) { [void]$c.Add((New-Check 'Defender.QuickScan' 'Antivirus' 'Last quick scan' 'WARNING' 'never' 'No quick scan has ever completed.' 'Start-MpScan -ScanType QuickScan')) }
        else {
            $ql = Get-AgeLevel -Age $q -Warn (Th 'QuickScanWarnDays' 7) -Critical 1000000
            [void]$c.Add((New-Check 'Defender.QuickScan' 'Antivirus' 'Last quick scan' $ql $(if ($null -eq $q) { 'unknown' } else { "$q day(s) ago" }) '' 'Start-MpScan -ScanType QuickScan'))
        }
        if ($null -eq $d.TamperProtected) { [void]$c.Add((New-Check 'Defender.Tamper' 'Antivirus' 'Tamper protection' 'UNKNOWN' 'unknown')) }
        elseif ($d.TamperProtected) { [void]$c.Add((New-Check 'Defender.Tamper' 'Antivirus' 'Tamper protection' 'OK' 'On')) }
        else { [void]$c.Add((New-Check 'Defender.Tamper' 'Antivirus' 'Tamper protection' 'WARNING' 'Off' 'Malware or a local admin can switch Defender off.' 'Windows Security > Virus & threat protection settings > Tamper Protection.')) }
    }

    # --- Disk encryption
    $b = $Raw.BitLocker
    if ($null -eq $b) { [void]$c.Add((New-Check 'BitLocker.System' 'Encryption' 'System drive encryption' 'UNKNOWN' 'unknown' $unknownNeedsAdmin 'Run the console as Administrator.')) }
    elseif ($b.SystemProtected) { [void]$c.Add((New-Check 'BitLocker.System' 'Encryption' 'System drive encryption' 'OK' "BitLocker on ($($b.SystemDrive))")) }
    else { [void]$c.Add((New-Check 'BitLocker.System' 'Encryption' 'System drive encryption' 'CRITICAL' 'Off' 'A lost or stolen laptop exposes all its data.' 'Enable BitLocker and escrow the recovery key (AD or Entra ID).')) }

    # --- Firewall
    $f = $Raw.Firewall
    if ($null -eq $f) { [void]$c.Add((New-Check 'Firewall.Profiles' 'Network' 'Windows Firewall' 'UNKNOWN' 'unknown')) }
    else {
        $off = @(@('Domain', $f.Domain), @('Private', $f.Private), @('Public', $f.Public) | Where-Object { -not $_[1] } | ForEach-Object { $_[0] })
        if ($off.Count -eq 0) { [void]$c.Add((New-Check 'Firewall.Profiles' 'Network' 'Windows Firewall' 'OK' 'On (all profiles)')) }
        else { [void]$c.Add((New-Check 'Firewall.Profiles' 'Network' 'Windows Firewall' 'CRITICAL' ('Off: ' + ($off -join ', ')) 'Incoming connections are not filtered on those networks.' 'Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True')) }
    }

    # --- Patching
    $u = $Raw.Updates
    if ($null -eq $u) {
        [void]$c.Add((New-Check 'Updates.LastPatch' 'Updates' 'Last installed update' 'UNKNOWN' 'unknown'))
        [void]$c.Add((New-Check 'Updates.Reboot' 'Updates' 'Restart pending' 'UNKNOWN' 'unknown'))
    }
    else {
        $pl = Get-AgeLevel -Age $u.LastPatchAgeDays -Warn (Th 'PatchWarnDays' 30) -Critical (Th 'PatchCriticalDays' 60)
        [void]$c.Add((New-Check 'Updates.LastPatch' 'Updates' 'Last installed update' $pl $(if ($null -eq $u.LastPatchAgeDays) { 'unknown' } else { "$($u.LastPatchAgeDays) day(s) ago" }) 'Date of the most recent hotfix. Monthly cumulative updates are expected.' 'Check Windows Update / WSUS / Intune update rings.'))
        if ($u.RebootPending) { [void]$c.Add((New-Check 'Updates.Reboot' 'Updates' 'Restart pending' 'WARNING' 'Yes' 'Some updates only apply after a restart.' 'Restart the computer.')) }
        else { [void]$c.Add((New-Check 'Updates.Reboot' 'Updates' 'Restart pending' 'OK' 'No')) }
    }
    if ($null -eq $Raw.UptimeDays) { [void]$c.Add((New-Check 'System.Uptime' 'Updates' 'Time since last restart' 'UNKNOWN' 'unknown')) }
    else {
        $ul = if ([double]$Raw.UptimeDays -le (Th 'UptimeWarnDays' 30)) { 'OK' } else { 'WARNING' }
        [void]$c.Add((New-Check 'System.Uptime' 'Updates' 'Time since last restart' $ul "$($Raw.UptimeDays) day(s)" 'A PC that is never restarted keeps old drivers and pending patches.' 'Restart the computer.'))
    }

    # --- Platform
    if ($null -eq $Raw.SecureBoot) { [void]$c.Add((New-Check 'Boot.SecureBoot' 'Platform' 'Secure Boot' 'UNKNOWN' 'unknown' 'Needs Administrator, or the PC boots in legacy BIOS mode.')) }
    elseif ($Raw.SecureBoot) { [void]$c.Add((New-Check 'Boot.SecureBoot' 'Platform' 'Secure Boot' 'OK' 'On')) }
    else { [void]$c.Add((New-Check 'Boot.SecureBoot' 'Platform' 'Secure Boot' 'WARNING' 'Off' 'Boot-level malware is not blocked.' 'Enable Secure Boot in the UEFI settings (Windows 11 requires it).')) }
    $t = $Raw.Tpm
    if ($null -eq $t) { [void]$c.Add((New-Check 'Boot.Tpm' 'Platform' 'TPM' 'UNKNOWN' 'unknown' $unknownNeedsAdmin)) }
    elseif ($t.Present -and $t.Ready) { [void]$c.Add((New-Check 'Boot.Tpm' 'Platform' 'TPM' 'OK' 'Present and ready')) }
    else { [void]$c.Add((New-Check 'Boot.Tpm' 'Platform' 'TPM' 'WARNING' $(if ($t.Present) { 'Present, not ready' } else { 'Not found' }) 'BitLocker and Windows Hello work best with a TPM.' 'Enable the TPM (fTPM / PTT) in the UEFI settings.')) }

    # --- Exposure
    if ($null -eq $Raw.Smb1) { [void]$c.Add((New-Check 'Exposure.Smb1' 'Exposure' 'SMBv1 protocol' 'UNKNOWN' 'unknown')) }
    elseif ($Raw.Smb1) { [void]$c.Add((New-Check 'Exposure.Smb1' 'Exposure' 'SMBv1 protocol' 'CRITICAL' 'Enabled' 'SMBv1 was used by WannaCry/NotPetya.' 'Disable-WindowsOptionalFeature -Online -FeatureName SMB1Protocol')) }
    else { [void]$c.Add((New-Check 'Exposure.Smb1' 'Exposure' 'SMBv1 protocol' 'OK' 'Disabled')) }
    $r = $Raw.Rdp
    if ($null -eq $r) { [void]$c.Add((New-Check 'Exposure.Rdp' 'Exposure' 'Remote Desktop' 'UNKNOWN' 'unknown')) }
    elseif (-not $r.Enabled) { [void]$c.Add((New-Check 'Exposure.Rdp' 'Exposure' 'Remote Desktop' 'OK' 'Off')) }
    elseif ($r.Nla) { [void]$c.Add((New-Check 'Exposure.Rdp' 'Exposure' 'Remote Desktop' 'WARNING' 'On (NLA required)' 'RDP is a favourite entry point for attackers. Make sure it is intended and not reachable from the Internet.' 'Restrict access with a firewall rule or a VPN / gateway.')) }
    else { [void]$c.Add((New-Check 'Exposure.Rdp' 'Exposure' 'Remote Desktop' 'CRITICAL' 'On without NLA' 'Without Network Level Authentication the logon screen is exposed before authentication.' 'System Properties > Remote > require Network Level Authentication.')) }
    if ($null -eq $Raw.Uac) { [void]$c.Add((New-Check 'Exposure.Uac' 'Exposure' 'User Account Control' 'UNKNOWN' 'unknown')) }
    elseif ($Raw.Uac) { [void]$c.Add((New-Check 'Exposure.Uac' 'Exposure' 'User Account Control' 'OK' 'On')) }
    else { [void]$c.Add((New-Check 'Exposure.Uac' 'Exposure' 'User Account Control' 'CRITICAL' 'Off' 'Every program runs with full rights of an administrator.' 'Set EnableLUA to 1 and restart.')) }
    if ($null -eq $Raw.GuestEnabled) { [void]$c.Add((New-Check 'Exposure.Guest' 'Exposure' 'Guest account' 'UNKNOWN' 'unknown')) }
    elseif ($Raw.GuestEnabled) { [void]$c.Add((New-Check 'Exposure.Guest' 'Exposure' 'Guest account' 'WARNING' 'Enabled' 'An anonymous local account exists.' 'Disable-LocalUser -Name Guest')) }
    else { [void]$c.Add((New-Check 'Exposure.Guest' 'Exposure' 'Guest account' 'OK' 'Disabled')) }

    # --- Certificates
    $certs = $Raw.Certificates
    if ($null -eq $certs) { [void]$c.Add((New-Check 'Certificates.Expiry' 'Certificates' 'Machine certificates' 'UNKNOWN' 'unknown')) }
    else {
        $warnDays = Th 'CertWarnDays' 30
        $list = @($certs | Where-Object { $null -ne $_ })
        $expired = @($list | Where-Object { [double]$_.DaysLeft -lt 0 })
        $soon = @($list | Where-Object { [double]$_.DaysLeft -ge 0 -and [double]$_.DaysLeft -lt $warnDays })
        if ($expired.Count -gt 0) {
            $names = ($expired | Select-Object -First 3 | ForEach-Object { $_.Subject }) -join '; '
            [void]$c.Add((New-Check 'Certificates.Expiry' 'Certificates' 'Machine certificates' 'CRITICAL' "$($expired.Count) expired" "Expired: $names" 'Renew or remove the certificate (certlm.msc > Personal).'))
        }
        elseif ($soon.Count -gt 0) {
            $names = ($soon | Select-Object -First 3 | ForEach-Object { "$($_.Subject) ($($_.DaysLeft) d)" }) -join '; '
            [void]$c.Add((New-Check 'Certificates.Expiry' 'Certificates' 'Machine certificates' 'WARNING' "$($soon.Count) expire within $([int]$warnDays) days" $names 'Renew the certificate before it expires.'))
        }
        else { [void]$c.Add((New-Check 'Certificates.Expiry' 'Certificates' 'Machine certificates' 'OK' "$($list.Count) certificate(s), none expiring soon")) }
    }
    return @($c)
}

function Get-DevicePolicyAssessment {
    <#
    .SYNOPSIS
        Registry facts about USB / AutoRun policy -> checks. Raw values are $null when the setting is absent.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Raw)

    $c = New-Object System.Collections.ArrayList
    $nd = $Raw.NoDriveTypeAutoRun
    # Bit 0x04 = removable drives, 0x20 = CD/DVD; 255 = every type.
    if ($null -ne $nd -and (([int]$nd -band 0x04) -ne 0)) { [void]$c.Add((New-Check 'Device.AutoRun' 'Device policy' 'AutoRun on removable drives' 'OK' 'Disabled by policy')) }
    else { [void]$c.Add((New-Check 'Device.AutoRun' 'Device policy' 'AutoRun on removable drives' 'WARNING' 'Not disabled by policy' 'Windows 10 ignores autorun.inf on USB sticks, but AutoPlay can still offer to run content.' 'GPO: Computer Configuration > Administrative Templates > Windows Components > AutoPlay Policies > Turn off AutoPlay (All drives).')) }

    $ap = $Raw.DisableAutoplay
    if ($null -ne $ap -and [int]$ap -eq 1) { [void]$c.Add((New-Check 'Device.AutoPlay' 'Device policy' 'AutoPlay for this user' 'OK' 'Off')) }
    else { [void]$c.Add((New-Check 'Device.AutoPlay' 'Device policy' 'AutoPlay for this user' 'INFO' 'On' 'Windows asks what to do when a drive is plugged in.' 'Settings > Devices > AutoPlay.')) }

    if ($null -ne $Raw.DenyAll -and [int]$Raw.DenyAll -eq 1) { [void]$c.Add((New-Check 'Device.Storage' 'Device policy' 'Removable storage' 'OK' 'All access denied by policy')) }
    else {
        $w = ($null -ne $Raw.DenyWrite -and [int]$Raw.DenyWrite -eq 1)
        $r = ($null -ne $Raw.DenyRead -and [int]$Raw.DenyRead -eq 1)
        $x = ($null -ne $Raw.DenyExecute -and [int]$Raw.DenyExecute -eq 1)
        if ($w -or $r -or $x) {
            $parts = @(); if ($r) { $parts += 'read denied' }; if ($w) { $parts += 'write denied' }; if ($x) { $parts += 'execute denied' }
            [void]$c.Add((New-Check 'Device.Storage' 'Device policy' 'Removable storage' 'OK' ('Restricted: ' + ($parts -join ', '))))
        }
        else { [void]$c.Add((New-Check 'Device.Storage' 'Device policy' 'Removable storage' 'INFO' 'Unrestricted' 'Any USB drive can be read and written.' 'GPO: Computer Configuration > Administrative Templates > System > Removable Storage Access.')) }
    }

    if ($null -ne $Raw.UsbstorStart -and [int]$Raw.UsbstorStart -eq 4) { [void]$c.Add((New-Check 'Device.UsbDriver' 'Device policy' 'USB storage driver (USBSTOR)' 'OK' 'Disabled')) }
    else { [void]$c.Add((New-Check 'Device.UsbDriver' 'Device policy' 'USB storage driver (USBSTOR)' 'INFO' 'Enabled' 'Normal on a PC where USB drives are allowed.' 'Set HKLM\SYSTEM\CurrentControlSet\Services\USBSTOR\Start to 4 to block all USB storage.')) }

    if ($null -ne $Raw.BitLockerToGoRequired -and [int]$Raw.BitLockerToGoRequired -eq 1) { [void]$c.Add((New-Check 'Device.BitLockerToGo' 'Device policy' 'Encryption required to write on USB drives' 'OK' 'Required')) }
    else { [void]$c.Add((New-Check 'Device.BitLockerToGo' 'Device policy' 'Encryption required to write on USB drives' 'INFO' 'Not required' 'Data copied to a USB drive is readable by whoever finds it.' 'GPO: BitLocker Drive Encryption > Removable Data Drives > Deny write access to removable drives not protected by BitLocker.')) }
    return @($c)
}

function Get-ComplianceScore {
    # OK = 1, WARNING = 0.5, CRITICAL = 0. UNKNOWN and INFO are left out of the percentage and counted apart.
    param($Check)
    $list = @($Check | Where-Object { $null -ne $_ })
    $ok = @($list | Where-Object { $_.Level -eq 'OK' }).Count
    $warn = @($list | Where-Object { $_.Level -eq 'WARNING' }).Count
    $crit = @($list | Where-Object { $_.Level -eq 'CRITICAL' }).Count
    $unknown = @($list | Where-Object { $_.Level -eq 'UNKNOWN' }).Count
    $info = @($list | Where-Object { $_.Level -eq 'INFO' }).Count
    $scored = $ok + $warn + $crit
    $percent = $null
    if ($scored -gt 0) { $percent = [int][math]::Round((($ok + 0.5 * $warn) / $scored) * 100) }
    $level = 'UNKNOWN'
    if ($scored -gt 0) { $level = if ($crit -gt 0) { 'CRITICAL' } elseif ($warn -gt 0) { 'WARNING' } else { 'OK' } }
    return @{ Percent = $percent; Level = $level; Ok = $ok; Warning = $warn; Critical = $crit; Unknown = $unknown; Info = $info; Scored = $scored }
}

# ---------------------------------------------------------------------------
# Collectors (Windows)
# ---------------------------------------------------------------------------

function ConvertTo-ComplianceReportHtml {
    <#
    .SYNOPSIS
        Compliance checks + score -> one self-contained HTML page (used by Tools\New-ScheduledReport.ps1).
    .NOTES
        Every value is HTML-encoded. The level is written as a word and a shape, never as color alone.
    #>
    param($Check, $Score, [string]$ComputerName, [datetime]$GeneratedAt = (Get-Date), [string[]]$HealthLine = @())

    $enc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
    $shape = @{ OK = '&#9679;'; WARNING = '&#9650;'; CRITICAL = '&#9632;'; UNKNOWN = '&#9675;'; INFO = '&#9675;' }
    $color = @{ OK = '#0a6b2f'; WARNING = '#8a5a00'; CRITICAL = '#b00020'; UNKNOWN = '#555555'; INFO = '#555555' }
    $rows = New-Object System.Text.StringBuilder
    $order = @{ CRITICAL = 0; WARNING = 1; UNKNOWN = 2; INFO = 3; OK = 4 }
    $i = 0
    $sorted = @($Check | Where-Object { $null -ne $_ } | ForEach-Object { $i++; $o = $order[[string]$_.Level]; if ($null -eq $o) { $o = 5 }; [PSCustomObject]@{ Sort = $o; Index = $i; Item = $_ } } | Sort-Object Sort, Index)
    foreach ($entry in $sorted) {
        $c = $entry.Item
        $lv = [string]$c.Level
        $fix = if ($lv -eq 'OK') { '' } else { $c.Remedy }  # a fix next to a passing check is misleading
        $sh = $shape[$lv]; if (-not $sh) { $sh = '' }
        $co = $color[$lv]; if (-not $co) { $co = '#555555' }
        [void]$rows.AppendLine(('<tr><td style="color:{0};font-weight:600">{1} {2}</td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td></tr>' -f $co, $sh, (& $enc $lv), (& $enc $c.Category), (& $enc $c.Name), (& $enc $c.Value), (& $enc $fix)))
    }
    $pct = if ($null -ne $Score.Percent) { "$($Score.Percent)%" } else { 'n/a' }
    $health = ''
    if (@($HealthLine).Count -gt 0) { $health = '<h2>Health</h2><ul>' + ((@($HealthLine) | ForEach-Object { '<li>' + (& $enc $_) + '</li>' }) -join '') + '</ul>' }
    return @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Endpoint compliance - $(& $enc $ComputerName)</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#111}table{border-collapse:collapse;width:100%}th,td{border:1px solid #bbb;padding:6px 8px;text-align:left;vertical-align:top}th{background:#eee}</style></head>
<body><h1>Endpoint compliance - $(& $enc $ComputerName)</h1>
<p>Generated $($GeneratedAt.ToString('yyyy-MM-dd HH:mm')) - score <b>$(& $enc $pct)</b> ($($Score.Ok) OK, $($Score.Warning) warning, $($Score.Critical) critical, $($Score.Unknown) unknown)</p>
$health
<table><tr><th>Level</th><th>Category</th><th>Check</th><th>Value</th><th>Fix</th></tr>
$($rows.ToString())</table>
<p><small>Read-only snapshot. UNKNOWN means the value could not be read (for example without Administrator), not that it is fine.</small></p></body></html>
"@
}

function Get-RemovableDrive {
    <#
    .SYNOPSIS
        USB-attached volumes: removable drives (DriveType 2) and external USB disks that Windows calls "fixed".
    #>
    [CmdletBinding()]
    param()

    $found = @{}
    try {
        foreach ($disk in @(Get-Disk -ErrorAction Stop | Where-Object { $_.BusType -eq 'USB' })) {
            foreach ($vol in @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue)) {
                if ($vol.DriveLetter) {
                    $found[[string]$vol.DriveLetter] = [PSCustomObject]@{
                        Drive = "$($vol.DriveLetter):"; Label = [string]$vol.FileSystemLabel; FileSystem = [string]$vol.FileSystem
                        SizeGB = [math]::Round($vol.Size / 1GB, 2); FreeGB = [math]::Round($vol.SizeRemaining / 1GB, 2)
                        Model = ([string]$disk.FriendlyName).Trim(); Serial = ([string]$disk.SerialNumber).Trim(); Bus = 'USB' }
                }
            }
        }
    }
    catch { Write-ToolkitLog -Message "USB disk query (Get-Disk) failed: $($_.Exception.Message)" -Level WARN -Module Endpoint }
    try {
        foreach ($ld in @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop)) {
            $letter = ([string]$ld.DeviceID).Substring(0, 1)
            if (-not $found.ContainsKey($letter)) {
                $found[$letter] = [PSCustomObject]@{
                    Drive = [string]$ld.DeviceID; Label = [string]$ld.VolumeName; FileSystem = [string]$ld.FileSystem
                    SizeGB = [math]::Round(([double]$ld.Size) / 1GB, 2); FreeGB = [math]::Round(([double]$ld.FreeSpace) / 1GB, 2)
                    Model = ''; Serial = ''; Bus = 'Removable' }
            }
        }
    }
    catch { Write-ToolkitLog -Message "Removable drive query (Win32_LogicalDisk) failed: $($_.Exception.Message)" -Level WARN -Module Endpoint }
    $result = @($found.Keys | Sort-Object | ForEach-Object { $found[$_] })
    return $result
}

function Get-DriveEncryption {
    # BitLocker To Go state of one drive; 'Unknown' without Administrator rights.
    param([Parameter(Mandatory = $true)][string]$Drive)
    try {
        if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) { return 'Unknown' }
        $v = Get-BitLockerVolume -MountPoint $Drive -ErrorAction Stop
        if ($v.ProtectionStatus -eq 'On' -or [string]$v.ProtectionStatus -eq '1') { return 'Encrypted' }
        if ([string]$v.VolumeStatus -match 'FullyEncrypted|EncryptionInProgress') { return 'Encrypted (protection suspended)' }
        return 'Not encrypted'
    }
    catch { return 'Unknown' }
}

function Get-ShortcutTarget {
    # Target and arguments of a .lnk (COM; Windows only). Returns $null when it cannot be read.
    param([string]$Path)
    try {
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut($Path)
        return @{ Target = [string]$lnk.TargetPath; Arguments = [string]$lnk.Arguments }
    }
    catch { return $null }
}

function Get-FileSha256 {
    param([string]$Path, [long]$MaxBytes)
    try {
        $info = New-Object System.IO.FileInfo($Path)
        if ($info.Length -gt $MaxBytes) { return '(too large to hash)' }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '') }
        finally { $stream.Dispose(); $sha.Dispose() }
    }
    catch { return '' }
}

function Invoke-RemovableMediaCheck {
    <#
    .SYNOPSIS
        Looks at the files of a drive (names, hidden flag, file header, shortcut targets) and applies Get-FileRisk.
        It never opens a file beyond its first two bytes and never runs anything.
    .PARAMETER MaxFiles
        Stops after this many files (the result says it was truncated).
    .PARAMETER HashMaxMB
        SHA-256 is computed only for files with a finding of level WARNING or CRITICAL, up to this size.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxFiles = 20000,
        [int]$HashMaxMB = 100,
        [bool]$ResolveShortcuts = $true
    )

    $root = [System.IO.Path]::GetFullPath($Path)
    $items = New-Object System.Collections.ArrayList
    $count = 0
    $truncated = $false
    $hashed = 0
    # Select-Object -First stops the enumeration early: a drive with millions of files is not listed in full.
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -Force -File -ErrorAction SilentlyContinue | Select-Object -First ($MaxFiles + 1))
    foreach ($file in $files) {
        if ($count -ge $MaxFiles) { $truncated = $true; break }
        $count++
        $isRoot = ($file.DirectoryName.TrimEnd('\', '/') -eq $root.TrimEnd('\', '/'))
        $hidden = (($file.Attributes -band [System.IO.FileAttributes]::Hidden) -ne 0)
        $header = $false
        if ($file.Length -ge 2 -and $file.Length -le 2GB) {
            try {
                $fs = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                try { $buf = New-Object byte[] 2; [void]$fs.Read($buf, 0, 2); $header = Test-ExecutableHeader -Bytes $buf }
                finally { $fs.Dispose() }
            }
            catch { }
        }
        $risks = @(Get-FileRisk -Name $file.Name -IsRoot $isRoot -Hidden $hidden -ExecutableHeader $header)
        if ($ResolveShortcuts -and $file.Extension -ieq '.lnk') {
            $t = Get-ShortcutTarget -Path $file.FullName
            if ($null -ne $t) {
                $sr = Get-ShortcutRisk -Target $t.Target -Arguments $t.Arguments
                if ($null -ne $sr) { $risks += @{ Rule = 'ShortcutTarget'; Level = $sr.Level; Detail = $sr.Detail } }
            }
        }
        foreach ($r in $risks) {
            $sha = ''
            if (($r.Level -eq 'WARNING' -or $r.Level -eq 'CRITICAL') -and $hashed -lt 200) {
                $sha = Get-FileSha256 -Path $file.FullName -MaxBytes ([long]$HashMaxMB * 1MB)
                if ($sha) { $hashed++ }
            }
            $relative = $file.FullName.Substring([Math]::Min($root.Length, $file.FullName.Length)).TrimStart('\', '/')
            [void]$items.Add([PSCustomObject]@{
                Level = $r.Level; Rule = $r.Rule; File = $relative; Size_KB = [math]::Round($file.Length / 1KB, 1)
                Hidden = $hidden; Detail = $r.Detail; SHA256 = $sha })
        }
    }
    $sorted = @($items | Sort-Object -Property @{ Expression = { Get-LevelRank $_.Level }; Descending = $true }, File)
    return [PSCustomObject]@{ Path = $root; FilesChecked = $count; Truncated = $truncated; Findings = $sorted }
}

function Invoke-DefenderScan {
    <#
    .SYNOPSIS
        Custom Windows Defender scan of one path (blocks until the scan ends). Returns Ran, Error, Detections.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $result = [PSCustomObject]@{ Ran = $false; Error = ''; Detections = @(); Seconds = 0 }
    if (-not (Get-Command Start-MpScan -ErrorAction SilentlyContinue)) {
        $result.Error = 'The Windows Defender commands are not available (Defender is not installed, or another antivirus manages this PC).'
        return $result
    }
    $started = Get-Date
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        if (-not $st.AntivirusEnabled -or -not $st.AMServiceEnabled) {
            $result.Error = 'Windows Defender is not the active antivirus on this PC, so it cannot scan.'
            return $result
        }
        Write-ToolkitLog -Message "Defender custom scan started on $Path" -Level INFO -Module Endpoint
        Start-MpScan -ScanType CustomScan -ScanPath $Path -ErrorAction Stop
        $result.Ran = $true
        $since = $started.AddSeconds(-5)
        $found = @()
        foreach ($d in @(Get-MpThreatDetection -ErrorAction SilentlyContinue | Where-Object { $_.InitialDetectionTime -ge $since })) {
            $res = (@($d.Resources) -join '; ')
            if ($res.IndexOf($Path.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $name = ''
                try { $name = [string](Get-MpThreat -ThreatID $d.ThreatID -ErrorAction Stop).ThreatName } catch { }
                $found += [PSCustomObject]@{ Threat = $name; Resource = $res; Detected = $d.InitialDetectionTime; Action_taken = [bool]$d.ActionSuccess }
            }
        }
        $result.Detections = @($found)
        Write-ToolkitLog -Message "Defender scan of $Path finished: $($found.Count) detection(s)" -Level $(if ($found.Count -gt 0) { 'WARN' } else { 'SUCCESS' }) -Module Endpoint
    }
    catch {
        $result.Error = "Defender could not scan: $($_.Exception.Message)"
        Write-ToolkitLog -Message "Defender scan of $Path failed: $($_.Exception.Message)" -Level ERROR -Module Endpoint
    }
    $result.Seconds = [int]((Get-Date) - $started).TotalSeconds
    return $result
}

function Update-DefenderSignatures {
    [CmdletBinding()]
    param()
    if (-not (Get-Command Update-MpSignature -ErrorAction SilentlyContinue)) { throw 'The Windows Defender commands are not available on this PC.' }
    Update-MpSignature -ErrorAction Stop
    Write-ToolkitLog -Message 'Defender signatures updated' -Level SUCCESS -Module Endpoint
    return $true
}

function Get-UsbHistory {
    <#
    .SYNOPSIS
        USB storage devices this PC has seen (HKLM\SYSTEM\CurrentControlSet\Enum\USBSTOR), with first/last connection when Windows records them.
    #>
    [CmdletBinding()]
    param()

    $rows = New-Object System.Collections.ArrayList
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Enum\USBSTOR'
    if (-not (Test-Path -LiteralPath $base)) { return @() }
    foreach ($class in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
        $meta = ConvertFrom-UsbstorKey -KeyName $class.PSChildName
        foreach ($inst in @(Get-ChildItem -LiteralPath $class.PSPath -ErrorAction SilentlyContinue)) {
            $friendly = ''
            try { $friendly = [string](Get-ItemProperty -LiteralPath $inst.PSPath -Name FriendlyName -ErrorAction Stop).FriendlyName } catch { }
            $first = $null; $last = $null; $removed = $null
            try {
                $devId = 'USBSTOR\' + $class.PSChildName + '\' + $inst.PSChildName
                foreach ($p in @(Get-PnpDeviceProperty -InstanceId $devId -KeyName 'DEVPKEY_Device_FirstInstallDate', 'DEVPKEY_Device_LastArrivalDate', 'DEVPKEY_Device_LastRemovalDate' -ErrorAction Stop)) {
                    switch ($p.KeyName) {
                        'DEVPKEY_Device_FirstInstallDate' { $first = $p.Data }
                        'DEVPKEY_Device_LastArrivalDate'  { $last = $p.Data }
                        'DEVPKEY_Device_LastRemovalDate'  { $removed = $p.Data }
                    }
                }
            }
            catch { }
            $serial = [string]$inst.PSChildName
            [void]$rows.Add([PSCustomObject]@{
                Device = $(if ($friendly) { $friendly } else { ("$($meta.Vendor) $($meta.Product)").Trim() })
                Vendor = $meta.Vendor; Product = $meta.Product; Serial = ($serial -replace '&\d+$', '')
                First_connected = $(if ($first) { ([datetime]$first).ToString('yyyy-MM-dd HH:mm') } else { '' })
                Last_connected = $(if ($last) { ([datetime]$last).ToString('yyyy-MM-dd HH:mm') } else { '' })
                Last_removed = $(if ($removed) { ([datetime]$removed).ToString('yyyy-MM-dd HH:mm') } else { '' }) })
        }
    }
    Write-ToolkitLog -Message "USB history read: $($rows.Count) device(s)" -Level INFO -Module Endpoint
    return @($rows | Sort-Object -Property Last_connected -Descending)
}

function Get-RegistryValueOrNull {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

function Get-DevicePolicyRaw {
    [CmdletBinding()]
    param()
    $removable = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\RemovableStorageDevices'
    $disks = $removable + '\{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}'
    return @{
        NoDriveTypeAutoRun    = Get-RegistryValueOrNull 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoDriveTypeAutoRun'
        DisableAutoplay       = Get-RegistryValueOrNull 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\AutoplayHandlers' 'DisableAutoplay'
        DenyAll               = Get-RegistryValueOrNull $removable 'Deny_All'
        DenyWrite             = Get-RegistryValueOrNull $disks 'Deny_Write'
        DenyRead              = Get-RegistryValueOrNull $disks 'Deny_Read'
        DenyExecute           = Get-RegistryValueOrNull $disks 'Deny_Execute'
        UsbstorStart          = Get-RegistryValueOrNull 'HKLM:\SYSTEM\CurrentControlSet\Services\USBSTOR' 'Start'
        BitLockerToGoRequired = Get-RegistryValueOrNull 'HKLM:\SOFTWARE\Policies\Microsoft\FVE' 'RDVDenyWriteAccess'
    }
}

function Get-ComplianceRaw {
    <#
    .SYNOPSIS
        Facts about this computer for ConvertTo-ComplianceCheck. A section that cannot be read stays $null (= unknown).
    #>
    [CmdletBinding()]
    param([int]$CertificateMaxCount = 200)

    $raw = @{ Defender = $null; BitLocker = $null; Firewall = $null; Updates = $null; SecureBoot = $null; Tpm = $null
              Smb1 = $null; Rdp = $null; Uac = $null; GuestEnabled = $null; UptimeDays = $null; Certificates = $null }
    $now = Get-Date

    try {
        if (Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue) {
            $m = Get-MpComputerStatus -ErrorAction Stop
            if ($m.AntivirusEnabled -or $m.AMServiceEnabled) {
                $sigAge = $null
                if ($m.AntivirusSignatureLastUpdated) { $sigAge = [int][math]::Floor(($now - [datetime]$m.AntivirusSignatureLastUpdated).TotalDays) }
                $tamper = $null
                if ($m.PSObject.Properties['IsTamperProtected']) { $tamper = [bool]$m.IsTamperProtected }
                $raw.Defender = @{ ServiceEnabled = [bool]$m.AMServiceEnabled; RealTime = [bool]$m.RealTimeProtectionEnabled
                                   SignatureAgeDays = $sigAge; QuickScanAgeDays = $m.QuickScanAge; TamperProtected = $tamper }
            }
        }
    } catch { Write-ToolkitLog -Message "Compliance: Defender status unavailable: $($_.Exception.Message)" -Level WARN -Module Endpoint }

    try {
        if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
            $sys = $env:SystemDrive
            $v = Get-BitLockerVolume -MountPoint $sys -ErrorAction Stop
            $raw.BitLocker = @{ SystemDrive = $sys; SystemProtected = ([string]$v.ProtectionStatus -eq 'On' -or [string]$v.ProtectionStatus -eq '1') }
        }
    } catch { Write-ToolkitLog -Message "Compliance: BitLocker status unavailable: $($_.Exception.Message)" -Level WARN -Module Endpoint }

    try {
        if (Get-Command Get-NetFirewallProfile -ErrorAction SilentlyContinue) {
            $p = @{}
            foreach ($fp in @(Get-NetFirewallProfile -ErrorAction Stop)) { $p[[string]$fp.Name] = ([string]$fp.Enabled -eq 'True') }
            if ($p.Count -gt 0) { $raw.Firewall = @{ Domain = [bool]$p['Domain']; Private = [bool]$p['Private']; Public = [bool]$p['Public'] } }
        }
    } catch { Write-ToolkitLog -Message "Compliance: firewall status unavailable: $($_.Exception.Message)" -Level WARN -Module Endpoint }

    try {
        $latest = Get-CimInstance -ClassName Win32_QuickFixEngineering -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
        $age = $null
        if ($latest) { $age = [int][math]::Floor(($now - [datetime]$latest.InstalledOn).TotalDays) }
        $pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                   (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
                   ($null -ne (Get-RegistryValueOrNull 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' 'PendingFileRenameOperations'))
        $raw.Updates = @{ LastPatchAgeDays = $age; RebootPending = [bool]$pending }
    } catch { Write-ToolkitLog -Message "Compliance: update status unavailable: $($_.Exception.Message)" -Level WARN -Module Endpoint }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $raw.UptimeDays = [int][math]::Floor(($now - [datetime]$os.LastBootUpTime).TotalDays)
    } catch { }

    try { if (Get-Command Confirm-SecureBootUEFI -ErrorAction SilentlyContinue) { $raw.SecureBoot = [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } } catch { }
    try {
        if (Get-Command Get-Tpm -ErrorAction SilentlyContinue) {
            $t = Get-Tpm -ErrorAction Stop
            $raw.Tpm = @{ Present = [bool]$t.TpmPresent; Ready = [bool]$t.TpmReady }
        }
    } catch { }

    try {
        if (Get-Command Get-SmbServerConfiguration -ErrorAction SilentlyContinue) { $raw.Smb1 = [bool](Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol }
        else {
            $s = Get-RegistryValueOrNull 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters' 'SMB1'
            if ($null -ne $s) { $raw.Smb1 = ([int]$s -ne 0) }
        }
    } catch { }

    $deny = Get-RegistryValueOrNull 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' 'fDenyTSConnections'
    if ($null -ne $deny) {
        $nla = Get-RegistryValueOrNull 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' 'UserAuthentication'
        $raw.Rdp = @{ Enabled = ([int]$deny -eq 0); Nla = ($null -eq $nla -or [int]$nla -eq 1) }
    }
    $lua = Get-RegistryValueOrNull 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' 'EnableLUA'
    if ($null -ne $lua) { $raw.Uac = ([int]$lua -eq 1) }
    # The built-in guest account is found by its well-known RID 501: its name is localized (Invite on French Windows).
    try { if (Get-Command Get-LocalUser -ErrorAction SilentlyContinue) { $guest = @(Get-LocalUser -ErrorAction Stop | Where-Object { $_.SID.Value -like 'S-1-5-21-*-501' })[0]; if ($null -ne $guest) { $raw.GuestEnabled = [bool]$guest.Enabled } } } catch { }

    try {
        if (Test-Path -LiteralPath 'Cert:\LocalMachine\My') {
            $raw.Certificates = @(Get-ChildItem -LiteralPath 'Cert:\LocalMachine\My' -ErrorAction Stop | Select-Object -First $CertificateMaxCount | ForEach-Object {
                @{ Subject = [string]$_.Subject; Thumbprint = [string]$_.Thumbprint; DaysLeft = [int][math]::Floor(($_.NotAfter - $now).TotalDays) } })
        }
    } catch { }

    Write-ToolkitLog -Message 'Compliance facts collected' -Level INFO -Module Endpoint
    return $raw
}

Export-ModuleMember -Function Test-ExecutableHeader, Get-ShortcutRisk, Get-FileRisk, Get-LevelRank, Get-ScanVerdict, Resolve-ScanPath,
    ConvertFrom-UsbstorKey, ConvertTo-ComplianceCheck, Get-DevicePolicyAssessment, Get-ComplianceScore, ConvertTo-ComplianceReportHtml,
    Get-RemovableDrive, Get-DriveEncryption, Invoke-RemovableMediaCheck, Invoke-DefenderScan, Update-DefenderSignatures,
    Get-UsbHistory, Get-DevicePolicyRaw, Get-ComplianceRaw
