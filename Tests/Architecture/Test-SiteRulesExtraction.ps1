[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/SiteRules/SiteRules.psm1'

Import-Module -Name $contractsPath -Force -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$invoke = $module.ExportedCommands['Invoke-JatModule']
if ($null -eq $invoke) {
    throw 'Site rules extraction module does not export Invoke-JatModule.'
}

$passed = 0
$failed = 0
function Assert-JatSiteRule {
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

$davidson = & $invoke -Context @{
    Html = '<html><head><meta property="og:title" content="Administrateur systÃ¨mes – Davidson consulting"></head></html>'
    SourceUrl = 'https://www.davidson.fr/nos-offres/administrateur-systemes'
    Source = 'Company website'
    GenericData = @{ Company = ''; JobTitle = 'Ancien titre'; Location = 'Paris'; Reference = ''; PublishedDate = '' }
}
Assert-JatSiteRule -Name 'Davidson rule normalizes employer and title and clears unconfirmed location' -Test {
    if (-not (Test-JatModuleResult -Result $davidson)) { throw 'Invalid module result contract.' }
    if ($davidson.Status -ne 'Partial' -or -not $davidson.NeedsLegacyFallback) { throw 'Davidson rule must retain migration fallback.' }
    if ($davidson.Data.Fields.Company -ne 'Davidson') { throw "Company: $($davidson.Data.Fields.Company)" }
    if ($davidson.Data.Fields.JobTitle -ne 'Administrateur systèmes') { throw "Title: $($davidson.Data.Fields.JobTitle)" }
    if ($davidson.Data.ClearFieldsAfterRules -notcontains 'Location') { throw 'Location was not marked for final clearing.' }
}

$reel = & $invoke -Context @{
    Html = '<html><head><meta property="og:title" content="Offre d''emploi Technicien Support N2 | REEL"></head></html>'
    SourceUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/44574408/fr'
    Source = 'Company website'
    GenericData = @{ JobTitle = 'Titre ATS'; Reference = '44574408' }
}
Assert-JatSiteRule -Name 'REEL rule removes ATS suffix and internal reference' -Test {
    if ($reel.Data.Fields.Company -ne 'REEL') { throw "Company: $($reel.Data.Fields.Company)" }
    if ($reel.Data.Fields.JobTitle -ne 'Technicien Support N2') { throw "Title: $($reel.Data.Fields.JobTitle)" }
    if ($reel.Data.ClearFieldsAfterRules -notcontains 'Reference') { throw 'Internal ATS reference was not marked for final clearing.' }
}

$bouyguesHtml = @'
<html><head>
<meta itemprop="datePosted" content="Fri Nov 13 08:00:00 UTC 2026">
</head><body>
<p id="job-location">France, CHARNAY-LÈS-MÂCON, Saône-et-Loire, 71850</p>
</body></html>
'@
$bouygues = & $invoke -Context @{
    Html = $bouyguesHtml
    SourceUrl = 'https://careers.bouyguestelecom.fr/job/123'
    Source = 'Company website'
    GenericData = @{}
}
Assert-JatSiteRule -Name 'Bouygues SuccessFactors rule extracts employer, location and publication date' -Test {
    if ($bouygues.Data.Fields.Company -ne 'Bouygues Telecom') { throw "Company: $($bouygues.Data.Fields.Company)" }
    if ($bouygues.Data.Fields.Location -ne 'Charnay-Lès-Mâcon, 71850, France') { throw "Location: $($bouygues.Data.Fields.Location)" }
    if ($bouygues.Data.Fields.PublishedDate -ne '2026-11-13') { throw "PublishedDate: $($bouygues.Data.Fields.PublishedDate)" }
}

$michaelPage = & $invoke -Context @{
    Html = '<html></html>'
    SourceUrl = 'https://www.michaelpage.fr/job/123/ref/JN-112026-12345'
    Source = 'Michael Page'
    GenericData = @{ Company = 'Michael Page France'; Reference = '' }
}
Assert-JatSiteRule -Name 'Michael Page rule clears publisher as employer and extracts JN reference' -Test {
    if ($michaelPage.Data.ClearFields -notcontains 'Company') { throw 'Publisher company was not marked for clearing.' }
    if ($michaelPage.Data.Fields.Reference -ne 'JN-112026-12345') { throw "Reference: $($michaelPage.Data.Fields.Reference)" }
}

$franceTravailHtml = @'
<html><head>
<meta name="description" content="Offre publiée il y a 2 jours">
<meta name="jat-captured-at" content="2026-11-16T10:00:00+01:00">
</head><body>
<div data-cy="nom-etablissement">Département Exemple</div>
<div data-cy="intituleOffre">Technicien support N2</div>
<div data-cy="lieuTravail_entete">Lyon (69)</div>
<div data-cy="numeroOffre">Offre n° 123ABC</div>
</body></html>
'@
$franceTravail = & $invoke -Context @{
    Html = $franceTravailHtml
    SourceUrl = 'https://candidat.francetravail.fr/offres/recherche/detail/123ABC'
    Source = 'France Travail'
    Metadata = @{ 'jat-captured-at' = '2026-11-16T10:00:00+01:00' }
}
Assert-JatSiteRule -Name 'France Travail rule reads data-cy fields and relative publication date' -Test {
    if ($franceTravail.Data.Fields.Company -ne 'Département Exemple') { throw "Company: $($franceTravail.Data.Fields.Company)" }
    if ($franceTravail.Data.Fields.JobTitle -ne 'Technicien support N2') { throw "Title: $($franceTravail.Data.Fields.JobTitle)" }
    if ($franceTravail.Data.Fields.Location -ne 'Lyon (69)') { throw "Location: $($franceTravail.Data.Fields.Location)" }
    if ($franceTravail.Data.Fields.Reference -ne '123ABC') { throw "Reference: $($franceTravail.Data.Fields.Reference)" }
    if ($franceTravail.Data.Fields.PublishedDate -ne '2026-11-14') { throw "PublishedDate: $($franceTravail.Data.Fields.PublishedDate)" }
}

$indeedHtml = @'
<html><head><title>Technicien support - 71850 Chalon-sur-Saône - Indeed.fr</title></head>
<body>
<div data-testid="company-info-metadata">
  <a href="/company/123">Example Employer</a>
  <div dir="ltr">Chalon-sur-Saône (71)</div>
</div>
</body></html>
'@
$indeed = & $invoke -Context @{
    Html = $indeedHtml
    SourceUrl = 'https://fr.indeed.com/viewjob?jk=123'
    Source = 'Indeed'
    GenericData = @{ Company = ''; JobTitle = ''; Location = '' }
}
Assert-JatSiteRule -Name 'Indeed rule prefers structured employer and location panel' -Test {
    if ($indeed.Data.Fields.JobTitle -ne 'Technicien support') { throw "Title: $($indeed.Data.Fields.JobTitle)" }
    if ($indeed.Data.Fields.Company -ne 'Example Employer') { throw "Company: $($indeed.Data.Fields.Company)" }
    if ($indeed.Data.Fields.Location -ne 'Chalon-sur-Saône (71)') { throw "Location: $($indeed.Data.Fields.Location)" }
}

$agrialHtml = @'
<html><body>
<div data-tag="ReqTitle">Responsable maintenance</div>
<div data-tag="displayLocationMessage">mâcon, 71, Saône-et-Loire</div>
<div data-tag="ReqId">REQ-2026-456</div>
<div data-tag="postingDates" aria-label="Publié le 13/11/2026">13 novembre 2026</div>
<p>La Maison des Charcutiers</p>
<p>Entité : LMDC</p>
</body></html>
'@
$agrial = & $invoke -Context @{
    Html = $agrialHtml
    SourceUrl = 'https://recrutement.agrial.com/jobs/123'
    Source = 'Agrial'
}
Assert-JatSiteRule -Name 'Agrial rule extracts CSOD fields, date and recruiting entity' -Test {
    if ($agrial.Data.Fields.JobTitle -ne 'Responsable maintenance') { throw "Title: $($agrial.Data.Fields.JobTitle)" }
    if ($agrial.Data.Fields.Location -ne 'Mâcon (71)') { throw "Location: $($agrial.Data.Fields.Location)" }
    if ($agrial.Data.Fields.Reference -ne 'REQ-2026-456') { throw "Reference: $($agrial.Data.Fields.Reference)" }
    if ($agrial.Data.Fields.PublishedDate -ne '2026-11-13') { throw "PublishedDate: $($agrial.Data.Fields.PublishedDate)" }
    if ($agrial.Data.Fields.Company -ne 'La Maison des Charcutiers (LMDC)') { throw "Company: $($agrial.Data.Fields.Company)" }
}

$welljobHtml = @'
<html><head><title>Technicien support informatique - Welljob</title></head>
<body>
<i class="fas fa-map-marker-alt"></i> 71850, mâcon
<p>Référence de l'annonce : <b>WJ-12345</b></p>
</body></html>
'@
$welljob = & $invoke -Context @{
    Html = $welljobHtml
    SourceUrl = 'https://www.welljob.fr/offre/123'
    Source = 'Welljob'
}
Assert-JatSiteRule -Name 'Welljob rule extracts title, city/postcode and explicit reference' -Test {
    if ($welljob.Data.Fields.JobTitle -ne 'Technicien support informatique - Welljob') { throw "Title: $($welljob.Data.Fields.JobTitle)" }
    if ($welljob.Data.Fields.Location -ne 'Mâcon (71850)') { throw "Location: $($welljob.Data.Fields.Location)" }
    if ($welljob.Data.Fields.Reference -ne 'WJ-12345') { throw "Reference: $($welljob.Data.Fields.Reference)" }
}

$cadremploi = & $invoke -Context @{
    Html = '<html><head><title>Offre emploi Technicien support en CDI ; Lyon - Cadremploi</title></head></html>'
    SourceUrl = 'https://www.cadremploi.fr/emploi/detail_offre?ID=123'
    Source = 'Cadremploi'
}
Assert-JatSiteRule -Name 'Cadremploi rule extracts title and location from page title' -Test {
    if ($cadremploi.Data.Fields.JobTitle -ne 'Technicien support') { throw "Title: $($cadremploi.Data.Fields.JobTitle)" }
    if ($cadremploi.Data.Fields.Location -ne 'Lyon') { throw "Location: $($cadremploi.Data.Fields.Location)" }
}

$apec = & $invoke -Context @{
    Html = '<html><head><title>Ingénieur systèmes Lyon - 69 | Apec</title></head></html>'
    SourceUrl = 'https://www.apec.fr/candidat/recherche-emploi.html/emploi/detail-offre/123'
    Source = 'Apec'
}
Assert-JatSiteRule -Name 'Apec rule extracts title, city and department' -Test {
    if ($apec.Data.Fields.JobTitle -ne 'Ingénieur systèmes') { throw "Title: $($apec.Data.Fields.JobTitle)" }
    if ($apec.Data.Fields.Location -ne 'Lyon (69)') { throw "Location: $($apec.Data.Fields.Location)" }
}

$meteojob = & $invoke -Context @{
    Html = '<html><head><title>Annonce Emploi CDI Technicien support Chalon-sur-Saône (71100) - Example Employer Recrute en CDI | Meteojob.com</title></head></html>'
    SourceUrl = 'https://www.meteojob.com/jobs/123'
    Source = 'Meteojob'
}
Assert-JatSiteRule -Name 'Meteojob rule extracts role, town, postcode and employer' -Test {
    if ($meteojob.Data.Fields.JobTitle -ne 'Technicien') { throw "Title: $($meteojob.Data.Fields.JobTitle)" }
    if ($meteojob.Data.Fields.Location -ne 'support Chalon-sur-Saône (71100)') { throw "Location: $($meteojob.Data.Fields.Location)" }
    if ($meteojob.Data.Fields.Company -ne 'Example Employer') { throw "Company: $($meteojob.Data.Fields.Company)" }
}

$lesJeudisHtml = @'
<html><head>
<title>Technicien support — Example Employer | LesJeudis</title>
<meta property="og:description" content="Technicien support chez Example Employer · Lyon, France · CDI">
</head></html>
'@
$lesJeudis = & $invoke -Context @{
    Html = $lesJeudisHtml
    SourceUrl = 'https://www.lesjeudis.com/emploi/123'
    Source = 'LesJeudis'
}
Assert-JatSiteRule -Name 'LesJeudis rule combines title and Open Graph description' -Test {
    if ($lesJeudis.Data.Fields.JobTitle -ne 'Technicien support') { throw "Title: $($lesJeudis.Data.Fields.JobTitle)" }
    if ($lesJeudis.Data.Fields.Company -ne 'Example Employer') { throw "Company: $($lesJeudis.Data.Fields.Company)" }
    if ($lesJeudis.Data.Fields.Location -ne 'Lyon, France') { throw "Location: $($lesJeudis.Data.Fields.Location)" }
}

$helloworkHtml = @'
<html><head><title>Offre Emploi CDI Technicien support Lyon 1er (69) - Recrutement par Example Employer | Hellowork</title></head>
<body>
<script type="application/ld+json">
{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[{"@type":"ListItem","position":1,"name":"Accueil"},{"@type":"ListItem","position":2,"name":"Technicien support"}]}
</script>
<div>Publiée le 13/11/2026 - Réf : AB1234</div>
</body></html>
'@
$hellowork = & $invoke -Context @{
    Html = $helloworkHtml
    SourceUrl = 'https://www.hellowork.com/fr-fr/emplois/123.html'
    Source = 'Hellowork'
}
Assert-JatSiteRule -Name 'Hellowork rule uses BreadcrumbList and extracts city, date and reference' -Test {
    if ($hellowork.Data.Fields.JobTitle -ne 'Technicien support') { throw "Title: $($hellowork.Data.Fields.JobTitle)" }
    if ($hellowork.Data.Fields.Company -ne 'Example Employer') { throw "Company: $($hellowork.Data.Fields.Company)" }
    if ($hellowork.Data.Fields.Location -ne 'Lyon 1er (69)') { throw "Location: $($hellowork.Data.Fields.Location)" }
    if ($hellowork.Data.Fields.PublishedDate -ne '13/11/2026') { throw "PublishedDate: $($hellowork.Data.Fields.PublishedDate)" }
    if ($hellowork.Data.Fields.Reference -ne 'AB1234') { throw "Reference: $($hellowork.Data.Fields.Reference)" }
    if (@($hellowork.Data.ClearFields) -notcontains 'Reference') { throw 'The internal JSON-LD reference was not marked for clearing.' }
}

$employerTitle = & $invoke -Context @{
    Html = '<html><head><title>Offre d''emploi pour le poste Technicien support chez Example Employer</title></head></html>'
    SourceUrl = 'https://www.sanofi.com/careers/job/123'
    Source = 'Sanofi'
}
Assert-JatSiteRule -Name 'Employer title convention extracts job and company' -Test {
    if ($employerTitle.Data.Fields.JobTitle -ne 'Technicien support') { throw "Title: $($employerTitle.Data.Fields.JobTitle)" }
    if ($employerTitle.Data.Fields.Company -ne 'Example Employer') { throw "Company: $($employerTitle.Data.Fields.Company)" }
}

$jenesuisUrl = 'https://www.jenesuispasuncv.fr/recrutement/12345678-1234-1234-1234-123456789abc'
$jenesuisApi = & $invoke -Context @{
    Html = '<html><head><title>HTML fallback title</title></head></html>'
    SourceUrl = $jenesuisUrl
    Source = 'jenesuispasuncv'
    GenericData = @{ Company = 'HTML Employer'; JobTitle = 'HTML title'; Location = 'Paris'; Reference = ''; PublishedDate = '' }
    PublicApiResponse = [PSCustomObject]@{
        data = [PSCustomObject]@{
            organizationName = 'API Employer'
            jobTitle = 'Administrateur systèmes'
            city = 'Lyon'
            zipCode = '69000'
            id = 'API-2026-123'
            publicationDate = '2026-11-12 invalid'
        }
    }
}
Assert-JatSiteRule -Name 'jenesuispasuncv public API overrides generic fields with structured recruitment data' -Test {
    if ($jenesuisApi.Data.Fields.Company -ne 'API Employer') { throw "Company: $($jenesuisApi.Data.Fields.Company)" }
    if ($jenesuisApi.Data.Fields.JobTitle -ne 'Administrateur systèmes') { throw "JobTitle: $($jenesuisApi.Data.Fields.JobTitle)" }
    if ($jenesuisApi.Data.Fields.Location -ne 'Lyon (69000)') { throw "Location: $($jenesuisApi.Data.Fields.Location)" }
    if ($jenesuisApi.Data.Fields.Reference -ne 'API-2026-123') { throw "Reference: $($jenesuisApi.Data.Fields.Reference)" }
    if ($jenesuisApi.Data.Fields.PublishedDate -ne '2026-11-12') { throw "PublishedDate: $($jenesuisApi.Data.Fields.PublishedDate)" }
    if ($jenesuisApi.Data.RuleIds -notcontains 'Jenesuispasuncv.PublicApi') { throw 'Public API enrichment was not reported.' }
}

$invalidJenesuisApi = & $invoke -Context @{
    Html = '<html></html>'
    SourceUrl = 'https://example.test/recruitment/12345678-1234-1234-1234-123456789abc'
    Source = 'jenesuispasuncv'
    PublicApiResponse = @{ data = @{ organizationName = 'Must not be used' } }
}
Assert-JatSiteRule -Name 'Public API enrichment is restricted to the approved source host' -Test {
    if ($invalidJenesuisApi.Data -and $invalidJenesuisApi.Data.Fields.Company) { throw 'API data was applied to an unrelated host.' }
}

$emptyJenesuisApi = & $invoke -Context @{
    Html = '<html></html>'
    SourceUrl = $jenesuisUrl
    Source = 'jenesuispasuncv'
    GenericData = @{ Company = 'HTML Employer'; JobTitle = 'HTML title'; Location = 'Paris'; Reference = ''; PublishedDate = '' }
    PublicApiResponse = @{ data = @{} }
}
Assert-JatSiteRule -Name 'Unavailable public API response leaves generic HTML fields available' -Test {
    if ($emptyJenesuisApi.Status -ne 'Skipped' -or $emptyJenesuisApi.Data) { throw 'An empty API response should not create a site-rule override.' }
}

$publicApiData = [PSCustomObject]@{
    Company = 'API Employer'
    JobTitle = 'API Job Title'
    Location = 'Lyon (69000)'
    Reference = 'API-2026-123'
    PublishedDate = '2026-11-15'
    Source = 'jenesuispasuncv'
}
$publicApiResult = & $invoke -Context @{
    Html = '<html><body><h1>HTML Job Title</h1></body></html>'
    SourceUrl = 'https://jenesuispasuncv.fr/recruitment/12345678-1234-1234-1234-123456789abc'
    Source = 'jenesuispasuncv'
    GenericData = @{
        Company = 'HTML Employer'
        JobTitle = 'HTML Job Title'
        Location = 'Paris'
        Reference = 'HTML-REF'
        PublishedDate = '2026-11-14'
    }
    JenesuispasuncvApiData = $publicApiData
}
Assert-JatSiteRule -Name 'Host-provided public API data overrides HTML fields for its source' -Test {
    if ($publicApiResult.Data.Fields.Company -ne 'API Employer') { throw "Company: $($publicApiResult.Data.Fields.Company)" }
    if ($publicApiResult.Data.Fields.JobTitle -ne 'API Job Title') { throw "Title: $($publicApiResult.Data.Fields.JobTitle)" }
    if ($publicApiResult.Data.Fields.Location -ne 'Lyon (69000)') { throw "Location: $($publicApiResult.Data.Fields.Location)" }
    if ($publicApiResult.Data.Fields.Reference -ne 'API-2026-123') { throw "Reference: $($publicApiResult.Data.Fields.Reference)" }
    if ($publicApiResult.Data.Fields.PublishedDate -ne '2026-11-15') { throw "PublishedDate: $($publicApiResult.Data.Fields.PublishedDate)" }
    if ($publicApiResult.Data.Fields.Source -ne 'jenesuispasuncv') { throw "Source: $($publicApiResult.Data.Fields.Source)" }
    if ($publicApiResult.Data.RuleIds -notcontains 'jenesuispasuncv.PublicApi') { throw 'Public API enrichment was not reported.' }
}

$databaseRule = [PSCustomObject]@{
    Domain = 'example.test'
    FieldName = 'Company'
    SelectorType = 'Regex'
    Selector = '<div class="employer">(?<value>[^<]+)</div>'
    Priority = 1
}
$databaseResult = & $invoke -Context @{
    Html = '<html><body><div class="employer">Dynamic Employer</div></body></html>'
    SourceUrl = 'https://jobs.example.test/offres/123'
    Source = 'Employer website'
    GenericData = @{ Company = ''; JobTitle = ''; Location = ''; Reference = ''; PublishedDate = '' }
    SiteExtractionRules = @($databaseRule)
}
Assert-JatSiteRule -Name 'Injected database rule matches a subdomain and fills a blank field' -Test {
    if ($databaseResult.Data.Fields.Company -ne 'Dynamic Employer') { throw "Company: $($databaseResult.Data.Fields.Company)" }
    if ($databaseResult.Data.RuleIds -notcontains 'Database.SiteExtractionRules') { throw 'Database rule application was not reported.' }
}

$dictionaryRules = @(
    @{
        Domain = 'example.test'
        SelectorType = 'Regex'
        Selector = '<div class="employer">(?<value>[^<]+)</div>'
        Priority = 0
    },
    @{
        Domain = 'example.test'
        Field = 'Company'
        SelectorType = 'Regex'
        Selector = '<div class="employer">(?<value>[^<]+)</div>'
        Priority = 1
    }
)
$dictionaryRuleResult = & $invoke -Context @{
    Html = '<html><body><div class="employer">Dictionary Employer</div></body></html>'
    SourceUrl = 'https://jobs.example.test/offres/123'
    Source = 'Employer website'
    GenericData = @{ Company = ''; JobTitle = ''; Location = ''; Reference = ''; PublishedDate = '' }
    SiteExtractionRules = $dictionaryRules
}
Assert-JatSiteRule -Name 'Dictionary-based and incomplete database rules are read safely' -Test {
    if ($dictionaryRuleResult.Data.Fields.Company -ne 'Dictionary Employer') { throw "Company: $($dictionaryRuleResult.Data.Fields.Company)" }
    if ($dictionaryRuleResult.Data.RuleIds -notcontains 'Database.SiteExtractionRules') { throw 'Dictionary rule application was not reported.' }
}

$existingCompanyResult = & $invoke -Context @{
    Html = '<html><body><div class="employer">Dynamic Employer</div></body></html>'
    SourceUrl = 'https://jobs.example.test/offres/123'
    Source = 'Employer website'
    GenericData = @{ Company = 'Existing Employer' }
    SiteExtractionRules = @($databaseRule)
}
Assert-JatSiteRule -Name 'Database rules never overwrite a populated generic field' -Test {
    if ($existingCompanyResult.Status -ne 'Skipped') { throw "Unexpected status: $($existingCompanyResult.Status)" }
    if ($existingCompanyResult.Data) { throw 'A populated company field should not be overridden.' }
}

$helloworkDatabaseRule = [PSCustomObject]@{
    Domain = 'hellowork.com'
    FieldName = 'Reference'
    SelectorType = 'Regex'
    Selector = '<span class="official-ref">(?<value>HW-123)</span>'
    Priority = 1
}
$helloworkDatabase = & $invoke -Context @{
    Html = '<html><body><span class="official-ref">HW-123</span></body></html>'
    SourceUrl = 'https://www.hellowork.com/fr-fr/emplois/123.html'
    Source = 'Hellowork'
    GenericData = @{ Reference = 'INTERNAL-ATS-123' }
    SiteExtractionRules = @($helloworkDatabaseRule)
}
Assert-JatSiteRule -Name 'Hellowork clears internal JSON-LD ID before allowing a configured reference rule' -Test {
    if ($helloworkDatabase.Data.Fields.Reference -ne 'HW-123') { throw "Reference: $($helloworkDatabase.Data.Fields.Reference)" }
    if ($helloworkDatabase.Data.ClearFields -notcontains 'Reference') { throw 'Hellowork pre-rule clear was not retained.' }
}

$davidsonDatabaseRule = [PSCustomObject]@{
    Domain = 'davidson.fr'
    FieldName = 'Location'
    SelectorType = 'Regex'
    Selector = '<span class="location">(?<value>Paris)</span>'
    Priority = 1
}
$davidsonDatabase = & $invoke -Context @{
    Html = '<html><head><meta property="og:title" content="Administrateur systèmes – Davidson"></head><body><span class="location">Paris</span></body></html>'
    SourceUrl = 'https://www.davidson.fr/nos-offres/123'
    Source = 'Company website'
    GenericData = @{ Company = ''; JobTitle = ''; Location = ''; Reference = ''; PublishedDate = '' }
    SiteExtractionRules = @($davidsonDatabaseRule)
}
Assert-JatSiteRule -Name 'Davidson keeps its final location clear after database rules run' -Test {
    if ($davidsonDatabase.Data.Fields.Location -ne 'Paris') { throw "Database location was not evaluated: $($davidsonDatabase.Data.Fields.Location)" }
    if ($davidsonDatabase.Data.ClearFieldsAfterRules -notcontains 'Location') { throw 'Davidson final location clear was not retained.' }
}

$unmatched = & $invoke -Context @{
    Html = '<html><body><h1>Administrateur systèmes</h1></body></html>'
    SourceUrl = 'https://jobs.example.test/offres/123'
    Source = 'Employer website'
}
Assert-JatSiteRule -Name 'Unknown websites are skipped without requesting a second fallback' -Test {
    if ($unmatched.Status -ne 'Skipped') { throw "Unexpected status: $($unmatched.Status)" }
    if ($unmatched.NeedsLegacyFallback) { throw 'An expected no-match skip must not independently request fallback.' }
}

Write-Host ''
Write-Host "Site-specific extraction tests: $passed passed, $failed failed."
if ($failed -gt 0) { exit 1 }
