[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('JAT-RealMasters-' + [Guid]::NewGuid().ToString('N'))
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$engine = $null
$planner = $null
$manager = $null
$analysisJobModule = $null

function Assert-JatMasterTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

try {
    $corePath = Join-Path $tempRoot 'Core'
    $modulePaths = @(
        'Modules/Master/Extraction',
        'Modules/Master/Association',
        'Modules/Extraction/LinkedIn',
        'Modules/Extraction/GenericHtml',
        'Modules/Extraction/SiteRules',
        'Modules/Association'
    )
    New-Item -ItemType Directory -Path $corePath -Force | Out-Null
    foreach ($relativePath in $modulePaths) {
        New-Item -ItemType Directory -Path (Join-Path $tempRoot $relativePath) -Force | Out-Null
    }

    foreach ($fileName in @('Engine.psm1', 'HierarchicalExecutor.psm1', 'ModuleManager.psm1', 'ModulePlanner.psm1', 'Contracts.psm1', 'AnalysisJob.psm1')) {
        Copy-Item -LiteralPath (Join-Path $sourceRoot ('Core/' + $fileName)) -Destination (Join-Path $corePath $fileName) -Force
    }

    $moduleFiles = @(
        'Modules/Master/Extraction/Extraction.psm1',
        'Modules/Master/Association/Association.psm1',
        'Modules/Extraction/LinkedIn/LinkedIn.psm1',
        'Modules/Extraction/GenericHtml/GenericHtml.psm1',
        'Modules/Extraction/SiteRules/SiteRules.psm1',
        'Modules/Association/ExternalSource.psm1',
        'Modules/Association/Intervieweb.psm1'
    )
    foreach ($relativeFile in $moduleFiles) {
        Copy-Item -LiteralPath (Join-Path $sourceRoot $relativeFile) -Destination (Join-Path $tempRoot $relativeFile) -Force
    }

    $linkedInSourcePath = Join-Path $sourceRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
    $linkedInCopyPath = Join-Path $tempRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
    $sourceHash = (Get-FileHash -LiteralPath $linkedInSourcePath -Algorithm SHA256).Hash
    $copyHash = (Get-FileHash -LiteralPath $linkedInCopyPath -Algorithm SHA256).Hash
    if ($sourceHash -ne $copyHash) { throw 'The isolated LinkedIn module copy differs from the checked-out source file.' }
    $parseTokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($linkedInCopyPath, [ref]$parseTokens, [ref]$parseErrors) | Out-Null
    if ($parseErrors.Count -gt 0) {
        throw ('The copied LinkedIn module failed parsing: ' + (($parseErrors | ForEach-Object { $_.Message }) -join ' | '))
    }

    $registry = @{
        SchemaVersion = 2
        Modules = @(
            @{
                Id = 'Master.Extraction'
                Type = 'Master'
                Role = 'Master'
                Path = 'Modules/Master/Extraction/Extraction.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
                ChildModules = @('Extraction.LinkedIn', 'Extraction.GenericHtml', 'Extraction.SiteRules')
            },
            @{
                Id = 'Extraction.LinkedIn'
                Type = 'Extraction'
                Role = 'Child'
                ParentId = 'Master.Extraction'
                Path = 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = 'Extraction.GenericHtml'
                Type = 'Extraction'
                Role = 'Child'
                ParentId = 'Master.Extraction'
                Path = 'Modules/Extraction/GenericHtml/GenericHtml.psm1'
                Enabled = $true
                Priority = 90
                Dependencies = @()
            },
            @{
                Id = 'Extraction.SiteRules'
                Type = 'Extraction'
                Role = 'Child'
                ParentId = 'Master.Extraction'
                Path = 'Modules/Extraction/SiteRules/SiteRules.psm1'
                Enabled = $true
                Priority = 100
                Dependencies = @('Extraction.GenericHtml')
            },
            @{
                Id = 'Master.Association'
                Type = 'Master'
                Role = 'Master'
                Path = 'Modules/Master/Association/Association.psm1'
                Enabled = $true
                Priority = 20
                Dependencies = @('Master.Extraction')
                ChildModules = @('Association.ExternalSource', 'Association.intervieweb')
            },
            @{
                Id = 'Association.ExternalSource'
                Type = 'Association'
                Role = 'Child'
                ParentId = 'Master.Association'
                Path = 'Modules/Association/ExternalSource.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = 'Association.intervieweb'
                Type = 'Association'
                Role = 'Child'
                ParentId = 'Master.Association'
                Path = 'Modules/Association/Intervieweb.psm1'
                Enabled = $true
                Priority = 20
                Dependencies = @('Association.ExternalSource')
            }
        )
    }
    $registry | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath (Join-Path $corePath 'module-registry.json') -Encoding UTF8

    $manager = Import-Module -Name (Join-Path $corePath 'ModuleManager.psm1') -Force -PassThru
    $planner = Import-Module -Name (Join-Path $corePath 'ModulePlanner.psm1') -Force -PassThru

    $metadata = @{
        'jat-capture-source' = 'linkedin'
        'jat-extraction-hint' = 'linkedin'
        'jat-association-hint' = 'external-source'
        'jat-partner-source' = 'intervieweb'
        'jat-source-url' = 'https://www.linkedin.com/jobs/view/4490746598/'
        'jat-captured-at' = '2026-11-16T10:00:00+01:00'
    }

    $registryCommand = $manager.ExportedCommands['Get-JatModuleRegistry']
    $registry = & $registryCommand -ProjectRoot $tempRoot
    $plan = Get-JatModulePlan -Metadata $metadata -Registry $registry -HasExternalSource $true

    $engine = Import-Module -Name (Join-Path $corePath 'Engine.psm1') -Force -PassThru
    $invokeCommand = $engine.ExportedCommands['Invoke-JatIsolatedAnalysis']
    $linkedinHtml = @'
<html>
<head>
<meta name="jat-capture-source" content="linkedin">
<meta name="jat-source-url" content="https://www.linkedin.com/jobs/view/4490746598/">
<meta name="jat-captured-at" content="2026-11-16T10:00:00+01:00">
</head>
<body>
<a href="https://www.linkedin.com/safety/go?url=https%3A%2F%2Finrecruitingfr.intervieweb.it%2Freel%2Fjobs%2F44574408%2Ffr&amp;trk=public_jobs_apply-link-offsite">Postuler</a>
</body>
</html>
'@

    $externalHtml = @'
<html>
<head><title>Offre REEL</title><meta name="jat-partner-source" content="intervieweb"></head>
<body><h1>Technicien Support N2</h1></body>
</html>
'@

    $context = @{
        Html = $linkedinHtml
        SourcePath = 'Annonces_test/linkedin/linkedin-capture.htm'
        SourceUrl = 'https://www.linkedin.com/jobs/view/4490746598/'
        Metadata = $metadata
        ExternalSource = @{
            Html = $externalHtml
            SourcePath = 'Annonces_test/company_website/reel-capture.htm'
            SourceUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/44574408/fr'
            Source = 'REEL'
            Metadata = @{}
        }
    }

    $analysis = & $invokeCommand -Plan $plan -Context $context -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'The real extraction and association masters are selected' -Test {
        if (@($plan.ModuleIds).Count -ne 2) { throw 'Expected two master modules.' }
        if (@($plan.ModuleIds) -contains 'Extraction.LinkedIn') { throw 'LinkedIn child was exposed directly to Engine.' }
        if (@($plan.ModuleIds) -contains 'Association.ExternalSource') { throw 'Association child was exposed directly to Engine.' }
    }

    Assert-JatMasterTest -Name 'The real master pipeline returns both aggregate results' -Test {
        if (-not $analysis.Success) { throw ('Analysis failed: ' + $analysis.Error) }
        if (@($analysis.Results).Count -ne 2) { throw 'Expected two master aggregate results.' }
        if (@($analysis.Results.ModuleId) -contains 'Extraction.LinkedIn') { throw 'A child result was returned to the kernel.' }
    }

    Assert-JatMasterTest -Name 'LinkedIn extraction is aggregated by Master.Extraction' -Test {
        $result = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        if ($null -eq $result -or $result.Data.ExtractionModuleId -ne 'Extraction.LinkedIn') {
            throw 'LinkedIn child output was not aggregated by its master.'
        }
        if ($result.Data.LinkedIn.PartnerUrlKey -ne 'inrecruitingfr.intervieweb.it/reel/jobs/44574408') {
            throw 'LinkedIn partner URL evidence was not preserved.'
        }
    }

    Assert-JatMasterTest -Name 'External association detects the exact partner URL' -Test {
        $result = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $result -or $result.Data.ExternalAssociation.Decision -ne 'ExplicitExternalMatch') {
            throw 'The exact external URL match was not returned.'
        }
        if (-not $result.Data.ExternalAssociation.IsMatch) {
            throw 'The exact URL match was not marked as a match.'
        }
    }

    Assert-JatMasterTest -Name 'Intervieweb tenant identification is aggregated' -Test {
        $result = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $result -or $result.Data.Intervieweb.Company -ne 'REEL') {
            throw 'The REEL Intervieweb tenant was not identified.'
        }
    }

    Assert-JatMasterTest -Name 'Association remains subject to manual core validation' -Test {
        $result = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $result -or -not $result.Data.RequiresManualConfirmation -or $result.Data.AutoAssociationAllowed) {
            throw 'Manual confirmation safeguards were not preserved.'
        }
        if (-not $result.Data.PreserveBothArchives) {
            throw 'Both source archives are not marked for preservation.'
        }
    }

    $contactRhUrl = 'https://bouygues-telecom.contactrh.com/jobs/12/44574408/fr_FR'
    $contactRhHtml = $linkedinHtml.Replace(
        'https%3A%2F%2Finrecruitingfr.intervieweb.it%2Freel%2Fjobs%2F44574408%2Ffr',
        [uri]::EscapeDataString($contactRhUrl)
    )
    $contactRhContext = @{
        Html = $contactRhHtml
        SourcePath = 'Annonces_test/linkedin/bouygues-linkedin.htm'
        SourceUrl = 'https://www.linkedin.com/jobs/view/4490746598/'
        Metadata = $metadata
        ExternalSource = @{
            Html = $externalHtml
            SourcePath = 'Annonces_test/company_website/bouygues-contactrh.htm'
            SourceUrl = $contactRhUrl
            Source = 'Bouygues Telecom'
            Metadata = @{}
        }
    }
    $contactRhAnalysis = & $invokeCommand -Plan $plan -Context $contactRhContext -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'A ContactRH URL match is not penalized by an unrelated Intervieweb child skip' -Test {
        if (-not $contactRhAnalysis.Success) { throw ('ContactRH analysis failed: ' + $contactRhAnalysis.Error) }
        $association = @($contactRhAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $association -or $association.Data.ExternalAssociation.Decision -ne 'ExplicitExternalMatch') {
            throw 'The ContactRH exact URL match was not retained.'
        }
        if ($association.Data.Intervieweb.Decision -ne 'NotIntervieweb') {
            throw 'The non-Intervieweb platform was not identified as an expected skip.'
        }
        if ($association.NeedsLegacyFallback) {
            throw 'An expected non-Intervieweb skip incorrectly forced association fallback.'
        }
    }

    $sharedDescription = 'Nous recherchons un technicien support experimente pour assurer le traitement des incidents reseau et securite, accompagner les utilisateurs et documenter les procedures techniques.'
    $contentLinkedInHtml = @'
