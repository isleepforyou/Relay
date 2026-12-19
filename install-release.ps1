# Run from this checkout on the Windows computer that already has Relay configured.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^v[0-9]+\.[0-9]+\.[0-9]+$')][string]$Tag)
$ErrorActionPreference = 'Stop'
$base = Join-Path $env:LOCALAPPDATA 'Programs\Relay'
$exe = Join-Path $base 'Relay.exe'
$settings = Join-Path $env:LOCALAPPDATA 'RelayDictation\settings.bin'
if (!(Test-Path $exe) -or !(Test-Path $settings)) { throw 'Existing Relay installation and settings required.' }
$before = (Get-FileHash $settings).Hash
$stage = Join-Path $PSScriptRoot "work\release-$Tag"
New-Item -ItemType Directory -Force $stage | Out-Null
$repo = 'https://api.github.com/repos/isleepforyou/Relay'
function Get-RelayAssets {
    $auth = "protocol=https`nhost=github.com`npath=isleepforyou/Relay.git`n`n" | git -c credential.interactive=false credential fill
    if ($LASTEXITCODE) { throw 'GitHub sign-in required.' }
    $token = ($auth | Where-Object { $_.StartsWith('password=') }).Substring(9)
    $headers = @{Authorization="Bearer $token"; Accept='application/vnd.github+json'}
    $release = Invoke-RestMethod "$repo/releases/latest" -Headers $headers
    if ($release.tag_name -cne $Tag -or $release.draft -or $release.prerelease) { throw 'Expected tag is not the latest stable release.' }
    $headers.Accept = 'application/octet-stream'
    foreach ($name in 'Relay.exe','Relay.exe.sig','SHA256SUMS.txt') {
        $asset = $release.assets | Where-Object name -ceq $name
        if (!$asset -or $asset.id -notmatch '^\d+$') { throw "Missing asset $name" }
        Invoke-WebRequest "$repo/releases/assets/$($asset.id)" -Headers $headers -OutFile (Join-Path $stage $name)
    }
}
Get-RelayAssets
$source = Join-Path $stage 'Relay.exe'
$hash = (Get-FileHash $source).Hash
if ((Get-Content (Join-Path $stage 'SHA256SUMS.txt')) -notcontains "$hash  Relay.exe") { throw 'Checksum mismatch.' }
$verifier = [Security.Cryptography.ECDsa]::Create()
try {
    $key = [Convert]::FromBase64String((Get-Content (Join-Path $PSScriptRoot 'mac/update-public.der.b64') -Raw))
    $read = 0
    $verifier.ImportSubjectPublicKeyInfo($key,[ref]$read)
    $sig = [IO.File]::ReadAllBytes("$source.sig")
    if (!$verifier.VerifyData([IO.File]::ReadAllBytes($source),$sig,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.DSASignatureFormat]::Rfc3279DerSequence)) {
        throw 'Invalid Relay signature. Installation stopped.'
    }
} finally { $verifier.Dispose() }
if (!('RelayWindow' -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class RelayWindow {
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls,string title);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out int id);
    [DllImport("user32")] static extern IntPtr SendMessageTimeout(IntPtr h,uint msg,IntPtr w,IntPtr l,uint flags,uint timeout,out IntPtr result);
    public static int Ask(int pid,uint message) {
        IntPtr h=FindWindow(null,"Relay | Bilingual dictation"), result;
        int owner;
        if(h==IntPtr.Zero || GetWindowThreadProcessId(h,out owner)==0 || owner!=pid) return 0;
        if(SendMessageTimeout(h,message,IntPtr.Zero,IntPtr.Zero,2,2000,out result)==IntPtr.Zero)return 0;
        return result.ToInt32();
    }
}
"@
}
function Stop-IdleRelay($process) {
    if ([RelayWindow]::Ask($process.Id,0x8051) -ne 1 -or [RelayWindow]::Ask($process.Id,0x8052) -ne 1) {
        throw 'Relay is busy, settings are open, or this build needs a manual Quit from the tray. Update deferred.'
    }
    if (!$process.WaitForExit(6000)) { throw 'Relay is still shutting down.' }
}
$running = Get-Process Relay -ErrorAction SilentlyContinue | Where-Object Path -eq $exe
if ($running) { Stop-IdleRelay $running }
$backup = Join-Path $base "before-$Tag.exe"
$pending = Join-Path $base "incoming-$Tag.exe"
$swapped = $false
$newApp = $null
try {
    Copy-Item $source $pending -Force
    if ((Get-FileHash $pending).Hash -ne $hash) { throw 'Staged executable changed.' }
    [IO.File]::Replace($pending,$exe,$backup)
    $swapped = $true
    $newApp = Start-Process $exe -ArgumentList '--tray' -PassThru -WindowStyle Hidden
    for ($i=0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 250
        if ($newApp.HasExited) { throw 'Relay exited at startup.' }
        if ([RelayWindow]::Ask($newApp.Id,0x8051) -eq 1) { break }
    }
    if ($i -eq 40) { throw 'Relay could not confirm readiness.' }
    if ((Get-FileHash $settings).Hash -ne $before) { throw 'Settings changed during installation.' }
    if ((Get-FileHash $exe).Hash -ne $hash) { throw 'Installed hash mismatch.' }
    "Ready $Tag. Process $($newApp.Id), hotkeys registered, saved key loaded, settings unchanged."
} catch {
    if ($newApp -and !$newApp.HasExited) {
        if ([RelayWindow]::Ask($newApp.Id,0x8052) -ne 1 -or !$newApp.WaitForExit(6000)) { throw "Cannot safely stop Relay. Previous binary: $backup" }
    }
    if ($swapped) { [IO.File]::Replace($backup,$exe,$pending) }
    Start-Process $exe -ArgumentList '--tray' -WindowStyle Hidden
    throw
}
