Set-StrictMode -Version Latest

function Invoke-JatImportOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Operations,
        [Parameter(Mandatory)][string]$Name,
        [Parameter()][hashtable]$Arguments = @{}
    )

    $operation = $Operations[$Name]
    if ($operation -isnot [scriptblock]) {
        throw "Import preparation operation '$Name' is not available."
    }

    return & $operation @Arguments
}

function ConvertTo-JatImportHttpUrl {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Url,
        [Parameter(Mandatory)][string]$FieldLabel
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return ''
    }

    $uri = $null
    if (-not [uri]::TryCreate($Url.Trim(), [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -notin @('http', 'https')) {
        throw "$FieldLabel must be a valid HTTP or HTTPS address."
    }

    return $uri.AbsoluteUri
}

function Add-JatImportCaptureMetadata {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Html,
        [AllowNull()][string]$Source,
        [AllowNull()][string]$Url
    )

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return [string]$Html
    }

    $isLinkedIn = (
        $Source -eq 'LinkedIn' -or
        $Url -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
    )
    $isIntervieweb = (
        $Url -match '(?i)^https?://[a-z0-9-]+\.intervieweb\.it/'
    )

    $metadataToAdd = ''

    if ($isLinkedIn) {
        if ($Html -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-capture-source["'']') {
            $metadataToAdd += '<meta name="jat-capture-source" content="linkedin">' + [Environment]::NewLine
        }
        if ($Html -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-extraction-hint["'']') {
            $metadataToAdd += '<meta name="jat-extraction-hint" content="linkedin">' + [Environment]::NewLine
        }
    }

    if ($isIntervieweb) {
        if ($Html -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-association-hint["'']') {
            $metadataToAdd += '<meta name="jat-association-hint" content="external-source">' + [Environment]::NewLine
        }
        if ($Html -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-partner-source["'']') {
            $metadataToAdd += '<meta name="jat-partner-source" content="intervieweb">' + [Environment]::NewLine
        }
    }

    if (-not $metadataToAdd) {
        return $Html
    }

    if ($Html -match '(?i)</head\s*>') {
        return [regex]::Replace(
            $Html,
            '(?i)</head\s*>',
            [System.Text.RegularExpressions.MatchEvaluator]{
                param($match)
                $metadataToAdd + $match.Value
            },
            1
        )
    }

    return $metadataToAdd + $Html
}

function New-JatImportApplicationRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$PreparedImport,
        [Parameter(Mandatory)][string]$CandidateDate
    )

    return [PSCustomObject]@{
        Company = [string]$PreparedImport.Company
        JobTitle = [string]$PreparedImport.JobTitle
        Location = [string]$PreparedImport.Location
        Reference = [string]$PreparedImport.Reference
        PublishedDate = [string]$PreparedImport.PublishedDate
        CandidateDate = $CandidateDate
        Source = [string]$PreparedImport.Source
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = [string]$PreparedImport.Method
        HtmlFilePath = ''
        ApplyUrl = [string]$PreparedImport.ApplyUrl
        LinkedInUrl = [string]$PreparedImport.LinkedInUrl
        Republished = [bool]$PreparedImport.Republished
        Clic_postuler = [bool]$PreparedImport.Clic_postuler
    }
}

function Get-JatImportDuplicateAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Record,
        [Parameter()][switch]$IsFranceTravailPartner,
        [Parameter()][switch]$IsLinkedInExternalPartner,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    if ($IsFranceTravailPartner -or $IsLinkedInExternalPartner) {
        return [PSCustomObject]@{
            Duplicate = $null
            PotentialDuplicate = $null
            Skipped = $true
        }
    }

    $duplicate = Invoke-JatImportOperation -Operations $Operations -Name 'FindApplicationDuplicate' -Arguments @{ Data = $Record }
    if ($null -ne $duplicate) {
        return [PSCustomObject]@{
            Duplicate = $duplicate
            PotentialDuplicate = $null
            Skipped = $false
        }
    }

    $potentialDuplicate = Invoke-JatImportOperation -Operations $Operations -Name 'FindPotentialApplicationDuplicate' -Arguments @{ Data = $Record }
    return [PSCustomObject]@{
        Duplicate = $null
        PotentialDuplicate = $potentialDuplicate
        Skipped = $false
    }
}

