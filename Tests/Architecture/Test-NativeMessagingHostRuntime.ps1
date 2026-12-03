[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) {
    throw 'Native Messaging Host runtime tests require Windows.'
}

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$hostSource = Join-Path $projectRoot 'ChromeExtension/ChromeExtension_JobTracker/NativeMessagingHost.cs'
$frameworkRoots = @(
    (Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319'),
    (Join-Path $env:WINDIR 'Microsoft.NET/Framework/v4.0.30319')
)
$cscPath = $null
$extensionsAssembly = $null
foreach ($root in $frameworkRoots) {
    $candidateCompiler = Join-Path $root 'csc.exe'
    $candidateAssembly = Join-Path $root 'System.Web.Extensions.dll'
    if ((Test-Path -LiteralPath $candidateCompiler -PathType Leaf) -and
        (Test-Path -LiteralPath $candidateAssembly -PathType Leaf)) {
        $cscPath = $candidateCompiler
        $extensionsAssembly = $candidateAssembly
        break
    }
}
if (-not $cscPath) {
    throw 'The .NET Framework C# compiler and System.Web.Extensions.dll are required for Native Messaging Host runtime tests.'
}

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('JatNativeHostRuntime_' + [guid]::NewGuid().ToString('N'))
$downloadRoot = Join-Path $testRoot 'downloads/JobApplicationTracker'
New-Item -ItemType Directory -Path $downloadRoot -Force | Out-Null
$hostExe = Join-Path $testRoot 'NativeMessagingHost.exe'
$state = [PSCustomObject]@{ ServerProcess = $null }
$hostConfig = Join-Path $testRoot 'host-config.json'
$dummyApplication = Join-Path $testRoot 'SuiviCandidatures.ps1'
$pwshPath = (Get-Process -Id $PID).Path
[System.IO.File]::WriteAllText($dummyApplication, '# test application')
[PSCustomObject]@{
    downloadRoot = $downloadRoot
    applicationScript = $dummyApplication
    pwshPath = $pwshPath
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $hostConfig -Encoding UTF8

$compileOutput = & $cscPath /nologo /target:exe "/out:$hostExe" "/reference:$extensionsAssembly" $hostSource 2>&1
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $hostExe -PathType Leaf)) {
    throw "NativeMessagingHost.cs compilation failed: $($compileOutput -join [Environment]::NewLine)"
}

function ConvertTo-NativeMessagingInputFile {
    param([string]$Path, [string]$Action, [string]$OutputPath)

    $json = @{ action = $Action; path = $Path } | ConvertTo-Json -Compress
    $payload = [System.Text.Encoding]::UTF8.GetBytes($json)
    $length = [BitConverter]::GetBytes([int]$payload.Length)
    $bytes = [byte[]]::new(4 + $payload.Length)
    [Array]::Copy($length, 0, $bytes, 0, 4)
    [Array]::Copy($payload, 0, $bytes, 4, $payload.Length)
    [System.IO.File]::WriteAllBytes($OutputPath, $bytes)
}

