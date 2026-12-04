[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'

Import-Module -Name $contractsPath -Force -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$invoke = $module.ExportedCommands['Invoke-JatModule']
if ($null -eq $invoke) {
    throw 'LinkedIn extraction module does not export Invoke-JatModule.'
}

$passed = 0
$failed = 0
function Assert-JatLinkedInParity {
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

$partnerUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/44574408/fr'
$encodedPartnerUrl = [uri]::EscapeDataString($partnerUrl)
$html = @"
<!doctype html>
<html lang="fr">
<head>
<script type="application/ld+json">
{
  "@context": "https://schema.org",
  "@type": ["Thing", "https://schema.org/JobPosting"],
  "title": "Administrateur JSON-LD",
  "datePosted": "2026-11-11 invalid",
  "identifier": { "@type": "PropertyValue", "value": "PLATFORM-123" },
  "hiringOrganization": { "@type": "Organization", "name": "Example Employer" },
  "jobLocation": [
    {
      "@type": "Place",
      "address": {
        "@type": "PostalAddress",
        "addressLocality": "Montréal",
        "postalCode": "H2X 1Y4",
        "addressCountry": { "@type": "Country", "name": "", "value": "Canada" }
      }
    },
    {
      "@type": "Place",
      "address": "Remote - France"
    }
  ]
}
</script>
</head>
<body>
<div data-testid="lazy-column">
  <p>Titre visible qui ne doit pas remplacer le JSON-LD</p>
  <h2>À propos de l'offre d'emploi</h2>
</div>
<a href="https://careers.example.test/wrong">Site de l'entreprise</a>
<a aria-label="Postuler sur le site de l’entreprise" href="https://www.linkedin.com/safety/go?url=$encodedPartnerUrl&amp;trk=public_jobs_apply-link-offsite">
  Postuler sur le site de l’entreprise
</a>
<div>Clic de candidature</div>
</body>
</html>
"@

$result = & $invoke -Context @{
    Html = $html
    SourceUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
    Source = 'LinkedIn'
    CaptureDate = '2026-11-16T10:00:00+01:00'
}

Assert-JatLinkedInParity -Name 'LinkedIn extraction respects the module result contract' -Test {
    if (-not (Test-JatModuleResult -Result $result)) { throw 'Invalid module result contract.' }
    if ($result.ModuleId -ne 'Extraction.LinkedIn') { throw "Unexpected module ID: $($result.ModuleId)" }
}

Assert-JatLinkedInParity -Name 'JSON-LD title remains authoritative over the visible panel' -Test {
    if ($result.Data.JobTitle -ne 'Administrateur JSON-LD') { throw "Received: $($result.Data.JobTitle)" }
}

Assert-JatLinkedInParity -Name 'JSON-LD company is preserved' -Test {
    if ($result.Data.Company -ne 'Example Employer') { throw "Received: $($result.Data.Company)" }
}

Assert-JatLinkedInParity -Name 'Invalid date with a valid ISO prefix matches legacy fallback' -Test {
    if ($result.Data.PublishedDate -ne '2026-11-11') { throw "Received: $($result.Data.PublishedDate)" }
}

Assert-JatLinkedInParity -Name 'Multiple locations and country object values match legacy formatting' -Test {
    $expected = 'Montréal (H2X 1Y4), Canada / Remote - France'
    if ($result.Data.Location -ne $expected) { throw "Expected '$expected'; received '$($result.Data.Location)'." }
}

Assert-JatLinkedInParity -Name 'LinkedIn listing ID is not stored as the employer reference' -Test {
    if ($result.Data.Reference) { throw "Unexpected reference: $($result.Data.Reference)" }
    if ($result.Data.LinkedInJobId -ne '1234567890') { throw "Unexpected LinkedIn ID: $($result.Data.LinkedInJobId)" }
}

Assert-JatLinkedInParity -Name 'Only the actual Apply button supplies partner URL evidence' -Test {
    if ($result.Data.PartnerUrl -ne $partnerUrl) { throw "Unexpected partner URL: $($result.Data.PartnerUrl)" }
    if ($result.Data.ApplyUrl -ne $partnerUrl) { throw "Unexpected apply URL: $($result.Data.ApplyUrl)" }
    if ($result.Data.PartnerHost -ne 'inrecruitingfr.intervieweb.it') { throw "Unexpected host: $($result.Data.PartnerHost)" }
    if ($result.Data.PartnerUrlKey -ne 'inrecruitingfr.intervieweb.it/reel/jobs/44574408') { throw "Unexpected key: $($result.Data.PartnerUrlKey)" }
}

Assert-JatLinkedInParity -Name 'Apply click indicator is retained' -Test {
    if (-not $result.Data.Clic_postuler) { throw 'Apply click indicator was not detected.' }
}

$relativeHtml = @'
<html><head>
<script type="application/ld+json">
{"@context":"https://schema.org","@type":"JobPosting","title":"Technicien support","datePosted":"2026-11-01","jobLocation":{"@type":"Place","address":{"@type":"PostalAddress","addressLocality":"Lyon","addressRegion":"Auvergne-Rhône-Alpes"}}}
</script>
</head><body>
<span>Paris, Île-de-France, France</span><span></span> · <span></span><span>il y a 2 jours</span>
</body></html>
'@
$relativeResult = & $invoke -Context @{
    Html = $relativeHtml
    SourceUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
    Source = 'LinkedIn'
    CaptureDate = '2026-11-16T10:00:00+01:00'
}

Assert-JatLinkedInParity -Name 'LinkedIn header location overrides JSON-LD location as in legacy flow' -Test {
    if ($relativeResult.Data.Location -ne 'Paris, Île-de-France, France') { throw "Received: $($relativeResult.Data.Location)" }
}

Assert-JatLinkedInParity -Name 'Relative publication date uses the capture timestamp' -Test {
    if ($relativeResult.Data.PublishedDate -ne '2026-11-14') { throw "Received: $($relativeResult.Data.PublishedDate)" }
}

$republishedHtml = $relativeHtml.Replace('il y a 2 jours','Republication il y a 3 jours')
$republishedResult = & $invoke -Context @{
    Html = $republishedHtml
    SourceUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
    Source = 'LinkedIn'
    CaptureDate = '2026-11-16T10:00:00+01:00'
}

Assert-JatLinkedInParity -Name 'Republished LinkedIn listing clears the original publication date' -Test {
    if (-not $republishedResult.Data.Republished) { throw 'Republished flag was not set.' }
    if ($republishedResult.Data.PublishedDate) { throw "Republished listing retained date '$($republishedResult.Data.PublishedDate)'." }
}

$nonApplyHtml = @'
<html><body>
<a href="https://careers.example.test/jobs/123">Voir le site de l'entreprise</a>
</body></html>
'@
$nonApplyResult = & $invoke -Context @{
    Html = $nonApplyHtml
    SourceUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
    Source = 'LinkedIn'
}
Assert-JatLinkedInParity -Name 'Unrelated external links are not mistaken for Apply evidence' -Test {
    if ($nonApplyResult.Data.PartnerUrl) { throw "Unexpected partner URL: $($nonApplyResult.Data.PartnerUrl)" }
}

$secondPartnerUrl = 'https://jobs.example.test/offers/987'
$encodedSecondPartnerUrl = [uri]::EscapeDataString($secondPartnerUrl)
$ambiguousHtml = @"
<html><body>
<a aria-label="Postuler sur le site de l’entreprise" href="https://www.linkedin.com/safety/go?url=$encodedPartnerUrl">Postuler</a>
<a aria-label="Postuler sur le site de l’entreprise" href="https://www.linkedin.com/safety/go?url=$encodedSecondPartnerUrl">Postuler</a>
</body></html>
"@
$ambiguousResult = & $invoke -Context @{
    Html = $ambiguousHtml
    SourceUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
    Source = 'LinkedIn'
}
Assert-JatLinkedInParity -Name 'Multiple distinct Apply destinations are rejected as ambiguous' -Test {
    if ($ambiguousResult.Data.PartnerUrl) { throw "Ambiguous URL was accepted: $($ambiguousResult.Data.PartnerUrl)" }
}

Write-Host ''
Write-Host "LinkedIn extraction parity tests: $passed passed, $failed failed."
if ($failed -gt 0) { exit 1 }
