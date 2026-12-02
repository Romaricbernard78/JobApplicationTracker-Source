Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$modulePath = Join-Path $PSScriptRoot "..\Modules\Association\Intervieweb.psm1"

if (-not (Test-Path $modulePath)) {
    throw "Intervieweb module not found: $modulePath"
}

Import-Module $modulePath -Force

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

function Invoke-TestContext {
    param(
        [AllowNull()][string]$Url
    )

    $context = [pscustomobject]@{
        ExternalSource = [pscustomobject]@{
            SourceUrl = $Url
        }
    }

    return Invoke-JatModule -Context $context
}

Write-Host "`n=== Intervieweb module tests ===" -ForegroundColor Cyan

# Test 1: REEL French URL
$result = Invoke-TestContext `
    -Url "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/fr"

Assert-Test `
    -Name "REEL French URL is recognized" `
    -Condition ($result.Status -eq "Partial")

Assert-Test `
    -Name "REEL tenant is identified" `
    -Condition ($result.Data.Tenant -eq "reel")

Assert-Test `
    -Name "REEL company is identified" `
    -Condition ($result.Data.Company -eq "REEL")

Assert-Test `
    -Name "REEL offer identifier is extracted" `
    -Condition ($result.Data.OfferIdentifier -eq "12345")

Assert-Test `
    -Name "REEL French language is extracted" `
    -Condition ($result.Data.Descriptor.Language -eq "fr")

Assert-Test `
    -Name "REEL French stable key is normalized" `
    -Condition ($result.Data.StableKey -eq "inrecruitingfr.intervieweb.it/reel/jobs/12345")

# Test 2: REEL English URL
$resultEnglish = Invoke-TestContext `
    -Url "https://inrecruitingfr.intervieweb.it/reel/jobs/12345/en"

Assert-Test `
    -Name "REEL English URL is recognized" `
    -Condition ($resultEnglish.Status -eq "Partial")

Assert-Test `
    -Name "REEL English tenant is identified" `
    -Condition ($resultEnglish.Data.Tenant -eq "reel")

Assert-Test `
    -Name "REEL English language is extracted" `
    -Condition ($resultEnglish.Data.Descriptor.Language -eq "en")

Assert-Test `
    -Name "REEL French and English URLs have the same stable key" `
    -Condition ($result.Data.StableKey -ceq $resultEnglish.Data.StableKey)

# Test 3: Unknown Intervieweb tenant
$resultUnknown = Invoke-TestContext `
    -Url "https://example.intervieweb.it/jobs/98765"

Assert-Test `
    -Name "Unknown Intervieweb tenant is recognized as Intervieweb" `
    -Condition ($resultUnknown.Status -eq "Partial")

Assert-Test `
    -Name "Unknown tenant is not identified as REEL" `
    -Condition ([string]::IsNullOrWhiteSpace($resultUnknown.Data.Tenant))

Assert-Test `
    -Name "Unknown tenant does not invent a company" `
    -Condition ([string]::IsNullOrWhiteSpace($resultUnknown.Data.Company))

Assert-Test `
    -Name "Unknown tenant decision is explicit" `
    -Condition ($resultUnknown.Data.Decision -eq "UnknownInterviewebTenant")

# Test 4: Non-Intervieweb URL
$resultOther = Invoke-TestContext `
    -Url "https://www.linkedin.com/jobs/view/123456789"

Assert-Test `
    -Name "Non-Intervieweb URL is skipped" `
    -Condition ($resultOther.Status -eq "Skipped")

Assert-Test `
    -Name "Non-Intervieweb decision is explicit" `
    -Condition ($resultOther.Data.Decision -eq "NotIntervieweb")

# Test 5: Missing URL
$resultMissing = Invoke-TestContext -Url $null

Assert-Test `
    -Name "Missing URL is skipped" `
    -Condition ($resultMissing.Status -eq "Skipped")

Assert-Test `
    -Name "Missing URL decision is explicit" `
    -Condition ($resultMissing.Data.Decision -eq "NoSourceUrl")

# Test 6: Contract consistency
Assert-Test `
    -Name "Module contract version is 1" `
    -Condition ($result.ContractVersion -eq 1)

Assert-Test `
    -Name "Module ID is Association.Intervieweb" `
    -Condition ($result.ModuleId -eq "Association.Intervieweb")

Assert-Test `
    -Name "Legacy fallback is disabled for identified REEL tenant" `
    -Condition ($result.NeedsLegacyFallback -eq $false)

# Summary
Write-Host "`n=== Test summary ===" -ForegroundColor Cyan
Write-Host "Passed : $script:Passed" -ForegroundColor Green
Write-Host "Failed : $script:Failed" -ForegroundColor Red
Write-Host "Total  : $($script:Passed + $script:Failed)"

if ($script:Failed -gt 0) {
    exit 1
}

Write-Host "`nAll Intervieweb module tests passed." -ForegroundColor Green
exit 0