<html>
<head>
<meta name="jat-capture-source" content="linkedin">
<meta name="jat-source-url" content="https://www.linkedin.com/jobs/view/4490746598/">
</head>
<body>
<script type="application/ld+json">{"@context":"https://schema.org","@type":"JobPosting","description":"Nous recherchons un technicien support experimente pour assurer le traitement des incidents reseau et securite, accompagner les utilisateurs et documenter les procedures techniques."}</script>
<a href="https://careers.example.com/jobs/999">Postuler</a>
</body>
</html>
'@
    $contentExternalHtml = @'
<html>
<head>
<script type="application/ld+json">{"@context":"https://schema.org","@type":"JobPosting","description":"Nous recherchons un technicien support experimente pour assurer le traitement des incidents reseau et securite, accompagner les utilisateurs et documenter les procedures techniques."}</script>
</head>
<body><h1>Technicien support</h1></body>
</html>
'@
    $contentContext = @{
        Html = $contentLinkedInHtml
        SourcePath = 'Annonces_test/linkedin/content-match.htm'
        SourceUrl = 'https://www.linkedin.com/jobs/view/4490746598/'
        Metadata = $metadata
        ExternalSource = @{
            Html = $contentExternalHtml
            SourcePath = 'Annonces_test/company_website/content-match.htm'
            SourceUrl = 'https://careers.example.com/jobs/123'
            Source = 'Example'
            Metadata = @{}
        }
    }
    $contentAnalysis = & $invokeCommand -Plan $plan -Context $contentContext -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Master.Association preserves content-match candidates for manual confirmation' -Test {
        if (-not $contentAnalysis.Success) { throw ('Content analysis failed: ' + $contentAnalysis.Error) }
        $association = @($contentAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $association -or $association.Data.ExternalAssociation.Decision -ne 'ContentMatchCandidate') {
            throw 'The description comparison candidate was not preserved.'
        }
        if ($association.Data.ExternalAssociation.IsMatch) {
            throw 'A content candidate was incorrectly converted into an automatic match.'
        }
        if (-not $association.Data.RequiresManualConfirmation -or $association.Data.AutoAssociationAllowed) {
            throw 'Manual confirmation was not enforced for the content candidate.'
        }
    }

    $contentCandidateContext = @{
        Html = $contentLinkedInHtml
        SourcePath = 'Annonces_test/linkedin/content-candidate.htm'
        SourceUrl = 'https://www.linkedin.com/jobs/view/4490746598/'
        Metadata = $metadata
        ExternalCandidates = @(
            @{
                ApplicationId = 7
                Company = 'Example Ltd'
                JobTitle = 'Technicien support'
                Location = 'Paris'
                ApplyUrl = 'https://careers.example.com/jobs/123'
                HtmlFilePath = 'Annonces_test/company_website/content-match.htm'
                Html = $contentExternalHtml
            },
            @{
                ApplicationId = 8
                Company = 'Example Ltd'
                JobTitle = 'Technicien support'
                Location = 'Lyon'
                ApplyUrl = 'https://careers.example.com/jobs/456'
                HtmlFilePath = 'Annonces_test/company_website/content-match-2.htm'
                Html = $contentExternalHtml
            }
        )
    }
    $contentCandidateAnalysis = & $invokeCommand -Plan $plan -Context $contentCandidateContext -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Master.Association invokes the ExternalSource child content-candidate operation' -Test {
        if (-not $contentCandidateAnalysis.Success) {
            throw ('Content-candidate analysis failed: ' + $contentCandidateAnalysis.Error)
        }
        $association = @($contentCandidateAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $association -or $association.Data.Decision -ne 'ContentMatchCandidates') {
            throw 'Master.Association did not return the content-candidate collection.'
        }
        if (@($association.Data.ExternalContentCandidates).Count -ne 2) {
            throw 'The ExternalSource child did not return both matching candidates.'
        }
        $candidate = $association.Data.ExternalContentCandidates[0]
        $secondCandidate = $association.Data.ExternalContentCandidates[1]
        if ($candidate.ApplicationId -ne 7 -or
            $candidate.MatchMethod -ne 'DescriptionContent' -or
            $candidate.Decision -ne 'ContentMatchCandidate' -or
            $secondCandidate.ApplicationId -ne 8) {
            throw 'The ExternalSource child candidate evidence was not preserved by Master.Association.'
        }
        if (-not $association.Data.RequiresManualConfirmation -or $association.Data.AutoAssociationAllowed) {
            throw 'The content-candidate operation bypassed manual confirmation safeguards.'
        }
    }

    Assert-JatMasterTest -Name 'Legacy fallback remains active during extraction migration' -Test {
        if (-not $analysis.RequiresLegacyFallback) {
            throw 'The existing extraction child migration fallback was not propagated.'
        }
        if ($analysis.Persisted) {
            throw 'Results requiring legacy fallback must not be persisted by this engine path.'
        }
    }

    Assert-JatMasterTest -Name 'The isolated runspace is released after real module execution' -Test {
        if (-not $analysis.RunspaceReleased) {
            throw 'Runspace was not released.'
        }
    }

    $analysisJobModule = Import-Module -Name (Join-Path $corePath 'AnalysisJob.psm1') -Force -PassThru
    $invokeAnalysisJobCommand = $analysisJobModule.ExportedCommands['Invoke-JatAnalysisJob']
    $analysisJobResult = & $invokeAnalysisJobCommand -Html $linkedinHtml -SourcePath 'Annonces_test/linkedin/linkedin-capture.htm' -SourceUrl 'https://www.linkedin.com/jobs/view/4490746598/' -ExternalHtml $externalHtml -ExternalSourcePath 'Annonces_test/company_website/reel-capture.htm' -ExternalSourceUrl 'https://inrecruitingfr.intervieweb.it/reel/jobs/44574408/fr' -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'AnalysisJob calls Engine without force-reloading its active service module' -Test {
        if (-not $analysisJobResult.Success) {
            throw ('AnalysisJob failed: ' + $analysisJobResult.Error)
        }
        if (@($analysisJobResult.Results).Count -ne 2) {
            throw 'AnalysisJob did not return the two master results.'
        }
        if (-not $analysisJobResult.RequiresLegacyFallback) {
            throw 'The LinkedIn child fallback was not preserved through AnalysisJob.'
        }
    }

    $gestmaxUrl = 'https://emploi.saoneetloire.fr/offre/technicien-support-123'
    $gestmaxMetadata = @{
        'jat-capture-source' = 'company-website'
        'jat-source-url' = $gestmaxUrl
    }
    $gestmaxPlan = Get-JatModulePlan -Metadata $gestmaxMetadata -Registry $registry -HasExternalSource $false
    $gestmaxHtml = @'
