[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$contractsPath = Join-Path $sourceRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $sourceRoot 'Modules/Extraction/GenericHtml/GenericHtml.psm1'

Import-Module -Name $contractsPath -Force -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$invoke = $module.ExportedCommands['Invoke-JatModule']
if ($null -eq $invoke) {
    throw 'Generic HTML extraction module does not export Invoke-JatModule.'
}

$passed = 0
$failed = 0
function Assert-JatExtraction {
    param([string]$Name,[scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

$html = @'
<!doctype html>
<html lang="fr">
<head>
<meta property="og:title" content="Administrateur systèmes et réseaux">
<script type="application/ld+json">
{
  "@context": "https://schema.org",
  "@graph": [
    {
      "@type": "Organization",
      "name": "Example Employer"
    },
    {
      "@type": ["Thing", "JobPosting"],
      "title": "Administrateur systèmes et réseaux",
      "datePosted": "2026-11-10",
      "identifier": { "@type": "PropertyValue", "name": "Reference", "value": "JOB-2026-12345" },
      "hiringOrganization": { "@type": "Organization", "name": "Example Employer" },
      "jobLocation": {
        "@type": "Place",
        "address": {
          "@type": "PostalAddress",
          "addressLocality": "Lyon",
          "addressRegion": "Auvergne-Rhône-Alpes",
          "postalCode": "69000",
          "addressCountry": { "@type": "Country", "name": "France" }
        }
      },
      "description": "<p>Administration des serveurs.</p>"
    }
  ]
}
</script>
</head>
<body><h1>Administrateur systèmes et réseaux</h1></body>
</html>
'@

$result = & $invoke -Context @{
    Html = $html
    SourceUrl = 'https://jobs.example.test/offers/12345'
    Source = 'ExampleATS'
}

Assert-JatExtraction -Name 'Generic extraction returns a valid module result' -Test {
    if (-not (Test-JatModuleResult -Result $result)) { throw 'Result does not satisfy the module contract.' }
    if ($result.ModuleId -ne 'Extraction.GenericHtml') { throw "Unexpected module ID: $($result.ModuleId)" }
}

Assert-JatExtraction -Name 'JobPosting nested in @graph and array @type is identified' -Test {
    if ($result.Data.JobTitle -ne 'Administrateur systèmes et réseaux') { throw "Unexpected title: $($result.Data.JobTitle)" }
}

Assert-JatExtraction -Name 'Country object is normalized to its name' -Test {
    $expected = 'Lyon, Auvergne-Rhône-Alpes, 69000, France'
    if ($result.Data.Location -ne $expected) { throw "Expected '$expected', received '$($result.Data.Location)'." }
}

Assert-JatExtraction -Name 'Employer, publication date and reference remain intact' -Test {
    if ($result.Data.Company -ne 'Example Employer') { throw "Unexpected employer: $($result.Data.Company)" }
    if ($result.Data.PublishedDate -ne '2026-11-10') { throw "Unexpected publication date: $($result.Data.PublishedDate)" }
    if ($result.Data.Reference -ne 'JOB-2026-12345') { throw "Unexpected reference: $($result.Data.Reference)" }
}

Write-Host ''
Write-Host "Extraction child tests: $passed passed, $failed failed."
if ($failed -gt 0) { exit 1 }
