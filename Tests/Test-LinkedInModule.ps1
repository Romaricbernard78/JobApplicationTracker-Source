Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$analysisJobPath = Join-Path $projectRoot 'Core/AnalysisJob.psm1'

$passed = 0
$failed = 0

function Write-JatTestResult {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter()]
        [string]$Details = ''
    )

    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red

        if (-not [string]::IsNullOrWhiteSpace($Details)) {
            Write-Host "       $Details" -ForegroundColor DarkRed
        }
    }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - LinkedIn Test' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

# ------------------------------------------------------------
# 1. Verify required files
# ------------------------------------------------------------

Write-JatTestResult `
    -Name 'ModuleManager.psm1 exists' `
    -Condition (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)

Write-JatTestResult `
    -Name 'Engine.psm1 exists' `
    -Condition (Test-Path -LiteralPath $enginePath -PathType Leaf)

Write-JatTestResult `
    -Name 'Contracts.psm1 exists' `
    -Condition (Test-Path -LiteralPath $contractsPath -PathType Leaf)

Write-JatTestResult `
    -Name 'AnalysisJob.psm1 exists' `
    -Condition (Test-Path -LiteralPath $analysisJobPath -PathType Leaf)

Write-JatTestResult `
    -Name 'LinkedIn.psm1 exists' `
    -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)

if ($failed -gt 0) {
    Write-Host ''
    Write-Host 'Required files are missing. Test stopped.' -ForegroundColor Red
    exit 1
}

# ------------------------------------------------------------
# 2. Load kernel components
# ------------------------------------------------------------

try {
    Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop
    Import-Module -Name $enginePath -Force -ErrorAction Stop
    Import-Module -Name $analysisJobPath -Force -ErrorAction Stop

    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $true
}
catch {
    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $false `
        -Details $_.Exception.Message

    Write-Host ''
    Write-Host "Test stopped because kernel loading failed." -ForegroundColor Red
    exit 1
}

# ------------------------------------------------------------
# 3. Build a synthetic LinkedIn capture
# ------------------------------------------------------------

$sourceUrl = 'https://www.linkedin.com/jobs/view/4486862640/'

$partnerUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547/en/'

$encodedPartnerUrl = [uri]::EscapeDataString($partnerUrl)

$html = @"
<!DOCTYPE html>
<html lang="fr-FR">
<head>
    <meta charset="UTF-8">

    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-source-url" content="$sourceUrl">
    <meta name="jat-job-id" content="4486862640">
    <meta name="jat-capture-date" content="2026-11-12T09:00:00+01:00">

    <meta property="og:title" content="Administrateur Systèmes et réseaux - H/F | LinkedIn">

    <title>Administrateur Systèmes et réseaux - H/F | LinkedIn</title>
</head>
<body>

    <h1>Administrateur Systèmes et réseaux - H/F</h1>

    <a href="https://www.linkedin.com/company/reel/">
        REEL
    </a>

    <div class="job-details">
        <span>Lyon, Auvergne-Rhône-Alpes, France</span>
        <span></span>
        ·
        <span></span>
        <span>il y a 1 semaine</span>
    </div>

    <div class="application">
        Clic de candidature

        <a aria-label="Postuler sur le site de l’entreprise" href="https://www.linkedin.com/safety/go?url=$encodedPartnerUrl&amp;trk=public_jobs_apply-link-offsite">
            Postuler sur le site de l’entreprise
        </a>
    </div>

</body>
</html>
"@

$context = @{
    Html = $html
    SourceUrl = $sourceUrl
    Source = 'linkedin'
    CaptureDate = '2026-11-12T09:00:00+01:00'
}

Write-JatTestResult `
    -Name 'Synthetic LinkedIn capture created' `
    -Condition ($html.Length -gt 0)

# ------------------------------------------------------------
# 4. Execute the current schema 2 analysis pipeline
# ------------------------------------------------------------

$analysis = $null

try {
    $analysis = Invoke-JatAnalysisJob `
        -Html $html `
        -SourceUrl $sourceUrl `
        -ProjectRoot $projectRoot

    Write-JatTestResult `
        -Name 'Schema 2 analysis completed through Master.Extraction' `
        -Condition ($null -ne $analysis -and $analysis.Success -eq $true) `
        -Details $(if ($null -ne $analysis) { [string]$analysis.Error } else { 'No analysis result returned.' })
}
catch {
    Write-JatTestResult `
        -Name 'Schema 2 analysis completed through Master.Extraction' `
        -Condition $false `
        -Details $_.Exception.Message
}

