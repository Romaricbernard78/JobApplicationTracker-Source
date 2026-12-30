Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'
$modulePlannerPath = Join-Path $projectRoot 'Core/ModulePlanner.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/GenericHtml/GenericHtml.psm1'
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'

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
Write-Host ' JobApplicationTracker - Generic HTML Test' -ForegroundColor Cyan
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
    -Name 'ModulePlanner.psm1 exists' `
    -Condition (Test-Path -LiteralPath $modulePlannerPath -PathType Leaf)

Write-JatTestResult `
    -Name 'GenericHtml.psm1 exists' `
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
    # Engine imports ModuleManager with -Force in its own scope.
    # Load Engine first, then restore the commands needed by the test.
    Import-Module -Name $enginePath -Force -ErrorAction Stop
    Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop
    Import-Module -Name $modulePlannerPath -Force -ErrorAction Stop

    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $true
}
catch {
    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $false `
        -Details $_.Exception.Message

    exit 1
}

# ------------------------------------------------------------
# 3. Build a synthetic job advertisement
# ------------------------------------------------------------

$sourceUrl = 'https://jobs.example.test/offers/administrateur-systemes-12345'

$html = @"
<!DOCTYPE html>
<html lang="fr-FR">
<head>
    <meta charset="UTF-8">

    <title>Administrateur systèmes et réseaux</title>

    <link rel="canonical"
          href="https://jobs.example.test/offers/administrateur-systemes-12345">

    <meta property="og:title"
          content="Administrateur systèmes et réseaux">

    <meta property="og:description"
          content="Gestion et maintenance des infrastructures informatiques.">
          
    <script type="application/ld+json">
    {
        "@context": "https://schema.org",
        "@type": "JobPosting",
        "title": "Administrateur systèmes et réseaux",
        "datePosted": "2026-11-10",
        "description": "<p>Administration des serveurs Windows et Linux.</p><p>Gestion des sauvegardes et du réseau.</p>",
        "identifier": {
            "@type": "PropertyValue",
            "name": "Example Company",
            "value": "JOB-2026-12345"
        },
        "hiringOrganization": {
            "@type": "Organization",
            "name": "Example Company"
        },
        "jobLocation": {
            "@type": "Place",
            "address": {
                "@type": "PostalAddress",
                "addressLocality": "Lyon",
                "addressRegion": "Auvergne-Rhône-Alpes",
                "postalCode": "69000",
                "addressCountry": "FR"
            }
        }
    }
    </script>
</head>
<body>
    <h1>Administrateur systèmes et réseaux</h1>
</body>
</html>
"@

$metadata = Get-JatHtmlMetadata -Html $html

$context = @{
    Html = $html
    SourceUrl = $sourceUrl
    Source = 'ExampleATS'
    CaptureDate = '2026-11-12T09:00:00+01:00'
    Metadata = $metadata
}

Write-JatTestResult `
    -Name 'Synthetic job advertisement created' `
    -Condition ($html.Length -gt 0)

# ------------------------------------------------------------
# 4. Build the Schema 2 hierarchical analysis plan
# ------------------------------------------------------------

