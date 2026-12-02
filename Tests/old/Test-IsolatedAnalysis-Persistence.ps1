Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'

Write-Host ''
Write-Host '=== Isolated Analysis / Persistence test ===' -ForegroundColor Cyan
Write-Host ''

# --------------------------------------------------
# Test state
# --------------------------------------------------

$script:passed = 0
$script:failed = 0
$script:persistCalled = $false
$script:persistReceivedCount = 0
$script:persistReceivedResults = @()

# --------------------------------------------------
# Assertions
# --------------------------------------------------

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
# Prepare context
# --------------------------------------------------

$context = @{
    SourceUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/12345/it'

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
    $script:persistReceivedCount = $Results.Count
    $script:persistReceivedResults = @($Results)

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
    -Name 'One module result was returned' `
    -Condition (@($result.Results).Count -eq 1)

# --------------------------------------------------
# Validate module execution
# --------------------------------------------------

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
# Validate module results
# --------------------------------------------------

$externalResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Association.ExternalSource'
    }
) | Select-Object -First 1

Write-Host ''
Write-Host '=== ExternalSource diagnostics ===' -ForegroundColor Yellow

Write-Host "Status: $($externalResult.Status)"
Write-Host "NeedsLegacyFallback: $($externalResult.NeedsLegacyFallback)"

foreach ($diagnostic in $externalResult.Diagnostics) {
    Write-Host "Diagnostic: $diagnostic" -ForegroundColor Red
}

$interviewebResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Association.intervieweb'
    }
) | Select-Object -First 1

Assert-JatTest `
    -Name 'ExternalSource does not request legacy fallback' `
    -Condition ($externalResult.NeedsLegacyFallback -eq $false)

Assert-JatTest `
    -Name 'Intervieweb does not request legacy fallback' `
    -Condition ($interviewebResult.NeedsLegacyFallback -eq $false)

# --------------------------------------------------
# Validate engine success
# --------------------------------------------------

Assert-JatTest `
    -Name 'Engine reports success' `
    -Condition ($result.Success -eq $true)

Assert-JatTest `
    -Name 'Engine does not request legacy fallback' `
    -Condition ($result.RequiresLegacyFallback -eq $false)

# --------------------------------------------------
# Validate persistence callback
# --------------------------------------------------

Assert-JatTest `
    -Name 'Persistence callback was executed' `
    -Condition ($script:persistCalled -eq $true)

Assert-JatTest `
    -Name 'Persistence callback received two results' `
    -Condition ($script:persistReceivedCount -eq 2)

Assert-JatTest `
    -Name 'Persistence callback received the expected results' `
    -Condition (
        @($script:persistReceivedResults | Where-Object {
            $_.ModuleId -eq 'Association.ExternalSource'
        }).Count -eq 1 -and
        @($script:persistReceivedResults | Where-Object {
            $_.ModuleId -eq 'Association.intervieweb'
        }).Count -eq 1
    )

Assert-JatTest `
    -Name 'Engine reports successful persistence' `
    -Condition ($result.Persisted -eq $true)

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
    Write-Host 'All isolated persistence tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host 'Some isolated persistence tests failed.' -ForegroundColor Red
    exit 1
}