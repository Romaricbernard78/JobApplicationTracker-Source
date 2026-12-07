[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:RegisteredCommand = $null
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatHttpServiceTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name + ' : ' + $_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module = $null
try {
    $module = Import-Module -Name (Join-Path $sourceRoot 'Modules/Communication/Http/Http.psm1') -Force -PassThru -ErrorAction Stop
    $start = $module.ExportedCommands['Start-JatService']
    $stop = $module.ExportedCommands['Stop-JatService']
    $commandReference = [ref]$script:RegisteredCommand
    $executor = {
        param($Uri,$Method,$TimeoutSec,$Headers)
        $script:Calls.Add([PSCustomObject]@{Uri=$Uri;Method=$Method;TimeoutSec=$TimeoutSec;Headers=$Headers})
        return [PSCustomObject]@{data='ok'}
    }
    $startResult = & $start -Context @{
        AllowedHosts = @('api.jenesuispasuncv.fr')
        HttpRequestExecutor = $executor
        OnHttpReady = { param($RequestCommand) $commandReference.Value = $RequestCommand }.GetNewClosure()
    }

    Assert-JatHttpServiceTest -Name 'HTTP service starts and registers its Engine command' -Test {
        if ($startResult.Status -ne 'Started' -or $null -eq $script:RegisteredCommand -or $script:RegisteredCommand.Name -ne 'Invoke-JatHttpRequest') {
            throw 'The service did not register its request command.'
        }
    }

    $response = & $script:RegisteredCommand -Uri 'https://api.jenesuispasuncv.fr/api/odas/public/recruitment/123' -Method Get -TimeoutSec 15 -Headers @{Accept='application/json'}
    Assert-JatHttpServiceTest -Name 'Allowlisted HTTPS GET requests are delegated with their bounded parameters' -Test {
        if ($response.data -ne 'ok' -or $script:Calls.Count -ne 1) { throw 'The valid request did not reach the executor.' }
        if ($script:Calls[0].Method -ne 'Get' -or $script:Calls[0].TimeoutSec -ne 15 -or $script:Calls[0].Headers.Accept -ne 'application/json') {
            throw 'The HTTP request parameters were not preserved.'
        }
    }

    $before = $script:Calls.Count
    foreach ($invalidUrl in @(
        'http://api.jenesuispasuncv.fr/api/test',
        'https://api.jenesuispasuncv.fr:8443/api/test',
        'https://example.com/api/test',
        'https://user@api.jenesuispasuncv.fr/api/test',
        'https://api.jenesuispasuncv.fr/api/test#fragment'
    )) {
        $rejected = $false
        try { $null = & $script:RegisteredCommand -Uri $invalidUrl } catch { $rejected = $true }
        if (-not $rejected) { throw "Unsafe URL was not rejected: $invalidUrl" }
    }
    Assert-JatHttpServiceTest -Name 'Non-HTTPS, non-standard port, non-allowlisted, user-info and fragment URLs are rejected before transport' -Test {
        if ($script:Calls.Count -ne $before) { throw 'A rejected URL reached the HTTP executor.' }
    }

    $rejectedTimeout = $false
    try { $null = & $script:RegisteredCommand -Uri 'https://api.jenesuispasuncv.fr/api/test' -TimeoutSec 90 } catch { $rejectedTimeout = $true }
    Assert-JatHttpServiceTest -Name 'Request timeout is bounded to 1..30 seconds' -Test {
        if (-not $rejectedTimeout -or $script:Calls.Count -ne $before) { throw 'An out-of-range timeout was not rejected.' }
    }

    $stopResult = & $stop -Context @{
        OnHttpStopped = { $commandReference.Value = $null }.GetNewClosure()
    }
    Assert-JatHttpServiceTest -Name 'HTTP service shutdown unregisters the Engine command' -Test {
        if ($stopResult.Status -ne 'Stopped' -or $null -ne $script:RegisteredCommand) { throw 'The HTTP command remained registered after shutdown.' }
    }
}
finally {
    if ($null -ne $module) { Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach ($failure in $script:Failures) { Write-Host $failure }; exit 1 }
exit 0
