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
Write-Host ' JobApplicationTracker - HTML Comparison Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

# 1. Verify and load the module
$moduleExists = Test-Path -LiteralPath $modulePath -PathType Leaf
Write-JatTestResult -Name 'ExternalSource.psm1 exists' -Condition $moduleExists

if (-not $moduleExists) {
    Write-Host 'Required module is missing. Test stopped.' -ForegroundColor Red
    exit 1
}

try {
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $comparisonCommand = Get-Command -Name Compare-JatExternalHtmlCaptures -ErrorAction Stop
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition ($null -ne $comparisonCommand)
}
catch {
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition $false -Details $_.Exception.Message
    exit 1
}

# 2. JSON-LD JobPosting extraction
Write-Host ''
Write-Host 'Scenario 1 - JSON-LD extraction' -ForegroundColor Yellow

$jsonDescription = 'The technical support team maintains computer systems and network infrastructure. It provides assistance to users and ensures the security of information systems.'
$jsonLd = @{
    '@context' = 'https://schema.org'
    '@type' = 'JobPosting'
    title = 'Technicien informatique'
    description = $jsonDescription
} | ConvertTo-Json -Depth 5 -Compress

$jsonHtml = @"
<html>
<head>
<script type="application/ld+json">
$jsonLd
</script>
</head>
<body><h1>Technicien informatique</h1></body>
</html>
"@

$jsonResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $jsonHtml -ExternalHtml $jsonHtml

Write-JatTestResult -Name 'JSON-LD description extracted for LinkedIn capture' -Condition ($jsonResult.LinkedInDescription -match 'technical support team') -Details $jsonResult.LinkedInDescription
Write-JatTestResult -Name 'JSON-LD description extracted for external capture' -Condition ($jsonResult.ExternalDescription -match 'security of information systems') -Details $jsonResult.ExternalDescription

# 3. LinkedIn expandable description extraction
Write-Host ''
Write-Host 'Scenario 2 - LinkedIn extraction' -ForegroundColor Yellow

$linkedinHtml = @'
<html><body>
<div class="job-description">
    <div data-testid="expandable-text-box">
        <p>The technical support team maintains computer systems.</p>
        <div><p>It provides assistance to users and ensures network security.</p></div>
    </div>
</div>
</body></html>
'@

$externalHtmlForLinkedIn = @'
<html><body>
<div itemprop="description">
    <p>The technical support team maintains computer systems.</p>
    <p>It provides assistance to users and ensures network security.</p>
</div>
</body></html>
'@

$linkedinResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $linkedinHtml -ExternalHtml $externalHtmlForLinkedIn

Write-JatTestResult -Name 'LinkedIn expandable description extracted' -Condition ($linkedinResult.LinkedInDescription -match 'technical support team') -Details $linkedinResult.LinkedInDescription
Write-JatTestResult -Name 'Nested LinkedIn HTML cleaned correctly' -Condition ($linkedinResult.LinkedInDescription -notmatch '<p>|</p>|<div>|</div>') -Details $linkedinResult.LinkedInDescription

# 4. External itemprop description extraction
Write-Host ''
Write-Host 'Scenario 3 - External HTML extraction' -ForegroundColor Yellow

Write-JatTestResult -Name 'External itemprop description extracted' -Condition ($linkedinResult.ExternalDescription -match 'network security') -Details $linkedinResult.ExternalDescription
Write-JatTestResult -Name 'External HTML tags cleaned correctly' -Condition ($linkedinResult.ExternalDescription -notmatch '<p>|</p>|<div>|</div>') -Details $linkedinResult.ExternalDescription

# 5. Text normalization
Write-Host ''
Write-Host 'Scenario 4 - Text normalization' -ForegroundColor Yellow

$normalizedLinkedInHtml = @'
<div data-testid="expandable-text-box">
    <p>L'équipe technique assure la sécurité des systèmes et accompagne les utilisateurs au quotidien.</p>
</div>
'@

$normalizedExternalHtml = @'
<div itemprop="description">
    <p>L’EQUIPE technique assure la securite des systemes et accompagne les utilisateurs au quotidien !</p>
</div>
'@

$normalizationResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $normalizedLinkedInHtml -ExternalHtml $normalizedExternalHtml

Write-JatTestResult -Name 'Accents, case and punctuation normalized' -Condition ($normalizationResult.HasCommonPassages -eq $true) -Details "LinkedIn words: $($normalizationResult.LinkedInWordCount); External words: $($normalizationResult.ExternalWordCount)"
Write-JatTestResult -Name 'Normalized common passage detected' -Condition ($normalizationResult.CommonPassages.Count -gt 0) -Details (($normalizationResult.CommonPassages | ForEach-Object { $_.Text }) -join ' | ')

