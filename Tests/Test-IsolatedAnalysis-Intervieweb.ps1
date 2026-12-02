Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'

Write-Host ''
Write-Host '=== Isolated Analysis / Intervieweb test ===' -ForegroundColor Cyan
Write-Host ''

# --------------------------------------------------
# Assertions
# --------------------------------------------------

$script:passed = 0
$script:failed = 0
$script:persistCalled = $false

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
# Load core modules
# --------------------------------------------------

try {
    Import-Module $moduleManagerPath -Force -ErrorAction Stop
    Import-Module $enginePath -Force -ErrorAction Stop

    Write-Host '[INFO] Core modules loaded.' -ForegroundColor Gray
}
catch {
    Write-Host "[FATAL] Unable to load core modules: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# --------------------------------------------------
# Prepare LinkedIn HTML
# --------------------------------------------------

$html = @'
<!DOCTYPE html>
<html lang="fr">
<head>
    <meta charset="UTF-8">
    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-source-url" content="https://www.linkedin.com/jobs/view/4485766015/">
    <meta property="og:title" content="Technicien support informatique">
</head>
<body>
    <h1>Technicien support informatique</h1>
    <a href="https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it">
        Consulter l'offre
    </a>
</body>
</html>
'@

# --------------------------------------------------
# Prepare analysis context
# --------------------------------------------------

$context = @{
    Html = $html

    SourceUrl = 'https://www.linkedin.com/jobs/view/4485766015/'

    Source = 'LinkedIn'

    LinkedInSource = @{
        Source = 'LinkedIn'
        LinkedInUrl = 'https://www.linkedin.com/jobs/view/4485766015/'
        LinkedInJobId = '4485766015'
        PartnerUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it'
        PartnerUrlKey = 'inrecruitingfr.intervieweb.it/reel/jobs/12345'
    }

    ExternalSource = @{
        Source = 'REEL'
        SourceUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it'
        Company = 'REEL'
        StableKey = 'inrecruitingfr.intervieweb.it/reel/jobs/12345'
    }
}

# --------------------------------------------------
# Prepare module plan
# --------------------------------------------------

$plan = [PSCustomObject]@{
    RequiresLegacyFallback = $false

    Modules = @(
        [PSCustomObject]@{
            Id = 'Extraction.LinkedIn'
        }

        [PSCustomObject]@{
            Id = 'Association.ExternalSource'
        }

        [PSCustomObject]@{
            Id = 'Association.intervieweb'
        }
    )
}

# --------------------------------------------------
# Persistence callback
# --------------------------------------------------

$persistCallback = {
    param(
        [Parameter(Mandatory)]
        [object[]]$Results
    )

    $script:persistCalled = $true

    return $true
}

# --------------------------------------------------
# Execute isolated analysis
# --------------------------------------------------

Write-Host '[INFO] Starting isolated analysis...' -ForegroundColor Gray

$result = $null

try {
    $result = Invoke-JatIsolatedAnalysis `
        -Plan $plan `
        -Context $context `
        -ProjectRoot $projectRoot `
        -Persist $persistCallback
}
catch {
    Write-Host "[FATAL] Engine invocation failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# --------------------------------------------------
# Validate engine response
# --------------------------------------------------

Assert-JatTest `
    -Name 'Engine returned a result' `
    -Condition ($null -ne $result)

if ($null -eq $result) {
    exit 1
}

Assert-JatTest `
    -Name 'Engine completed without an execution error' `
    -Condition ($null -eq $result.Error)

Assert-JatTest `
    -Name 'Three module results were returned' `
    -Condition (@($result.Results).Count -eq 3)

Assert-JatTest `
    -Name 'LinkedIn result is present' `
    -Condition (@($result.Results | Where-Object {
        $_.ModuleId -eq 'Extraction.LinkedIn'
    }).Count -eq 1)

Assert-JatTest `
    -Name 'ExternalSource result is present' `
    -Condition (@($result.Results | Where-Object {
        $_.ModuleId -eq 'Association.ExternalSource'
    }).Count -eq 1)

Assert-JatTest `
    -Name 'Intervieweb result is present' `
    -Condition (@($result.Results | Where-Object {
        $_.ModuleId -eq 'Association.intervieweb'
    }).Count -eq 1)

# --------------------------------------------------
# Validate module order
# --------------------------------------------------

$actualOrder = @(
    $result.Results | ForEach-Object {
        $_.ModuleId
    }
)

$expectedOrder = @(
    'Extraction.LinkedIn'
    'Association.ExternalSource'
    'Association.intervieweb'
)

$orderCorrect = $actualOrder.Count -eq $expectedOrder.Count

if ($orderCorrect) {
    for ($i = 0; $i -lt $expectedOrder.Count; $i++) {
        if ($actualOrder[$i] -ne $expectedOrder[$i]) {
            $orderCorrect = $false
            break
        }
    }
}

Assert-JatTest `
    -Name 'Modules executed in the expected order' `
    -Condition $orderCorrect

# --------------------------------------------------
# Validate individual results
# --------------------------------------------------

$linkedinResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Extraction.LinkedIn'
    }
) | Select-Object -First 1

$externalResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Association.ExternalSource'
    }
) | Select-Object -First 1

$interviewebResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Association.intervieweb'
    }
) | Select-Object -First 1

Assert-JatTest `
    -Name 'LinkedIn result requests legacy fallback' `
    -Condition ($linkedinResult.NeedsLegacyFallback -eq $true)

Assert-JatTest `
    -Name 'ExternalSource result does not request legacy fallback' `
    -Condition ($externalResult.NeedsLegacyFallback -eq $false)

Assert-JatTest `
    -Name 'Intervieweb result does not request legacy fallback' `
    -Condition ($interviewebResult.NeedsLegacyFallback -eq $false)

# --------------------------------------------------
# Validate fallback and persistence
# --------------------------------------------------

Assert-JatTest `
    -Name 'Engine requests legacy fallback' `
    -Condition ($result.RequiresLegacyFallback -eq $true)

Assert-JatTest `
    -Name 'Persistence was not executed' `
    -Condition ($script:persistCalled -eq $false)

Assert-JatTest `
    -Name 'Engine reports no persistence' `
    -Condition ($result.Persisted -eq $false)

# --------------------------------------------------
# Validate Runspace cleanup
# --------------------------------------------------

Assert-JatTest `
    -Name 'Runspace was released' `
    -Condition ($result.RunspaceReleased -eq $true)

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
    Write-Host 'All isolated analysis tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host 'Some isolated analysis tests failed.' -ForegroundColor Red
    exit 1
}