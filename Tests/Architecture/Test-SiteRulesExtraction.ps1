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
    Html = '<html><head><meta property="og:title" content="Administrateur systèmes – Davidson consulting"></head></html>'
    SourceUrl = 'https://www.davidson.fr/nos-offres/administrateur-systemes'
    Source = 'Company website'
    GenericData = @{ Company = ''; JobTitle = 'Ancien titre'; Location = 'Paris'; Reference = ''; PublishedDate = '' }
}
Assert-JatSiteRule -Name 'Davidson rule normalizes employer and title and clears unconfirmed location' -Test {
    if (-not (Test-JatModuleResult -Result $davidson)) { throw 'Invalid module result contract.' }
    if ($davidson.Status -ne 'Partial' -or -not $davidson.NeedsLegacyFallback) { throw 'Davidson rule must retain migration fallback.' }
    if ($davidson.Data.Fields.Company -ne 'Davidson') { throw "Company: $($davidson.Data.Fields.Company)" }
    if ($davidson.Data.Fields.JobTitle -ne 'Administrateur systèmes') { throw "Title: $($davidson.Data.Fields.JobTitle)" }
    if ($davidson.Data.ClearFields -notcontains 'Location') { throw 'Location was not marked for clearing.' }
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
    if ($reel.Data.ClearFields -notcontains 'Reference') { throw 'Internal ATS reference was not marked for clearing.' }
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

$hellowork = & $invoke -Context @{
    Html = '<html></html>'
    SourceUrl = 'https://www.hellowork.com/fr-fr/emplois/123.html'
    Source = 'Hellowork'
    GenericData = @{ Reference = 'INTERNAL-ATS-123' }
}
Assert-JatSiteRule -Name 'Hellowork rule clears internal ATS identifiers from employer reference' -Test {
    if ($hellowork.Data.ClearFields -notcontains 'Reference') { throw 'Reference was not marked for clearing.' }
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
