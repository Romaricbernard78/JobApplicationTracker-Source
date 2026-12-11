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
$applicationPath = Join-Path $sourceRoot 'SuiviCandidatures.ps1'

$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$popup = Get-Content -LiteralPath $popupPath -Raw
$nativeHost = Get-Content -LiteralPath $hostPath -Raw
$installer = Get-Content -LiteralPath $installerPath -Raw
$pipeModule = Get-Content -LiteralPath $pipeModulePath -Raw
$application = Get-Content -LiteralPath $applicationPath -Raw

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

Assert-JatChromeIntegration 'Extension sanitizes the original source URL before writing capture metadata' {
    if ($popup -notmatch 'url:\s*sanitizeUrl\(location\.href\)') {
        throw 'The original browser URL is stored without passing through sanitizeUrl.'
    }
    if ($popup -notmatch 'function removeSensitiveParameters\(' -or
        -not $popup.Contains('access_token') -or
        -not $popup.Contains('oauth_token') -or
        -not $popup.Contains('oauth_verifier') -or
        -not $popup.Contains('|code|') -or
        -not $popup.Contains('client[_-]?secret') -or
        -not $popup.Contains('session(?:_?id)?') -or
        -not $popup.Contains('const queryIndex = hashContent.indexOf')) {
        throw 'Sensitive query/fragment parameter filtering is incomplete.'
    }
    if ($popup -notmatch "url\.username\s*=\s*''" -or
        $popup -notmatch "url\.password\s*=\s*''") {
        throw 'URL userinfo credentials are not removed.'
    }
    if ($popup -notmatch 'function escapeHtmlAttribute\(' -or
        $popup -notmatch 'escapeHtmlAttribute\(data\.url\)') {
        throw 'Capture metadata URL is not safely HTML-attribute encoded.'
    }
    if ($application -notmatch "Get-MetaByName -Html \`$Html -Name 'jat-captured-at'") {
        throw 'The application no longer reads the capture timestamp metadata.'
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

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
