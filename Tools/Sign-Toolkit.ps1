<#
.SYNOPSIS
    Signs (or checks the signature of) every script of the toolkit with an Authenticode code-signing certificate.

.DESCRIPTION
    Why: with the execution policy AllSigned, Windows only runs scripts signed by a publisher it trusts. A signature
    also proves the file was not changed after signing.

    Sign with a certificate from your store:   .\Tools\Sign-Toolkit.ps1 -Thumbprint <thumbprint>
    Make a self-signed certificate (lab only): .\Tools\Sign-Toolkit.ps1 -NewSelfSigned
    Check signatures (exit code 1 if any file is not Valid): .\Tools\Sign-Toolkit.ps1 -Verify

    A self-signed certificate is NOT trusted by other PCs. For production use a certificate from your internal CA
    (AD CS) and publish its root through Group Policy. This script never adds anything to the Trusted Publishers or
    Trusted Root stores: that is a trust decision for the administrator.

    Files: *.ps1, *.psm1 and *.psd1 under the toolkit folder (not .git). Signing rewrites the file: commit first.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Thumbprint,
    [switch]$NewSelfSigned,
    [switch]$Verify,
    [string]$TimestampServer
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Path $PSScriptRoot -Parent

$files = @(Get-ChildItem -Path $root -Recurse -File -Include *.ps1, *.psm1, *.psd1 | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })

if ($Verify) {
    $bad = 0
    foreach ($f in $files) {
        $sig = Get-AuthenticodeSignature -FilePath $f.FullName
        if ($sig.Status -ne 'Valid') { $bad++ }
        '{0,-14} {1}' -f $sig.Status, $f.FullName.Substring($root.Length + 1)
    }
    Write-Host ("{0} file(s) checked, {1} not Valid." -f $files.Count, $bad)
    if ($bad -gt 0) { exit 1 }
    return
}

if ($NewSelfSigned) {
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Enterprise Admin Toolkit (self-signed, lab)' -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(2)
    Write-Host "Certificate created. Thumbprint: $($cert.Thumbprint)"
    Write-Host 'It is not trusted yet. To trust it on THIS lab PC only, an administrator imports the public certificate into Trusted Publishers and Trusted Root.'
    if (-not $Thumbprint) { $Thumbprint = $cert.Thumbprint }
    else { return }
}

if (-not $Thumbprint) { throw 'Give -Thumbprint <thumbprint> (or -NewSelfSigned for a lab certificate).' }
$cert = Get-ChildItem -Path Cert:\CurrentUser\My, Cert:\LocalMachine\My -CodeSigningCert -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $Thumbprint } | Select-Object -First 1
if ($null -eq $cert) { throw "No code-signing certificate with thumbprint $Thumbprint was found (the private key must be present)." }

$signed = 0
foreach ($f in $files) {
    if (-not $PSCmdlet.ShouldProcess($f.FullName, 'Sign')) { continue }
    $params = @{ FilePath = $f.FullName; Certificate = $cert }
    if ($TimestampServer) { $params['TimestampServer'] = $TimestampServer }
    $result = Set-AuthenticodeSignature @params
    if ($result.Status -in 'Valid', 'UnknownError') { $signed++ }
    '{0,-14} {1}' -f $result.Status, $f.FullName.Substring($root.Length + 1)
}
Write-Host "$signed file(s) signed with $($cert.Subject). 'UnknownError' on a self-signed certificate means signed but not trusted yet."
