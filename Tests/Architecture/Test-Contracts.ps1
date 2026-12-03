[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module -Name (Join-Path $projectRoot "Core/Contracts.psm1") -Force -ErrorAction Stop

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatContractTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

Assert-JatContractTest -Name "Une requête valide est créée et normalisée" -Test {
    $request = New-JatModuleCallRequest -CallerModuleId "Master.Extraction" -TargetModuleId "Extraction.LinkedIn" -Operation "Extract" -Payload @{ Url = "https://example.test/job"; Count = 2 }
    if (-not (Test-JatModuleCallRequest -Request $request)) { throw "Request validation failed." }
    if ($request.CallerModuleId -ne "Master.Extraction") { throw "CallerModuleId mismatch." }
    if ($request.Payload.Url -ne "https://example.test/job") { throw "Payload was not preserved." }
}

Assert-JatContractTest -Name "Une requête avec identifiant invalide est rejetée" -Test {
    $request = [PSCustomObject]@{
        ContractVersion = 1
        RequestId = "not-a-guid"
        CallerModuleId = "Master.Extraction"
        TargetModuleId = "Extraction.LinkedIn"
        Operation = "Extract"
        Payload = @{}
    }
    if (Test-JatModuleCallRequest -Request $request) { throw "Invalid request was accepted." }
}

Assert-JatContractTest -Name "Une réponse valide conserve le lien avec la requête" -Test {
    $requestId = [Guid]::NewGuid().ToString()
    $response = New-JatModuleCallResponse -RequestId $requestId -TargetModuleId "Extraction.LinkedIn" -Status "Success" -Data @{ Company = "Example" }
    if (-not (Test-JatModuleCallResponse -Response $response)) { throw "Response validation failed." }
    if ($response.RequestId -ne $requestId) { throw "Request correlation was lost." }
    if ($response.Data.Company -ne "Example") { throw "Response data was not preserved." }
}

Assert-JatContractTest -Name "Une réponse avec statut inconnu est rejetée" -Test {
    $response = [PSCustomObject]@{
        ContractVersion = 1
        RequestId = [Guid]::NewGuid().ToString()
        TargetModuleId = "Extraction.LinkedIn"
        Status = "Unknown"
        Data = $null
        Diagnostics = @()
    }
    if (Test-JatModuleCallResponse -Response $response) { throw "Unknown response status was accepted." }
}

Assert-JatContractTest -Name "Une réponse transmet le statut Skipped et le fallback" -Test {
    $requestId = [Guid]::NewGuid().ToString()
    $response = New-JatModuleCallResponse -RequestId $requestId -TargetModuleId "Extraction.LinkedIn" -Status "Skipped" -NeedsLegacyFallback $true
    if (-not (Test-JatModuleCallResponse -Response $response)) { throw "Skipped response validation failed." }
    if ($response.Status -ne "Skipped" -or -not $response.NeedsLegacyFallback) { throw "Skipped or fallback metadata was lost." }
}

Assert-JatContractTest -Name "Le contrat historique des résultats de module reste compatible" -Test {
    $result = New-JatModuleResult -ModuleId "Association.intervieweb" -Data @{ Matched = $true }
    if (-not (Test-JatModuleResult -Result $result)) { throw "Legacy module result contract changed." }
}

Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) {
        Write-Host (" - " + $failure)
    }
    exit 1
}
exit 0
