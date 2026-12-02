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
Write-Host ' JobApplicationTracker - JSON-LD Robustness Tests' -ForegroundColor Cyan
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

# Case 1: Multiple JSON-LD blocks. The first is not a JobPosting;
# the second contains the description that should be selected.
Write-Host ''
Write-Host 'Case 1 - Multiple JSON-LD blocks' -ForegroundColor Yellow

$irrelevantJson = @{
    '@context' = 'https://schema.org'
    '@type' = 'Organization'
    name = 'Example employer'
    description = 'This organization description must not be selected.'
} | ConvertTo-Json -Depth 5 -Compress

$jobDescription = 'The infrastructure support team maintains secure business systems and assists internal users every working day.'
$jobJson = @{
    '@context' = 'https://schema.org'
    '@type' = 'JobPosting'
    title = 'IT Support Specialist'
    description = $jobDescription
} | ConvertTo-Json -Depth 5 -Compress

$multipleBlocksHtml = @"
<html><head>
<script type="application/ld+json">
$irrelevantJson
</script>
<script type="application/ld+json">
$jobJson
</script>
</head><body></body></html>
"@

$multipleBlocksResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $multipleBlocksHtml -ExternalHtml $multipleBlocksHtml
Write-JatTestResult -Name 'JobPosting found after an unrelated JSON-LD block' -Condition ($multipleBlocksResult.LinkedInDescription -match 'infrastructure support team') -Details $multipleBlocksResult.LinkedInDescription
Write-JatTestResult -Name 'Unrelated Organization description is not selected' -Condition ($multipleBlocksResult.LinkedInDescription -notmatch 'organization description must not be selected') -Details $multipleBlocksResult.LinkedInDescription

# Case 2: JobPosting nested inside an @graph array.
Write-Host ''
Write-Host 'Case 2 - Nested @graph structure' -ForegroundColor Yellow

$graphJson = @{
    '@context' = 'https://schema.org'
    '@graph' = @(
        @{
            '@type' = 'Organization'
            name = 'Example employer'
        },
        @{
            '@type' = 'WebPage'
            name = 'Job details'
            mainEntity = @{
                '@type' = 'JobPosting'
                title = 'Systems Administrator'
                description = 'Systems administrators monitor network availability and maintain secure infrastructure for business operations.'
            }
        }
    )
} | ConvertTo-Json -Depth 10 -Compress

$graphHtml = @"
<html><head>
<script type="application/ld+json">
$graphJson
</script>
</head><body></body></html>
"@

$graphResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $graphHtml -ExternalHtml $graphHtml
Write-JatTestResult -Name 'JobPosting nested in @graph is discovered' -Condition ($graphResult.LinkedInDescription -match 'monitor network availability') -Details $graphResult.LinkedInDescription
Write-JatTestResult -Name 'Nested JobPosting description is extracted in full' -Condition ($graphResult.LinkedInDescription -match 'business operations') -Details $graphResult.LinkedInDescription

# Case 3: An invalid JSON-LD block must not prevent a later valid block
# from being inspected.
Write-Host ''
Write-Host 'Case 3 - Invalid JSON-LD followed by valid JSON-LD' -ForegroundColor Yellow

$validAfterInvalidJson = @{
    '@context' = 'https://schema.org'
    '@type' = 'JobPosting'
    title = 'Helpdesk Technician'
    description = 'Helpdesk technicians troubleshoot workstation incidents and provide technical assistance to employees.'
} | ConvertTo-Json -Depth 5 -Compress

$invalidThenValidHtml = @"
<html><head>
<script type="application/ld+json">
{ "broken": true, this is not valid JSON }
</script>
<script type="application/ld+json">
$validAfterInvalidJson
</script>
</head><body></body></html>
"@

$invalidThenValidResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $invalidThenValidHtml -ExternalHtml $invalidThenValidHtml
Write-JatTestResult -Name 'Invalid JSON-LD block is skipped without aborting extraction' -Condition ($invalidThenValidResult.LinkedInDescription -match 'troubleshoot workstation incidents') -Details $invalidThenValidResult.LinkedInDescription
Write-JatTestResult -Name 'Valid block after malformed block is extracted in full' -Condition ($invalidThenValidResult.LinkedInDescription -match 'technical assistance to employees') -Details $invalidThenValidResult.LinkedInDescription

Remove-Module -Name ExternalSource -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All JSON-LD robustness tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some JSON-LD robustness tests failed.' -ForegroundColor Red
    exit 1
}
