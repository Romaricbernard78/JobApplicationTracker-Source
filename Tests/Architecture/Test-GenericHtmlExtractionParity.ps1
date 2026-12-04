[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/GenericHtml/GenericHtml.psm1'

Import-Module -Name $contractsPath -Force -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$invoke = $module.ExportedCommands['Invoke-JatModule']
if ($null -eq $invoke) {
    throw 'Generic HTML extraction module does not export Invoke-JatModule.'
}

$passed = 0
$failed = 0
function Assert-JatGenericParity {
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
<meta property="og:site_name" content="Example Employer">
<meta property="article:published_time" content="2026-11-12T08:30:00Z">
<meta name="geo.placename" content="Lyon, France">
<meta name="job:identifier" content="REF-2026-123">
<meta property="og:url" content="https://jobs.example.test/offres/123">
<meta property="og:description" content="Administration des serveurs et assistance aux utilisateurs.">
<link rel="canonical" href="https://canonical.example.test/wrong">
<title>Un titre de page différent</title>
</head>
<body>
<h1>Un titre visible différent</h1>
<a href="/candidater/123">Je souhaite candidater</a>
</body>
</html>
'@

$result = & $invoke -Context @{
    Html = $html
    SourceUrl = 'https://jobs.example.test/offres/123?tracking=1'
    Source = 'Employer website'
}

Assert-JatGenericParity -Name 'Generic extraction respects the module result contract' -Test {
    if (-not (Test-JatModuleResult -Result $result)) { throw 'Invalid module result contract.' }
    if ($result.ModuleId -ne 'Extraction.GenericHtml') { throw "Unexpected module ID: $($result.ModuleId)" }
}

Assert-JatGenericParity -Name 'Open Graph title has priority over H1 and title tag' -Test {
    if ($result.Data.JobTitle -ne 'Administrateur systèmes et réseaux') { throw "Received: $($result.Data.JobTitle)" }
}

Assert-JatGenericParity -Name 'Employer is recovered from Open Graph site name' -Test {
    if ($result.Data.Company -ne 'Example Employer') { throw "Received: $($result.Data.Company)" }
}

Assert-JatGenericParity -Name 'Publication date follows legacy publication metadata' -Test {
    if ($result.Data.PublishedDate -ne '2026-11-12') { throw "Received: $($result.Data.PublishedDate)" }
}

Assert-JatGenericParity -Name 'Geo placename metadata fills the location' -Test {
    if ($result.Data.Location -ne 'Lyon, France') { throw "Received: $($result.Data.Location)" }
}

Assert-JatGenericParity -Name 'job:identifier metadata fills the reference' -Test {
    if ($result.Data.Reference -ne 'REF-2026-123') { throw "Received: $($result.Data.Reference)" }
}

Assert-JatGenericParity -Name 'Open Graph URL has priority over the canonical link' -Test {
    if ($result.Data.CanonicalUrl -ne 'https://jobs.example.test/offres/123') { throw "Received: $($result.Data.CanonicalUrl)" }
}

Assert-JatGenericParity -Name 'Relative application URL is resolved against the source page' -Test {
    if ($result.Data.ApplyUrl -ne 'https://jobs.example.test/candidater/123') { throw "Received: $($result.Data.ApplyUrl)" }
}

Assert-JatGenericParity -Name 'Open Graph description is retained' -Test {
    if ($result.Data.Description -ne 'Administration des serveurs et assistance aux utilisateurs.') { throw "Received: $($result.Data.Description)" }
}

$unsafeHtml = @'
<html><body>
<a href="javascript:submitApplication()">Postuler</a>
<a href="mailto:jobs@example.test">Candidater</a>
</body></html>
'@
$unsafeResult = & $invoke -Context @{
    Html = $unsafeHtml
    SourceUrl = 'https://jobs.example.test/offres/123'
    Source = 'Employer website'
}
Assert-JatGenericParity -Name 'Unsafe application schemes are rejected' -Test {
    if ($unsafeResult.Data.ApplyUrl) { throw "Unsafe ApplyUrl was returned: $($unsafeResult.Data.ApplyUrl)" }
}

$mojibakeHtml = @'
<html><head>
<meta property="og:title" content="Technicien systÃ¨mes">
<meta property="og:site_name" content="DÃ©partement de SaÃ´ne-et-Loire">
<meta name="geo.placename" content="MÃ¢con">
</head><body></body></html>
'@
$mojibakeResult = & $invoke -Context @{
    Html = $mojibakeHtml
    SourceUrl = 'https://jobs.example.test/offres/456'
    Source = 'Employer website'
}
Assert-JatGenericParity -Name 'Legacy mojibake repair is applied to extracted fields' -Test {
    if ($mojibakeResult.Data.JobTitle -ne 'Technicien systèmes') { throw "Title received: $($mojibakeResult.Data.JobTitle)" }
    if ($mojibakeResult.Data.Company -ne 'Département de Saône-et-Loire') { throw "Company received: $($mojibakeResult.Data.Company)" }
    if ($mojibakeResult.Data.Location -ne 'Mâcon') { throw "Location received: $($mojibakeResult.Data.Location)" }
}

Write-Host ''
Write-Host "Generic HTML extraction parity tests: $passed passed, $failed failed."
if ($failed -gt 0) { exit 1 }
