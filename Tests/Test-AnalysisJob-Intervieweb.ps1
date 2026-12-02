Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot
$analysisJobPath = Join-Path $projectRoot "Core\AnalysisJob.psm1"

if (-not (Test-Path -LiteralPath $analysisJobPath -PathType Leaf)) {
    throw "AnalysisJob.psm1 not found: $analysisJobPath"
}

# --------------------------------------------------
# Test helpers
# --------------------------------------------------

$script:Passed = 0
$script:Failed = 0

function Assert-Test {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Condition,

        [string]$Details = ""
    )

    if ($Condition) {
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:Failed++
        Write-Host "[FAIL] $Name $Details" -ForegroundColor Red
    }
}

# --------------------------------------------------
# HTML fixtures
# --------------------------------------------------

$linkedinHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-extraction-hint" content="linkedin">
    <meta name="jat-association-hint" content="external-source">
    <meta name="jat-partner-source" content="intervieweb">
    <title>Test integration LinkedIn</title>
</head>
<body>
    <h1>Administrateur systèmes H/F</h1>
    <a href="https://inrecruitingfr.intervieweb.it/reel/jobs/123456/en">
        Voir l'annonce
    </a>
</body>
</html>
'@

$externalHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta name="jat-source-url"
          content="https://inrecruitingfr.intervieweb.it/reel/jobs/123456/fr">
    <title>Test annonce REEL</title>
</head>
<body>
    <h1>Administrateur systèmes H/F</h1>
</body>
</html>
'@

# --------------------------------------------------
# Test execution
# --------------------------------------------------

Write-Host "`n=== AnalysisJob / Intervieweb integration test ===" -ForegroundColor Cyan

try {

    Write-Host "[INFO] Loading AnalysisJob..." -ForegroundColor Gray

    Import-Module $analysisJobPath -Force -ErrorAction Stop

    Assert-Test `
        -Name "AnalysisJob module loaded" `
        -Condition ($null -ne (Get-Command Invoke-JatAnalysisJob -ErrorAction SilentlyContinue))

    Write-Host "[INFO] Starting complete analysis..." -ForegroundColor Gray

    $result = Invoke-JatAnalysisJob `
        -Html $linkedinHtml `
        -SourceUrl "https://www.linkedin.com/jobs/view/123456/" `
        -ExternalHtml $externalHtml `
        -ExternalSourceUrl "https://inrecruitingfr.intervieweb.it/reel/jobs/123456/fr" `
        -ProjectRoot $projectRoot

    Assert-Test `
        -Name "AnalysisJob returned a result" `
        -Condition ($null -ne $result)

    if ($null -ne $result) {

        Assert-Test `
            -Name "AnalysisJob completed without an execution error" `
            -Condition ([string]::IsNullOrWhiteSpace([string]$result.Error)) `
            -Details $result.Error

        Assert-Test `
            -Name "Engine reports successful execution" `
            -Condition ($result.Success -eq $true)

        Assert-Test `
            -Name "Runspace was released" `
            -Condition ($result.RunspaceReleased -eq $true)

        $moduleResults = @($result.Results)

        Assert-Test `
            -Name "Three module results were returned" `
            -Condition ($moduleResults.Count -eq 3)

        $linkedinResult = $moduleResults |
            Where-Object { $_.ModuleId -eq "Extraction.LinkedIn" } |
            Select-Object -First 1

        $externalResult = $moduleResults |
            Where-Object { $_.ModuleId -eq "Association.ExternalSource" } |
            Select-Object -First 1

        $interviewebResult = $moduleResults |
            Where-Object { $_.ModuleId -eq "Association.intervieweb" } |
            Select-Object -First 1

        Assert-Test `
            -Name "LinkedIn result is present" `
            -Condition ($null -ne $linkedinResult)

        Assert-Test `
            -Name "ExternalSource result is present" `
            -Condition ($null -ne $externalResult)

        Assert-Test `
            -Name "Intervieweb result is present" `
            -Condition ($null -ne $interviewebResult)

        if ($null -ne $linkedinResult -and
            $null -ne $externalResult -and
            $null -ne $interviewebResult) {

            Assert-Test `
                -Name "Modules executed in the expected order" `
                -Condition (
                    $moduleResults[0].ModuleId -eq "Extraction.LinkedIn" -and
                    $moduleResults[1].ModuleId -eq "Association.ExternalSource" -and
                    $moduleResults[2].ModuleId -eq "Association.intervieweb"
                )

            Assert-Test `
                -Name "ExternalSource confirms the explicit REEL association" `
                -Condition (
                    $externalResult.Data.Decision -eq "ExplicitExternalMatch"
                )

            Assert-Test `
                -Name "Intervieweb identifies the REEL tenant" `
                -Condition (
                    $interviewebResult.Data.Tenant -eq "reel"
                )

            Assert-Test `
                -Name "Intervieweb does not request legacy fallback" `
                -Condition (
                    $interviewebResult.NeedsLegacyFallback -eq $false
                )

            Assert-Test `
                -Name "ExternalSource does not request legacy fallback" `
                -Condition (
                    $externalResult.NeedsLegacyFallback -eq $false
                )

            Assert-Test `
                -Name "LinkedIn requests legacy fallback during migration" `
                -Condition (
                    $linkedinResult.NeedsLegacyFallback -eq $true
                )
        }

        Assert-Test `
            -Name "AnalysisJob requests legacy fallback" `
            -Condition ($result.RequiresLegacyFallback -eq $true)

        Assert-Test `
            -Name "No persistence was executed" `
            -Condition ($result.Persisted -eq $false)
    }
}
catch {
    $script:Failed++

    Write-Host "[FAIL] Unexpected execution error" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
}

finally {

    Remove-Module AnalysisJob -Force -ErrorAction SilentlyContinue
    Remove-Module Engine -Force -ErrorAction SilentlyContinue
    Remove-Module ModulePlanner -Force -ErrorAction SilentlyContinue
    Remove-Module ModuleManager -Force -ErrorAction SilentlyContinue
    Remove-Module Contracts -Force -ErrorAction SilentlyContinue
}

# --------------------------------------------------
# Summary
# --------------------------------------------------

Write-Host "`n=== Test summary ===" -ForegroundColor Cyan
Write-Host "Passed : $script:Passed" -ForegroundColor Green
Write-Host "Failed : $script:Failed" -ForegroundColor Red
Write-Host "Total  : $($script:Passed + $script:Failed)"

if ($script:Failed -gt 0) {
    Write-Host "`nAnalysisJob integration tests failed." -ForegroundColor Red
    exit 1
}

Write-Host "`nAll AnalysisJob integration tests passed." -ForegroundColor Green
exit 0