Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot
$analysisJobPath = Join-Path $projectRoot 'Core/AnalysisJob.psm1'

Write-Host ''
Write-Host '=== AnalysisJob / Capture normalization test ===' -ForegroundColor Cyan
Write-Host ''

# --------------------------------------------------
# Assertions
# --------------------------------------------------

$script:passed = 0
$script:failed = 0

function Assert-JatTest {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Condition
    )

    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
    }
}

# --------------------------------------------------
# Load AnalysisJob
# --------------------------------------------------

try {
    if (-not (Test-Path -LiteralPath $analysisJobPath -PathType Leaf)) {
        throw "AnalysisJob module not found: $analysisJobPath"
    }

    Import-Module `
        -Name $analysisJobPath `
        -Force `
        -ErrorAction Stop

    Write-Host '[PASS] AnalysisJob module loaded' -ForegroundColor Green
}
catch {
    Write-Host "[FATAL] Unable to load AnalysisJob: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# --------------------------------------------------
# Prepare LinkedIn capture
# --------------------------------------------------

$linkedinUrl = 'https://www.linkedin.com/jobs/view/4485766015/'

$reelUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it'

$linkedinHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta charset="UTF-8">
    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-extraction-hint" content="linkedin">
    <meta name="jat-source-url" content="https://www.linkedin.com/jobs/view/4485766015/">
    <meta property="og:title" content="Technicien support informatique">
</head>
<body>
    <h1>Technicien support informatique</h1>
    <a href="https://www.linkedin.com/safety/go?url=https%3A%2F%2Finrecruitingfr.intervieweb.it%2Freel%2Fjobs%2F12345%2Fit">
        Postuler
    </a>
</body>
</html>
'@

# --------------------------------------------------
# Prepare REEL capture
# --------------------------------------------------

$reelHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta charset="UTF-8">
    <meta name="jat-capture-source" content="external-source">
    <meta name="jat-association-hint" content="external-source">
    <meta name="jat-partner-source" content="intervieweb">
    <meta name="jat-source-url" content="https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it">
    <title>Administrateur systèmes et réseaux - REEL</title>
</head>
<body>
    <h1>Administrateur systèmes et réseaux</h1>
</body>
</html>
'@

# --------------------------------------------------
# Helper: retrieve a result by module ID
# --------------------------------------------------

function Get-JatTestModuleResult {
    param(
        [Parameter(Mandatory)]
        [object]$AnalysisResult,

        [Parameter(Mandatory)]
        [string]$ModuleId
    )

    return @(
        $AnalysisResult.Results | Where-Object {
            $_.ModuleId -ieq $ModuleId
        }
    ) | Select-Object -First 1
}

# --------------------------------------------------
# Helper: execute one capture order
# --------------------------------------------------

function Invoke-JatNormalizationScenario {
    param(
        [Parameter(Mandatory)]
        [string]$ScenarioName,

        [Parameter(Mandatory)]
        [ValidateSet('LinkedInFirst', 'ReelFirst')]
        [string]$CaptureOrder
    )

    Write-Host ''
    Write-Host "--- Scenario: $ScenarioName ---" -ForegroundColor Cyan

    $result = $null

    try {
        if ($CaptureOrder -eq 'LinkedInFirst') {

            $result = Invoke-JatAnalysisJob `
                -Html $linkedinHtml `
                -SourceUrl $linkedinUrl `
                -ExternalHtml $reelHtml `
                -ExternalSourceUrl $reelUrl `
                -ProjectRoot $projectRoot
        }
        else {

            $result = Invoke-JatAnalysisJob `
                -Html $reelHtml `
                -SourceUrl $reelUrl `
                -ExternalHtml $linkedinHtml `
                -ExternalSourceUrl $linkedinUrl `
                -ProjectRoot $projectRoot
        }
    }
    catch {
        Write-Host "[FAIL] $ScenarioName execution: $($_.Exception.Message)" -ForegroundColor Red
        $script:failed++
        return
    }

    Assert-JatTest `
        -Name "$ScenarioName - AnalysisJob returned a result" `
        -Condition ($null -ne $result)

    if ($null -eq $result) {
        return
    }

    Assert-JatTest `
        -Name "$ScenarioName - Execution completed successfully" `
        -Condition ($result.Success -eq $true)

    Assert-JatTest `
        -Name "$ScenarioName - Runspace was released" `
        -Condition ($result.RunspaceReleased -eq $true)

    # Schema 2 exposes master modules to the Engine; child outputs are
    # available only inside their corresponding aggregate result.
    Assert-JatTest `
        -Name "$ScenarioName - Master.Extraction selected" `
        -Condition (
            @($result.ModuleIds | Where-Object { $_ -ieq 'Master.Extraction' }).Count -eq 1
        )

    Assert-JatTest `
        -Name "$ScenarioName - Master.Association selected" `
        -Condition (
            @($result.ModuleIds | Where-Object { $_ -ieq 'Master.Association' }).Count -eq 1
        )

    Assert-JatTest `
        -Name "$ScenarioName - Engine receives only the two master modules" `
        -Condition (
            @($result.ModuleIds).Count -eq 2 -and
            @($result.ModuleIds | Where-Object { $_ -in @('Extraction.LinkedIn', 'Association.ExternalSource', 'Association.Intervieweb') }).Count -eq 0
        )

    $extractionResult = Get-JatTestModuleResult -AnalysisResult $result -ModuleId 'Master.Extraction'
    $associationResult = Get-JatTestModuleResult -AnalysisResult $result -ModuleId 'Master.Association'

    Assert-JatTest `
        -Name "$ScenarioName - Master.Extraction aggregate returned" `
        -Condition ($null -ne $extractionResult)

    Assert-JatTest `
        -Name "$ScenarioName - Master.Association aggregate returned" `
        -Condition ($null -ne $associationResult)

    $linkedinResult = $null
    if ($null -ne $extractionResult -and $null -ne $extractionResult.Data) {
        $linkedinResult = $extractionResult.Data.LinkedIn
        if ($null -eq $linkedinResult) {
            $linkedinResult = $extractionResult.Data.ExtractedData
        }
    }

    $externalResult = $null
    $interviewebResult = $null
    if ($null -ne $associationResult -and $null -ne $associationResult.Data) {
        $externalResult = $associationResult.Data.ExternalAssociation
        $interviewebResult = $associationResult.Data.Intervieweb
    }

    Assert-JatTest `
        -Name "$ScenarioName - LinkedIn child output preserved in extraction aggregate" `
        -Condition ($null -ne $linkedinResult)

    Assert-JatTest `
        -Name "$ScenarioName - ExternalSource child output preserved in association aggregate" `
        -Condition ($null -ne $externalResult)

    Assert-JatTest `
        -Name "$ScenarioName - Intervieweb child output preserved in association aggregate" `
        -Condition ($null -ne $interviewebResult)

    if ($null -ne $externalResult) {
        Assert-JatTest `
            -Name "$ScenarioName - Explicit REEL association confirmed" `
            -Condition (
                $externalResult.Decision -eq 'ExplicitExternalMatch' -and
                $externalResult.IsMatch -eq $true
            )

        Assert-JatTest `
            -Name "$ScenarioName - REEL is the primary source" `
            -Condition (
                $null -ne $externalResult.PrimarySource -and
                $externalResult.PrimarySource.Source -eq 'REEL'
            )

        Assert-JatTest `
            -Name "$ScenarioName - LinkedIn is the secondary source" `
            -Condition (
                $null -ne $externalResult.SecondarySource -and
                $externalResult.SecondarySource.Source -eq 'LinkedIn'
            )

        Assert-JatTest `
            -Name "$ScenarioName - Both archives must be preserved" `
            -Condition ($externalResult.PreserveBothArchives -eq $true)
    }

    if ($null -ne $interviewebResult) {
        Assert-JatTest `
            -Name "$ScenarioName - Intervieweb identifies the REEL tenant" `
            -Condition ($interviewebResult.Tenant -eq 'reel')
    }

    Assert-JatTest `
        -Name "$ScenarioName - No persistence was executed" `
        -Condition ($result.Persisted -eq $false)

    # Verify the normalization diagnostic for the reversed order.
    if ($CaptureOrder -eq 'ReelFirst') {

        Assert-JatTest `
            -Name "$ScenarioName - Capture order normalization was reported" `
            -Condition (
                @($result.Diagnostics | Where-Object {
                    $_ -like '*LinkedIn devient la source d''extraction principale*'
                }).Count -gt 0
            )
    }
}

# --------------------------------------------------
# Execute both capture orders
# --------------------------------------------------

Invoke-JatNormalizationScenario `
    -ScenarioName 'LinkedIn followed by REEL' `
    -CaptureOrder 'LinkedInFirst'

Invoke-JatNormalizationScenario `
    -ScenarioName 'REEL followed by LinkedIn' `
    -CaptureOrder 'ReelFirst'

# --------------------------------------------------
# Summary
# --------------------------------------------------

Write-Host ''
Write-Host '=== Test summary ===' -ForegroundColor Cyan

Write-Host "Passed : $script:passed" -ForegroundColor Green
Write-Host "Failed : $script:failed" -ForegroundColor $(if ($script:failed -eq 0) { 'Green' } else { 'Red' })
Write-Host "Total  : $($script:passed + $script:failed)"

Write-Host ''

if ($script:failed -eq 0) {
    Write-Host 'All capture normalization tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host 'Some capture normalization tests failed.' -ForegroundColor Red
    exit 1
}