if ($null -eq $analysis -or -not $analysis.Success) {
    Write-Host ''
    Write-Host 'Analysis failed. Remaining checks skipped.' -ForegroundColor Red
}
else {

    # --------------------------------------------------------
    # 6. Verify module result and contract
    # --------------------------------------------------------

    $results = @($analysis.Results)
    $extractionResults = @($results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })

    Write-JatTestResult `
        -Name 'Exactly one extraction master result returned' `
        -Condition ($extractionResults.Count -eq 1) `
        -Details "All returned masters: $($results.ModuleId -join ', ')"

    if ($extractionResults.Count -eq 1) {
        $result = $extractionResults[0]

        Write-JatTestResult `
            -Name 'Correct module identifier' `
            -Condition ($result.ModuleId -eq 'Master.Extraction')

        Write-JatTestResult `
            -Name 'Result follows JAT contract version 1' `
            -Condition ($result.ContractVersion -eq 1)

        Write-JatTestResult `
            -Name 'LinkedIn module returned Partial status' `
            -Condition ($result.Status -eq 'Partial')

        Write-JatTestResult `
            -Name 'Legacy fallback remains enabled during migration' `
            -Condition ($result.NeedsLegacyFallback -eq $true)

        $data = $result.Data.LinkedIn

        # ----------------------------------------------------
        # 7. Verify extracted LinkedIn information
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Job title extracted' `
            -Condition ($data.JobTitle -eq 'Administrateur Systèmes et réseaux - H/F')

        Write-JatTestResult `
            -Name 'Company extracted' `
            -Condition ($data.Company -eq 'REEL')

        Write-JatTestResult `
            -Name 'LinkedIn job ID extracted' `
            -Condition ($data.LinkedInJobId -eq '4486862640')

        Write-JatTestResult `
            -Name 'Canonical LinkedIn URL extracted' `
            -Condition ($data.LinkedInUrl -eq $sourceUrl)

        Write-JatTestResult `
            -Name 'Application click detected' `
            -Condition ($data.Clic_postuler -eq $true)

        # ----------------------------------------------------
        # 8. Verify external ATS URL extraction
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'External application URL extracted' `
            -Condition (-not [string]::IsNullOrWhiteSpace([string]$data.PartnerUrl))

        Write-JatTestResult `
            -Name 'External ATS host identified' `
            -Condition ($data.PartnerHost -eq 'inrecruitingfr.intervieweb.it')

        $expectedPartnerKey = 'inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547'

        Write-JatTestResult `
            -Name 'Stable Intervieweb URL key extracted' `
            -Condition ($data.PartnerUrlKey -eq $expectedPartnerKey) `
            -Details "Expected: $expectedPartnerKey ; Received: $($data.PartnerUrlKey)"

        # ----------------------------------------------------
        # 9. Verify Runspace lifecycle
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Runspace released after analysis' `
            -Condition ($analysis.RunspaceReleased -eq $true)

        Write-JatTestResult `
            -Name 'No persistence performed during legacy fallback' `
            -Condition ($analysis.Persisted -eq $false)

        Write-JatTestResult `
            -Name 'Engine requests legacy fallback' `
            -Condition ($analysis.RequiresLegacyFallback -eq $true)

        # The module must not have been imported into the kernel session.
        $kernelModule = Get-Module |
            Where-Object {
                $_.Path -eq $modulePath
            } |
            Select-Object -First 1

        Write-JatTestResult `
            -Name 'LinkedIn child module did not leak into kernel session' `
            -Condition ($null -eq $kernelModule)

        # Regression case for the exact URL-key normalization used by the
        # legacy Get-NormalizedAnnouncementUrlKey function. Legacy only strips
        # the known Intervieweb language suffixes and lowercases the full key.
        $variantPartnerUrl = 'https://inrecruitingfr.intervieweb.it/REEL/JOBS/Example-Job/pl/'
        $variantEncodedPartnerUrl = [uri]::EscapeDataString($variantPartnerUrl)
        $variantHtml = $html.Replace($encodedPartnerUrl, $variantEncodedPartnerUrl)
        $variantAnalysis = Invoke-JatAnalysisJob `
            -Html $variantHtml `
            -SourceUrl $sourceUrl `
            -ProjectRoot $projectRoot
        $variantExtraction = @($variantAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        $variantKey = [string]$variantExtraction.Data.LinkedIn.PartnerUrlKey

        Write-JatTestResult `
            -Name 'Partner URL key preserves legacy Intervieweb language and casing rules' `
            -Condition ($variantKey -eq 'inrecruitingfr.intervieweb.it/reel/jobs/example-job/pl') `
            -Details "Expected legacy key with /pl preserved; received: $variantKey"

    }
}

# ------------------------------------------------------------
# 10. Summary
# ------------------------------------------------------------

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All LinkedIn module tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some LinkedIn module tests failed.' -ForegroundColor Red
    exit 1
}