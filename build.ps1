$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $options = @('/nologo','/platform:x64','/r:System.Net.Http.dll','/r:System.Web.Extensions.dll','/r:System.Security.dll')
    New-Item -ItemType Directory -Force work,outputs | Out-Null
    & $compiler @options /main:Checks /out:work\Checks.exe src\Relay.cs tests\Checks.cs
    if ($LASTEXITCODE) { throw 'Test compilation failed.' }
    & .\work\Checks.exe
    if ($LASTEXITCODE) { throw 'Offline checks failed.' }
    & $compiler @options /target:winexe /out:outputs\Relay.exe src\Relay.cs
    if ($LASTEXITCODE) { throw 'Relay compilation failed. Quit Relay before rebuilding.' }
    Copy-Item src\Relay.cs outputs\Relay.cs
    Copy-Item README.md outputs\Setup.md
    Compress-Archive -Path outputs\Relay.exe,outputs\Relay.cs,outputs\Setup.md -DestinationPath outputs\Relay-Windows.zip -Force
} finally {
    Pop-Location
}