# 6. Minimum common passage length / generic wording
Write-Host ''
Write-Host 'Scenario 5 - Minimum passage length' -ForegroundColor Yellow

$shortLinkedInHtml = @'
<div data-testid="expandable-text-box">
    <p>Nous recherchons une personne motivée pour rejoindre notre équipe technique.</p>
</div>
'@

$shortExternalHtml = @'
<div itemprop="description">
    <p>Nous recherchons une personne motivée pour développer nos applications internes.</p>
</div>
'@

$shortResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $shortLinkedInHtml -ExternalHtml $shortExternalHtml -MinimumWords 8
Write-JatTestResult -Name 'Generic common wording shorter than threshold rejected' -Condition ($shortResult.HasCommonPassages -eq $false) -Details "Common passages found: $($shortResult.CommonPassages.Count)"

# 7. Empty and incomplete descriptions
Write-Host ''
Write-Host 'Scenario 6 - Empty and incomplete descriptions' -ForegroundColor Yellow

$emptyResult = Compare-JatExternalHtmlCaptures -LinkedInHtml '' -ExternalHtml ''
Write-JatTestResult -Name 'Empty HTML handled without exception' -Condition ($null -ne $emptyResult -and $emptyResult.HasCommonPassages -eq $false)
Write-JatTestResult -Name 'Empty descriptions return zero words' -Condition ($emptyResult.LinkedInWordCount -eq 0 -and $emptyResult.ExternalWordCount -eq 0)

$incompleteLinkedInHtml = @'
<html><body><div data-testid="expandable-text-box">
<p>Some incomplete description without a closing container.
</body></html>
'@

$incompleteResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $incompleteLinkedInHtml -ExternalHtml ''
Write-JatTestResult -Name 'Incomplete HTML handled without exception' -Condition ($null -ne $incompleteResult -and $incompleteResult.HasCommonPassages -eq $false)

# 8. Long descriptions and comparison duration
Write-Host ''
Write-Host 'Scenario 7 - Long descriptions' -ForegroundColor Yellow

$firstPrefix = @(1..200 | ForEach-Object { "linkedinword$_" })
$secondPrefix = @(1..200 | ForEach-Object { "externalword$_" })
$commonLongPassage = @('the technical support team maintains secure computer systems', 'and provides assistance to internal users every day')
$firstSuffix = @(1..200 | ForEach-Object { "linkedinend$_" })
$secondSuffix = @(1..200 | ForEach-Object { "externalend$_" })

$longLinkedInDescription = ($firstPrefix + $commonLongPassage + $firstSuffix) -join ' '
$longExternalDescription = ($secondPrefix + $commonLongPassage + $secondSuffix) -join ' '

$longLinkedInHtml = @"
<div data-testid="expandable-text-box"><p>$longLinkedInDescription</p></div>
"@
$longExternalHtml = @"
<div itemprop="description"><p>$longExternalDescription</p></div>
"@

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$longResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $longLinkedInHtml -ExternalHtml $longExternalHtml
$stopwatch.Stop()

Write-JatTestResult -Name 'Long descriptions compared successfully' -Condition ($longResult.LinkedInWordCount -gt 300 -and $longResult.ExternalWordCount -gt 300) -Details "LinkedIn: $($longResult.LinkedInWordCount) words; External: $($longResult.ExternalWordCount) words"
Write-JatTestResult -Name 'Common passage detected in long descriptions' -Condition ($longResult.HasCommonPassages -eq $true) -Details (($longResult.CommonPassages | ForEach-Object { $_.Text }) -join ' | ')
Write-Host ("Long comparison duration: {0:N0} ms" -f $stopwatch.Elapsed.TotalMilliseconds) -ForegroundColor Gray

# 9. Invalid minimum word count
Write-Host ''
Write-Host 'Scenario 8 - Parameter validation' -ForegroundColor Yellow

$invalidParameterRejected = $false
try {
    Compare-JatExternalHtmlCaptures -LinkedInHtml $linkedinHtml -ExternalHtml $externalHtmlForLinkedIn -MinimumWords 0 | Out-Null
}
catch {
    $invalidParameterRejected = $true
}
Write-JatTestResult -Name 'Invalid MinimumWords value rejected' -Condition $invalidParameterRejected

# 10. Summary and cleanup
Remove-Module -Name ExternalSource -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All HTML comparison tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some HTML comparison tests failed.' -ForegroundColor Red
    exit 1
}