function Save-JatImportCaptureArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange(0, 2)][int]$SelectedTabIndex,
        [Parameter()][AllowEmptyString()][string]$Source = '',
        [Parameter()][AllowEmptyString()][string]$Company = '',
        [Parameter()][AllowEmptyString()][string]$HtmlContent = '',
        [Parameter()][AllowEmptyString()][string]$HtmlFilePath = '',
        [Parameter()][switch]$IsEnrichment,
        [Parameter()][AllowEmptyString()][string]$ExistingArchivePath = '',
        [Parameter(Mandatory)][scriptblock]$GetArchivePath
    )

    if ($SelectedTabIndex -eq 0 -and -not [string]::IsNullOrWhiteSpace($HtmlContent)) {
        $storedName = '{0}.html' -f ([guid]::NewGuid().ToString('N'))
        $archivePath = & $GetArchivePath -Source $Source -Company $Company -FileName $storedName
        [System.IO.File]::WriteAllText(
            [string]$archivePath,
            $HtmlContent,
            [System.Text.UTF8Encoding]::new($false)
        )
        return [string]$archivePath
    }

    if ($SelectedTabIndex -ne 2 -or
        [string]::IsNullOrWhiteSpace($HtmlFilePath) -or
        -not (Test-Path -LiteralPath $HtmlFilePath -PathType Leaf)) {
        return ''
    }

    $sourcePath = [System.IO.Path]::GetFullPath($HtmlFilePath)

    if ($IsEnrichment) {
        if (-not [string]::IsNullOrWhiteSpace($ExistingArchivePath) -and
            [string]::Equals(
                $sourcePath,
                [System.IO.Path]::GetFullPath($ExistingArchivePath),
                [StringComparison]::OrdinalIgnoreCase
            )) {
            return $sourcePath
        }

        $extension = [System.IO.Path]::GetExtension($sourcePath)
        $storedName = '{0}{1}' -f ([guid]::NewGuid().ToString('N')), $extension
        $archivePath = & $GetArchivePath -Source $Source -Company $Company -FileName $storedName
        Copy-Item -LiteralPath $sourcePath -Destination ([string]$archivePath) -ErrorAction Stop
        return [string]$archivePath
    }

    $archivePath = & $GetArchivePath -Source $Source -Company $Company -FileName ([System.IO.Path]::GetFileName($sourcePath))
    $archivePath = [System.IO.Path]::GetFullPath([string]$archivePath)

    if ([string]::Equals($sourcePath, $archivePath, [StringComparison]::OrdinalIgnoreCase)) {
        return $archivePath
    }

    if (Test-Path -LiteralPath $archivePath -PathType Leaf) {
        $sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash
        $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash

        if ($sourceHash -ne $archiveHash) {
            throw "An archive file with the same name already exists but has different content: $archivePath. The source file was not moved. Rename or archive the existing file manually, then retry."
        }

        Remove-Item -LiteralPath $sourcePath -Force -ErrorAction Stop
        return $archivePath
    }

    [System.IO.File]::Move($sourcePath, $archivePath)
    return $archivePath
}

