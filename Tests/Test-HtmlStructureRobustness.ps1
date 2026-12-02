Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'
$passed = 0
$failed = 0

function Write-JatTestResult {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Condition,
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
Write-Host ' JobApplicationTracker - HTML Structure Robustness Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Host "[FAIL] Module not found: $modulePath" -ForegroundColor Red
    exit 1
}

try {
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $command = Get-Command -Name Compare-JatExternalHtmlCaptures -ErrorAction Stop
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition ($null -ne $command)
}
catch {
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition $false -Details $_.Exception.Message
    exit 1
}

# Case 1: Nested containers using the same tag name.
Write-Host ''
Write-Host 'Case 1 - Nested elements with identical tag names' -ForegroundColor Yellow

$nestedLinkedIn = @'
<div data-testid="expandable-text-box">
    <div>Outer section begins.</div>
    <div>
        <div>Nested section contains the technical support team and secure infrastructure responsibilities.</div>
    </div>
    <div>Outer section ends.</div>
</div>
'@

$nestedExternal = @'
<div itemprop="description">
    <div>Outer section begins.</div>
    <div>
        <div>Nested section contains the technical support team and secure infrastructure responsibilities.</div>
    </div>
    <div>Outer section ends.</div>
</div>
'@

$nestedResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $nestedLinkedIn -ExternalHtml $nestedExternal
Write-JatTestResult -Name 'Nested same-name div elements do not truncate extraction' -Condition ($nestedResult.LinkedInDescription -match 'Outer section ends')
Write-JatTestResult -Name 'Content inside the deepest nested div is retained' -Condition ($nestedResult.LinkedInDescription -match 'technical support team and secure infrastructure')

# Case 2: Attribute order should not matter for quoted target attributes.
Write-Host ''
Write-Host 'Case 2 - HTML attribute order' -ForegroundColor Yellow

$attributeOrderLinkedIn = @'
<div class="job-description" aria-label="Job details" data-testid="expandable-text-box">
    The infrastructure support team maintains secure business systems and assists internal users every day.
</div>
'@

$attributeOrderExternal = @'
<div class="job-description" itemprop="description" aria-label="Job details">
    The infrastructure support team maintains secure business systems and assists internal users every day.
</div>
'@

$attributeOrderResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $attributeOrderLinkedIn -ExternalHtml $attributeOrderExternal
Write-JatTestResult -Name 'LinkedIn marker is detected after other attributes' -Condition ($attributeOrderResult.LinkedInDescription -match 'infrastructure support team') -Details $attributeOrderResult.LinkedInDescription
Write-JatTestResult -Name 'External itemprop is detected between other attributes' -Condition ($attributeOrderResult.ExternalDescription -match 'infrastructure support team') -Details $attributeOrderResult.ExternalDescription

# Case 3: Missing closing tags.
Write-Host ''
Write-Host 'Case 3 - Missing closing tags' -ForegroundColor Yellow

$missingInnerCloseLinkedIn = @'
<div data-testid="expandable-text-box">
    <p>The infrastructure support team maintains secure systems and assists internal users every day.
</div>
'@

$missingInnerCloseExternal = @'
<div itemprop="description">
    <p>The infrastructure support team maintains secure systems and assists internal users every day.
</div>
'@

$missingInnerCloseResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $missingInnerCloseLinkedIn -ExternalHtml $missingInnerCloseExternal
Write-JatTestResult -Name 'Missing inner paragraph closing tags do not prevent extraction' -Condition ($missingInnerCloseResult.LinkedInDescription -match 'assists internal users every day') -Details $missingInnerCloseResult.LinkedInDescription
Write-JatTestResult -Name 'Descriptions with missing inner closing tags remain comparable' -Condition ($missingInnerCloseResult.HasCommonPassages -eq $true)

$missingContainerClose = @'
<div data-testid="expandable-text-box">
    <p>This description container is never closed, so its boundary is ambiguous.
'@

$missingContainerResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $missingContainerClose -ExternalHtml ''
Write-JatTestResult -Name 'Missing outer container closing tag is handled without exception' -Condition ($null -ne $missingContainerResult)
Write-JatTestResult -Name 'Unclosed outer container currently returns an empty description' -Condition ([string]::IsNullOrWhiteSpace($missingContainerResult.LinkedInDescription)) -Details $missingContainerResult.LinkedInDescription

# Case 4: Multiple itemprop description elements.
Write-Host ''
Write-Host 'Case 4 - Multiple itemprop description elements' -ForegroundColor Yellow

$multipleItempropExternal = @'
<html><body>
    <div itemprop="description">
        First description block: introductory employer information only.
    </div>
    <div itemprop="description">
        Second description block: the infrastructure support team maintains secure systems and assists internal users every day.
    </div>
</body></html>
'@

$multipleItempropResult = Compare-JatExternalHtmlCaptures -LinkedInHtml '' -ExternalHtml $multipleItempropExternal
Write-JatTestResult -Name 'First matching itemprop description element is selected' -Condition ($multipleItempropResult.ExternalDescription -match 'First description block') -Details $multipleItempropResult.ExternalDescription
Write-JatTestResult -Name 'Later itemprop description is not merged into the first' -Condition ($multipleItempropResult.ExternalDescription -notmatch 'Second description block') -Details $multipleItempropResult.ExternalDescription

Remove-Module -Name ExternalSource -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All HTML structure robustness tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some HTML structure robustness tests failed.' -ForegroundColor Red
    exit 1
}