function Read-NativeMessagingOutputFile {
    param([string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 4) { throw 'Native Messaging output did not contain a four-byte length prefix.' }
    $length = [BitConverter]::ToInt32($bytes, 0)
    if ($length -lt 1 -or $bytes.Length -ne (4 + $length)) {
        throw 'Native Messaging output length prefix did not match the payload size.'
    }
    return [System.Text.Encoding]::UTF8.GetString($bytes, 4, $length) | ConvertFrom-Json
}

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
function Assert-JatNativeHost {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        $script:failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

try {
    Assert-JatNativeHost 'Native Messaging Host compiles against the installed .NET Framework' {
        if (-not (Test-Path -LiteralPath $hostExe -PathType Leaf)) {
            throw 'Native Messaging Host executable was not produced.'
        }
    }

    Assert-JatNativeHost 'Host accepts a valid framed request and forwards it to the per-user pipe' {
        $capturePath = Join-Path $downloadRoot 'valid-capture.htm'
        [System.IO.File]::WriteAllText($capturePath, '<html>valid capture</html>')

        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $pipeName = 'JobApplicationTracker_'
        foreach ($character in $sid.ToCharArray()) {
            if ([char]::IsLetterOrDigit($character)) {
                $pipeName += [string]$character
            } else {
                $pipeName += '_'
            }
        }

        $readyPath = Join-Path $testRoot 'pipe-ready.txt'
        $receivedPath = Join-Path $testRoot 'pipe-message.json'
        $serverScript = Join-Path $testRoot 'PipeServer.ps1'
        $serverContent = @'
param([string]$PipeName, [string]$ReadyPath, [string]$ReceivedPath)
$pipe = [System.IO.Pipes.NamedPipeServerStream]::new($PipeName, [System.IO.Pipes.PipeDirection]::InOut, 1)
try {
    [System.IO.File]::WriteAllText($ReadyPath, 'ready')
    $pipe.WaitForConnection()
    $reader = [System.IO.StreamReader]::new($pipe, [System.Text.Encoding]::UTF8, $false, 1024, $true)
    $writer = [System.IO.StreamWriter]::new($pipe, [System.Text.UTF8Encoding]::new($false), 1024, $true)
    $message = $reader.ReadLine()
    [System.IO.File]::WriteAllText($ReceivedPath, $message)
    $writer.WriteLine('{"status":"queued"}')
    $writer.Flush()
}
finally {
    $pipe.Dispose()
}
'@
        [System.IO.File]::WriteAllText($serverScript, $serverContent)

        $serverArguments = '-NoLogo -NoProfile -File "{0}" "{1}" "{2}" "{3}"' -f $serverScript, $pipeName, $readyPath, $receivedPath
        $state.ServerProcess = Start-Process -FilePath $pwshPath -ArgumentList $serverArguments -WindowStyle Hidden -PassThru
        $readyDeadline = (Get-Date).AddSeconds(10)
        while (-not (Test-Path -LiteralPath $readyPath) -and (Get-Date) -lt $readyDeadline) {
            if ($state.ServerProcess.HasExited) { throw 'Named-pipe test server exited before becoming ready.' }
            Start-Sleep -Milliseconds 100
        }
        if (-not (Test-Path -LiteralPath $readyPath)) { throw 'Named-pipe test server did not become ready.' }

        $inputPath = Join-Path $testRoot 'valid-input.bin'
        $outputPath = Join-Path $testRoot 'valid-output.bin'
        $errorPath = Join-Path $testRoot 'valid-error.txt'
        ConvertTo-NativeMessagingInputFile -Path $capturePath -Action 'capture' -OutputPath $inputPath

        $hostProcess = Start-Process -FilePath $hostExe -WorkingDirectory $testRoot -RedirectStandardInput $inputPath -RedirectStandardOutput $outputPath -RedirectStandardError $errorPath -NoNewWindow -PassThru
        if (-not $hostProcess.WaitForExit(20000)) {
            Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue
            throw 'Native Messaging Host timed out while forwarding a valid capture.'
        }
        if (-not $state.ServerProcess.WaitForExit(10000)) {
            throw 'Named-pipe test server did not exit after the Native Messaging request.'
        }

        if ($hostProcess.ExitCode -ne 0) {
            $errorText = if (Test-Path -LiteralPath $errorPath) { Get-Content -LiteralPath $errorPath -Raw } else { '' }
            throw "Native Messaging Host returned exit code $($hostProcess.ExitCode): $errorText"
        }

        $response = Read-NativeMessagingOutputFile -Path $outputPath
        $received = Get-Content -LiteralPath $receivedPath -Raw | ConvertFrom-Json
        if ($response.status -ne 'queued' -or
            $received.action -ne 'capture' -or
            [System.IO.Path]::GetFullPath($received.path) -ne [System.IO.Path]::GetFullPath($capturePath)) {
            throw 'Native Messaging response or forwarded pipe request was incorrect.'
        }
    }

    Assert-JatNativeHost 'Host rejects capture files outside the authorized download root' {
        $outsidePath = Join-Path $testRoot 'outside.htm'
        [System.IO.File]::WriteAllText($outsidePath, '<html>outside</html>')
        $inputPath = Join-Path $testRoot 'invalid-input.bin'
        $outputPath = Join-Path $testRoot 'invalid-output.bin'
        $errorPath = Join-Path $testRoot 'invalid-error.txt'
        ConvertTo-NativeMessagingInputFile -Path $outsidePath -Action 'capture' -OutputPath $inputPath

        $hostProcess = Start-Process -FilePath $hostExe -WorkingDirectory $testRoot -RedirectStandardInput $inputPath -RedirectStandardOutput $outputPath -RedirectStandardError $errorPath -NoNewWindow -PassThru
        if (-not $hostProcess.WaitForExit(5000)) {
            Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue
            throw 'Native Messaging Host timed out while rejecting an invalid capture path.'
        }
        $response = Read-NativeMessagingOutputFile -Path $outputPath
        if ($hostProcess.ExitCode -eq 0 -or
            $response.status -ne 'error' -or
            $response.message -notmatch 'outside the authorized') {
            throw 'Native Messaging Host accepted a path outside the configured download root.'
        }
    }
}
finally {
    if ($null -ne $state.ServerProcess -and -not $state.ServerProcess.HasExited) {
        try { Stop-Process -Id $state.ServerProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
    }

    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure }
    exit 1
}
exit 0
