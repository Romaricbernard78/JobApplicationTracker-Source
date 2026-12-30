Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot
$analysisJobPath = Join-Path $projectRoot 'Core/AnalysisJob.psm1'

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

        [string]$Details = ''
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

function Get-TestModuleResult {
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
# HTML fixtures
# --------------------------------------------------

$reelUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/123456/fr'
$linkedinUrl = 'https://www.linkedin.com/jobs/view/123456/'

$linkedinHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta charset="UTF-8">
    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-extraction-hint" content="linkedin">
    <meta name="jat-association-hint" content="external-source">
    <meta name="jat-partner-source" content="intervieweb">
    <title>Test integration LinkedIn</title>
</head>
<body>
    <h1>Administrateur systèmes H/F</h1>
    <a href="https://www.linkedin.com/safety/go?url=https%3A%2F%2Finrecruitingfr.intervieweb.it%2Freel%2Fjobs%2F123456%2Ffr">
        Postuler
    </a>
</body>
</html>
'@

$externalHtml = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta charset="UTF-8">
    <meta name="jat-capture-source" content="external-source">
    <meta name="jat-association-hint" content="external-source">
    <meta name="jat-partner-source" content="intervieweb">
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
    Import-Module $analysisJobPath -Force -ErrorAction Stop

    Assert-Test `
        -Name 'AnalysisJob module loaded' `
        -Condition ($null -ne (Get-Command Invoke-JatAnalysisJob -ErrorAction SilentlyContinue))

    $result = Invoke-JatAnalysisJob `
        -Html $linkedinHtml `
        -SourceUrl $linkedinUrl `
        -ExternalHtml $externalHtml `
        -ExternalSourceUrl $reelUrl `
        -ProjectRoot $projectRoot

    Assert-Test `
        -Name 'AnalysisJob returned a result' `
        -Condition ($null -ne $result)

    if ($null -ne $result) {
        Assert-Test `
            -Name 'AnalysisJob completed without an execution error' `
            -Condition ([string]::IsNullOrWhiteSpace([string]$result.Error)) `
            -Details $result.Error

        Assert-Test `
            -Name 'Engine reports successful execution' `
            -Condition ($result.Success -eq $true)

        Assert-Test `
            -Name 'Runspace was released' `
            -Condition ($result.RunspaceReleased -eq $true)

        # Schema 2 exposes the two masters to Engine. Child results remain
        # nested inside the corresponding master aggregate.
        Assert-Test `
            -Name 'Master.Extraction selected' `
            -Condition (@($result.ModuleIds | Where-Object { $_ -ieq 'Master.Extraction' }).Count -eq 1)

        Assert-Test `
            -Name 'Master.Association selected' `
            -Condition (@($result.ModuleIds | Where-Object { $_ -ieq 'Master.Association' }).Count -eq 1)

        Assert-Test `
            -Name 'Engine receives only the two master modules' `
            -Condition (
                @($result.ModuleIds).Count -eq 2 -and
                @($result.ModuleIds | Where-Object {
                    $_ -in @('Extraction.LinkedIn', 'Association.ExternalSource', 'Association.Intervieweb')
                }).Count -eq 0
            )

        $extractionResult = Get-TestModuleResult -AnalysisResult $result -ModuleId 'Master.Extraction'
        $associationResult = Get-TestModuleResult -AnalysisResult $result -ModuleId 'Master.Association'

        Assert-Test `
            -Name 'Master.Extraction aggregate returned' `
            -Condition ($null -ne $extractionResult)

        Assert-Test `
            -Name 'Master.Association aggregate returned' `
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

        Assert-Test `
            -Name 'LinkedIn child output preserved in extraction aggregate' `
            -Condition ($null -ne $linkedinResult)

        Assert-Test `
            -Name 'ExternalSource child output preserved in association aggregate' `
            -Condition ($null -ne $externalResult)

        Assert-Test `
            -Name 'Intervieweb child output preserved in association aggregate' `
            -Condition ($null -ne $interviewebResult)

        if ($null -ne $externalResult) {
            Assert-Test `
                -Name 'ExternalSource confirms the explicit REEL association' `
                -Condition (
                    $externalResult.Decision -eq 'ExplicitExternalMatch' -and
                    $externalResult.IsMatch -eq $true
                )

            Assert-Test `
                -Name 'REEL is the primary source' `
                -Condition (
                    $null -ne $externalResult.PrimarySource -and
                    $externalResult.PrimarySource.Source -eq 'REEL'
                )

            Assert-Test `
                -Name 'LinkedIn is the secondary source' `
                -Condition (
                    $null -ne $externalResult.SecondarySource -and
                    $externalResult.SecondarySource.Source -eq 'LinkedIn'
                )

            Assert-Test `
                -Name 'Both archives must be preserved' `
                -Condition ($externalResult.PreserveBothArchives -eq $true)
        }

        if ($null -ne $interviewebResult) {
            Assert-Test `
                -Name 'Intervieweb identifies the REEL tenant' `
                -Condition ($interviewebResult.Tenant -eq 'reel')
        }

        Assert-Test `
            -Name 'Master association does not request legacy fallback' `
            -Condition ($associationResult.NeedsLegacyFallback -eq $false)

        Assert-Test `
            -Name 'AnalysisJob keeps legacy fallback active during migration' `
            -Condition ($result.RequiresLegacyFallback -eq $true)

        Assert-Test `
            -Name 'No persistence was executed' `
            -Condition ($result.Persisted -eq $false)
    }
}
catch {
    $script:Failed++
    Write-Host '[FAIL] Unexpected execution error' -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
}
finally {
    Remove-Module AnalysisJob -Force -ErrorAction SilentlyContinue
    Remove-Module Engine -Force -ErrorAction SilentlyContinue
    Remove-Module ModulePlanner -Force -ErrorAction SilentlyContinue
    Remove-Module ModuleManager -Force -ErrorAction SilentlyContinue
    Remove-Module Contracts -Force -ErrorAction SilentlyContinue
}

Write-Host "`n=== Test summary ===" -ForegroundColor Cyan
Write-Host "Passed : $script:Passed" -ForegroundColor Green
Write-Host "Failed : $script:Failed" -ForegroundColor Red
Write-Host "Total  : $($script:Passed + $script:Failed)"

if ($script:Failed -gt 0) {
    Write-Host "`nAnalysisJob Intervieweb integration tests failed." -ForegroundColor Red
    exit 1
}

Write-Host "`nAll AnalysisJob Intervieweb integration tests passed." -ForegroundColor Green
exit 0
