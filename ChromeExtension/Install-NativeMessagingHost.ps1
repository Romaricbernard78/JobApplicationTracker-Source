param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-p]{32}$')]
    [string]$ExtensionId,
    [string]$InstallDirectory = "$env:LOCALAPPDATA\JobApplicationTracker\NativeHost",
    [string]$ApplicationScript = 'D:\programation\JobApplicationTracker\SuiviCandidatures.ps1',
    [string]$DownloadDirectory = 'D:\Users\romna\Downloads\JobApplicationTracker'
)
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'NativeMessagingHost.cs'
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Native host source not found: $source" }
if (-not (Test-Path -LiteralPath $ApplicationScript -PathType Leaf)) { throw "JobApplicationTracker script not found: $ApplicationScript. Pass -ApplicationScript with its actual path." }
New-Item -ItemType Directory -Path $InstallDirectory -Force | Out-Null
$installedSource = Join-Path $InstallDirectory 'NativeMessagingHost.cs'
Copy-Item -LiteralPath $source -Destination $installedSource -Force
# Keep the compiler and framework reference assemblies from the SAME .NET Framework
# architecture. Mixing Framework and Framework64 can import System.Web.Extensions twice.
$frameworkRoots = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319')
)
$frameworkRoot = $frameworkRoots | Where-Object {
    (Test-Path -LiteralPath (Join-Path $_ 'csc.exe')) -and
    (Test-Path -LiteralPath (Join-Path $_ 'System.Web.Extensions.dll'))
} | Select-Object -First 1
if (-not $frameworkRoot) {
    throw 'The .NET Framework C# compiler and System.Web.Extensions.dll were not found in a matching Framework directory.'
}
$csc = Join-Path $frameworkRoot 'csc.exe'
$reference = Join-Path $frameworkRoot 'System.Web.Extensions.dll'
$exe = Join-Path $InstallDirectory 'JobApplicationTracker.NativeHost.exe'
$compilerArgs = @(
    '/nologo',
    '/target:exe',
    '/platform:anycpu',
    "/out:$exe",
    "/reference:$reference",
    $installedSource
)
& $csc @compilerArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exe)) { throw 'Native Messaging Host compilation failed.' }
$config = [ordered]@{
    applicationScript = [IO.Path]::GetFullPath($ApplicationScript)
    downloadRoot = [IO.Path]::GetFullPath($DownloadDirectory)
    pwshPath = (Get-Command pwsh.exe -ErrorAction Stop).Source
}
$config | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $InstallDirectory 'host-config.json') -Encoding utf8
$manifestPath = Join-Path $InstallDirectory 'com.jobapplicationtracker.bridge.json'
$manifest = [ordered]@{
    name = 'com.jobapplicationtracker.bridge'
    description = 'JobApplicationTracker local PowerShell bridge'
    path = $exe
    type = 'stdio'
    allowed_origins = @("chrome-extension://$ExtensionId/")
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding utf8
$registryPath = 'HKCU:\Software\Google\Chrome\NativeMessagingHosts\com.jobapplicationtracker.bridge'
New-Item -Path $registryPath -Force | Out-Null
Set-Item -Path $registryPath -Value $manifestPath
Write-Host 'Native Messaging Host installed.' -ForegroundColor Green
Write-Host "Extension ID : $ExtensionId"
Write-Host "Host manifest: $manifestPath"
Write-Host "Application  : $ApplicationScript"
Write-Host 'Restart Chrome completely, then test the extension.'