function Invoke-JatImportPreparation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange(0, 2)][int]$SelectedTabIndex,
        [Parameter(Mandatory)][hashtable]$FormData,
        [Parameter()][AllowNull()][object]$ImportedData,
        [Parameter()][AllowNull()][string]$ImportedUrl,
        [Parameter()][AllowNull()][string]$ImportedHtml,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $url = ''
    $source = ''
    $method = ''
    $company = ''
    $title = ''
    $location = ''
    $reference = ''
    $publishedDate = ''
    $applyUrl = ''
    $linkedInUrl = ''
    $republished = $false
    $clicPostuler = $false
    $extractionWarning = ''
    $description = ''
    $htmlFilePath = ''
    $jatHtml = ''
    $raw = ''
    $extension = ''

    if ($SelectedTabIndex -eq 0) {
        if ($null -eq $ImportedData) {
            throw 'Click Analyze before continuing.'
        }

        $company = [string]$ImportedData.Company
        $title = [string]$ImportedData.JobTitle
        $location = [string]$ImportedData.Location
        $reference = [string]$ImportedData.Reference
        $publishedDate = [string]$ImportedData.PublishedDate
        $applyUrl = [string]$ImportedData.ApplyUrl
        $linkedInUrl = [string]$ImportedData.LinkedInUrl
        $republished = [bool]$ImportedData.Republished
        $clicPostuler = [bool]$ImportedData.Clic_postuler
        $extractionWarning = [string]$ImportedData.ExtractionWarning
        $url = [string]$ImportedUrl
        $source = [string]$ImportedData.Source
        $description = [string]$ImportedHtml
        $jatHtml = [string]$ImportedHtml
        $method = 'URL'
    }
    elseif ($SelectedTabIndex -eq 1) {
        $description = [string]$FormData.PasteText
        $description = $description.Trim()
        if ([string]::IsNullOrWhiteSpace($description)) {
            throw 'Paste the job posting text before continuing.'
        }

        $title = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetJobTitleFromText' -Arguments @{ Text = $description })
        $company = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCompanyFromText' -Arguments @{ Text = $description })
        $url = ConvertTo-JatImportHttpUrl -Url ([string]$FormData.PasteUrl) -FieldLabel 'The original URL'
        if ($url) {
            $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $url })
        }
        $method = 'Copy/paste'
    }
    else {
        $selectedPath = [string]$FormData.FilePath
        if (-not (Test-Path -LiteralPath $selectedPath -PathType Leaf)) {
            throw 'Select an HTML or TXT file.'
        }

        $raw = [System.IO.File]::ReadAllText($selectedPath, [System.Text.Encoding]::UTF8)
        $raw = [string](Invoke-JatImportOperation -Operations $Operations -Name 'RepairMojibake' -Arguments @{ Text = $raw })
        $extension = [System.IO.Path]::GetExtension($selectedPath).ToLowerInvariant()

        if ($extension -in @('.html', '.htm')) {
            $htmlFilePath = $selectedPath
            $jatHtml = $raw

            $singleFileMetadata = Invoke-JatImportOperation -Operations $Operations -Name 'GetSingleFileMetadata' -Arguments @{ Html = $raw }
            $url = [string]$singleFileMetadata.Url

            if (-not $url) {
                $url = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCanonicalUrlFromHtml' -Arguments @{ Html = $raw })
            }
            if (-not $url -and -not [string]::IsNullOrWhiteSpace([string]$FormData.FileUrl)) {
                $url = ConvertTo-JatImportHttpUrl -Url ([string]$FormData.FileUrl) -FieldLabel 'The original URL'
            }

            if ($singleFileMetadata.Url) {
                $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = [string]$singleFileMetadata.Url })
            }
            elseif ($url) {
                $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $url })
            }

            $job = Invoke-JatImportOperation -Operations $Operations -Name 'GetJobPostingFromHtml' -Arguments @{
                Html = $raw
                Url = $url
                Source = $source
            }

            $description = $raw
            $company = [string]$job.Company
            $title = [string]$job.JobTitle
            $location = [string]$job.Location
            $reference = [string]$job.Reference
            $publishedDate = [string]$job.PublishedDate
            $applyUrl = [string]$job.ApplyUrl
            $linkedInUrl = [string]$job.LinkedInUrl
            $republished = [bool]$job.Republished
            $clicPostuler = [bool]$job.Clic_postuler
            $extractionWarning = [string]$job.ExtractionWarning
            $source = [string]$job.Source
        }
        else {
            $description = $raw
            $title = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetJobTitleFromText' -Arguments @{ Text = $raw })
            $company = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCompanyFromText' -Arguments @{ Text = $raw })

            if (-not [string]::IsNullOrWhiteSpace([string]$FormData.FileUrl)) {
                $url = ConvertTo-JatImportHttpUrl -Url ([string]$FormData.FileUrl) -FieldLabel 'The original URL'
                $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $url })
            }
        }

        $method = 'HTML capture / file'
    }

    $jatHtml = Add-JatImportCaptureMetadata -Html $jatHtml -Source $source -Url $url

    return [PSCustomObject]@{
        Company = $company
        JobTitle = $title
        Location = $location
        Reference = $reference
        PublishedDate = $publishedDate
        ApplyUrl = $applyUrl
        LinkedInUrl = $linkedInUrl
        Republished = $republished
        Clic_postuler = $clicPostuler
        ExtractionWarning = $extractionWarning
        Url = $url
        Source = $source
        Method = $method
        Description = $description
        HtmlFilePath = $htmlFilePath
        JatHtml = $jatHtml
        Raw = $raw
        Extension = $extension
    }
}

