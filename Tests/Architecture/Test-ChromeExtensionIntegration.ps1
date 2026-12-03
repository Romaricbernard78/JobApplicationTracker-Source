[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$extensionRoot = Join-Path $sourceRoot 'ChromeExtension/ChromeExtension_JobTracker'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatChromeIntegration {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

$manifestPath = Join-Path $extensionRoot 'manifest.json'
$popupPath = Join-Path $extensionRoot 'popup.js'
$hostPath = Join-Path $extensionRoot 'NativeMessagingHost.cs'
$installerPath = Join-Path $extensionRoot 'Install-NativeMessagingHost.ps1'
$pipeModulePath = Join-Path $sourceRoot 'Modules/Communication/Chrome/Chrome.psm1'

$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$popup = Get-Content -LiteralPath $popupPath -Raw
$nativeHost = Get-Content -LiteralPath $hostPath -Raw
$installer = Get-Content -LiteralPath $installerPath -Raw
$pipeModule = Get-Content -LiteralPath $pipeModulePath -Raw

Assert-JatChromeIntegration 'Manifest declares Manifest V3 and Native Messaging permission' {
    if ($manifest.manifest_version -ne 3) { throw 'Expected manifest_version 3.' }
    if ($manifest.permissions -notcontains 'nativeMessaging') { throw 'nativeMessaging permission is missing.' }
}

Assert-JatChromeIntegration 'Extension and installer use the same Native Messaging host name' {
    if ($popup -notmatch "NATIVE_HOST\s*=\s*'com\.jobapplicationtracker\.bridge'") {
        throw 'popup.js host name is missing or unexpected.'
    }
    if ($installer -notmatch "name\s*=\s*'com\.jobapplicationtracker\.bridge'") {
        throw 'Installer host name is missing or unexpected.'
    }
}

Assert-JatChromeIntegration 'Extension sends the capture action and downloaded file path' {
    if ($popup -notmatch 'sendNativeMessage\s*\(' -or
        $popup -notmatch "action:\s*'capture'" -or
        $popup -notmatch 'path:\s*filePath') {
        throw 'Expected Native Messaging capture payload { action: capture, path: filePath }.'
    }
}

Assert-JatChromeIntegration 'Native host validates the capture action and HTML file extension' {
    if ($nativeHost -notmatch 'GetString\(requestData,\s*"action"\)\s*!=\s*"capture"') {
        throw 'Native host does not enforce the capture action.'
    }
    if ($nativeHost -notmatch 'extension\s*!=\s*"[.]htm"\s*&&\s*extension\s*!=\s*"[.]html"') {
        throw 'Native host does not restrict accepted files to HTML.'
    }
}

Assert-JatChromeIntegration 'Native host and application derive the same Named Pipe name' {
    if ($nativeHost -notmatch 'JobApplicationTracker_' -or
        $nativeHost -notmatch 'WindowsIdentity.GetCurrent\(\)\.User\.Value') {
        throw 'Native host does not derive its pipe name from the current Windows SID.'
    }
    if (-not $pipeModule.Contains("return 'JobApplicationTracker_' + (`$sid -replace '[^A-Za-z0-9]', '_')")) {
        throw 'PowerShell communication module pipe-name algorithm changed.'
    }
}

Assert-JatChromeIntegration 'Application can inspect queued Chrome capture paths without dequeuing messages' {
    if ($pipeModule -notmatch 'public static string\[\] Snapshot\(\)' -or
        $pipeModule -notmatch 'function Get-JatChromePendingCapturePaths' -or
        $pipeModule -notmatch "'Get-JatChromePendingCapturePaths'") {
        throw 'Chrome communication does not expose a non-destructive snapshot of queued capture paths.'
    }
    if ($pipeModule -notmatch '\[JatChromePipeTransport\]::Snapshot\(\)' -or
        $pipeModule -notmatch '\$request\[''action''\].*capture' -or
        $pipeModule -notmatch '\$request\[''path''\]') {
        throw 'Pending capture path extraction does not inspect queued capture messages safely.'
    }
}

Assert-JatChromeIntegration 'Chrome ingress can be frozen before queued captures are inspected at shutdown' {
    if ($pipeModule -notmatch 'public static void BeginShutdown\(\)' -or
        $pipeModule -notmatch 'function Stop-JatChromeReception' -or
        $pipeModule -notmatch 'Accepting = false' -or
        $pipeModule -notmatch 'status\\":\\"shutting_down') {
        throw 'Chrome communication does not provide a synchronized shutdown gate for new capture requests.'
    }
}

Assert-JatChromeIntegration 'Native host forwards capture JSON to the application pipe and returns its acknowledgement' {
    if ($nativeHost -notmatch 'request\["action"\]\s*=\s*"capture"' -or
        $nativeHost -notmatch 'request\["path"\]\s*=\s*capturePath' -or
        $nativeHost -notmatch 'WriteMessage\(output,\s*parsed\)') {
        throw 'Native host request/response forwarding contract is incomplete.'
    }
    if ($pipeModule -notmatch 'PipeOptions\.CurrentUserOnly' -or
        $pipeModule -notmatch '\\"status\\":\\"queued\\"') {
        throw 'Application pipe security or queued acknowledgement contract changed.'
    }
}

Assert-JatChromeIntegration 'Installer binds the generated Native Messaging manifest to the installed extension ID' {
    if ($installer -notmatch 'allowed_origins\s*=\s*@\("chrome-extension://\$ExtensionId/"\)' -or
        $installer -notmatch 'NativeMessagingHosts\\com\.jobapplicationtracker\.bridge') {
        throw 'Installer does not register the extension origin and Chrome host manifest.'
    }
}

Assert-JatChromeIntegration 'Named-pipe runtime queues, snapshots and freezes capture ingress safely' {
    $chromeModulePath = Join-Path $sourceRoot 'Modules/Communication/Chrome/Chrome.psm1'
    Import-Module -Name $chromeModulePath -Force -ErrorAction Stop

    $pipeName = 'JAT_Integration_' + [guid]::NewGuid().ToString('N')
    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('JatChromeRuntime_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    $capturePath = Join-Path $tempRoot 'capture.htm'
    [System.IO.File]::WriteAllText($capturePath, '<html>capture fixture</html>')
    $serviceStarted = $false

    try {
        Start-JatService -Context @{ PipeName = $pipeName } | Out-Null
        $serviceStarted = $true

        $firstMessage = @{ action = 'capture'; path = $capturePath } | ConvertTo-Json -Compress
        $firstResponse = $null
        for ($attempt = 0; $attempt -lt 30 -and $null -eq $firstResponse; $attempt++) {
            try {
                $firstResponse = [JatChromePipeTransport]::Send($pipeName, $firstMessage, 500)
            }
            catch {
                Start-Sleep -Milliseconds 100
            }
        }
        if ($firstResponse -notmatch '"status":"queued"') {
            throw "First capture was not acknowledged as queued: $firstResponse"
        }

        $pendingPaths = @(Get-JatChromePendingCapturePaths)
        $expectedPath = [System.IO.Path]::GetFullPath($capturePath)
        if ($pendingPaths.Count -ne 1 -or $pendingPaths[0] -ne $expectedPath) {
            throw 'Pending Chrome capture path snapshot is incomplete or incorrect.'
        }

        Stop-JatChromeReception
        $secondMessage = @{ action = 'capture'; path = $capturePath } | ConvertTo-Json -Compress
        $secondResponse = [JatChromePipeTransport]::Send($pipeName, $secondMessage, 3000)
        if ($secondResponse -notmatch '"status":"shutting_down"') {
            throw "Chrome ingress accepted a new capture during shutdown: $secondResponse"
        }

        $pendingAfterShutdown = @(Get-JatChromePendingCapturePaths)
        if ($pendingAfterShutdown.Count -ne 1 -or $pendingAfterShutdown[0] -ne $expectedPath) {
            throw 'Shutdown gate changed or discarded an already queued capture.'
        }

        $request = Receive-JatChromeRequest
        if ($null -eq $request -or $request.action -ne 'capture' -or $request.path -ne $expectedPath) {
            throw 'The queued capture could not be received after ingress was frozen.'
        }
    }
    finally {
        if ($serviceStarted) {
            Stop-JatService | Out-Null
        }
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