$registry = Get-JatModuleRegistry -ProjectRoot $projectRoot
$plan = Get-JatModulePlan `
    -Metadata $metadata `
    -ProjectRoot $projectRoot `
    -Registry $registry

Write-JatTestResult `
    -Name 'Analysis plan selects extraction master' `
    -Condition (@($plan.ModuleIds) -contains 'Master.Extraction')

Write-JatTestResult `
    -Name 'Analysis plan selects GenericHtml child module' `
    -Condition (@($plan.SelectedChildIds) -contains 'Extraction.GenericHtml')

Write-JatTestResult `
    -Name 'Analysis plan maps GenericHtml child to extraction master' `
    -Condition (@($plan.MasterChildMap['Master.Extraction']) -contains 'Extraction.GenericHtml')

Write-JatTestResult `
    -Name 'Analysis plan does not request legacy fallback before execution' `
    -Condition ($plan.RequiresLegacyFallback -eq $false)

# ------------------------------------------------------------
# 5. Execute analysis in an isolated Runspace
# ------------------------------------------------------------

$analysis = $null
$script:PersistCalled = $false
$persistCallback = {
    param([object[]]$Results)
    $script:PersistCalled = $true
    return $true
}

try {
    $analysis = Invoke-JatIsolatedAnalysis `
        -Plan $plan `
        -Context $context `
        -ProjectRoot $projectRoot `
        -Persist $persistCallback

    Write-JatTestResult `
        -Name 'Isolated analysis completed' `
        -Condition (
            $null -ne $analysis -and
            $analysis.Success -eq $true
        ) `
        -Details $(if ($null -ne $analysis) {
            [string]$analysis.Error
        }
        else {
            'No analysis result returned.'
        })
}
catch {
    Write-JatTestResult `
        -Name 'Isolated analysis completed' `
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

    Write-JatTestResult `
        -Name 'Exactly one module result returned' `
        -Condition ($results.Count -eq 1)

    if ($results.Count -eq 1) {
        $result = $results[0]

        Write-JatTestResult `
            -Name 'Correct master module identifier' `
            -Condition ($result.ModuleId -eq 'Master.Extraction')

        Write-JatTestResult `
            -Name 'Result follows JAT contract version 1' `
            -Condition ($result.ContractVersion -eq 1)

        Write-JatTestResult `
            -Name 'GenericHtml returned Partial status' `
            -Condition ($result.Status -eq 'Partial')

        Write-JatTestResult `
            -Name 'Legacy fallback remains enabled' `
            -Condition ($result.NeedsLegacyFallback -eq $true)

        $data = $result.Data

        Write-JatTestResult `
            -Name 'Master result identifies GenericHtml child module' `
            -Condition ($data.ExtractionModuleId -eq 'Extraction.GenericHtml')

        # ----------------------------------------------------
        # 7. Verify JSON-LD extraction
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Job title extracted from JSON-LD' `
            -Condition (
                $data.JobTitle -eq 'Administrateur systèmes et réseaux'
            )

        Write-JatTestResult `
            -Name 'Company extracted from JSON-LD' `
            -Condition ($data.Company -eq 'Example Company')

        Write-JatTestResult `
            -Name 'Location extracted from JSON-LD' `
            -Condition (
                $data.Location -eq 'Lyon, Auvergne-Rhône-Alpes, 69000, FR'
            ) `
            -Details "Received: $($data.Location)"

        Write-JatTestResult `
            -Name 'Publication date extracted' `
            -Condition ($data.PublishedDate -eq '2026-11-10')

        Write-JatTestResult `
            -Name 'Job reference extracted' `
            -Condition ($data.Reference -eq 'JOB-2026-12345')

        # ----------------------------------------------------
        # 8. Verify HTML metadata
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Canonical URL extracted' `
            -Condition ($data.CanonicalUrl -eq $sourceUrl)

        Write-JatTestResult `
            -Name 'Description extracted and cleaned' `
            -Condition (
                $data.Description -match 'Administration des serveurs Windows et Linux' -and
                $data.Description -match 'Gestion des sauvegardes et du réseau' -and
                $data.Description -notmatch '<[^>]+>'
            ) `
            -Details "Received: $($data.Description)"

        Write-JatTestResult `
            -Name 'Source preserved' `
            -Condition ($data.Source -eq 'ExampleATS')

        Write-JatTestResult `
            -Name 'Extraction module identified' `
            -Condition ($data.ExtractionModule -eq 'Extraction.GenericHtml')

        # ----------------------------------------------------
        # 9. Verify diagnostics
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Diagnostics returned as an array' `
            -Condition ($result.Diagnostics -is [array])

        Write-JatTestResult `
            -Name 'Migration diagnostic present' `
            -Condition (
                @($result.Diagnostics | Where-Object {
                    $_ -match 'migration mode'
                }).Count -gt 0
            )

        # ----------------------------------------------------
        # 10. Verify Runspace lifecycle
        # ----------------------------------------------------

        Write-JatTestResult `
            -Name 'Runspace released after analysis' `
            -Condition ($analysis.RunspaceReleased -eq $true)

        Write-JatTestResult `
            -Name 'No persistence performed during fallback' `
            -Condition (
                $analysis.Persisted -eq $false -and
                -not $script:PersistCalled
            )

        Write-JatTestResult `
            -Name 'Engine requests legacy fallback' `
            -Condition ($analysis.RequiresLegacyFallback -eq $true)

        $kernelModule = Get-Module |
            Where-Object {
                $_.Path -eq $modulePath
            } |
            Select-Object -First 1

        Write-JatTestResult `
            -Name 'GenericHtml module did not leak into kernel session' `
            -Condition ($null -eq $kernelModule)
    }
}

# ------------------------------------------------------------
# 11. Summary
# ------------------------------------------------------------

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All GenericHtml module tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some GenericHtml module tests failed.' -ForegroundColor Red
    exit 1
}