function Invoke-JatImportAnalysis {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter()][AllowEmptyString()][string]$SourcePath = '',
        [Parameter()][AllowEmptyString()][string]$SourceUrl = '',
        [Parameter()][AllowEmptyString()][string]$ExternalHtml = '',
        [Parameter()][AllowEmptyString()][string]$ExternalSourcePath = '',
        [Parameter()][AllowEmptyString()][string]$ExternalSourceUrl = '',
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][object]$Record,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return [PSCustomObject]@{
            AnalysisResult = $null
            Record = $Record
        }
    }

    $analysisJobPath = Join-Path $ProjectRoot 'Core/AnalysisJob.psm1'
    if (-not (Test-Path -LiteralPath $analysisJobPath -PathType Leaf)) {
        Write-Warning "[JAT Analysis] AnalysisJob.psm1 not found: $analysisJobPath"
        return [PSCustomObject]@{
            AnalysisResult = $null
            Record = $Record
        }
    }

    try {
        $analysisParameters = @{
            Html = $Html
            SourcePath = $SourcePath
            SourceUrl = $SourceUrl
            ProjectRoot = $ProjectRoot
        }

        if (-not [string]::IsNullOrWhiteSpace($ExternalHtml)) {
            $analysisParameters.ExternalHtml = $ExternalHtml
            $analysisParameters.ExternalSourcePath = $ExternalSourcePath
            $analysisParameters.ExternalSourceUrl = $ExternalSourceUrl
        }

        Write-Host "[JAT DEBUG] Invoke-JatAnalysisJob called at $(Get-Date -Format 'HH:mm:ss')"
        Write-Host "[JAT DEBUG] Current source URL: $SourceUrl"
        Write-Host "[JAT DEBUG] Secondary capture available: $(-not [string]::IsNullOrWhiteSpace($ExternalHtml))"

        Write-Host "[JAT DEBUG] Analysis operation registry type: $($Operations.GetType().FullName); entries: $($Operations.Count)"
        $analysisResult = Invoke-JatImportOperation -Operations $Operations -Name 'InvokeEngineAnalysis' -Arguments @{ Parameters = $analysisParameters }

        Write-Host "[JAT DEBUG] Analysis operation registry after Engine: $($Operations.GetType().FullName); entries: $($Operations.Count)"
        Write-Host "`n[JAT DEBUG] External association decision:" -ForegroundColor Cyan
        $externalAssociationResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Association.ExternalSource'
        }
        if ($null -ne $externalAssociationResult) {
            $externalAssociationResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }
        else {
            Write-Host 'No external association result.'
        }

        $linkedinResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Extraction.LinkedIn'
        }
        $externalAssociationResult = Invoke-JatImportOperation -Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Association.ExternalSource'
        }

        Write-Host "`n[JAT DEBUG] Complete LinkedIn data:" -ForegroundColor Cyan
        if ($null -ne $linkedinResult) {
            $linkedinResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }
        else {
            Write-Host 'No LinkedIn extraction result.'
        }

        Write-Host "`n[JAT DEBUG] External association data:" -ForegroundColor Cyan
        if ($null -ne $externalAssociationResult) {
            $externalAssociationResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }
        else {
            Write-Host 'No external association result.'
        }

        Write-Host '[JAT DEBUG] Analysis result:'
        $analysisResult | Format-List * | Out-String | Write-Host

        Write-Host "`n[JAT DEBUG] Full error details:" -ForegroundColor Yellow
        if ($null -ne $analysisResult.Error) {
            $analysisResult.Error | Format-List * -Force | Out-String | Write-Host
            Write-Host '[JAT DEBUG] Error type:'
            Write-Host $analysisResult.Error.GetType().FullName

            if ($analysisResult.Error.Exception) {
                Write-Host '[JAT DEBUG] Exception details:'
                $analysisResult.Error.Exception | Format-List * -Force | Out-String | Write-Host
            }
        }
        else {
            Write-Host 'No error object returned.'
        }

        Write-Host "`n[JAT DEBUG] Full diagnostics:" -ForegroundColor Yellow
        foreach ($diagnostic in $analysisResult.Diagnostics) {
            Write-Host $diagnostic
        }
        Write-Host '[JAT DEBUG] Module results:'
        $analysisResult.Results | Format-List * | Out-String | Write-Host

        foreach ($diagnostic in $analysisResult.Diagnostics) {
            Write-Verbose "[JAT Analysis] $diagnostic"
        }

        if (-not $analysisResult.Success) {
            Write-Warning "[JAT Analysis] Modular analysis was unsuccessful: $($analysisResult.Error)"
        }
        if ($analysisResult.RequiresLegacyFallback) {
            Write-Verbose '[JAT Analysis] Legacy extraction remains authoritative.'
        }

        if (-not $analysisResult.RequiresLegacyFallback) {
            try {
                $mergeResult = Invoke-JatImportOperation -Operations $Operations -Name 'InvokeRecordMerge' -Arguments @{
                    Record = $Record
                    AnalysisResult = $analysisResult
                }

                if ($null -ne $mergeResult -and $null -ne $mergeResult.Record) {
                    $Record = $mergeResult.Record

                    if ($mergeResult.Applied) {
                        Write-Host '[JAT MERGE] Modular data applied.' -ForegroundColor Green
                        Write-Host "[JAT MERGE] Updated fields: $($mergeResult.UpdatedFields -join ', ')"
                    }
                    else {
                        Write-Host '[JAT MERGE] No modular data applied.'
                    }

                    if ($mergeResult.IgnoredFields.Count -gt 0) {
                        Write-Host "[JAT MERGE] Ignored fields: $($mergeResult.IgnoredFields -join ', ')"
                    }

                    foreach ($diagnostic in $mergeResult.Diagnostics) {
                        Write-Verbose "[JAT MERGE] $diagnostic"
                    }
                }
            }
            catch {
                Write-Warning "[JAT MERGE] Merge failed. Legacy record remains authoritative. $($_.Exception.Message)"
            }
        }

        return [PSCustomObject]@{
            AnalysisResult = $analysisResult
            Record = $Record
        }
    }
    catch {
        Write-Warning "[JAT Analysis] Parallel analysis failed. Legacy import will continue. $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        return [PSCustomObject]@{
            AnalysisResult = $null
            Record = $Record
        }
    }
}