<html><head><title>Technicien support informatique</title></head>
<body>
<h1>Technicien support informatique</h1>
<p class="entete-ref">REF : 71-2026-001</p>
<div class="item-label-vac_ville">Lieu de travail</div><div>MACONNAIS</div>
</body></html>
'@
    $gestmaxAnalysis = & $invokeCommand -Plan $gestmaxPlan -Context @{
        Html = $gestmaxHtml
        SourceUrl = $gestmaxUrl
        Source = 'Company website'
        Metadata = $gestmaxMetadata
    } -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Generic extraction and site-specific Gestmax rules are orchestrated together' -Test {
        if (-not $gestmaxAnalysis.Success) { throw ('Gestmax analysis failed: ' + $gestmaxAnalysis.Error) }
        $result = @($gestmaxAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        if ($null -eq $result) { throw 'Master.Extraction result was not returned.' }
        if ($result.Data.ExtractionModuleId -ne 'Extraction.GenericHtml') { throw 'GenericHtml was not the primary extraction child.' }
        if ($null -eq $result.Data.SiteRules) {
            throw ('SiteRules child did not return data. Master diagnostics: ' + (@($result.Diagnostics) -join ' | '))
        }
        if ($result.Data.SiteRules.RuleIds -notcontains 'Gestmax.SaoneEtLoire') { throw 'Gestmax site rule was not applied.' }
        if ($result.Data.Company -ne 'Département de Saône-et-Loire') { throw "Unexpected company: $($result.Data.Company)" }
        if ($result.Data.JobTitle -ne 'Technicien support informatique') { throw "Unexpected title: $($result.Data.JobTitle)" }
        if ($result.Data.Location -ne 'Mâconnais') { throw "Unexpected location: $($result.Data.Location)" }
        if ($result.Data.Reference -ne '71-2026-001') { throw "Unexpected reference: $($result.Data.Reference)" }
        if (-not $result.NeedsLegacyFallback) { throw 'Site-specific extraction must keep legacy fallback enabled during migration.' }
    }

    $davidsonUrl = 'https://www.davidson.fr/nos-offres/administrateur-systemes'
    $davidsonMetadata = @{
        'jat-capture-source' = 'company-website'
        'jat-source-url' = $davidsonUrl
    }
    $davidsonPlan = Get-JatModulePlan -Metadata $davidsonMetadata -Registry $registry -HasExternalSource $false
    $davidsonHtml = @'
