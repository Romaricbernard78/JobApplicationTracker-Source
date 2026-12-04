[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $sourceRoot 'Core/ImportWorkflow.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatImportWorkflow {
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

function New-TestImportOperations {
    return @{
        GetJobTitleFromText = { param($Text) 'Parsed job title' }
        GetCompanyFromText = { param($Text) 'Parsed company' }
        RepairMojibake = { param($Text) $Text }
        GetSingleFileMetadata = { param($Html) [PSCustomObject]@{ Url = 'https://jobs.intervieweb.it/jobs/123' } }
        GetCanonicalUrlFromHtml = { param($Html) 'https://canonical.example/jobs/123' }
        GetSourceFromUrl = {
            param($Url)
            if ($Url -match 'linkedin\.com') { 'LinkedIn' }
            elseif ($Url -match 'intervieweb\.it') { 'Employer website' }else { 'Employer website' }
        }
        GetJobPostingFromHtml = {
            param($Html, $Url, $Source)
            [PSCustomObject]@{
                Company = 'Example Ltd'
                JobTitle = 'Systems Administrator'
                Location = 'Lyon'
                Reference = 'REF-123'
                PublishedDate = '2026-12-01'
                ApplyUrl = 'https://apply.example/jobs/123'
                LinkedInUrl = ''
                Republished = $false
                Clic_postuler = $true
                ExtractionWarning = ''
                Source = $Source
            }
        }
    }
}

$operations = New-TestImportOperations
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('JatImportWorkflow_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

try {
    Assert-JatImportWorkflow 'Copy/paste preparation parses text and validates optional URL' {
        $result = Invoke-JatImportPreparation -SelectedTabIndex 1 -FormData @{
            PasteText = 'Some job announcement'
            PasteUrl = 'https://jobs.example.com/opening'
        } -Operations $operations

        if ($result.JobTitle -ne 'Parsed job title' -or
            $result.Company -ne 'Parsed company' -or
            $result.Source -ne 'Employer website' -or
            $result.Method -ne 'Copy/paste' -or
            $result.Url -ne 'https://jobs.example.com/opening') {
            throw 'Copy/paste fields were not prepared as expected.'
        }
    }

    Assert-JatImportWorkflow 'URL preparation preserves analyzed data and stamps LinkedIn metadata' {
        $result = Invoke-JatImportPreparation -SelectedTabIndex 0 -FormData @{} -ImportedData ([PSCustomObject]@{
            Company = 'LinkedIn company'
            JobTitle = 'LinkedIn job'
            Location = 'Paris'
            Reference = 'LNK-1'
            PublishedDate = '2026-12-02'
            ApplyUrl = 'https://external.example/apply'
            LinkedInUrl = 'https://www.linkedin.com/jobs/view/123'
            Republished = $true
            Clic_postuler = $true
            ExtractionWarning = ''
            Source = 'LinkedIn'
        }) -ImportedUrl 'https://www.linkedin.com/jobs/view/123' -ImportedHtml '<html><head></head><body>job</body></html>' -Operations $operations

        if ($result.Company -ne 'LinkedIn company' -or
            $result.Method -ne 'URL' -or
            $result.JatHtml -notmatch 'jat-capture-source.*linkedin' -or
            $result.JatHtml -notmatch 'jat-extraction-hint.*linkedin') {
            throw 'URL import fields or LinkedIn metadata were not preserved.'
        }
    }

    Assert-JatImportWorkflow 'HTML preparation uses SingleFile URL as the source authority' {
        $htmlPath = Join-Path $tempRoot 'capture.html'
        [System.IO.File]::WriteAllText($htmlPath, '<html><head></head><body>captured job</body></html>', [System.Text.UTF8Encoding]::new($false))

        $result = Invoke-JatImportPreparation -SelectedTabIndex 2 -FormData @{
            FilePath = $htmlPath
            FileUrl = 'https://fallback.example/job'
        } -Operations $operations

        if ($result.Url -ne 'https://jobs.intervieweb.it/jobs/123' -or
            $result.Source -ne 'Employer website' -or
            $result.JobTitle -ne 'Systems Administrator' -or
            $result.ApplyUrl -ne 'https://apply.example/jobs/123' -or
            $result.HtmlFilePath -ne $htmlPath -or
            $result.JatHtml -notmatch 'jat-association-hint.*external-source' -or
            $result.JatHtml -notmatch 'jat-partner-source.*intervieweb') {
            throw 'HTML capture metadata, extraction or source authority was not preserved.'
        }
    }

    Assert-JatImportWorkflow 'Capture metadata stamping is idempotent' {
        $html = '<html><head><meta name="jat-capture-source" content="linkedin"></head><body></body></html>'
        $first = Add-JatImportCaptureMetadata -Html $html -Source 'LinkedIn' -Url 'https://www.linkedin.com/jobs/view/123'
        $second = Add-JatImportCaptureMetadata -Html $first -Source 'LinkedIn' -Url 'https://www.linkedin.com/jobs/view/123'
        if (([regex]::Matches($second, 'name="jat-capture-source"')).Count -ne 1 -or
            ([regex]::Matches($second, 'name="jat-extraction-hint"')).Count -ne 1) {
            throw 'Repeated metadata preparation added duplicate JAT meta tags.'
        }
    }

    $archiveRoot = Join-Path $tempRoot 'archives'
    $getArchivePath = {
        param($Source, $Company, $FileName)
        $safeSource = if ([string]::IsNullOrWhiteSpace($Source)) { 'Unknown' } else { $Source -replace '[^A-Za-z0-9_-]', '_' }
        $directory = Join-Path $archiveRoot $safeSource
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        return (Join-Path $directory $FileName)
    }.GetNewClosure()

    Assert-JatImportWorkflow 'URL import archives analyzed HTML without a BOM' {
        $archivedPath = Save-JatImportCaptureArchive -SelectedTabIndex 0 -Source 'LinkedIn' -Company 'Example' -HtmlContent '<html>url capture</html>' -GetArchivePath $getArchivePath
        if (-not (Test-Path -LiteralPath $archivedPath -PathType Leaf)) {
            throw 'The analyzed URL capture was not archived.'
        }
        $bytes = [System.IO.File]::ReadAllBytes($archivedPath)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) {
            throw 'The archived HTML unexpectedly contains a UTF-8 BOM.'
        }
    }

    Assert-JatImportWorkflow 'Normal HTML import moves the capture into the archive' {
        $sourcePath = Join-Path $tempRoot 'move-me.htm'
        [System.IO.File]::WriteAllText($sourcePath, '<html>move</html>')
        $archivedPath = Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source 'Employer website' -Company 'Example' -HtmlFilePath $sourcePath -GetArchivePath $getArchivePath
        if ((Test-Path -LiteralPath $sourcePath) -or -not (Test-Path -LiteralPath $archivedPath -PathType Leaf)) {
            throw 'Normal HTML import did not move the source file to the archive.'
        }
    }

    Assert-JatImportWorkflow 'Enrichment archives a separate copy and preserves the selected source' {
        $sourcePath = Join-Path $tempRoot 'enrichment.htm'
        [System.IO.File]::WriteAllText($sourcePath, '<html>enrichment</html>')
        $existingPath = Join-Path $archiveRoot 'existing.htm'
        [System.IO.File]::WriteAllText($existingPath, '<html>existing</html>')
        $archivedPath = Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source 'LinkedIn' -Company 'Example' -HtmlFilePath $sourcePath -IsEnrichment -ExistingArchivePath $existingPath -GetArchivePath $getArchivePath
        if (-not (Test-Path -LiteralPath $sourcePath) -or
            -not (Test-Path -LiteralPath $archivedPath -PathType Leaf) -or
            [string]::Equals($sourcePath, $archivedPath, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Enrichment did not preserve the selected source and create a separate archive copy.'
        }
    }

    Assert-JatImportWorkflow 'Enrichment keeps an already archived source in place' {
        $existingPath = Join-Path $archiveRoot 'already-archived.htm'
        [System.IO.File]::WriteAllText($existingPath, '<html>already archived</html>')
        $archivedPath = Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source 'Employer website' -Company 'Example' -HtmlFilePath $existingPath -IsEnrichment -ExistingArchivePath $existingPath -GetArchivePath $getArchivePath
        if ($archivedPath -ne [System.IO.Path]::GetFullPath($existingPath)) {
            throw 'An existing archive was unnecessarily copied during enrichment.'
        }
    }

    Assert-JatImportWorkflow 'Archive destination rejects path traversal outside the environment archive root' {
        $safeDestination = Resolve-JatImportArchiveDestinationPath -ArchiveRoot $archiveRoot -SourceFolder 'company_website' -CompanyFolder 'example_ltd' -FileName 'posting.html'
        $expectedPrefix = [System.IO.Path]::GetFullPath($archiveRoot).TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
        if (-not $safeDestination.StartsWith($expectedPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'A valid archive destination was not contained by the selected archive root.'
        }

        $rejectedSourceFolder = $false
        $rejectedCompanyFolder = $false
        $rejectedFileName = $false
        try {
            Resolve-JatImportArchiveDestinationPath -ArchiveRoot $archiveRoot -SourceFolder '..\outside' -CompanyFolder 'company' -FileName 'posting.html' | Out-Null
        }
        catch {
            $rejectedSourceFolder = $true
        }
        try {
            Resolve-JatImportArchiveDestinationPath -ArchiveRoot $archiveRoot -SourceFolder 'source' -CompanyFolder '..\..' -FileName 'posting.html' | Out-Null
        }
        catch {
            $rejectedCompanyFolder = $true
        }
        try {
            Resolve-JatImportArchiveDestinationPath -ArchiveRoot $archiveRoot -SourceFolder 'source' -CompanyFolder 'company' -FileName '..\outside.html' | Out-Null
        }
        catch {
            $rejectedFileName = $true
        }

        if (-not $rejectedSourceFolder -or -not $rejectedCompanyFolder -or -not $rejectedFileName) {
            throw 'An archive path traversal segment was accepted.'
        }
    }

    Assert-JatImportWorkflow 'Archive collision with identical content reuses archive and preserves selected source' {
        $sourcePath = Join-Path $tempRoot 'identical-collision.htm'
        $collisionDirectory = Join-Path $archiveRoot 'IdenticalCollision'
        New-Item -ItemType Directory -Path $collisionDirectory -Force | Out-Null
        $collisionPath = Join-Path $collisionDirectory 'identical-collision.htm'
        $identicalContent = '<html>same archive content</html>'
        [System.IO.File]::WriteAllText($sourcePath, $identicalContent)
        [System.IO.File]::WriteAllText($collisionPath, $identicalContent)
        $collisionResolver = {
            param($Source, $Company, $FileName)
            return $collisionPath
        }.GetNewClosure()
        $archivedPath = Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source 'IdenticalCollision' -Company 'Example' -HtmlFilePath $sourcePath -GetArchivePath $collisionResolver
        if ($archivedPath -ne $collisionPath -or
            -not (Test-Path -LiteralPath $sourcePath) -or
            [System.IO.File]::ReadAllText($sourcePath) -ne $identicalContent -or
            [System.IO.File]::ReadAllText($collisionPath) -ne $identicalContent) {
            throw 'An identical archive collision did not preserve the selected source and existing archive.'
        }
    }

    Assert-JatImportWorkflow 'Archive collision with different content preserves the source file' {
        $sourcePath = Join-Path $tempRoot 'collision.htm'
        [System.IO.File]::WriteAllText($sourcePath, '<html>source</html>')
        $collisionDirectory = Join-Path $archiveRoot 'Collision'
        New-Item -ItemType Directory -Path $collisionDirectory -Force | Out-Null
        $collisionPath = Join-Path $collisionDirectory 'collision.htm'
        [System.IO.File]::WriteAllText($collisionPath, '<html>different archive</html>')
        $collisionResolver = {
            param($Source, $Company, $FileName)
            return $collisionPath
        }.GetNewClosure()
        $thrown = $false
        try {
            Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source 'Collision' -Company 'Example' -HtmlFilePath $sourcePath -GetArchivePath $collisionResolver | Out-Null
        }
        catch {
            $thrown = $true
        }
        if (-not $thrown -or -not (Test-Path -LiteralPath $sourcePath)) {
            throw 'A conflicting archive overwrote or removed the original source file.'
        }
    }

    Assert-JatImportWorkflow 'Prepared import is converted into the application record contract' {
        $prepared = [PSCustomObject]@{
            Company = 'Example Ltd'
            JobTitle = 'Systems Administrator'
            Location = 'Lyon'
            Reference = 'REF-123'
            PublishedDate = '2026-12-01'
            Source = 'Employer website'
            Method = 'HTML capture / file'
            ApplyUrl = 'https://apply.example/jobs/123'
            LinkedInUrl = ''
            Republished = $false
            Clic_postuler = $true
        }
        $record = New-JatImportApplicationRecord -PreparedImport $prepared -CandidateDate '2026-12-03'
        if ($record.Company -ne 'Example Ltd' -or
            $record.JobTitle -ne 'Systems Administrator' -or
            $record.CandidateDate -ne '2026-12-03' -or
            $record.Status -ne 'To review' -or
            $record.ImportMethod -ne 'HTML capture / file' -or
            $record.HtmlFilePath -ne '') {
            throw 'The normalized application record does not match the import contract.'
        }
    }

    Assert-JatImportWorkflow 'Exact duplicate stops before the potential-duplicate query' {
        $operations = @{
            FindApplicationDuplicate = { param($Data) [PSCustomObject]@{ Id = 17 } }
            FindPotentialApplicationDuplicate = { param($Data) throw 'Potential duplicate query should not run after an exact duplicate.' }
        }
        $assessment = Get-JatImportDuplicateAssessment -Record ([PSCustomObject]@{ JobTitle = 'Same job' }) -Operations $operations
        if ($assessment.Duplicate.Id -ne 17 -or $null -ne $assessment.PotentialDuplicate -or $assessment.Skipped) {
            throw 'Exact duplicate assessment returned an unexpected result.'
        }
    }

    Assert-JatImportWorkflow 'Potential duplicate is checked only after exact duplicate is absent' {
        $operations = @{
            FindApplicationDuplicate = { param($Data) $null }
            FindPotentialApplicationDuplicate = { param($Data) [PSCustomObject]@{ Id = 23 } }
        }
        $assessment = Get-JatImportDuplicateAssessment -Record ([PSCustomObject]@{ JobTitle = 'Incomplete job' }) -Operations $operations
        if ($null -ne $assessment.Duplicate -or $assessment.PotentialDuplicate.Id -ne 23 -or $assessment.Skipped) {
            throw 'Potential duplicate assessment returned an unexpected result.'
        }
    }

    Assert-JatImportWorkflow 'Partner evidence bypasses application duplicate checks' {
        $operations = @{
            FindApplicationDuplicate = { param($Data) throw 'Exact duplicate query must be skipped for partner evidence.' }
            FindPotentialApplicationDuplicate = { param($Data) throw 'Potential duplicate query must be skipped for partner evidence.' }
        }
        $assessment = Get-JatImportDuplicateAssessment -Record ([PSCustomObject]@{}) -IsLinkedInExternalPartner -Operations $operations
        if (-not $assessment.Skipped -or $null -ne $assessment.Duplicate -or $null -ne $assessment.PotentialDuplicate) {
            throw 'Partner evidence was not exempted from duplicate checks.'
        }
    }

    Assert-JatImportWorkflow 'LinkedIn capture resolves its exact external application archive' {
        $externalPath = Join-Path $tempRoot 'external-existing.html'
        [System.IO.File]::WriteAllText($externalPath, '<html><head></head><body>external archive</body></html>')
        $context = Resolve-JatImportAnalysisContext -Source 'LinkedIn' -SourceUrl 'https://www.linkedin.com/jobs/view/123' -Html '<html>linkedin</html>' -IsLinkedInExternalPartner -ExistingExternalApplication ([PSCustomObject]@{ HtmlFilePath = $externalPath }) -LinkedInExternalEvidence ([PSCustomObject]@{ PartnerUrl = 'https://careers.example.com/jobs/123' }) -Operations @{}
        if ($context.AnalysisExternalPath -ne $externalPath -or
            $context.AnalysisExternalUrl -ne 'https://careers.example.com/jobs/123' -or
            $context.AnalysisExternalHtml -notmatch 'external archive' -or
            -not $context.IsCurrentLinkedIn) {
            throw 'The exact external application archive was not resolved.'
        }
    }

    Assert-JatImportWorkflow 'External capture resolves one pending LinkedIn evidence record by URL key' {
        $linkedinPath = Join-Path $tempRoot 'pending-linkedin.html'
        [System.IO.File]::WriteAllText($linkedinPath, '<html><head></head><body>pending LinkedIn</body></html>')
        $operations = @{
            GetNormalizedAnnouncementUrlKey = { param($Url) 'normalized-key' }
            FindPendingLinkedInEvidence = {
                param($PartnerUrlKey)
                @([PSCustomObject]@{
                    Id = 91
                    SecondaryUrl = 'https://www.linkedin.com/jobs/view/123'
                    EvidenceHtmlPath = $linkedinPath
                    PartnerUrl = 'https://careers.example.com/jobs/123'
                })
            }
        }
        $context = Resolve-JatImportAnalysisContext -Source 'Employer website' -SourceUrl 'https://careers.example.com/jobs/123' -Html '<html>external</html>' -Operations $operations
        if ($context.PendingLinkedInEvidence.Id -ne 91 -or
            $context.AnalysisExternalPath -ne $linkedinPath -or
            $context.AnalysisExternalUrl -ne 'https://www.linkedin.com/jobs/view/123' -or
            $context.AnalysisExternalHtml -notmatch 'jat-capture-source.*linkedin') {
            throw 'Pending LinkedIn evidence was not resolved and prepared.'
        }
    }

    Assert-JatImportWorkflow 'Unique content candidate supplies the secondary archive when URL evidence is absent' {
        $candidatePath = Join-Path $tempRoot 'content-candidate.html'
        [System.IO.File]::WriteAllText($candidatePath, '<html><head></head><body>candidate archive</body></html>')
        $operations = @{
            GetSingleFileMetadata = { param($Html) [PSCustomObject]@{ Url = '' } }
            GetCanonicalUrlFromHtml = { param($Html) '' }
        }
        $preflightCandidates = @([PSCustomObject]@{
            ApplicationId = 7
            Company = 'Example Ltd'
            JobTitle = 'Systems Administrator'
            CommonPassages = @('shared passage')
            HtmlFilePath = $candidatePath
            ApplyUrl = 'https://careers.example.com/jobs/123'
        })
        $context = Resolve-JatImportAnalysisContext -Source 'LinkedIn' -SourceUrl 'https://www.linkedin.com/jobs/view/123' -Html '<html>LinkedIn text</html>' -PreflightContentCandidates $preflightCandidates -Operations $operations
        if ($context.LinkedInContentCandidates.Count -ne 1 -or
            $context.AnalysisExternalPath -ne $candidatePath -or
            $context.AnalysisExternalUrl -ne 'https://careers.example.com/jobs/123' -or
            $context.AnalysisExternalHtml -notmatch 'candidate archive') {
            throw 'The unique content candidate was not loaded as secondary analysis context.'
        }
    }

    Assert-JatImportWorkflow 'Multiple content candidates are not selected automatically' {
        $operations = @{}
        $preflightCandidates = @(
            [PSCustomObject]@{ ApplicationId = 7; Company = 'A'; JobTitle = 'Job'; CommonPassages = @('one'); HtmlFilePath = ''; ApplyUrl = '' }
            [PSCustomObject]@{ ApplicationId = 8; Company = 'B'; JobTitle = 'Job'; CommonPassages = @('two'); HtmlFilePath = ''; ApplyUrl = '' }
        )
        $context = Resolve-JatImportAnalysisContext -Source 'LinkedIn' -SourceUrl 'https://www.linkedin.com/jobs/view/123' -Html '<html>LinkedIn text</html>' -PreflightContentCandidates $preflightCandidates -Operations $operations
        if ($context.LinkedInContentCandidates.Count -ne 2 -or
            -not [string]::IsNullOrWhiteSpace($context.AnalysisExternalHtml)) {
            throw 'Multiple content candidates were selected without user validation.'
        }
    }

    Assert-JatImportWorkflow 'LinkedIn preflight extraction obtains partner URL through Master.Extraction' {
        $state = [PSCustomObject]@{ Parameters = $null }
        $contentCandidate = [PSCustomObject]@{
            ApplicationId = 7
            Company = 'Example Ltd'
            JobTitle = 'Systems Administrator'
            Location = 'Paris'
            ApplyUrl = 'https://careers.example.com/jobs/123'
            HtmlFilePath = 'archive.html'
            Html = '<html>external archive</html>'
            CommonPassages = @('shared passage')
        }
        $analysisResult = [PSCustomObject]@{
            Success = $true
            RequiresLegacyFallback = $true
            Error = $null
            Diagnostics = @()
            Results = @()
        }
        $operations = @{
            InvokeEngineAnalysis = {
                param($Parameters)
                $state.Parameters = $Parameters
                $analysisResult
            }.GetNewClosure()
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{
                        Data = [PSCustomObject]@{
                            PartnerUrl = 'https://careers.example.com/jobs/123'
                            PartnerUrlKey = 'careers.example.com/jobs/123'
                            PartnerHost = 'careers.example.com'
                            LinkedInUrl = 'https://www.linkedin.com/jobs/view/123'
                        }
                    }
                }
                if ($ModuleId -eq 'Master.Association') {
                    return [PSCustomObject]@{
                        Data = [PSCustomObject]@{
                            ExternalContentCandidates = @($contentCandidate)
                        }
                    }
                }
                return $null
            }
        }
        $result = Invoke-JatImportPreflightExtraction -Html '<html>LinkedIn capture</html>' -SourceUrl 'https://www.linkedin.com/jobs/view/123' -ExternalCandidates @($contentCandidate) -ProjectRoot $sourceRoot -Operations $operations
        if ($result.LinkedInData.PartnerUrlKey -ne 'careers.example.com/jobs/123' -or
            $result.ContentCandidates.Count -ne 1 -or
            $result.ContentCandidates[0].ApplicationId -ne 7 -or
            $state.Parameters.Html -ne '<html>LinkedIn capture</html>' -or
            $state.Parameters.AdditionalContext.ExternalCandidates.Count -ne 1 -or
            $state.Parameters.AdditionalContext.ExternalCandidates[0].Html -ne '<html>external archive</html>' -or
            $state.Parameters.ContainsKey('ExternalHtml')) {
            throw 'LinkedIn preflight did not return content candidates through Master.Association.'
        }
    }

    Assert-JatImportWorkflow 'Partner evidence resolver delegates LinkedIn preflight and content comparison to Engine' {
        $state = [PSCustomObject]@{ CandidateInputsRequested = $false; AnalysisParameters = $null }
        $candidate = [PSCustomObject]@{
            ApplicationId = 7
            Company = 'Example Ltd'
            JobTitle = 'Systems Administrator'
            Location = 'Paris'
            ApplyUrl = 'https://careers.example.com/jobs/123'
            HtmlFilePath = 'archive.html'
            Html = '<html>external archive</html>'
        }
        $analysisResult = [PSCustomObject]@{
            Success = $true
            RequiresLegacyFallback = $false
            Error = $null
            Diagnostics = @()
            Results = @()
        }
        $operations = @{
            GetExternalLinkedInContentCandidateInputs = {
                $state.CandidateInputsRequested = $true
                @($candidate)
            }.GetNewClosure()
            InvokeEngineAnalysis = {
                param($Parameters)
                $state.AnalysisParameters = $Parameters
                $analysisResult
            }.GetNewClosure()
            FindExternalLinkedInTargetApplication = {
                param($PartnerUrl)
                $null
            }
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{
                        Data = [PSCustomObject]@{
                            PartnerUrl = 'https://careers.example.com/jobs/123'
                            PartnerUrlKey = 'careers.example.com/jobs/123'
                            PartnerHost = 'careers.example.com'
                            LinkedInUrl = 'https://www.linkedin.com/jobs/view/123'
                        }
                    }
                }
                if ($ModuleId -eq 'Master.Association') {
                    return [PSCustomObject]@{
                        Data = [PSCustomObject]@{
                            ExternalContentCandidates = @($candidate)
                        }
                    }
                }
                return $null
            }
        }
        $result = Resolve-JatImportPartnerEvidence -Source 'LinkedIn' -SelectedTabIndex 2 -Extension '.html' -Raw '<html>LinkedIn capture</html>' -JatHtml '<html>LinkedIn capture</html>' -Url 'https://www.linkedin.com/jobs/view/123' -LinkedInUrl 'https://www.linkedin.com/jobs/view/123' -ProjectRoot $sourceRoot -Operations $operations
        if (-not $state.CandidateInputsRequested -or
            $state.AnalysisParameters.AdditionalContext.ExternalCandidates.Count -ne 1 -or
            $result.LinkedInExternalEvidence.PartnerUrlKey -ne 'careers.example.com/jobs/123' -or
            $result.PreflightContentCandidates.Count -ne 1 -or
            $result.PreflightAnalysisResult -ne $analysisResult -or
            $result.IsLinkedInExternalPartner -ne $true) {
            throw 'LinkedIn partner evidence and content candidates were not resolved through the Engine preflight.'
        }
    }

    Assert-JatImportWorkflow 'Partner evidence resolver links France Travail evidence to one existing Hellowork application' {
        $state = [PSCustomObject]@{ EvidenceHtml = ''; LookupUrl = '' }
        $operations = @{
            GetFranceTravailPartnerEvidence = {
                param($Html)
                $state.EvidenceHtml = $Html
                [PSCustomObject]@{ PartnerUrl = 'https://www.hellowork.com/fr-fr/emplois/123.html' }
            }.GetNewClosure()
            GetNormalizedAnnouncementUrlKey = {
                param($Url)
                $state.LookupUrl = $Url
                'hellowork.com/fr-fr/emplois/123.html'
            }.GetNewClosure()
            FindHelloworkApplicationByPartnerUrl = {
                param($PartnerUrl)
                [PSCustomObject]@{ Id = 42; Company = 'Example' }
            }
        }
        $result = Resolve-JatImportPartnerEvidence -Source 'France Travail' -SelectedTabIndex 2 -Extension '.html' -Raw '<html>France Travail</html>' -ProjectRoot $sourceRoot -Operations $operations
        if (-not $result.IsFranceTravailPartner -or
            $result.ExistingHellowork.Id -ne 42 -or
            $state.EvidenceHtml -ne '<html>France Travail</html>' -or
            $state.LookupUrl -ne 'https://www.hellowork.com/fr-fr/emplois/123.html') {
            throw 'France Travail partner evidence was not resolved to its existing Hellowork application.'
        }
    }

    Assert-JatImportWorkflow 'Import analysis reuses preflight result when no secondary capture is available' {
        $preflightResult = [PSCustomObject]@{
            Success = $true
            RequiresLegacyFallback = $false
            Error = $null
            Diagnostics = @()
            Results = @()
        }
        $state = [PSCustomObject]@{ EngineCalled = $false; MergeCalled = $false }
        $record = [PSCustomObject]@{ Company = 'Legacy company'; JobTitle = 'Job' }
        $operations = @{
            InvokeEngineAnalysis = { param($Parameters) $state.EngineCalled = $true; throw 'Engine should not be called again.' }.GetNewClosure()
            GetAnalysisModuleResult = { param($AnalysisResult, $ModuleId) $null }
            InvokeRecordMerge = {
                param($Record, $AnalysisResult)
                $state.MergeCalled = $true
                [PSCustomObject]@{ Record = $Record; Applied = $false; UpdatedFields = @(); IgnoredFields = @(); Diagnostics = @() }
            }.GetNewClosure()
        }
        $result = Invoke-JatImportAnalysis -Html '<html>primary</html>' -PreflightAnalysisResult $preflightResult -ProjectRoot $sourceRoot -Record $record -Operations $operations
        if ($state.EngineCalled -or -not $state.MergeCalled -or $result.AnalysisResult -ne $preflightResult) {
            throw 'Import analysis reran Engine instead of reusing the preflight result.'
        }
    }

    Assert-JatImportWorkflow 'Modular analysis forwards primary and secondary capture context to Engine' {
        $originalRecord = [PSCustomObject]@{ Company = ''; JobTitle = 'Systems Administrator'; Source = 'Employer website' }
        $analysisResult = [PSCustomObject]@{
            Success = $true
            RequiresLegacyFallback = $false
            Error = $null
            Diagnostics = @()
            Results = @()
        }
        $captureState = [PSCustomObject]@{ Parameters = $null; RulesUrl = '' }
        $operations = @{
            InvokeEngineAnalysis = {
                param($Parameters)
                $captureState.Parameters = $Parameters
                $analysisResult
            }.GetNewClosure()
            GetAnalysisModuleResult = { param($AnalysisResult, $ModuleId) $null }
            GetSiteExtractionRules = {
                param($SourceUrl)
                $captureState.RulesUrl = $SourceUrl
                @(
                    [PSCustomObject]@{
                        Domain = 'careers.example.com'
                        FieldName = 'Company'
                        SelectorType = 'Regex'
                        Selector = '<span class="company">(?<value>[^<]+)</span>'
                        Priority = 1
                    },
                    @{
                        Domain = 'careers.example.com'
                        Field = 'Location'
                        SelectorType = 'Regex'
                        Selector = '<span class="location">(?<value>[^<]+)</span>'
                        Priority = 2
                    },
                    @{
                        Domain = 'careers.example.com'
                        FieldName = 'UnknownField'
                        SelectorType = 'Regex'
                        Selector = '<span>(?<value>[^<]+)</span>'
                        Priority = 3
                    },
                    @{
                        Domain = 'other.example.com'
                        FieldName = 'Reference'
                        SelectorType = 'Regex'
                        Selector = '<span>(?<value>[^<]+)</span>'
                        Priority = 4
                    },
                    @{
                        Domain = 'careers.example.com'
                        FieldName = 'PublishedDate'
                        SelectorType = 'Regex'
                        Selector = '['
                        Priority = 5
                    }
                )
            }.GetNewClosure()
            InvokeRecordMerge = {
                param($Record, $AnalysisResult)
                [PSCustomObject]@{
                    Record = [PSCustomObject]@{ Company = 'Merged company'; JobTitle = $Record.JobTitle }
                    Applied = $true
                    UpdatedFields = @('Company')
                    IgnoredFields = @()
                    Diagnostics = @()
                }
            }
        }
        $result = Invoke-JatImportAnalysis -Html '<html>primary</html>' -SourcePath 'C:\captures\primary.html' -SourceUrl 'https://careers.example.com/jobs/123' -ExternalHtml '<html>secondary</html>' -ExternalSourcePath 'C:\archives\secondary.html' -ExternalSourceUrl 'https://careers.example.com/jobs/123' -ProjectRoot $sourceRoot -Record $originalRecord -Operations $operations
        if ($captureState.Parameters.Html -ne '<html>primary</html>' -or
            $captureState.Parameters.ExternalHtml -ne '<html>secondary</html>' -or
            $captureState.Parameters.ExternalSourceUrl -ne 'https://careers.example.com/jobs/123' -or
            $captureState.Parameters.AdditionalContext.Source -ne 'Employer website' -or
            $captureState.Parameters.AdditionalContext.SiteExtractionRules.Count -ne 2 -or
            $captureState.Parameters.AdditionalContext.SiteExtractionRules[0].FieldName -ne 'Company' -or
            $captureState.Parameters.AdditionalContext.SiteExtractionRules[1].FieldName -ne 'Location' -or
            $captureState.Parameters.AdditionalContext.SiteExtractionRules[1].Domain -ne 'careers.example.com' -or
            $captureState.RulesUrl -ne 'https://careers.example.com/jobs/123' -or
            $result.Record.Company -ne 'Merged company' -or
            $null -eq $result.AnalysisResult) {
            throw 'Modular analysis context, source label or validated record merge was not preserved.'
        }
    }

    Assert-JatImportWorkflow 'Public ATS API enrichment is forwarded through the validated analysis context' {
        $originalRecord = [PSCustomObject]@{ Company = ''; JobTitle = 'API Job'; Source = 'jenesuispasuncv' }
        $analysisResult = [PSCustomObject]@{
            Success = $true
            RequiresLegacyFallback = $false
            Error = $null
            Diagnostics = @()
            Results = @()
        }
        $captureState = [PSCustomObject]@{ Parameters = $null; ApiUrl = ''; ApiSource = '' }
        $operations = @{
            InvokeEngineAnalysis = {
                param($Parameters)
                $captureState.Parameters = $Parameters
                $analysisResult
            }.GetNewClosure()
            GetAnalysisModuleResult = { param($AnalysisResult, $ModuleId) $null }
            GetPublicApiEnrichment = {
                param($SourceUrl, $Source)
                $captureState.ApiUrl = $SourceUrl
                $captureState.ApiSource = $Source
                if ($Source -ne 'jenesuispasuncv') { return $null }
                [PSCustomObject]@{
                    Company = 'API Employer'
                    JobTitle = 'API Job'
                    Location = 'Lyon (69000)'
                    Reference = 'API-123'
                    PublishedDate = '2026-11-15'
                    Source = 'jenesuispasuncv'
                }
            }.GetNewClosure()
            InvokeRecordMerge = {
                param($Record, $AnalysisResult)
                [PSCustomObject]@{
                    Record = $Record
                    Applied = $true
                    UpdatedFields = @()
                    IgnoredFields = @()
                    Diagnostics = @()
                }
            }
        }

        $apiUrl = 'https://jenesuispasuncv.fr/recruitment/12345678-1234-1234-1234-123456789abc'
        $result = Invoke-JatImportAnalysis -Html '<html>primary</html>' -SourceUrl $apiUrl -ProjectRoot $sourceRoot -Record $originalRecord -Operations $operations
        $apiContext = $captureState.Parameters.AdditionalContext.JenesuispasuncvApiData
        if ($captureState.ApiUrl -ne $apiUrl -or
            $captureState.ApiSource -ne 'jenesuispasuncv' -or
            $captureState.Parameters.AdditionalContext.Source -ne 'jenesuispasuncv' -or
            $apiContext.Company -ne 'API Employer' -or
            $apiContext.Reference -ne 'API-123' -or
            $null -eq $result.AnalysisResult) {
            throw 'Public API enrichment was not forwarded through AdditionalContext.'
        }
    }

    Assert-JatImportWorkflow 'Legacy fallback keeps the original record and skips modular merge' {
        $originalRecord = [PSCustomObject]@{ Company = 'Legacy company'; JobTitle = 'Systems Administrator' }
        $analysisResult = [PSCustomObject]@{
            Success = $false
            RequiresLegacyFallback = $true
            Error = 'Legacy fallback requested'
            Diagnostics = @('fallback')
            Results = @()
        }
        $operations = @{
            InvokeEngineAnalysis = { param($Parameters) $analysisResult }
            GetAnalysisModuleResult = { param($AnalysisResult, $ModuleId) $null }
            InvokeRecordMerge = { param($Record, $AnalysisResult) throw 'Merge must not run when legacy fallback is required.' }
        }
        $result = Invoke-JatImportAnalysis -Html '<html>primary</html>' -ProjectRoot $sourceRoot -Record $originalRecord -Operations $operations
        if ($result.Record.Company -ne 'Legacy company' -or $null -eq $result.AnalysisResult -or -not $result.AnalysisResult.RequiresLegacyFallback) {
            throw 'Legacy fallback did not preserve the original import record.'
        }
    }

    Assert-JatImportWorkflow 'Analysis engine exception is contained and leaves legacy record authoritative' {
        $originalRecord = [PSCustomObject]@{ Company = 'Legacy company'; JobTitle = 'Systems Administrator' }
        $operations = @{
            InvokeEngineAnalysis = { param($Parameters) throw 'Simulated Engine failure.' }
            GetAnalysisModuleResult = { param($AnalysisResult, $ModuleId) $null }
            InvokeRecordMerge = { param($Record, $AnalysisResult) throw 'Merge must not run after Engine failure.' }
        }
        $result = Invoke-JatImportAnalysis -Html '<html>primary</html>' -ProjectRoot $sourceRoot -Record $originalRecord -Operations $operations
        if ($null -ne $result.AnalysisResult -or $result.Record.Company -ne 'Legacy company') {
            throw 'An Engine exception changed the legacy record or escaped the import workflow.'
        }
    }

    Assert-JatImportWorkflow 'LinkedIn external association requires and records manual confirmation' {
        $state = [PSCustomObject]@{ DialogParameters = $null; Saved = $false; Confirmed = $false; Messages = @() }
        $operations = @{
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{ Data = [PSCustomObject]@{ Company = 'LinkedInCo'; JobTitle = 'Support N2'; Location = 'Paris' } }
                }
                return [PSCustomObject]@{
                    Data = [PSCustomObject]@{
                        Decision = 'ExplicitExternalMatch'
                        ExternalSource = [PSCustomObject]@{ Source = 'Employer website'; SourceUrl = 'https://careers.example.com/jobs/123' }
                    }
                }
            }
            ShowLinkedInAssociationConfirmation = {
                param($Parameters)
                $state.DialogParameters = $Parameters
                return $true
            }.GetNewClosure()
            SaveLinkedInExternalEvidence = { param($Evidence, $ArchivedHtmlPath, $Application) $state.Saved = $true }.GetNewClosure()
            FindSavedLinkedInEvidenceId = { param($PartnerUrlKey) 55 }
            ConfirmLinkedInContentAssociation = {
                param($ApplicationId, $AnnouncementLinkId, $LinkedInData, $LinkedInUrlFallback)
                $state.Confirmed = ($ApplicationId -eq 7 -and $AnnouncementLinkId -eq 55)
            }.GetNewClosure()
            ShowMessage = { param($Arguments) $state.Messages += ,$Arguments }.GetNewClosure()
        }
        $result = Invoke-JatImportAssociationWorkflow -IsLinkedInExternalPartner -LinkedInExternalEvidence ([PSCustomObject]@{ PartnerUrlKey = 'external-key'; LinkedInUrl = 'https://linkedin.com/jobs/view/123' }) -ExistingExternalApplication ([PSCustomObject]@{ Id = 7; Company = 'ExternalCo'; JobTitle = 'Support N2'; Location = 'Lyon' }) -AnalysisResult ([PSCustomObject]@{}) -Record ([PSCustomObject]@{ JobTitle = 'Support N2' }) -Operations $operations
        if (-not $state.Saved -or -not $state.Confirmed -or
            $state.DialogParameters.LocationCoherence -ne 'Different locations' -or
            $result.AssociationStatus -ne 'LinkedInAssociated') {
            throw 'LinkedIn evidence was not saved and manually confirmed with location coherence displayed.'
        }
    }

    Assert-JatImportWorkflow 'Content-based LinkedIn candidate requires manual confirmation and normalizes accented locations' {
        $state = [PSCustomObject]@{ DialogParameters = $null; Confirmed = $false; Saved = $false }
        $operations = @{
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{ Data = [PSCustomObject]@{ Company = 'Bouygues Telecom'; JobTitle = 'Technicien Support N2'; Location = 'Charnay-lès-Mâcon, 71850' } }
                }
                return [PSCustomObject]@{
                    Data = [PSCustomObject]@{
                        Decision = 'ContentMatchCandidate'
                        ExternalSource = [PSCustomObject]@{ Source = 'Employer website'; SourceUrl = 'https://careers.example.com/jobs/123' }
                    }
                }
            }
            ShowLinkedInAssociationConfirmation = {
                param($Parameters)
                $state.DialogParameters = $Parameters
                return $true
            }.GetNewClosure()
            SaveLinkedInExternalEvidence = { param($Evidence, $ArchivedHtmlPath, $Application) $state.Saved = $true }.GetNewClosure()
            FindSavedLinkedInEvidenceId = { param($PartnerUrlKey) 56 }
            ConfirmLinkedInContentAssociation = {
                param($ApplicationId, $AnnouncementLinkId, $LinkedInData, $LinkedInUrlFallback)
                $state.Confirmed = ($ApplicationId -eq 7 -and $AnnouncementLinkId -eq 56)
            }.GetNewClosure()
            ShowMessage = { param($Arguments) $null }
        }
        $candidate = [PSCustomObject]@{
            ApplicationId = 7
            Company = 'Bouygues Telecom'
            JobTitle = 'Technicien Support N2'
            Location = 'Charnay-les-Macon, France'
            CommonPassages = @('passage one', 'passage two')
        }
        $result = Invoke-JatImportAssociationWorkflow -IsLinkedInExternalPartner -LinkedInExternalEvidence ([PSCustomObject]@{ PartnerUrlKey = 'external-key'; LinkedInUrl = 'https://linkedin.com/jobs/view/123' }) -LinkedInContentCandidates @($candidate) -AnalysisResult ([PSCustomObject]@{}) -Record ([PSCustomObject]@{}) -Operations $operations
        if (-not $state.Saved -or -not $state.Confirmed -or
            $state.DialogParameters.LocationCoherence -ne 'Consistent' -or
            $state.DialogParameters.EvidenceDescription -ne 'Common passages found: 2' -or
            $result.AssociationStatus -ne 'LinkedInAssociated') {
            throw 'Content-based candidate was not manually confirmed with accent-insensitive location comparison.'
        }
    }

    Assert-JatImportWorkflow 'Multiple content candidates are never auto-associated' {
        $state = [PSCustomObject]@{ DialogShown = $false; Saved = $false }
        $operations = @{
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{ Data = [PSCustomObject]@{ Company = 'Company'; JobTitle = 'Job'; Location = 'Paris' } }
                }
                return [PSCustomObject]@{ Data = [PSCustomObject]@{ Decision = 'ContentMatchCandidate'; ExternalSource = $null } }
            }
            ShowLinkedInAssociationConfirmation = { param($Parameters) $state.DialogShown = $true; $true }.GetNewClosure()
            SaveLinkedInExternalEvidence = { param($Evidence, $ArchivedHtmlPath, $Application) $state.Saved = $true }.GetNewClosure()
            ShowMessage = { param($Arguments) $null }
        }
        $candidates = @(
            [PSCustomObject]@{ ApplicationId = 7; Company = 'A'; JobTitle = 'Job'; Location = 'Paris'; CommonPassages = @('one') }
            [PSCustomObject]@{ ApplicationId = 8; Company = 'B'; JobTitle = 'Job'; Location = 'Paris'; CommonPassages = @('two') }
        )
        $result = Invoke-JatImportAssociationWorkflow -IsLinkedInExternalPartner -LinkedInExternalEvidence ([PSCustomObject]@{ PartnerUrlKey = 'external-key'; LinkedInUrl = 'https://linkedin.com/jobs/view/123' }) -LinkedInContentCandidates $candidates -AnalysisResult ([PSCustomObject]@{}) -Record ([PSCustomObject]@{}) -Operations $operations
        if ($state.DialogShown -or -not $state.Saved -or $result.AssociationStatus -ne 'LinkedInPending') {
            throw 'Multiple candidates caused an automatic or unvalidated LinkedIn association.'
        }
    }

    Assert-JatImportWorkflow 'Declined LinkedIn association remains pending and is not confirmed' {
        $state = [PSCustomObject]@{ Saved = $false; ConfirmCalled = $false; Messages = @() }
        $operations = @{
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{ Data = [PSCustomObject]@{ Company = 'LinkedInCo'; JobTitle = 'Support N2'; Location = 'Paris' } }
                }
                return [PSCustomObject]@{ Data = [PSCustomObject]@{ Decision = 'ExplicitExternalMatch'; ExternalSource = $null } }
            }
            ShowLinkedInAssociationConfirmation = { param($Parameters) $false }
            SaveLinkedInExternalEvidence = { param($Evidence, $ArchivedHtmlPath, $Application) $state.Saved = $true }.GetNewClosure()
            FindSavedLinkedInEvidenceId = { param($PartnerUrlKey) 55 }
            ConfirmLinkedInContentAssociation = { param($ApplicationId, $AnnouncementLinkId, $LinkedInData, $LinkedInUrlFallback) $state.ConfirmCalled = $true }.GetNewClosure()
            ShowMessage = { param($Arguments) $state.Messages += ,$Arguments }.GetNewClosure()
        }
        $result = Invoke-JatImportAssociationWorkflow -IsLinkedInExternalPartner -LinkedInExternalEvidence ([PSCustomObject]@{ PartnerUrlKey = 'external-key'; LinkedInUrl = 'https://linkedin.com/jobs/view/123' }) -ExistingExternalApplication ([PSCustomObject]@{ Id = 7; Company = 'ExternalCo'; JobTitle = 'Support N2'; Location = 'Lyon' }) -AnalysisResult ([PSCustomObject]@{}) -Record ([PSCustomObject]@{ JobTitle = 'Support N2' }) -Operations $operations
        if (-not $state.Saved -or $state.ConfirmCalled -or $result.AssociationStatus -ne 'LinkedInDeclined') {
            throw 'Declined LinkedIn evidence was not retained as pending.'
        }
    }

    Assert-JatImportWorkflow 'New application confirms pending LinkedIn evidence and links pending France Travail evidence' {
        $state = [PSCustomObject]@{ Confirmed = $false; LinkedCount = 0; Messages = @() }
        $operations = @{
            AddApplication = { param($Data) 100 }
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                if ($ModuleId -eq 'Extraction.LinkedIn') {
                    return [PSCustomObject]@{ Data = [PSCustomObject]@{ Company = 'LinkedInCo'; JobTitle = 'Support N2'; Location = 'Paris' } }
                }
                return [PSCustomObject]@{ Data = [PSCustomObject]@{ Decision = 'ExplicitExternalMatch' } }
            }
            ConfirmYesNo = { param($Arguments) $true }
            ConfirmLinkedInContentAssociation = {
                param($ApplicationId, $AnnouncementLinkId, $LinkedInData, $LinkedInUrlFallback)
                $state.Confirmed = ($ApplicationId -eq 100 -and $AnnouncementLinkId -eq 91)
                return [PSCustomObject]@{ Success = $true }
            }.GetNewClosure()
            LinkPendingFranceTravailEvidence = {
                param($ApplicationId, $HelloworkUrl)
                $state.LinkedCount = 2
                return 2
            }.GetNewClosure()
            ShowMessage = { param($Arguments) $state.Messages += ,$Arguments }.GetNewClosure()
        }
        $result = Invoke-JatImportAssociationWorkflow -AnalysisResult ([PSCustomObject]@{}) -PendingLinkedInEvidence ([PSCustomObject]@{ Id = 91; SecondaryUrl = 'https://linkedin.com/jobs/view/123' }) -LinkedInContentCandidates @() -Record ([PSCustomObject]@{ JobTitle = 'Support N2' }) -Source 'Hellowork' -Url 'https://hellowork.com/jobs/123' -Operations $operations
        if ($result.ApplicationId -ne 100 -or -not $state.Confirmed -or $state.LinkedCount -ne 2) {
            throw 'New application association or France Travail pending-link processing did not complete.'
        }
    }

    Assert-JatImportWorkflow 'France Travail partner capture is saved without creating a second application' {
        $state = [PSCustomObject]@{ Saved = $false; Messages = @() }
        $operations = @{
            SaveFranceTravailPartnerEvidence = {
                param($Evidence, $FranceTravailUrl, $ArchivedHtmlPath, $Application)
                $state.Saved = ($Evidence.Reference -eq 'FT-1' -and $Application.Id -eq 7)
            }.GetNewClosure()
            ShowMessage = { param($Arguments) $state.Messages += ,$Arguments }.GetNewClosure()
        }
        $result = Invoke-JatImportAssociationWorkflow -IsFranceTravailPartner -FranceTravailEvidence ([PSCustomObject]@{ Reference = 'FT-1' }) -ExistingHellowork ([PSCustomObject]@{ Id = 7 }) -Record ([PSCustomObject]@{}) -Url 'https://francetravail.example/job/1' -Operations $operations
        if (-not $state.Saved -or $result.ApplicationSaved -or $result.AssociationStatus -ne 'FranceTravailLinked') {
            throw 'France Travail partner capture incorrectly created an application or was not saved.'
        }
    }

    Assert-JatImportWorkflow 'Enrichment updates the existing application instead of creating a new row' {
        $state = [PSCustomObject]@{ UpdatedId = 0; Added = $false }
        $operations = @{
            UpdateExistingApplication = { param($ApplicationId, $Data) $state.UpdatedId = $ApplicationId }.GetNewClosure()
            AddApplication = { param($Data) $state.Added = $true; 999 }.GetNewClosure()
            ShowMessage = { param($Arguments) $null }
        }
        $result = Invoke-JatImportAssociationWorkflow -EnrichmentApplicationId 23 -Record ([PSCustomObject]@{ JobTitle = 'Existing job' }) -Operations $operations
        if ($state.UpdatedId -ne 23 -or $state.Added -or $result.ApplicationId -ne 23 -or $result.AssociationStatus -ne 'Enriched') {
            throw 'Import enrichment created a duplicate row or failed to update the selected application.'
        }
    }

    Assert-JatImportWorkflow 'Temporary capture cleanup deletes only HTML files inside the capture root' {
        $captureRoot = Join-Path $tempRoot 'downloads'
        $archiveRoot = Join-Path $tempRoot 'archives'
        New-Item -ItemType Directory -Path $captureRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null

        $temporaryHtml = Join-Path $captureRoot 'temporary.htm'
        $temporaryHtmlPage = Join-Path $captureRoot 'temporary.html'
        $outsideHtml = Join-Path $tempRoot 'outside.htm'
        $archivedHtml = Join-Path $archiveRoot 'archived.htm'
        $temporaryText = Join-Path $captureRoot 'notes.txt'
        [System.IO.File]::WriteAllText($temporaryHtml, '<html>temporary</html>')
        [System.IO.File]::WriteAllText($temporaryHtmlPage, '<html>temporary html</html>')
        [System.IO.File]::WriteAllText($outsideHtml, '<html>outside</html>')
        [System.IO.File]::WriteAllText($archivedHtml, '<html>archive</html>')
        [System.IO.File]::WriteAllText($temporaryText, 'not html')

        $removed = Remove-JatTemporaryCaptureFile -Path $temporaryHtml -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot
        $htmlRemoved = Remove-JatTemporaryCaptureFile -Path $temporaryHtmlPage -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot
        $outsideRemoved = Remove-JatTemporaryCaptureFile -Path $outsideHtml -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot
        $archiveRemoved = Remove-JatTemporaryCaptureFile -Path $archivedHtml -CaptureRoot $tempRoot -ArchiveRoot $archiveRoot
        $textRemoved = Remove-JatTemporaryCaptureFile -Path $temporaryText -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot

        if (-not $removed -or
            (Test-Path -LiteralPath $temporaryHtml) -or
            -not $htmlRemoved -or (Test-Path -LiteralPath $temporaryHtmlPage) -or
            $outsideRemoved -or -not (Test-Path -LiteralPath $outsideHtml) -or
            $archiveRemoved -or -not (Test-Path -LiteralPath $archivedHtml) -or
            $textRemoved -or -not (Test-Path -LiteralPath $temporaryText)) {
            throw 'Temporary capture cleanup deleted a protected file or failed to remove a dedicated HTML capture.'
        }
    }

    Assert-JatImportWorkflow 'Text preview extraction is delegated to Core operations' {
        $operations = @{
            GetCompanyFromText = { param($Text) 'Example Ltd' }
            GetJobTitleFromText = { param($Text) 'Systems Administrator' }
            GetSourceFromUrl = { param($Url) 'LinkedIn' }
        }
        $preview = New-JatImportTextPreview -Text '  Systems Administrator at Example Ltd  ' -Url 'https://www.linkedin.com/jobs/view/123' -Operations $operations
        $emptyPreview = New-JatImportTextPreview -Text '   ' -Operations $operations
        if ($preview.Company -ne 'Example Ltd' -or
            $preview.JobTitle -ne 'Systems Administrator' -or
            $preview.Source -ne 'LinkedIn' -or
            $null -ne $emptyPreview) {
            throw 'Text preview extraction did not preserve the normalized preview contract.'
        }
    }

    Assert-JatImportWorkflow 'Saved HTML file preview uses Core metadata and extraction operations' {
        $previewPath = Join-Path $tempRoot 'preview-capture.html'
        [System.IO.File]::WriteAllText($previewPath, '<html>captured page</html>')
        $operations = @{
            RepairMojibake = { param($Text) $Text }
            GetSingleFileMetadata = { param($Html) [PSCustomObject]@{ Url = 'https://careers.example.com/jobs/123' } }
            GetCanonicalUrlFromHtml = { param($Html) 'https://canonical.example.com/job' }
            GetSourceFromUrl = { param($Url) 'Company website' }
            GetJobPostingFromHtml = {
                param($Html, $Url, $Source)
                [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Systems Administrator'; Source = $Source; Url = $Url }
            }
        }
        $preview = New-JatImportFilePreview -FilePath $previewPath -Operations $operations
        if ($preview.Data.Company -ne 'Example Ltd' -or
            $preview.Data.JobTitle -ne 'Systems Administrator' -or
            $preview.Url -ne 'https://careers.example.com/jobs/123' -or
            $preview.Source -ne 'Company website' -or
            $preview.Content -ne '<html>captured page</html>') {
            throw 'Saved HTML preview did not use SingleFile metadata and Core extraction operations.'
        }
    }

    Assert-JatImportWorkflow 'URL preview validates HTTP and delegates fetching and extraction' {
        $state = [PSCustomObject]@{ FetchUrl = ''; Timeout = 0; Headers = $null }
        $operations = @{
            FetchUrl = {
                param($Url, $TimeoutSec, $Headers)
                $state.FetchUrl = $Url
                $state.Timeout = $TimeoutSec
                $state.Headers = $Headers
                '<html>job posting</html>'
            }.GetNewClosure()
            GetSourceFromUrl = { param($Url) 'Company website' }
            GetJobPostingFromHtml = {
                param($Html, $Url, $Source)
                [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Systems Administrator'; Source = $Source }
            }
        }
        $preview = Invoke-JatImportUrlPreview -Url 'https://careers.example.com/jobs/123' -Operations $operations
        if ($preview.Data.Company -ne 'Example Ltd' -or
            $preview.Html -ne '<html>job posting</html>' -or
            $state.FetchUrl -ne 'https://careers.example.com/jobs/123' -or
            $state.Timeout -ne 25 -or
            $state.Headers['User-Agent'] -notmatch 'Chrome') {
            throw 'URL preview did not use the bounded HTTP fetch operation and extraction callbacks.'
        }

        $rejected = $false
        try {
            Invoke-JatImportUrlPreview -Url 'file:///C:/private.html' -Operations $operations | Out-Null
        }
        catch {
            $rejected = $true
        }
        if (-not $rejected) {
            throw 'A non-HTTP URL was accepted by the import preview.'
        }
    }

    Assert-JatImportWorkflow 'Save workflow keeps import dialog open when extraction warning is declined' {
        $state = [PSCustomObject]@{ DialogResult = 'NotClosed'; PartnerResolutionCalled = $false }
        $operations = @{
            UI = @{
                ConfirmYesNo = { param($Arguments) $false }
                CloseDialog = { param($DialogResult) $state.DialogResult = $DialogResult }.GetNewClosure()
            }
            PartnerEvidence = @{
                GetExternalLinkedInContentCandidateInputs = { $state.PartnerResolutionCalled = $true }.GetNewClosure()
            }
        }
        $prepared = [PSCustomObject]@{
            ExtractionWarning = 'Job title could not be extracted.'
            JobTitle = ''
            Source = 'Company website'
            Url = 'https://careers.example.com/jobs/123'
            LinkedInUrl = ''
            Extension = '.html'
            Raw = '<html>capture</html>'
            HtmlFilePath = 'capture.html'
        }
        $record = [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = '' }
        $result = Invoke-JatImportSaveWorkflow -PreparedImport $prepared -Record $record -SelectedTabIndex 2 -ProjectRoot $sourceRoot -CaptureRoot $tempRoot -ArchiveRoot $archiveRoot -Operations $operations
        if ($result.Status -ne 'WarningDeclined' -or
            $state.DialogResult -ne 'NotClosed' -or
            $state.PartnerResolutionCalled) {
            throw 'Declining an extraction warning should keep the dialog open and stop before partner resolution.'
        }
    }

    Assert-JatImportWorkflow 'Save workflow confirms extraction warning then resolves partners and completes import' {
        $captureRoot = Join-Path $tempRoot 'save-workflow-downloads'
        $archiveRoot = Join-Path $tempRoot 'save-workflow-archives'
        New-Item -ItemType Directory -Path $captureRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        $capturePath = Join-Path $captureRoot 'confirmed.html'
        [System.IO.File]::WriteAllText($capturePath, '<html>confirmed</html>')
        $archivePath = Join-Path (Join-Path $archiveRoot 'company') 'confirmed.html'
        $state = [PSCustomObject]@{ WarningPrompted = $false; Added = $false; DialogResult = $null }
        $operations = @{
            PartnerEvidence = @{}
            DuplicateAssessment = @{
                FindApplicationDuplicate = { param($Data) $null }
                FindPotentialApplicationDuplicate = { param($Data) $null }
            }
            Archive = @{
                GetArchivePath = {
                    param($Source, $Company, $FileName)
                    New-Item -ItemType Directory -Path (Split-Path -Parent $archivePath) -Force | Out-Null
                    $archivePath
                }.GetNewClosure()
            }
            AnalysisContext = @{}
            Analysis = @{}
            Association = @{
                AddApplication = { param($Data) $state.Added = $true; 18 }.GetNewClosure()
                ShowMessage = { param($Arguments) $null }
            }
            UI = @{
                ConfirmYesNo = { param($Arguments) $state.WarningPrompted = $true; $true }.GetNewClosure()
                ShowMessage = { param($Arguments) $null }
                CloseDialog = { param($DialogResult) $state.DialogResult = $DialogResult }.GetNewClosure()
            }
        }
        $prepared = [PSCustomObject]@{
            ExtractionWarning = 'The published date could not be extracted.'
            JobTitle = 'Systems Administrator'
            Source = 'Employer website'
            Url = ''
            LinkedInUrl = ''
            Extension = '.html'
            Raw = '<html>confirmed</html>'
            HtmlFilePath = $capturePath
        }
        $record = [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Systems Administrator'; HtmlFilePath = '' }
        $result = Invoke-JatImportSaveWorkflow -PreparedImport $prepared -Record $record -SelectedTabIndex 2 -ProjectRoot $sourceRoot -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations
        if ($result.Status -ne 'Completed' -or
            -not $state.WarningPrompted -or
            -not $state.Added -or
            $state.DialogResult -ne $true -or
            $result.PartnerEvidence.IsLinkedInExternalPartner -or
            -not (Test-Path -LiteralPath $archivePath)) {
            throw 'The save workflow did not confirm the extraction warning and complete the normal import path.'
        }
    }

    Assert-JatImportWorkflow 'Import completion workflow blocks duplicate persistence and removes only temporary capture' {
        $captureRoot = Join-Path $tempRoot 'completion-downloads'
        $archiveRoot = Join-Path $tempRoot 'completion-archives'
        New-Item -ItemType Directory -Path $captureRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        $capturePath = Join-Path $captureRoot 'duplicate.html'
        [System.IO.File]::WriteAllText($capturePath, '<html>duplicate</html>')
        $state = [PSCustomObject]@{ MessageShown = $false; DialogResult = $null; AssociationCalled = $false }
        $operations = @{
            DuplicateAssessment = @{
                FindApplicationDuplicate = { param($Data) [PSCustomObject]@{ Id = 9 } }
                FindPotentialApplicationDuplicate = { param($Data) $null }
            }
            UI = @{
                ShowMessage = { param($Arguments) $state.MessageShown = $true }.GetNewClosure()
                CloseDialog = { param($DialogResult) $state.DialogResult = $DialogResult }.GetNewClosure()
            }
        }
        $prepared = [PSCustomObject]@{ Source = 'Employer website'; Url = ''; HtmlFilePath = $capturePath }
        $record = [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Job'; HtmlFilePath = '' }
        $partner = [PSCustomObject]@{
            IsFranceTravailPartner = $false
            FranceTravailEvidence = $null
            ExistingHellowork = $null
            IsLinkedInExternalPartner = $false
            LinkedInExternalEvidence = $null
            ExistingExternalApplication = $null
            PreflightAnalysisResult = $null
            PreflightContentCandidates = @()
        }
        $result = Invoke-JatImportCompletionWorkflow -PreparedImport $prepared -Record $record -PartnerEvidence $partner -SelectedTabIndex 2 -ProjectRoot $sourceRoot -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations
        if ($result.Status -ne 'Duplicate' -or
            -not $state.MessageShown -or
            $state.DialogResult -ne $false -or
            (Test-Path -LiteralPath $capturePath)) {
            throw 'Duplicate import was not blocked before archive or persistence, or its temporary capture was not cleaned.'
        }
    }

    Assert-JatImportWorkflow 'Import completion workflow preserves source when potential duplicate enrichment is declined' {
        $captureRoot = Join-Path $tempRoot 'completion-decline-downloads'
        $archiveRoot = Join-Path $tempRoot 'completion-decline-archives'
        New-Item -ItemType Directory -Path $captureRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        $capturePath = Join-Path $captureRoot 'declined.html'
        [System.IO.File]::WriteAllText($capturePath, '<html>declined</html>')
        $state = [PSCustomObject]@{ DialogResult = $null; ArchiveResolverCalled = $false }
        $operations = @{
            DuplicateAssessment = @{
                FindApplicationDuplicate = { param($Data) $null }
                FindPotentialApplicationDuplicate = { param($Data) [PSCustomObject]@{ Id = 12; HtmlFilePath = 'existing.html' } }
            }
            UI = @{
                ConfirmYesNo = { param($Arguments) $false }
                CloseDialog = { param($DialogResult) $state.DialogResult = $DialogResult }.GetNewClosure()
            }
        }
        $prepared = [PSCustomObject]@{ Source = 'Employer website'; Url = ''; HtmlFilePath = $capturePath }
        $record = [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Job'; HtmlFilePath = '' }
        $partner = [PSCustomObject]@{ IsFranceTravailPartner = $false; IsLinkedInExternalPartner = $false }
        $result = Invoke-JatImportCompletionWorkflow -PreparedImport $prepared -Record $record -PartnerEvidence $partner -SelectedTabIndex 2 -ProjectRoot $sourceRoot -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations
        if ($result.Status -ne 'Cancelled' -or
            $state.DialogResult -ne $false -or
            -not (Test-Path -LiteralPath $capturePath)) {
            throw 'Declining enrichment should leave the source capture untouched and close the import dialog.'
        }
    }

    Assert-JatImportWorkflow 'Import completion workflow archives and persists only after duplicate checks' {
        $captureRoot = Join-Path $tempRoot 'completion-save-downloads'
        $archiveRoot = Join-Path $tempRoot 'completion-save-archives'
        New-Item -ItemType Directory -Path $captureRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        $capturePath = Join-Path $captureRoot 'save.html'
        [System.IO.File]::WriteAllText($capturePath, '<html>save</html>')
        $archivePath = Join-Path $archiveRoot 'company' 'save.html'
        $state = [PSCustomObject]@{ Added = $false; DialogResult = $null }
        $operations = @{
            DuplicateAssessment = @{
                FindApplicationDuplicate = { param($Data) $null }
                FindPotentialApplicationDuplicate = { param($Data) $null }
            }
            Archive = @{
                GetArchivePath = {
                    param($Source, $Company, $FileName)
                    $directory = Split-Path -Parent $archivePath
                    New-Item -ItemType Directory -Path $directory -Force | Out-Null
                    $archivePath
                }.GetNewClosure()
            }
            Association = @{
                AddApplication = { param($Data) $state.Added = $true; 17 }.GetNewClosure()
                ShowMessage = { param($Arguments) $null }
            }
            UI = @{
                ShowMessage = { param($Arguments) $null }
                ConfirmYesNo = { param($Arguments) $true }
                CloseDialog = { param($DialogResult) $state.DialogResult = $DialogResult }.GetNewClosure()
            }
        }
        $prepared = [PSCustomObject]@{ Source = 'Employer website'; Url = ''; HtmlFilePath = $capturePath }
        $record = [PSCustomObject]@{ Company = 'Example Ltd'; JobTitle = 'Job'; HtmlFilePath = '' }
        $partner = [PSCustomObject]@{
            IsFranceTravailPartner = $false
            FranceTravailEvidence = $null
            ExistingHellowork = $null
            IsLinkedInExternalPartner = $false
            LinkedInExternalEvidence = $null
            ExistingExternalApplication = $null
            PreflightAnalysisResult = $null
            PreflightContentCandidates = @()
        }
        $result = Invoke-JatImportCompletionWorkflow -PreparedImport $prepared -Record $record -PartnerEvidence $partner -SelectedTabIndex 2 -ProjectRoot $sourceRoot -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations
        if ($result.Status -ne 'Completed' -or
            -not $state.Added -or
            $state.DialogResult -ne $true -or
            -not (Test-Path -LiteralPath $archivePath) -or
            (Test-Path -LiteralPath $capturePath) -or
            $result.Record.HtmlFilePath -ne $archivePath) {
            throw 'Import completion did not archive the capture before creating the application and closing the dialog.'
        }
    }

    Assert-JatImportWorkflow 'Invalid non-HTTP URL is rejected' {
        $thrown = $false
        try {
            Invoke-JatImportPreparation -SelectedTabIndex 1 -FormData @{
                PasteText = 'Some job announcement'
                PasteUrl = 'file:///C:/private/job.html'
            } -Operations $operations
        }
        catch {
            $thrown = $true
        }
        if (-not $thrown) { throw 'A file URL was accepted as an original job posting URL.' }
    }

    Assert-JatImportWorkflow 'URL import requires an analyzed preview' {
        $thrown = $false
        try {
            Invoke-JatImportPreparation -SelectedTabIndex 0 -FormData @{} -Operations $operations
        }
        catch {
            $thrown = $true
        }
        if (-not $thrown) { throw 'URL import continued without analyzed data.' }
    }
}
finally {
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
