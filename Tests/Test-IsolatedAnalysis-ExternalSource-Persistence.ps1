Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------
# Configuration
# --------------------------------------------------

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'

Write-Host ''
Write-Host '=== Isolated ExternalSource / Persistence test ===' -ForegroundColor Cyan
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

$linkedInUrl = 'https://www.linkedin.com/jobs/view/4486862640/'

$partnerUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547/en/'

$externalUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547/fr/'

$expectedKey = 'inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547'

$context = @{
	LinkedIn = @{
        ApplyUrl = $partnerUrl
        PartnerUrl = $partnerUrl
        PartnerUrlKey = $expectedKey
        PartnerHost = 'inrecruitingfr.intervieweb.it'
    }
    LinkedInSource = @{
        Source = 'LinkedIn'
        SourceUrl = $linkedInUrl
        PartnerUrl = $partnerUrl
        PartnerUrlKey = $expectedKey
        ArchivePath = 'Annonces_test/LinkedIn_REEL.html'
    }

    ExternalSource = @{
        Source = 'REEL'
        SourceUrl = $externalUrl
        CanonicalUrl = $externalUrl
        ArchivePath = 'Annonces_test/REEL.html'
    }
}

# --------------------------------------------------
# Prepare module plan
# --------------------------------------------------

$plan = [PSCustomObject]@{
    RequiresLegacyFallback = $false

    Modules = @(
        [PSCustomObject]@{
            Id = 'Association.ExternalSource'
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

$externalResult = @(
    $result.Results | Where-Object {
        $_.ModuleId -eq 'Association.ExternalSource'
    }
) | Select-Object -First 1
Write-Host ''
Write-Host '=== ExternalSource diagnostic ===' -ForegroundColor Yellow
$externalResult | Format-List * | Out-String | Write-Host
$externalResult.Data | Format-List * | Out-String | Write-Host
Assert-JatTest `
    -Name 'ExternalSource result is present' `
    -Condition ($null -ne $externalResult)

if ($null -eq $externalResult) {
    exit 1
}

# --------------------------------------------------
# Validate module result
# --------------------------------------------------

Assert-JatTest `
    -Name 'ExternalSource follows JAT contract' `
    -Condition ($externalResult.ContractVersion -eq 1)

Assert-JatTest `
    -Name 'ExternalSource returned Partial status' `
    -Condition ($externalResult.Status -eq 'Partial')

Assert-JatTest `
    -Name 'ExternalSource does not request legacy fallback' `
    -Condition ($externalResult.NeedsLegacyFallback -eq $false)

Assert-JatTest `
    -Name 'ExternalSource identified an explicit match' `
    -Condition ($externalResult.Data.Decision -eq 'ExplicitExternalMatch')

Assert-JatTest `
    -Name 'ExternalSource confirmed the exact match' `
    -Condition ($externalResult.Data.IsMatch -eq $true)

Assert-JatTest `
    -Name 'ExternalSource identified the expected matching method' `
    -Condition ($externalResult.Data.MatchMethod -eq 'ExactStableExternalUrl')

Assert-JatTest `
    -Name 'ExternalSource returned the expected stable key' `
    -Condition ($externalResult.Data.MatchedKey -eq $expectedKey)

Assert-JatTest `
    -Name 'ExternalSource preserved both archives' `
    -Condition ($externalResult.Data.PreserveBothArchives -eq $true)

Assert-JatTest `
    -Name 'ExternalSource requires core validation' `
    -Condition ($externalResult.Data.RequiresCoreValidation -eq $true)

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
    -Name 'Persistence callback received one result' `
    -Condition ($script:persistReceivedCount -eq 1)

Assert-JatTest `
    -Name 'Persistence callback received ExternalSource result' `
    -Condition (
        @($script:persistReceivedResults | Where-Object {
            $_.ModuleId -eq 'Association.ExternalSource'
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
    Write-Host 'All isolated ExternalSource persistence tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host 'Some isolated ExternalSource persistence tests failed.' -ForegroundColor Red
    exit 1
}