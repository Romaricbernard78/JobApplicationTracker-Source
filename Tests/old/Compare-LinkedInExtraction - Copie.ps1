Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = 'D:\programation\JobApplicationTracker'
$mainScript = Join-Path $projectRoot 'SuiviCandidatures.ps1'
$modulePath = Join-Path $projectRoot 'Modules\Extraction\LinkedIn\LinkedIn.psm1'

Write-Host "`n=== LinkedIn extraction comparison ===" -ForegroundColor Cyan

# Validate project files.
foreach ($path in @($mainScript, $modulePath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required file not found: $path"
    }
}

# Request the HTML capture.
$htmlPath = Read-Host "`nFull path of the LinkedIn HTML capture"

if (-not (Test-Path -LiteralPath $htmlPath -PathType Leaf)) {
    throw "HTML capture not found: $htmlPath"
}

$html = Get-Content -LiteralPath $htmlPath -Raw

if ([string]::IsNullOrWhiteSpace($html)) {
    throw 'The HTML capture is empty.'
}

# Initialize the isolated test environment.
$script:AppRoot = $projectRoot
$script:DbPath = Join-Path $projectRoot 'Database\candidatures_test.db'
$script:DatabaseEnvironment = 'TEST'

if (-not (Test-Path -LiteralPath $script:DbPath -PathType Leaf)) {
    throw "Test database not found: $script:DbPath"
}

# Load historical function definitions without executing the application.
Write-Host "`nLoading historical functions..." -ForegroundColor Yellow

$tokens = $null
$parseErrors = $null

$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    $mainScript,
    [ref]$tokens,
    [ref]$parseErrors
)

if ($parseErrors.Count -gt 0) {
    throw "The main script contains parsing errors. Historical functions cannot be loaded safely."
}

$functionDefinitions = $ast.FindAll(
    {
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
    },
    $true
)

foreach ($functionDefinition in $functionDefinitions) {
    . ([scriptblock]::Create($functionDefinition.Extent.Text))
}

Write-Host "$($functionDefinitions.Count) function definitions loaded." -ForegroundColor Green

# Determine source URL and capture date from HTML metadata.
$sourceUrl = Get-MetaByName -Html $html -Name 'jat-source-url'
$captureDate = Get-MetaByName -Html $html -Name 'jat-captured-at'

if ([string]::IsNullOrWhiteSpace($sourceUrl)) {
    $sourceUrl = Read-Host 'LinkedIn job URL (leave empty if unavailable)'
}

# Run historical extraction.
Write-Host "`nRunning historical extraction..." -ForegroundColor Yellow

$legacyResult = Get-JobPostingFromHtml `
    -Html $html `
    -Url $sourceUrl `
    -Source 'LinkedIn'

if ($null -eq $legacyResult) {
    throw 'Historical extraction returned no result.'
}

# Load modular extractor.
Write-Host "`nLoading modular extractor..." -ForegroundColor Yellow

Import-Module $modulePath -Force

$moduleCommand = Get-Command Invoke-JatModule -ErrorAction Stop

# Build module context.
$context = @{
    Html        = $html
    SourceUrl   = $sourceUrl
    Source      = 'LinkedIn'
    CaptureDate = $captureDate
}

# Adapt invocation to the actual module function signature.
$moduleArguments = @{}

foreach ($parameterName in $moduleCommand.Parameters.Keys) {
    switch -Regex ($parameterName) {
        '^Context$' {
            $moduleArguments[$parameterName] = $context
            break
        }
        '^(Html|RawHtml|Content)$' {
            $moduleArguments[$parameterName] = $html
            break
        }
        '^(SourceUrl|Url|OriginalUrl)$' {
            $moduleArguments[$parameterName] = $sourceUrl
            break
        }
        '^(Source|CaptureSource)$' {
            $moduleArguments[$parameterName] = 'LinkedIn'
            break
        }
        '^(CaptureDate|CapturedAt)$' {
            $moduleArguments[$parameterName] = $captureDate
            break
        }
    }
}

if ($moduleArguments.Count -eq 0) {
    throw 'Unable to identify the parameters required by Invoke-JatModule.'
}

# Run modular extraction.
Write-Host "`nRunning modular extraction..." -ForegroundColor Yellow

$moduleResult = & $moduleCommand @moduleArguments

if ($null -eq $moduleResult) {
    throw 'Modular extraction returned no result.'
}

if ($moduleResult -is [array]) {
    $moduleResult = $moduleResult[-1]
}

$moduleData = $moduleResult.Data

if ($null -eq $moduleData) {
    throw 'The modular result does not contain a Data property.'
}

# Convert objects to dictionaries for comparison.
function Get-ComparisonValue {
    param(
        [object]$Object,
        [string]$Name
    )

    if ($null -eq $Object) {
        return ''
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return [string]$Object[$Name]
        }

        return ''
    }

    $property = $Object.PSObject.Properties[$Name]

    if ($null -ne $property) {
        return [string]$property.Value
    }

    return ''
}

# Compare common fields.
$fieldsToCompare = @(
    'Company',
    'JobTitle',
    'Location',
    'Reference',
    'PublishedDate',
    'Source',
    'LinkedInJobId',
    'LinkedInUrl',
    'ApplyUrl',
    'PartnerUrl',
    'PartnerUrlKey',
    'PartnerHost',
    'Republished',
    'Clic_postuler',
    'ExtractionWarning'
)

$comparison = foreach ($field in $fieldsToCompare) {
    $legacyValue = Get-ComparisonValue -Object $legacyResult -Name $field
    $moduleValue = Get-ComparisonValue -Object $moduleData -Name $field

    [PSCustomObject]@{
        Field       = $field
        Legacy      = $legacyValue
        Modular     = $moduleValue
        Identical   = ($legacyValue -ceq $moduleValue)
    }
}

# Display comparison.
Write-Host "`n=== COMPARISON RESULTS ===" -ForegroundColor Cyan

$comparison |
    Format-Table Field, Legacy, Modular, Identical -AutoSize -Wrap

# Display module diagnostics.
Write-Host "`n=== MODULAR RESULT STATUS ===" -ForegroundColor Cyan

[PSCustomObject]@{
    Status              = $moduleResult.Status
    NeedsLegacyFallback = $moduleResult.NeedsLegacyFallback
    Diagnostics         = ($moduleResult.Diagnostics -join ' | ')
} | Format-List

# Save complete results.
$outputPath = "$htmlPath.comparison.json"

$output = [ordered]@{
    CaptureFile = $htmlPath
    SourceUrl = $sourceUrl
    CaptureDate = $captureDate
    LegacyResult = $legacyResult
    ModularResult = $moduleResult
    Comparison = @($comparison)
}

$output |
    ConvertTo-Json -Depth 30 |
    Set-Content -LiteralPath $outputPath -Encoding UTF8

Write-Host "`nComparison completed." -ForegroundColor Green
Write-Host "Results saved to:" -ForegroundColor Cyan
Write-Host $outputPath -ForegroundColor White

$differences = @($comparison | Where-Object { -not $_.Identical })

Write-Host "`nIdentical fields: $($comparison.Count - $differences.Count) / $($comparison.Count)"

if ($differences.Count -gt 0) {
    Write-Host "Differences detected: $($differences.Count)" -ForegroundColor Yellow
} else {
    Write-Host 'All compared fields are identical.' -ForegroundColor Green
}