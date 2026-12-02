Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$interviewebPath = Join-Path $PSScriptRoot "..\Modules\Association\Intervieweb.psm1"
$externalSourcePath = Join-Path $PSScriptRoot "..\Modules\Association\ExternalSource.psm1"

foreach ($path in @($interviewebPath, $externalSourcePath)) {
    if (-not (Test-Path $path)) {
        throw "Required module not found: $path"
    }
}

$contractsPath = Join-Path $PSScriptRoot "..\Core\Contracts.psm1"

if (-not (Test-Path $contractsPath)) {
    throw "Contracts.psm1 not found: $contractsPath"
}

$contractsModule = Import-Module $contractsPath -Force -PassThru

$interviewebModule = Import-Module $interviewebPath -Force -PassThru
$externalSourceModule = Import-Module $externalSourcePath -Force -PassThru

$script:Passed = 0
$script:Failed = 0

function Assert-Test {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Condition,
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

function Invoke-ModuleFunction {
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.PSModuleInfo]$Module,

        [Parameter(Mandatory)]
        [object]$Context
    )

    $moduleCommand = $Module.ExportedCommands["Invoke-JatModule"]

    if ($null -eq $moduleCommand) {
        throw "Module '$($Module.Name)' does not export Invoke-JatModule."
    }

    return & $moduleCommand -Context $Context
}

Write-Host "`n=== Intervieweb / ExternalSource integration tests ===" -ForegroundColor Cyan

# --------------------------------------------------
# Test 1: Intervieweb identifies the REEL listing.
# --------------------------------------------------

$interviewebContext = [pscustomobject]@{
    ExternalSource = [pscustomobject]@{
        SourceUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/fr"
    }
}

$interviewebResult = Invoke-ModuleFunction `
    -Module $interviewebModule `
    -Context $interviewebContext

Assert-Test `
    -Name "Intervieweb identifies the REEL listing" `
    -Condition (
        $interviewebResult.Status -eq "Partial" -and
        $interviewebResult.Data.Tenant -eq "reel"
    )

$expectedStableKey = "inrecruitingfr.intervieweb.it/reel/jobs/12345"

Assert-Test `
    -Name "Intervieweb generates the expected stable key" `
    -Condition ($interviewebResult.Data.StableKey -ceq $expectedStableKey)

# --------------------------------------------------
# Test 2: ExternalSource associates LinkedIn with REEL.
# --------------------------------------------------

$externalContext = @{
    LinkedIn = @{
        PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
        PartnerUrlKey = $expectedStableKey
    }
    LinkedInSource = @{
        PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
        PartnerUrlKey = $expectedStableKey
        ArchivePath = "linkedin-capture.html"
    }
    ExternalSource = @{
        SourceName = "REEL"
        SourceUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/fr"
        ArchivePath = "reel-capture.html"
    }
}

$externalResult = Invoke-ModuleFunction `
    -Module $externalSourceModule `
    -Context $externalContext

Assert-Test `
    -Name "ExternalSource confirms the explicit REEL association" `
    -Condition ($externalResult.Data.Decision -eq "ExplicitExternalMatch")

Assert-Test `
    -Name "Exact REEL association does not request legacy fallback" `
    -Condition (
        $externalResult.Status -eq "Partial" -and
        $externalResult.NeedsLegacyFallback -eq $false
    )

# --------------------------------------------------
# Test 3: Different offer identifiers are not associated.
# --------------------------------------------------

$differentOfferContext = @{
	LinkedIn = @{
		PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
		PartnerUrlKey = $expectedStableKey
	}
    LinkedInSource = @{
        PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
        PartnerUrlKey = $expectedStableKey
        ArchivePath = "linkedin-capture.html"
    }
    ExternalSource = @{
        SourceName = "REEL"
        SourceUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/67890/fr"
        ArchivePath = "reel-other-capture.html"
    }
}

$differentOfferResult = Invoke-ModuleFunction `
    -Module $externalSourceModule `
    -Context $differentOfferContext

Assert-Test `
    -Name "Different REEL offer identifiers are not associated" `
    -Condition ($differentOfferResult.Data.Decision -ne "ExplicitExternalMatch")

Assert-Test `
    -Name "Different valid URLs do not request legacy fallback" `
    -Condition (
        $differentOfferResult.Status -eq "Partial" -and
        $differentOfferResult.NeedsLegacyFallback -eq $false
    )
# --------------------------------------------------
# Test 4: Invalid external source URL requests fallback.
# --------------------------------------------------

$invalidExternalContext = @{
    LinkedIn = @{
        PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
        PartnerUrlKey = $expectedStableKey
    }
    LinkedInSource = @{
        PartnerUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"
        PartnerUrlKey = $expectedStableKey
        ArchivePath = "linkedin-capture.html"
    }
    ExternalSource = @{
        SourceName = "REEL"
        SourceUrl = "ftp://inrecruitingfr.intervieweb.it/reel/jobs/12345"
        ArchivePath = "reel-capture.html"
    }
}