<html><head><meta property="og:title" content="Administrateur systèmes – Davidson consulting"></head>
<body><span class="location">Paris</span></body></html>
'@
    $davidsonRules = @(
        [PSCustomObject]@{
            Domain = 'davidson.fr'
            FieldName = 'Location'
            SelectorType = 'Regex'
            Selector = '<span class="location">(?<value>[^<]+)</span>'
            Priority = 1
        }
    )
    $davidsonAnalysis = & $invokeCommand -Plan $davidsonPlan -Context @{
        Html = $davidsonHtml
        SourceUrl = $davidsonUrl
        Source = 'Company website'
        Metadata = $davidsonMetadata
        SiteExtractionRules = $davidsonRules
    } -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Database site rules are injected and final Davidson location clearing is preserved' -Test {
        if (-not $davidsonAnalysis.Success) { throw ('Davidson analysis failed: ' + $davidsonAnalysis.Error) }
        $result = @($davidsonAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        if ($null -eq $result -or $null -eq $result.Data.SiteRules) { throw 'SiteRules master output is missing.' }
        if ($result.Data.SiteRules.RuleIds -notcontains 'Database.SiteExtractionRules') { throw 'Injected database rule was not applied.' }
        if ($result.Data.SiteRules.ClearFieldsAfterRules -notcontains 'Location') { throw 'Davidson post-rule clear was not retained.' }
        if (-not [string]::IsNullOrWhiteSpace([string]$result.Data.Location)) { throw "Davidson location should be empty after final normalization, received '$($result.Data.Location)'." }
        if (-not $result.NeedsLegacyFallback) { throw 'Database rule migration must keep legacy fallback enabled.' }
    }

    $jenesuisUrl = 'https://www.jenesuispasuncv.fr/recrutement/12345678-1234-1234-1234-123456789abc'
    $jenesuisMetadata = @{
        'jat-capture-source' = 'company-website'
        'jat-source-url' = $jenesuisUrl
    }
    $jenesuisPlan = Get-JatModulePlan -Metadata $jenesuisMetadata -Registry $registry -HasExternalSource $false
    $jenesuisAnalysis = & $invokeCommand -Plan $jenesuisPlan -Context @{
        Html = '<html><head><title>HTML fallback title</title><meta property="og:site_name" content="HTML Employer"></head><body><h1>HTML fallback title</h1></body></html>'
        SourceUrl = $jenesuisUrl
        Source = 'jenesuispasuncv'
        Metadata = $jenesuisMetadata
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
    } -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Public ATS API enrichment is merged by the real extraction master' -Test {
        if (-not $jenesuisAnalysis.Success) { throw ('Public API analysis failed: ' + $jenesuisAnalysis.Error) }
        $result = @($jenesuisAnalysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        if ($null -eq $result -or $result.Data.ExtractionModuleId -ne 'Extraction.GenericHtml') { throw 'Generic HTML primary result was not preserved.' }
        if ($result.Data.Company -ne 'API Employer' -or $result.Data.JobTitle -ne 'Administrateur systèmes') { throw 'API company/title values were not merged over generic extraction.' }
        if ($result.Data.Location -ne 'Lyon (69000)' -or $result.Data.Reference -ne 'API-2026-123' -or $result.Data.PublishedDate -ne '2026-11-12') { throw 'API location/reference/date values were not merged.' }
        if ($result.Data.SiteRules.RuleIds -notcontains 'Jenesuispasuncv.PublicApi') { throw 'Public API child evidence was not preserved in the master result.' }
        if (-not $result.NeedsLegacyFallback) { throw 'API enrichment must not disable the legacy fallback.' }
    }

    $legacyRegistry = @{
        SchemaVersion = 1
        Modules = @(
            @{
                Id = 'Extraction.LinkedIn'
                Type = 'Extraction'
                Path = 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = 'Association.ExternalSource'
                Type = 'Association'
                Path = 'Modules/Association/ExternalSource.psm1'
                Enabled = $true
                Priority = 50
                Dependencies = @()
            },
            @{
                Id = 'Association.intervieweb'
                Type = 'Association'
                Path = 'Modules/Association/Intervieweb.psm1'
                Enabled = $true
                Priority = 60
                Dependencies = @('Association.ExternalSource')
            }
        )
    }
    $legacyRegistry | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $corePath 'module-registry.json') -Encoding UTF8
    $legacyPlan = Get-JatModulePlan -Metadata $metadata -Registry $legacyRegistry -HasExternalSource $true
    $legacyAnalysis = & $invokeCommand -Plan $legacyPlan -Context $context -ProjectRoot $tempRoot

    Assert-JatMasterTest -Name 'Legacy flat execution uses generic ModuleResults handoff without Engine LinkedIn coupling' -Test {
        if (-not $legacyAnalysis.Success) {
            throw ('Legacy flat analysis failed: ' + $legacyAnalysis.Error)
        }
        $externalResult = @($legacyAnalysis.Results | Where-Object { $_.ModuleId -eq 'Association.ExternalSource' })[0]
        if ($null -eq $externalResult -or $externalResult.Data.Decision -ne 'ExplicitExternalMatch') {
            throw 'ExternalSource did not resolve LinkedIn data through generic ModuleResults.'
        }
        if (-not $legacyAnalysis.RequiresLegacyFallback) {
            throw 'The legacy extraction fallback signal was lost.'
        }
    }
}
finally {
    if ($null -ne $analysisJobModule) { Remove-Module -Name $analysisJobModule.Name -Force -ErrorAction SilentlyContinue }
    if ($null -ne $engine) { Remove-Module -Name $engine.Name -Force -ErrorAction SilentlyContinue }
    if ($null -ne $planner) { Remove-Module -Name $planner.Name -Force -ErrorAction SilentlyContinue }
    if ($null -ne $manager) { Remove-Module -Name $manager.Name -Force -ErrorAction SilentlyContinue }
    Remove-Module -Name ModuleManager -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