function Resolve-JatImportAnalysisContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Source,
        [Parameter()][AllowEmptyString()][string]$SourceUrl = '',
        [Parameter()][AllowEmptyString()][string]$Html = '',
        [Parameter()][switch]$IsFranceTravailPartner,
        [Parameter()][switch]$IsLinkedInExternalPartner,
        [Parameter()][AllowNull()][object]$ExistingExternalApplication,
        [Parameter()][AllowNull()][object]$LinkedInExternalEvidence,
        [Parameter()][AllowNull()][object]$PendingLinkedInEvidence,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $analysisExternalHtml = ''
    $analysisExternalPath = ''
    $analysisExternalUrl = ''
    $linkedInContentCandidates = @()
    $isCurrentLinkedIn = (
        $Source -eq 'LinkedIn' -or
        $SourceUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
    )

    if (
        $isCurrentLinkedIn -and
        $IsLinkedInExternalPartner -and
        $null -ne $ExistingExternalApplication
    ) {
        $analysisExternalPath = [string]$ExistingExternalApplication.HtmlFilePath
        $analysisExternalUrl = [string]$LinkedInExternalEvidence.PartnerUrl

        if (
            -not [string]::IsNullOrWhiteSpace($analysisExternalPath) -and
            (Test-Path -LiteralPath $analysisExternalPath -PathType Leaf)
        ) {
            $analysisExternalHtml = [System.IO.File]::ReadAllText($analysisExternalPath, [System.Text.Encoding]::UTF8)
            Write-Host '[JAT DEBUG] Existing external archive found.'
            Write-Host "[JAT DEBUG] External source URL: $analysisExternalUrl"
        }
    }
    elseif (
        -not $isCurrentLinkedIn -and
        -not $IsFranceTravailPartner -and
        -not [string]::IsNullOrWhiteSpace($SourceUrl)
    ) {
        $currentUrlKey = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetNormalizedAnnouncementUrlKey' -Arguments @{ Url = $SourceUrl })
        if (-not [string]::IsNullOrWhiteSpace($currentUrlKey)) {
            $pendingLinkedIn = @(
                Invoke-JatImportOperation -Operations $Operations -Name 'FindPendingLinkedInEvidence' -Arguments @{ PartnerUrlKey = $currentUrlKey }
            )

            if ($pendingLinkedIn.Count -eq 1) {
                $PendingLinkedInEvidence = $pendingLinkedIn[0]
                $pendingEvidencePath = [string]$pendingLinkedIn[0].EvidenceHtmlPath

                if (
                    -not [string]::IsNullOrWhiteSpace($pendingEvidencePath) -and
                    (Test-Path -LiteralPath $pendingEvidencePath -PathType Leaf)
                ) {
                    $analysisExternalHtml = [System.IO.File]::ReadAllText($pendingEvidencePath, [System.Text.Encoding]::UTF8)
                    $analysisExternalPath = $pendingEvidencePath
                    $analysisExternalUrl = [string]$pendingLinkedIn[0].SecondaryUrl
                    Write-Host '[JAT DEBUG] Pending LinkedIn archive found.'
                    Write-Host "[JAT DEBUG] LinkedIn source URL: $analysisExternalUrl"
                }
                else {
                    Write-Warning "[JAT Analysis] Pending LinkedIn archive was not found: $pendingEvidencePath"
                }
            }
        }
    }

    if (
        $isCurrentLinkedIn -and
        [string]::IsNullOrWhiteSpace($analysisExternalHtml) -and
        -not [string]::IsNullOrWhiteSpace($Html)
    ) {
        try {
            $linkedInContentCandidates = @(
                Invoke-JatImportOperation -Operations $Operations -Name 'FindExternalLinkedInContentCandidates' -Arguments @{ LinkedInHtml = $Html }
            )

            if ($linkedInContentCandidates.Count -gt 0) {
                Write-Host ("[JAT DEBUG] External application content candidates found: {0}" -f $linkedInContentCandidates.Count)

                foreach ($candidate in $linkedInContentCandidates) {
                    Write-Host (
                        "  Application ID: {0} | Company: {1} | Job title: {2} | Common passages: {3}" -f
                        $candidate.ApplicationId,
                        $candidate.Company,
                        $candidate.JobTitle,
                        @($candidate.CommonPassages).Count
                    )
                }

                if ($linkedInContentCandidates.Count -eq 1) {
                    $candidate = $linkedInContentCandidates[0]
                    $candidatePath = [string]$candidate.HtmlFilePath

                    if (
                        -not [string]::IsNullOrWhiteSpace($candidatePath) -and
                        (Test-Path -LiteralPath $candidatePath -PathType Leaf)
                    ) {
                        $analysisExternalHtml = [System.IO.File]::ReadAllText($candidatePath, [System.Text.Encoding]::UTF8)
                        $analysisExternalPath = $candidatePath

                        $externalMetadata = Invoke-JatImportOperation -Operations $Operations -Name 'GetSingleFileMetadata' -Arguments @{ Html = $analysisExternalHtml }
                        $analysisExternalUrl = [string]$externalMetadata.Url

                        if ([string]::IsNullOrWhiteSpace($analysisExternalUrl)) {
                            $analysisExternalUrl = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCanonicalUrlFromHtml' -Arguments @{ Html = $analysisExternalHtml })
                        }
                        if ([string]::IsNullOrWhiteSpace($analysisExternalUrl)) {
                            $analysisExternalUrl = [string]$candidate.ApplyUrl
                        }

                        Write-Host ("[JAT DEBUG] Unique external content candidate loaded. Application ID: {0}" -f $candidate.ApplicationId)
                    }
                    else {
                        Write-Warning "[JAT Analysis] External application archive not found: $candidatePath"
                    }
                }
                else {
                    Write-Warning '[JAT Analysis] Multiple external content candidates found. No secondary capture loaded.'
                }
            }
        }
        catch {
            Write-Warning "[JAT Analysis] External content comparison failed: $($_.Exception.Message)"
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($analysisExternalHtml)) {
        $analysisExternalHtml = Add-JatImportCaptureMetadata -Html $analysisExternalHtml -Source '' -Url $analysisExternalUrl
    }

    return [PSCustomObject]@{
        IsCurrentLinkedIn = $isCurrentLinkedIn
        AnalysisExternalHtml = $analysisExternalHtml
        AnalysisExternalPath = $analysisExternalPath
        AnalysisExternalUrl = $analysisExternalUrl
        LinkedInContentCandidates = @($linkedInContentCandidates)
        PendingLinkedInEvidence = $PendingLinkedInEvidence
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatImportPreparation',
    'New-JatImportApplicationRecord',
    'Get-JatImportDuplicateAssessment',
    'Resolve-JatImportAnalysisContext',
    'Invoke-JatImportAnalysis',
    'Save-JatImportCaptureArchive',
    'Add-JatImportCaptureMetadata',
    'ConvertTo-JatImportHttpUrl'
)