$invalidExternalResult = Invoke-ModuleFunction `
    -Module $externalSourceModule `
    -Context $invalidExternalContext

Assert-Test `
    -Name "Invalid external source URL cannot produce an exact association" `
    -Condition (
        $invalidExternalResult.Status -eq "Partial" -and
        $invalidExternalResult.Data.Decision -eq "NoAssociationCandidate" -and
        $invalidExternalResult.NeedsLegacyFallback -eq $false
    )

# --------------------------------------------------
# Test 5: Missing LinkedIn target does not create association.
# --------------------------------------------------

$missingTargetContext = @{
    LinkedIn = @{}
    LinkedInSource = @{
        ArchivePath = "linkedin-capture.html"
    }
    ExternalSource = @{
        SourceName = "REEL"
        SourceUrl = "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/fr"
        ArchivePath = "reel-capture.html"
    }
}

$missingTargetResult = Invoke-ModuleFunction `
    -Module $externalSourceModule `
    -Context $missingTargetContext

Assert-Test `
    -Name "Missing LinkedIn external target does not create an association" `
    -Condition (
        $missingTargetResult.Status -eq "Partial" -and
        $missingTargetResult.Data.Decision -eq "NoAssociationCandidate"
    )

Assert-Test `
    -Name "Missing LinkedIn target does not request legacy fallback" `
    -Condition (
        $missingTargetResult.NeedsLegacyFallback -eq $false
    )
# --------------------------------------------------
# Test 6: Known REEL tenant does not request legacy fallback.
# --------------------------------------------------

Assert-Test `
    -Name "Known REEL tenant does not request legacy fallback" `
    -Condition (
        $interviewebResult.NeedsLegacyFallback -eq $false
    )

# --------------------------------------------------
# Test 7: Unknown Intervieweb tenant remains usable.
# --------------------------------------------------

$unknownTenantContext = [pscustomobject]@{
    ExternalSource = [pscustomobject]@{
        SourceUrl = "https://example.intervieweb.it/jobs/98765"
    }
}

$unknownTenantResult = Invoke-ModuleFunction `
    -Module $interviewebModule `
    -Context $unknownTenantContext

Assert-Test `
    -Name "Unknown Intervieweb tenant is recognized without legacy fallback" `
    -Condition (
        $unknownTenantResult.Status -eq "Partial" -and
        $unknownTenantResult.Data.Decision -eq "UnknownInterviewebTenant" -and
        $unknownTenantResult.NeedsLegacyFallback -eq $false
    )

# --------------------------------------------------
# Test 8: Missing source URL requests legacy fallback.
# --------------------------------------------------

$noUrlContext = [pscustomobject]@{
    ExternalSource = @{}
}

$noUrlResult = Invoke-ModuleFunction `
    -Module $interviewebModule `
    -Context $noUrlContext

Assert-Test `
    -Name "Missing source URL requests legacy fallback" `
    -Condition (
        $noUrlResult.Status -eq "Skipped" -and
        $noUrlResult.NeedsLegacyFallback -eq $true
    )

# --------------------------------------------------
# Test 9: Non-Intervieweb URL requests legacy fallback.
# --------------------------------------------------

$nonInterviewebContext = [pscustomobject]@{
    ExternalSource = [pscustomobject]@{
        SourceUrl = "https://example.com/jobs/12345"
    }
}

$nonInterviewebResult = Invoke-ModuleFunction `
    -Module $interviewebModule `
    -Context $nonInterviewebContext

Assert-Test `
    -Name "Non-Intervieweb URL requests legacy fallback" `
    -Condition (
        $nonInterviewebResult.Status -eq "Skipped" -and
        $nonInterviewebResult.NeedsLegacyFallback -eq $true
    )

# --------------------------------------------------
# Test 10: Module exports.
# --------------------------------------------------

Assert-Test `
    -Name "Intervieweb module exports Invoke-JatModule" `
    -Condition (
        $null -ne $interviewebModule.ExportedCommands["Invoke-JatModule"]
    )

Assert-Test `
    -Name "ExternalSource module exports Invoke-JatModule" `
    -Condition (
        $null -ne $externalSourceModule.ExportedCommands["Invoke-JatModule"]
    )

# --------------------------------------------------
# Cleanup
# --------------------------------------------------

Remove-Module $interviewebModule -Force
Remove-Module $externalSourceModule -Force

# --------------------------------------------------
# Summary
# --------------------------------------------------

Write-Host "`n=== Test summary ===" -ForegroundColor Cyan
Write-Host "Passed : $script:Passed" -ForegroundColor Green
Write-Host "Failed : $script:Failed" -ForegroundColor Red
Write-Host "Total  : $($script:Passed + $script:Failed)"

if ($script:Failed -gt 0) {
    exit 1
}

Write-Host "`nAll Intervieweb integration tests passed." -ForegroundColor Green
exit 0