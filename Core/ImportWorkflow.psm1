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

function Get-JatImportRuleValue {
    [CmdletBinding()]
    param(
        [Parameter()][AllowNull()][object]$Rule,
        [Parameter(Mandatory)][string[]]$Names
    )

    if ($null -eq $Rule) { return $null }
    foreach ($name in $Names) {
        if ($Rule -is [System.Collections.IDictionary]) {
            if ($Rule.Contains($name)) { return $Rule[$name] }
        }else {
            $property = $Rule.PSObject.Properties[$name]
            if ($null -ne $property) { return $property.Value }
        }
    }
    return $null
}

function ConvertTo-JatImportSiteExtractionRules {
    [CmdletBinding()]
    param(
        [Parameter()][AllowNull()][object[]]$Rules,
        [Parameter(Mandatory)][string]$SourceUrl
    )

    $validRules = [System.Collections.Generic.List[object]]::new()
    $rejectedCount = 0
    $sourceUri = $null
    if (-not [uri]::TryCreate($SourceUrl, [UriKind]::Absolute, [ref]$sourceUri) -or
        $sourceUri.Scheme -notin @('http', 'https')) {
        return [PSCustomObject]@{ Rules = @(); RejectedCount = @($Rules).Count }
    }

    $sourceHost = $sourceUri.IdnHost.ToLowerInvariant()
    if ($sourceHost.StartsWith('www.')) { $sourceHost = $sourceHost.Substring(4) }
    $allowedFields = @('Company', 'JobTitle', 'Location', 'Reference', 'PublishedDate')

    foreach ($rule in @($Rules)) {
        if ($null -eq $rule) { continue }
        $fieldName = [string](Get-JatImportRuleValue -Rule $rule -Names @('FieldName', 'Field'))
        $selectorType = [string](Get-JatImportRuleValue -Rule $rule -Names @('SelectorType'))
        $domain = [string](Get-JatImportRuleValue -Rule $rule -Names @('Domain'))
        $selector = [string](Get-JatImportRuleValue -Rule $rule -Names @('Selector'))
        $priorityValue = Get-JatImportRuleValue -Rule $rule -Names @('Priority')

        $fieldName = $fieldName.Trim()
        $domain = $domain.Trim().ToLowerInvariant()
        if ($domain.StartsWith('www.')) { $domain = $domain.Substring(4) }

        $domainMatches = $domain -and (
            $sourceHost -eq $domain -or
            $sourceHost.EndsWith('.' + $domain, [System.StringComparison]::OrdinalIgnoreCase)
        )
        if ($fieldName -notin $allowedFields -or
            $selectorType -ine 'Regex' -or
            -not $domainMatches -or
            [string]::IsNullOrWhiteSpace($selector)) {
            $rejectedCount++
            continue
        }

        try {
            $null = [regex]::new($selector)
        }
        catch {
            $rejectedCount++
            continue
        }

        $priority = 0
        if ($null -ne $priorityValue) {
            $parsedPriority = 0
            if ([int]::TryParse([string]$priorityValue, [ref]$parsedPriority)) {
                $priority = $parsedPriority
            }
        }

        $validRules.Add([PSCustomObject]@{
            Domain = $domain
            FieldName = $fieldName
            SelectorType = 'Regex'
            Selector = $selector
            Priority = $priority
        })
    }

    return [PSCustomObject]@{
        Rules = @($validRules.ToArray())
        RejectedCount = $rejectedCount
    }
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

function Resolve-JatImportArchiveDestinationPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ArchiveRoot,
        [Parameter(Mandatory)][string]$SourceFolder,
        [Parameter(Mandatory)][string]$CompanyFolder,
        [Parameter(Mandatory)][string]$FileName
    )

    foreach ($segment in @($SourceFolder, $CompanyFolder, $FileName)) {
        if ([string]::IsNullOrWhiteSpace($segment) -or
            [System.IO.Path]::IsPathRooted($segment) -or
            $segment -in @('.', '..') -or
            $segment.Contains('/') -or
            $segment.Contains('\') -or
            $segment.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -ge 0) {
            throw 'Archive path segments must be non-empty, relative single names without invalid filename characters.'
        }
    }

    if ([System.IO.Path]::GetFileName($FileName) -cne $FileName) {
        throw 'Archive filename must be a single filename, not a path.'
    }

    $rootPath = [System.IO.Path]::GetFullPath($ArchiveRoot)
    $rootPrefix = $rootPath
    if (-not $rootPrefix.EndsWith([string][System.IO.Path]::DirectorySeparatorChar)) {
        $rootPrefix += [System.IO.Path]::DirectorySeparatorChar
    }

    $directoryPath = [System.IO.Path]::GetFullPath(
        [System.IO.Path]::Combine($rootPath, $SourceFolder, $CompanyFolder)
    )
    if (-not $directoryPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Resolved archive directory would escape the selected environment archive root.'
    }

    $directoryPrefix = $directoryPath
    if (-not $directoryPrefix.EndsWith([string][System.IO.Path]::DirectorySeparatorChar)) {
        $directoryPrefix += [System.IO.Path]::DirectorySeparatorChar
    }

    $destinationPath = [System.IO.Path]::GetFullPath(
        [System.IO.Path]::Combine($directoryPath, $FileName)
    )
    if (-not $destinationPath.StartsWith($directoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Resolved archive filename would escape its company archive directory.'
    }

    return $destinationPath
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

        # Reuse the existing archive, but preserve the user's selected source file.
        # Temporary Chrome captures are cleaned separately after ingress has been frozen.
        return $archivePath
    }

    [System.IO.File]::Move($sourcePath, $archivePath)
    return $archivePath
}

function New-JatImportTextPreview {
    [CmdletBinding()]
    param(
        [Parameter()][AllowEmptyString()][string]$Text = '',
        [Parameter()][AllowEmptyString()][string]$Url = '',
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $normalizedText = $Text.Trim()
    if ([string]::IsNullOrWhiteSpace($normalizedText)) {
        return $null
    }

    $source = ''
    if (-not [string]::IsNullOrWhiteSpace($Url)) {
        $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{
            Url = $Url.Trim()
        })
    }

    return [PSCustomObject]@{
        Company = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCompanyFromText' -Arguments @{ Text = $normalizedText })
        JobTitle = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetJobTitleFromText' -Arguments @{ Text = $normalizedText })
        Location = ''
        Reference = ''
        PublishedDate = ''
        Source = $source
    }
}

function New-JatImportFilePreview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter()][AllowEmptyString()][string]$FileUrl = '',
        [Parameter(Mandatory)][hashtable]$Operations
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "The selected import file does not exist: $FilePath"
    }

    $raw = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
    $content = [string](Invoke-JatImportOperation -Operations $Operations -Name 'RepairMojibake' -Arguments @{ Text = $raw })
    $extension = [System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()

    if ($extension -in @('.html', '.htm')) {
        $metadata = Invoke-JatImportOperation -Operations $Operations -Name 'GetSingleFileMetadata' -Arguments @{ Html = $content }
        $url = [string]$metadata.Url
        if ([string]::IsNullOrWhiteSpace($url)) {
            $url = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetCanonicalUrlFromHtml' -Arguments @{ Html = $content })
        }

        $source = ''
        if (-not [string]::IsNullOrWhiteSpace([string]$metadata.Url)) {
            $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = [string]$metadata.Url })
        }
        elseif (-not [string]::IsNullOrWhiteSpace($url)) {
            $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $url })
        }

        $previewData = Invoke-JatImportOperation -Operations $Operations -Name 'GetJobPostingFromHtml' -Arguments @{
            Html = $content
            Url = $url
            Source = $source
        }
    }else {
        $source = ''
        if (-not [string]::IsNullOrWhiteSpace($FileUrl)) {
            $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $FileUrl.Trim() })
        }
        $previewData = New-JatImportTextPreview -Text $content -Operations $Operations
        if ($null -ne $previewData) {
            $previewData.Source = $source
        }
        $url = $FileUrl
    }

    return [PSCustomObject]@{
        Data = $previewData
        Content = $content
        Url = $url
        Source = $source
        Extension = $extension
    }
}

function Invoke-JatImportUrlPreview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin @('http', 'https')) {
        throw 'Enter a valid HTTP or HTTPS URL.'
    }

    $html = [string](Invoke-JatImportOperation -Operations $Operations -Name 'FetchUrl' -Arguments @{
        Url = $uri.AbsoluteUri
        TimeoutSec = 25
        Headers = @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36' }
    })
    $source = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetSourceFromUrl' -Arguments @{ Url = $uri.AbsoluteUri })
    $job = Invoke-JatImportOperation -Operations $Operations -Name 'GetJobPostingFromHtml' -Arguments @{
        Html = $html
        Url = $uri.AbsoluteUri
        Source = $source
    }

    return [PSCustomObject]@{
        Data = $job
        Html = $html
        Url = $uri.AbsoluteUri
        Source = $source
    }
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
    }else {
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
        }else {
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

function ConvertTo-JatImportCityKey {
    [CmdletBinding()]
    param([AllowNull()][string]$City)

    if ([string]::IsNullOrWhiteSpace($City)) {
        return ''
    }

    $normalized = $City.Trim().ToLowerInvariant().Normalize([System.Text.NormalizationForm]::FormD)
    return [regex]::Replace($normalized, '\p{Mn}', '')
}

function Remove-JatTemporaryCaptureFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter()][AllowEmptyString()][string]$ArchiveRoot = ''
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf) -or
        -not (Test-Path -LiteralPath $CaptureRoot -PathType Container)) {
        return $false
    }

    $candidatePath = [System.IO.Path]::GetFullPath($Path)
    $captureRootPath = [System.IO.Path]::GetFullPath($CaptureRoot).TrimEnd('\') + '\'
    if (-not $candidatePath.StartsWith($captureRootPath, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $extension = [System.IO.Path]::GetExtension($candidatePath)
    if (-not [string]::Equals($extension, '.htm', [StringComparison]::OrdinalIgnoreCase) -and
        -not [string]::Equals($extension, '.html', [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    if (-not [string]::IsNullOrWhiteSpace($ArchiveRoot) -and
        (Test-Path -LiteralPath $ArchiveRoot -PathType Container)) {
        $archiveRootPath = [System.IO.Path]::GetFullPath($ArchiveRoot).TrimEnd('\') + '\'
        if ($candidatePath.StartsWith($archiveRootPath, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    Remove-Item -LiteralPath $candidatePath -Force -ErrorAction Stop
    return $true
}

function Clear-JatTemporaryCaptureFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter()][AllowEmptyString()][string]$ArchiveRoot = '',
        [Parameter()][AllowEmptyCollection()][string[]]$PendingCapturePaths = @()
    )

    $deletedPaths = [System.Collections.Generic.List[string]]::new()
    $preservedPaths = [System.Collections.Generic.List[string]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()

    if (-not (Test-Path -LiteralPath $CaptureRoot -PathType Container)) {
        return [PSCustomObject]@{ DeletedPaths=@(); PreservedPaths=@(); Errors=@() }
    }

    $preservedPathSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pendingPath in $PendingCapturePaths) {
        if ([string]::IsNullOrWhiteSpace($pendingPath)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($pendingPath)
            [void]$preservedPathSet.Add($fullPath)
        } catch {
            $errors.Add("Invalid pending capture path '$pendingPath': $($_.Exception.Message)")
        }
    }

    try {
        $captureFiles = @(Get-ChildItem -LiteralPath $CaptureRoot -File -ErrorAction Stop)
    } catch {
        $errors.Add("Capture folder could not be enumerated: $($_.Exception.Message)")
        return [PSCustomObject]@{
            DeletedPaths = @($deletedPaths)
            PreservedPaths = @($preservedPaths)
            Errors = @($errors)
        }
    }

    foreach ($captureFile in $captureFiles) {
        $fullPath = [System.IO.Path]::GetFullPath($captureFile.FullName)
        if ($preservedPathSet.Contains($fullPath)) {
            $preservedPaths.Add($fullPath)
            continue
        }

        try {
            if (Remove-JatTemporaryCaptureFile -Path $fullPath -CaptureRoot $CaptureRoot -ArchiveRoot $ArchiveRoot) {
                $deletedPaths.Add($fullPath)
            }
        } catch {
            $errors.Add("$fullPath : $($_.Exception.Message)")
        }
    }

    return [PSCustomObject]@{
        DeletedPaths = @($deletedPaths)
        PreservedPaths = @($preservedPaths)
        Errors = @($errors)
    }
}

function Invoke-JatManualApplicationSave {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$FormData,
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter(Mandatory)][string]$ArchiveRoot,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $title = [string]$FormData.JobTitle
    $source = [string]$FormData.Source
    $candidateDate = [string]$FormData.CandidateDate
    if ([string]::IsNullOrWhiteSpace($title)) { throw 'Job title is required.' }
    if ([string]::IsNullOrWhiteSpace($candidateDate)) { throw 'Candidate date is required.' }
    if ([string]::IsNullOrWhiteSpace($source)) { throw 'Source is required.' }

    $sourcePath = [string]$FormData.HtmlFilePath
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw 'Select the HTML file for this job posting.' }
    $extension = [System.IO.Path]::GetExtension($sourcePath).ToLowerInvariant()
    if ($extension -notin @('.htm', '.html')) { throw 'The selected file must have an .htm or .html extension.' }

    foreach ($operationName in @('NormalizePublishedDate','FindApplicationDuplicate','FindPotentialApplicationDuplicate','AddApplication','GetArchivePath')) {
        if ($Operations[$operationName] -isnot [scriptblock]) { throw "Manual application operation '$operationName' is not available." }
    }

    $record = [PSCustomObject]@{
        Company = [string]$FormData.Company
        JobTitle = $title
        Location = [string]$FormData.Location
        Reference = [string]$FormData.Reference
        PublishedDate = [string](& $Operations.NormalizePublishedDate -DateText ([string]$FormData.PublishedDate))
        CandidateDate = $candidateDate
        Source = $source
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = 'Manual'
        HtmlFilePath = ''
    }

    $duplicate = & $Operations.FindApplicationDuplicate -Data $record
    if ($duplicate) {
        Remove-JatTemporaryCaptureFile -Path $sourcePath -CaptureRoot $CaptureRoot -ArchiveRoot $ArchiveRoot | Out-Null
        return [PSCustomObject]@{
            Status = 'Duplicate'
            Message = 'This application already exists. Manual entry cancelled. A temporary capture from the dedicated download folder was removed when applicable.'
        }
    }

    $potentialDuplicate = & $Operations.FindPotentialApplicationDuplicate -Data $record
    if ($potentialDuplicate -and -not [bool]$FormData.AllowPotentialDuplicate) {
        return [PSCustomObject]@{
            Status = 'RequiresConfirmation'
            Message = "A record with the same job title and source already exists (ID $($potentialDuplicate.Id)), but some identifying fields are incomplete. Save this entry anyway?"
        }
    }

    $archivePath = Save-JatImportCaptureArchive -SelectedTabIndex 2 -Source $source -Company $record.Company -HtmlFilePath $sourcePath -GetArchivePath $Operations.GetArchivePath
    if ([string]::IsNullOrWhiteSpace($archivePath)) { throw 'The selected HTML file could not be archived.' }
    $record.HtmlFilePath = $archivePath
    & $Operations.AddApplication -Data $record
    return [PSCustomObject]@{ Status = 'Saved'; Message = ''; HtmlFilePath = $archivePath }
}

function Invoke-JatEditedApplicationSave {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$FormData,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $title = [string]$FormData.JobTitle
    $source = [string]$FormData.Source
    $candidateDate = [string]$FormData.CandidateDate
    if ([string]::IsNullOrWhiteSpace($title)) { throw 'Job title is required.' }
    if ([string]::IsNullOrWhiteSpace($candidateDate)) { throw 'Candidate date is required.' }
    if ([string]::IsNullOrWhiteSpace($source)) { throw 'Source is required.' }

    foreach ($operationName in @('NormalizePublishedDate','FindApplicationDuplicate','FindPotentialApplicationDuplicate','UpdateApplicationFields')) {
        if ($Operations[$operationName] -isnot [scriptblock]) { throw "Edited application operation '$operationName' is not available." }
    }

    $record = [PSCustomObject]@{
        Company = [string]$FormData.Company
        JobTitle = $title
        Location = [string]$FormData.Location
        Reference = [string]$FormData.Reference
        PublishedDate = [string](& $Operations.NormalizePublishedDate -DateText ([string]$FormData.PublishedDate))
        CandidateDate = $candidateDate
        Source = $source
    }

    $applicationId = [int]$FormData.Id
    $duplicate = & $Operations.FindApplicationDuplicate -Data $record -ExcludeId $applicationId
    if ($duplicate) {
        return [PSCustomObject]@{
            Status = 'Duplicate'
            Message = 'These details match another existing application. Changes were not saved.'
        }
    }

    $potentialDuplicate = & $Operations.FindPotentialApplicationDuplicate -Data $record -ExcludeId $applicationId
    if ($potentialDuplicate -and -not [bool]$FormData.AllowPotentialDuplicate) {
        return [PSCustomObject]@{
            Status = 'RequiresConfirmation'
            Message = "Another record has the same job title and source (ID $($potentialDuplicate.Id)) with incomplete identifying details. Save these changes anyway?"
        }
    }

    & $Operations.UpdateApplicationFields -Id $applicationId -Data $record
    return [PSCustomObject]@{ Status = 'Saved'; Message = '' }
}

function Invoke-JatImportAssociationWorkflow {
    [CmdletBinding()]
    param(
        [Parameter()][switch]$IsFranceTravailPartner,
        [Parameter()][AllowNull()][object]$FranceTravailEvidence,
        [Parameter()][AllowNull()][object]$ExistingHellowork,
        [Parameter()][AllowNull()][object]$LinkedInExternalEvidence,
        [Parameter()][AllowNull()][object]$ExistingExternalApplication,
        [Parameter()][object[]]$LinkedInContentCandidates = @(),
        [Parameter()][AllowNull()][object]$PendingLinkedInEvidence,
        [Parameter()][AllowNull()][object]$AnalysisResult,
        [Parameter()][switch]$IsLinkedInExternalPartner,
        [Parameter()][int]$EnrichmentApplicationId = 0,
        [Parameter(Mandatory)][object]$Record,
        [Parameter()][AllowEmptyString()][string]$Source = '',
        [Parameter()][AllowEmptyString()][string]$Url = '',
        [Parameter()][AllowEmptyString()][string]$ArchivedHtmlPath = '',
        [Parameter()][AllowNull()][object]$Owner,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $applicationId = 0
    $associationStatus = 'None'

    if ($IsFranceTravailPartner) {
        Invoke-JatImportOperation -Operations $Operations -Name 'SaveFranceTravailPartnerEvidence' -Arguments @{
            Evidence = $FranceTravailEvidence
            FranceTravailUrl = $Url
            ArchivedHtmlPath = $ArchivedHtmlPath
            Application = $ExistingHellowork
        } | Out-Null

        if ($ExistingHellowork) {
            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                Arguments = @(
                    "France Travail publication linked to the existing Hellowork application (ID $($ExistingHellowork.Id)). No second application was created.",
                    'Publication linked', 'OK', 'Information'
                )
            } | Out-Null
            $associationStatus = 'FranceTravailLinked'
        }else {
            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                Arguments = @(
                    'France Travail capture archived as a pending Hellowork association. No application was created. When the matching Hellowork capture is imported, the association will be completed automatically.',
                    'Association pending', 'OK', 'Information'
                )
            } | Out-Null
            $associationStatus = 'FranceTravailPending'
        }

        return [PSCustomObject]@{
            ApplicationId = 0
            AssociationStatus = $associationStatus
            ApplicationSaved = $false
        }
    }

    if ($IsLinkedInExternalPartner) {
        $contentCandidate = $null
        $linkedinData = $null
        $contentAssociationConfirmed = $false
        $linkedinResult = $null
        $externalAssociationResult = $null
        $associationMasterResult = $null
        $associationDecision = ''

        if ($null -ne $AnalysisResult) {
            $linkedinResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
                AnalysisResult = $AnalysisResult
                ModuleId = 'Extraction.LinkedIn'
            }
            $externalAssociationResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
                AnalysisResult = $AnalysisResult
                ModuleId = 'Association.ExternalSource'
            }
            $associationMasterResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
                AnalysisResult = $AnalysisResult
                ModuleId = 'Master.Association'
            }
            if ($null -ne $externalAssociationResult) {
                $associationDecision = [string]$externalAssociationResult.Data.Decision
            }
            if ([string]::IsNullOrWhiteSpace($associationDecision) -and $null -ne $associationMasterResult) {
                $masterData = $associationMasterResult.Data
                if ($masterData -is [System.Collections.IDictionary]) {
                    if ($masterData.Contains('Decision')) {
                        $associationDecision = [string]$masterData['Decision']
                    }
                }
                elseif ($null -ne $masterData.PSObject.Properties['Decision']) {
                    $associationDecision = [string]$masterData.Decision
                }
            }
        }

        if (@($LinkedInContentCandidates).Count -eq 0 -and $null -ne $associationMasterResult) {
            $masterData = $associationMasterResult.Data
            if ($masterData -is [System.Collections.IDictionary]) {
                if ($masterData.Contains('ExternalContentCandidates')) {
                    $LinkedInContentCandidates = @($masterData['ExternalContentCandidates'])
                }
            }
            elseif ($null -ne $masterData.PSObject.Properties['ExternalContentCandidates']) {
                $LinkedInContentCandidates = @($masterData.ExternalContentCandidates)
            }
        }

        if (
            $associationDecision -eq 'ExplicitExternalMatch' -and
            $null -ne $ExistingExternalApplication -and
            [int]$ExistingExternalApplication.Id -gt 0
        ) {
            $contentCandidate = [PSCustomObject]@{
                ApplicationId = [int]$ExistingExternalApplication.Id
                Company = [string]$ExistingExternalApplication.Company
                JobTitle = [string]$ExistingExternalApplication.JobTitle
                Location = [string]$ExistingExternalApplication.Location
                CommonPassages = @()
            }
        }
        elseif (
            $associationDecision -in @('ContentMatchCandidate', 'ContentMatchCandidates') -and
            @($LinkedInContentCandidates).Count -eq 1
        ) {
            $contentCandidate = @($LinkedInContentCandidates)[0]
        }

        $isValidContentCandidate = (
            $null -ne $contentCandidate -and
            [int]$contentCandidate.ApplicationId -gt 0 -and
            $null -ne $linkedinResult -and
            ($null -ne $externalAssociationResult -or $null -ne $associationMasterResult)
        )

        if ($isValidContentCandidate) {
            $linkedinData = $linkedinResult.Data
            $companyName = [string]$linkedinData.Company
            $jobTitle = [string]$linkedinData.JobTitle
            $externalCompany = [string]$contentCandidate.Company
            $externalJobTitle = [string]$contentCandidate.JobTitle

            if ($associationDecision -eq 'ExplicitExternalMatch') {
                $associationEvidenceDescription = 'Exact external URL match confirmed.'
            }else {
                $passageCount = @($contentCandidate.CommonPassages).Count
                $associationEvidenceDescription = "Common passages found: $passageCount"
            }

            $existingApplicationId = [int]$contentCandidate.ApplicationId
            $linkedInLocation = [string]$linkedinData.Location
            $externalLocation = [string]$contentCandidate.Location
            $linkedInCity = ($linkedInLocation -split ',')[0].Trim()
            $externalCity = ($externalLocation -split ',')[0].Trim()
            $normalizedLinkedInCity = ConvertTo-JatImportCityKey -City $linkedInCity
            $normalizedExternalCity = ConvertTo-JatImportCityKey -City $externalCity

            if (-not $normalizedLinkedInCity -or -not $normalizedExternalCity) {
                $locationCoherence = 'Unknown - location unavailable'
            }
            elseif ($normalizedLinkedInCity -eq $normalizedExternalCity) {
                $locationCoherence = 'Consistent'
            }else {
                $locationCoherence = 'Different locations'
            }

            $externalSource = $null
            if ($null -ne $externalAssociationResult) {
                $externalSource = $externalAssociationResult.Data.ExternalSource
            }
            elseif ($null -ne $associationMasterResult -and $null -ne $associationMasterResult.Data.ExternalAssociation) {
                $externalSource = $associationMasterResult.Data.ExternalAssociation.ExternalSource
            }
            $externalSourceName = if ($null -ne $externalSource) { [string]$externalSource.Source }else { '' }
            $externalSourceUrl = if ($null -ne $externalSource) { [string]$externalSource.SourceUrl }else { '' }

            $confirmationParameters = @{
                Owner = $Owner
                ExistingCompany = $externalCompany
                ExistingTitle = $externalJobTitle
                ExistingId = [string]$existingApplicationId
                ExistingLocation = $externalLocation
                LinkedInCompany = $companyName
                LinkedInTitle = $jobTitle
                LinkedInLocation = $linkedInLocation
                ExternalSourceName = $externalSourceName
                ExternalSourceUrl = $externalSourceUrl
                LocationCoherence = $locationCoherence
                EvidenceDescription = $associationEvidenceDescription
            }
            $contentAssociationConfirmed = [bool](Invoke-JatImportOperation -Operations $Operations -Name 'ShowLinkedInAssociationConfirmation' -Arguments @{
                Parameters = $confirmationParameters
            })
        }

        Invoke-JatImportOperation -Operations $Operations -Name 'SaveLinkedInExternalEvidence' -Arguments @{
            Evidence = $LinkedInExternalEvidence
            ArchivedHtmlPath = $ArchivedHtmlPath
            Application = $null
        } | Out-Null

        if ($contentAssociationConfirmed) {
            try {
                $announcementLinkId = [int](Invoke-JatImportOperation -Operations $Operations -Name 'FindSavedLinkedInEvidenceId' -Arguments @{
                    PartnerUrlKey = [string]$LinkedInExternalEvidence.PartnerUrlKey
                })
                if ($announcementLinkId -le 0) {
                    throw 'The LinkedIn evidence was saved, but its database ID could not be retrieved.'
                }

                Invoke-JatImportOperation -Operations $Operations -Name 'ConfirmLinkedInContentAssociation' -Arguments @{
                    ApplicationId = $existingApplicationId
                    AnnouncementLinkId = $announcementLinkId
                    LinkedInData = $linkedinData
                    LinkedInUrlFallback = [string]$LinkedInExternalEvidence.LinkedInUrl
                } | Out-Null

                Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                    Arguments = @(
                        "LinkedIn evidence successfully associated with existing application ID $existingApplicationId.`n`nBoth HTML archives have been preserved.",
                        'Association completed', 'OK', 'Information'
                    )
                } | Out-Null
                $associationStatus = 'LinkedInAssociated'
            }
            catch {
                Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                    Arguments = @(
                        "The LinkedIn evidence was archived, but its association could not be completed.`n`n$($_.Exception.Message)",
                        'Association failed', 'OK', 'Warning'
                    )
                } | Out-Null
                $associationStatus = 'LinkedInAssociationFailed'
            }
        }
        elseif ($null -ne $contentCandidate -and $isValidContentCandidate) {
            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                Arguments = @(
                    'The LinkedIn evidence has been archived as pending. The existing application has not been modified.',
                    'Association declined', 'OK', 'Information'
                )
            } | Out-Null
            $associationStatus = 'LinkedInDeclined'
        }
        elseif ($ExistingExternalApplication) {
            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                Arguments = @(
                    "LinkedIn publication linked to the existing external application (ID $($ExistingExternalApplication.Id)). No second application was created; both HTML archives are retained.",
                    'Publication linked', 'OK', 'Information'
                )
            } | Out-Null
            $associationStatus = 'LinkedInExistingExternal'
        }else {
            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                Arguments = @(
                    'LinkedIn capture archived as a pending external association. No application was created.',
                    'Association pending', 'OK', 'Information'
                )
            } | Out-Null
            $associationStatus = 'LinkedInPending'
        }

        return [PSCustomObject]@{
            ApplicationId = 0
            AssociationStatus = $associationStatus
            ApplicationSaved = $false
        }
    }

    if ($EnrichmentApplicationId -gt 0) {
        Invoke-JatImportOperation -Operations $Operations -Name 'UpdateExistingApplication' -Arguments @{
            ApplicationId = $EnrichmentApplicationId
            Data = $Record
        } | Out-Null

        Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
            Arguments = @(
                "Existing application ID $EnrichmentApplicationId successfully enriched.`n`nExisting information and the original HTML archive have been preserved. No new application was created.",
                'Application enriched', 'OK', 'Information'
            )
        } | Out-Null

        return [PSCustomObject]@{
            ApplicationId = $EnrichmentApplicationId
            AssociationStatus = 'Enriched'
            ApplicationSaved = $true
        }
    }

    $applicationId = [int](Invoke-JatImportOperation -Operations $Operations -Name 'AddApplication' -Arguments @{ Data = $Record })
    if ($applicationId -gt 0) {
        if ($null -ne $AnalysisResult) {
            $linkedinResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
                AnalysisResult = $AnalysisResult
                ModuleId = 'Extraction.LinkedIn'
            }
            $externalAssociationResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
                AnalysisResult = $AnalysisResult
                ModuleId = 'Association.ExternalSource'
            }

            $associationDecision = ''
            if ($null -ne $externalAssociationResult) {
                $associationDecision = [string]$externalAssociationResult.Data.Decision
            }

            $contentCandidate = $null
            if ($associationDecision -eq 'ExplicitExternalMatch' -and $null -ne $PendingLinkedInEvidence) {
                $contentCandidate = [PSCustomObject]@{
                    AnnouncementLinkId = [int]$PendingLinkedInEvidence.Id
                    ApplicationId = $null
                    SecondaryUrl = [string]$PendingLinkedInEvidence.SecondaryUrl
                    CommonPassages = @()
                }
            }
            elseif ($associationDecision -eq 'ContentMatchCandidate' -and @($LinkedInContentCandidates).Count -eq 1) {
                $contentCandidate = @($LinkedInContentCandidates)[0]
            }

            $isValidContentCandidate = (
                $null -ne $linkedinResult -and
                $null -ne $externalAssociationResult -and
                $null -ne $contentCandidate -and
                [int]$contentCandidate.AnnouncementLinkId -gt 0 -and
                $null -eq $contentCandidate.ApplicationId
            )

            if ($isValidContentCandidate) {
                $linkedinData = $linkedinResult.Data
                $companyName = [string]$linkedinData.Company
                $jobTitle = [string]$linkedinData.JobTitle

                if ($associationDecision -eq 'ExplicitExternalMatch') {
                    $associationEvidenceDescription = 'Exact external URL match confirmed.'
                }else {
                    $passageCount = @($contentCandidate.CommonPassages).Count
                    $associationEvidenceDescription = "Common passages found: $passageCount"
                }

                $confirmationMessage = @"
A LinkedIn publication appears to describe the same job announcement as the external page you are importing.

LinkedIn company: $companyName
LinkedIn job title: $jobTitle
Evidence: $associationEvidenceDescription

Do you want to associate this LinkedIn evidence with the new application (ID $applicationId)?

If you accept:
- Empty Company, Location and LinkedInUrl fields will be completed.
- The LinkedIn evidence will be linked to this application.
- Both HTML archives will be preserved.

If you decline, the application and LinkedIn evidence will remain separate.
"@

                $confirmed = [bool](Invoke-JatImportOperation -Operations $Operations -Name 'ConfirmYesNo' -Arguments @{
                    Arguments = @(
                        $confirmationMessage,
                        'Confirm LinkedIn association',
                        'YesNo',
                        'Question'
                    )
                })

                if ($confirmed) {
                    try {
                        $associationResult = Invoke-JatImportOperation -Operations $Operations -Name 'ConfirmLinkedInContentAssociation' -Arguments @{
                            ApplicationId = $applicationId
                            AnnouncementLinkId = [int]$contentCandidate.AnnouncementLinkId
                            LinkedInData = $linkedinData
                            LinkedInUrlFallback = [string]$contentCandidate.SecondaryUrl
                        }

                        if ($associationResult.Success) {
                            Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                                Arguments = @(
                                    "LinkedIn evidence successfully associated with application ID $applicationId.",
                                    'Association completed', 'OK', 'Information'
                                )
                            } | Out-Null
                            $associationStatus = 'LinkedInAssociated'
                        }
                    }
                    catch {
                        Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                            Arguments = @(
                                "The application was created, but the LinkedIn association could not be completed.`n`n$($_.Exception.Message)",
                                'Association failed', 'OK', 'Warning'
                            )
                        } | Out-Null
                        $associationStatus = 'LinkedInAssociationFailed'
                    }
                }else {
                    $associationStatus = 'LinkedInDeclined'
                }
            }
        }

        if ($Source -eq 'Hellowork' -and $Url) {
            $linkedCount = [int](Invoke-JatImportOperation -Operations $Operations -Name 'LinkPendingFranceTravailEvidence' -Arguments @{
                ApplicationId = $applicationId
                HelloworkUrl = $Url
            })

            if ($linkedCount -gt 0) {
                Invoke-JatImportOperation -Operations $Operations -Name 'ShowMessage' -Arguments @{
                    Arguments = @(
                        "$linkedCount pending France Travail publication(s) linked to this Hellowork application.",
                        'Publications linked', 'OK', 'Information'
                    )
                } | Out-Null
            }
        }
    }

    return [PSCustomObject]@{
        ApplicationId = $applicationId
        AssociationStatus = $associationStatus
        ApplicationSaved = ($applicationId -gt 0)
    }
}

function Resolve-JatImportPartnerEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Source,
        [Parameter(Mandatory)][ValidateRange(0, 2)][int]$SelectedTabIndex,
        [Parameter()][AllowEmptyString()][string]$Extension = '',
        [Parameter()][AllowEmptyString()][string]$Raw = '',
        [Parameter()][AllowEmptyString()][string]$ImportedHtml = '',
        [Parameter()][AllowEmptyString()][string]$JatHtml = '',
        [Parameter()][AllowEmptyString()][string]$Url = '',
        [Parameter()][AllowEmptyString()][string]$LinkedInUrl = '',
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $franceTravailEvidence = $null
    $isFranceTravailPartner = $false
    $existingHellowork = $null
    $linkedInExternalEvidence = $null
    $isLinkedInExternalPartner = $false
    $existingExternalApplication = $null
    $preflightAnalysisResult = $null
    $preflightContentCandidates = @()

    if ($Source -eq 'France Travail') {
        $franceTravailHtml = ''
        if ($SelectedTabIndex -eq 2 -and $Extension -in @('.html', '.htm')) {
            $franceTravailHtml = $Raw
        }
        elseif ($SelectedTabIndex -eq 0) {
            $franceTravailHtml = $ImportedHtml
        }

        if (-not [string]::IsNullOrWhiteSpace($franceTravailHtml)) {
            $franceTravailEvidence = Invoke-JatImportOperation -Operations $Operations -Name 'GetFranceTravailPartnerEvidence' -Arguments @{
                Html = $franceTravailHtml
            }
        }

        if (
            $null -ne $franceTravailEvidence -and
            -not [string]::IsNullOrWhiteSpace([string]$franceTravailEvidence.PartnerUrl)
        ) {
            $partnerUrlKey = [string](Invoke-JatImportOperation -Operations $Operations -Name 'GetNormalizedAnnouncementUrlKey' -Arguments @{
                Url = [string]$franceTravailEvidence.PartnerUrl
            })
            $isFranceTravailPartner = -not [string]::IsNullOrWhiteSpace($partnerUrlKey)
        }

        if ($isFranceTravailPartner) {
            $existingHellowork = Invoke-JatImportOperation -Operations $Operations -Name 'FindHelloworkApplicationByPartnerUrl' -Arguments @{
                PartnerUrl = [string]$franceTravailEvidence.PartnerUrl
            }
        }
    }

    if ($Source -eq 'LinkedIn' -and -not [string]::IsNullOrWhiteSpace($JatHtml)) {
        $externalContentCandidateInputs = @(
            Invoke-JatImportOperation -Operations $Operations -Name 'GetExternalLinkedInContentCandidateInputs'
        )

        $invokeEngineAnalysisOperation = $Operations['InvokeEngineAnalysis']
        $getAnalysisModuleResultOperation = $Operations['GetAnalysisModuleResult']
        if ($invokeEngineAnalysisOperation -isnot [scriptblock] -or
            $getAnalysisModuleResultOperation -isnot [scriptblock]) {
            throw 'LinkedIn partner preflight requires Engine analysis and module-result operations.'
        }

        $preflightOperations = @{
            InvokeEngineAnalysis = {
                param($Parameters)
                & $invokeEngineAnalysisOperation -Parameters $Parameters
            }.GetNewClosure()
            GetAnalysisModuleResult = {
                param($AnalysisResult, $ModuleId)
                & $getAnalysisModuleResultOperation -AnalysisResult $AnalysisResult -ModuleId $ModuleId
            }.GetNewClosure()
        }

        $preflightOutput = Invoke-JatImportPreflightExtraction -Html $JatHtml -SourceUrl $Url -ExternalCandidates $externalContentCandidateInputs -ProjectRoot $ProjectRoot -Operations $preflightOperations
        $preflightAnalysisResult = $preflightOutput.AnalysisResult
        $preflightLinkedInData = $preflightOutput.LinkedInData
        $preflightContentCandidates = @($preflightOutput.ContentCandidates)

        if (
            $null -ne $preflightLinkedInData -and
            -not [string]::IsNullOrWhiteSpace([string]$preflightLinkedInData.PartnerUrlKey)
        ) {
            $linkedInExternalEvidence = [PSCustomObject]@{
                PartnerUrl = [string]$preflightLinkedInData.PartnerUrl
                PartnerUrlKey = [string]$preflightLinkedInData.PartnerUrlKey
                LinkedInUrl = if ([string]::IsNullOrWhiteSpace([string]$preflightLinkedInData.LinkedInUrl)) { $LinkedInUrl }else { [string]$preflightLinkedInData.LinkedInUrl }
                PartnerHost = [string]$preflightLinkedInData.PartnerHost
            }
        }else {
            # Compatibility fallback until the modular extraction child has full parity.
            $linkedInExternalHtml = ''
            if ($SelectedTabIndex -eq 2 -and $Extension -in @('.html', '.htm')) {
                $linkedInExternalHtml = $Raw
            }
            elseif ($SelectedTabIndex -eq 0) {
                $linkedInExternalHtml = $ImportedHtml
            }

            if (-not [string]::IsNullOrWhiteSpace($linkedInExternalHtml)) {
                $linkedInExternalEvidence = Invoke-JatImportOperation -Operations $Operations -Name 'GetLinkedInExternalPartnerEvidence' -Arguments @{
                    Html = $linkedInExternalHtml
                    LinkedInUrl = $LinkedInUrl
                }
            }
        }
    }

    $isLinkedInExternalPartner = (
        $null -ne $linkedInExternalEvidence -and
        -not [string]::IsNullOrWhiteSpace([string]$linkedInExternalEvidence.PartnerUrlKey)
    )

    if ($isLinkedInExternalPartner) {
        $existingExternalApplication = Invoke-JatImportOperation -Operations $Operations -Name 'FindExternalLinkedInTargetApplication' -Arguments @{
            PartnerUrl = [string]$linkedInExternalEvidence.PartnerUrl
        }
    }

    return [PSCustomObject]@{
        FranceTravailEvidence = $franceTravailEvidence
        IsFranceTravailPartner = $isFranceTravailPartner
        ExistingHellowork = $existingHellowork
        LinkedInExternalEvidence = $linkedInExternalEvidence
        IsLinkedInExternalPartner = $isLinkedInExternalPartner
        ExistingExternalApplication = $existingExternalApplication
        PreflightAnalysisResult = $preflightAnalysisResult
        PreflightContentCandidates = @($preflightContentCandidates)
    }
}

function Invoke-JatImportSaveWorkflow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$PreparedImport,
        [Parameter(Mandatory)][object]$Record,
        [Parameter(Mandatory)][ValidateRange(0, 2)][int]$SelectedTabIndex,
        [Parameter()][AllowEmptyString()][string]$ImportedHtml = '',
        [Parameter()][AllowEmptyString()][string]$JatHtml = '',
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter(Mandatory)][string]$ArchiveRoot,
        [Parameter()][AllowNull()][object]$Owner,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $extractionWarning = [string]$PreparedImport.ExtractionWarning
    $jobTitle = [string]$PreparedImport.JobTitle
    $source = [string]$PreparedImport.Source
    if (
        -not [string]::IsNullOrWhiteSpace($extractionWarning) -or
        [string]::IsNullOrWhiteSpace($jobTitle) -or
        [string]::IsNullOrWhiteSpace($source) -or
        $source -eq 'Company website'
    ) {
        $warningText = if (-not [string]::IsNullOrWhiteSpace($extractionWarning)) {
            $extractionWarning
        }else {
            'Some key announcement information could not be identified (job title or source). Please check the preview and captured page.'
        }

        $confirmed = Invoke-JatImportOperation -Operations $Operations.UI -Name 'ConfirmYesNo' -Arguments @{
            Arguments = @(
                "Extraction warning:`n$warningText`n`nDo you want to continue importing this capture?",
                'Extraction warning', 'YesNo', 'Warning'
            )
        }

        if (-not [bool]$confirmed) {
            # Keep the import dialog open so the user can correct the preview and retry.
            return [PSCustomObject]@{
                Status = 'WarningDeclined'
                Record = $Record
                PartnerEvidence = $null
                Association = $null
                ArchivedHtmlPath = ''
                EnrichmentApplicationId = 0
            }
        }
    }

    $partnerEvidence = Resolve-JatImportPartnerEvidence -Source $source -SelectedTabIndex $SelectedTabIndex -Extension ([string]$PreparedImport.Extension) -Raw ([string]$PreparedImport.Raw) -ImportedHtml $ImportedHtml -JatHtml $JatHtml -Url ([string]$PreparedImport.Url) -LinkedInUrl ([string]$PreparedImport.LinkedInUrl) -ProjectRoot $ProjectRoot -Operations $Operations.PartnerEvidence

    $completionOperations = @{
        DuplicateAssessment = $Operations.DuplicateAssessment
        Archive = $Operations.Archive
        AnalysisContext = $Operations.AnalysisContext
        Analysis = $Operations.Analysis
        Association = $Operations.Association
        UI = $Operations.UI
    }

    $completion = Invoke-JatImportCompletionWorkflow -PreparedImport $PreparedImport -Record $Record -PartnerEvidence $partnerEvidence -SelectedTabIndex $SelectedTabIndex -ImportedHtml $ImportedHtml -JatHtml $JatHtml -ProjectRoot $ProjectRoot -CaptureRoot $CaptureRoot -ArchiveRoot $ArchiveRoot -Owner $Owner -Operations $completionOperations
    $completion | Add-Member -MemberType NoteProperty -Name PartnerEvidence -Value $partnerEvidence -Force
    return $completion
}

function Invoke-JatImportCompletionWorkflow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$PreparedImport,
        [Parameter(Mandatory)][object]$Record,
        [Parameter(Mandatory)][object]$PartnerEvidence,
        [Parameter(Mandatory)][ValidateRange(0, 2)][int]$SelectedTabIndex,
        [Parameter()][AllowEmptyString()][string]$ImportedHtml = '',
        [Parameter()][AllowEmptyString()][string]$JatHtml = '',
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter(Mandatory)][string]$ArchiveRoot,
        [Parameter()][AllowNull()][object]$Owner,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    $duplicateAssessment = Get-JatImportDuplicateAssessment -Record $Record -IsFranceTravailPartner:([bool]$PartnerEvidence.IsFranceTravailPartner) -IsLinkedInExternalPartner:([bool]$PartnerEvidence.IsLinkedInExternalPartner) -Operations $Operations.DuplicateAssessment
    $duplicate = $duplicateAssessment.Duplicate
    $potentialDuplicate = $duplicateAssessment.PotentialDuplicate

    if ($null -ne $duplicate) {
        if ($SelectedTabIndex -eq 2 -and -not [string]::IsNullOrWhiteSpace([string]$PreparedImport.HtmlFilePath)) {
            Remove-JatTemporaryCaptureFile -Path ([string]$PreparedImport.HtmlFilePath) -CaptureRoot $CaptureRoot -ArchiveRoot $ArchiveRoot | Out-Null
        }

        Invoke-JatImportOperation -Operations $Operations.UI -Name 'ShowMessage' -Arguments @{
            Arguments = @(
                'This application already exists. Import cancelled. A temporary capture from the dedicated download folder was removed when applicable.',
                'Duplicate application', 'OK', 'Information'
            )
        } | Out-Null
        Invoke-JatImportOperation -Operations $Operations.UI -Name 'CloseDialog' -Arguments @{ DialogResult = $false } | Out-Null

        return [PSCustomObject]@{
            Status = 'Duplicate'
            Record = $Record
            Association = $null
            ArchivedHtmlPath = ''
            EnrichmentApplicationId = 0
        }
    }

    $enrichmentApplicationId = 0
    if ($null -ne $potentialDuplicate) {
        $confirmed = Invoke-JatImportOperation -Operations $Operations.UI -Name 'ConfirmYesNo' -Arguments @{
            Arguments = @(
                "A record with the same job title and source already exists (ID $($potentialDuplicate.Id)), but some identifying fields are incomplete. Do you want to enrich this existing application instead of creating a new one?",
                'Possible duplicate', 'YesNo', 'Warning'
            )
        }

        if (-not [bool]$confirmed) {
            Invoke-JatImportOperation -Operations $Operations.UI -Name 'CloseDialog' -Arguments @{ DialogResult = $false } | Out-Null
            return [PSCustomObject]@{
                Status = 'Cancelled'
                Record = $Record
                Association = $null
                ArchivedHtmlPath = ''
                EnrichmentApplicationId = 0
            }
        }

        $enrichmentApplicationId = [int]$potentialDuplicate.Id
    }

    $existingArchivePath = ''
    if ($enrichmentApplicationId -gt 0 -and $null -ne $potentialDuplicate) {
        $existingArchivePath = [string]$potentialDuplicate.HtmlFilePath
    }

    $archiveOperations = $Operations.Archive
    $getArchivePath = $archiveOperations['GetArchivePath']
    if ($getArchivePath -isnot [scriptblock]) {
        throw 'Import archive path resolution operation is not available.'
    }

    $archivedHtmlPath = Save-JatImportCaptureArchive -SelectedTabIndex $SelectedTabIndex -Source ([string]$PreparedImport.Source) -Company ([string]$Record.Company) -HtmlContent $ImportedHtml -HtmlFilePath ([string]$PreparedImport.HtmlFilePath) -IsEnrichment:($enrichmentApplicationId -gt 0) -ExistingArchivePath $existingArchivePath -GetArchivePath $getArchivePath
    $Record.HtmlFilePath = $archivedHtmlPath

    $analysisResult = $null
    $pendingLinkedInEvidence = $null
    $linkedInContentCandidates = @()
    if (-not [string]::IsNullOrWhiteSpace($JatHtml)) {
        try {
            $analysisContext = Resolve-JatImportAnalysisContext -Source ([string]$PreparedImport.Source) -SourceUrl ([string]$PreparedImport.Url) -Html $JatHtml -IsFranceTravailPartner:([bool]$PartnerEvidence.IsFranceTravailPartner) -IsLinkedInExternalPartner:([bool]$PartnerEvidence.IsLinkedInExternalPartner) -ExistingExternalApplication $PartnerEvidence.ExistingExternalApplication -LinkedInExternalEvidence $PartnerEvidence.LinkedInExternalEvidence -PendingLinkedInEvidence $null -PreflightContentCandidates @($PartnerEvidence.PreflightContentCandidates) -Operations $Operations.AnalysisContext
            $linkedInContentCandidates = @($analysisContext.LinkedInContentCandidates)
            $pendingLinkedInEvidence = $analysisContext.PendingLinkedInEvidence

            $analysisOutput = Invoke-JatImportAnalysis -Html $JatHtml -SourcePath $archivedHtmlPath -SourceUrl ([string]$PreparedImport.Url) -ExternalHtml ([string]$analysisContext.AnalysisExternalHtml) -ExternalSourcePath ([string]$analysisContext.AnalysisExternalPath) -ExternalSourceUrl ([string]$analysisContext.AnalysisExternalUrl) -PreflightAnalysisResult $PartnerEvidence.PreflightAnalysisResult -ProjectRoot $ProjectRoot -Record $Record -Operations $Operations.Analysis
            $analysisResult = $analysisOutput.AnalysisResult
            $Record = $analysisOutput.Record
        }
        catch {
            Write-Warning "[JAT Analysis] Parallel analysis failed. Legacy import will continue. $($_.Exception.Message)"
        }
    }

    $associationOutput = Invoke-JatImportAssociationWorkflow -IsFranceTravailPartner:([bool]$PartnerEvidence.IsFranceTravailPartner) -FranceTravailEvidence $PartnerEvidence.FranceTravailEvidence -ExistingHellowork $PartnerEvidence.ExistingHellowork -LinkedInExternalEvidence $PartnerEvidence.LinkedInExternalEvidence -ExistingExternalApplication $PartnerEvidence.ExistingExternalApplication -LinkedInContentCandidates $linkedInContentCandidates -PendingLinkedInEvidence $pendingLinkedInEvidence -AnalysisResult $analysisResult -IsLinkedInExternalPartner:([bool]$PartnerEvidence.IsLinkedInExternalPartner) -EnrichmentApplicationId $enrichmentApplicationId -Record $Record -Source ([string]$PreparedImport.Source) -Url ([string]$PreparedImport.Url) -ArchivedHtmlPath $archivedHtmlPath -Owner $Owner -Operations $Operations.Association

    Invoke-JatImportOperation -Operations $Operations.UI -Name 'CloseDialog' -Arguments @{ DialogResult = $true } | Out-Null

    return [PSCustomObject]@{
        Status = 'Completed'
        Record = $Record
        Association = $associationOutput
        ArchivedHtmlPath = $archivedHtmlPath
        EnrichmentApplicationId = $enrichmentApplicationId
    }
}

function Invoke-JatImportPreflightExtraction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter()][AllowEmptyString()][string]$SourceUrl = '',
        [Parameter()][object[]]$ExternalCandidates = @(),
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][hashtable]$Operations
    )

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return [PSCustomObject]@{
            AnalysisResult = $null
            LinkedInData = $null
            ContentCandidates = @()
        }
    }

    $analysisJobPath = Join-Path $ProjectRoot 'Core/AnalysisJob.psm1'
    if (-not (Test-Path -LiteralPath $analysisJobPath -PathType Leaf)) {
        Write-Warning "[JAT Preflight] AnalysisJob.psm1 not found: $analysisJobPath"
        return [PSCustomObject]@{
            AnalysisResult = $null
            LinkedInData = $null
            ContentCandidates = @()
        }
    }

    try {
        $parameters = @{
            Html = $Html
            SourceUrl = $SourceUrl
            ProjectRoot = $ProjectRoot
        }
        if (@($ExternalCandidates).Count -gt 0) {
            $parameters.AdditionalContext = @{
                ExternalCandidates = @($ExternalCandidates)
            }
        }

        $invokeEngineAnalysisOperation = $Operations['InvokeEngineAnalysis']
        $getAnalysisModuleResultOperation = $Operations['GetAnalysisModuleResult']
        if ($invokeEngineAnalysisOperation -isnot [scriptblock] -or
            $getAnalysisModuleResultOperation -isnot [scriptblock]) {
            throw 'LinkedIn preflight requires Engine analysis and module-result operations.'
        }

        $analysisResult = & $invokeEngineAnalysisOperation -Parameters $parameters
        $linkedinResult = & $getAnalysisModuleResultOperation -AnalysisResult $analysisResult -ModuleId 'Extraction.LinkedIn'
        $associationMasterResult = & $getAnalysisModuleResultOperation -AnalysisResult $analysisResult -ModuleId 'Master.Association'
        $contentCandidates = @()
        if ($null -ne $associationMasterResult -and $null -ne $associationMasterResult.Data) {
            $contentCandidates = @($associationMasterResult.Data.ExternalContentCandidates)
        }

        return [PSCustomObject]@{
            AnalysisResult = $analysisResult
            LinkedInData = if ($null -ne $linkedinResult) { $linkedinResult.Data }else { $null }
            ContentCandidates = @($contentCandidates)
        }
    }
    catch {
        Write-Warning "[JAT Preflight] LinkedIn extraction through Master.Extraction failed: $($_.Exception.Message)"
        return [PSCustomObject]@{
            AnalysisResult = $null
            LinkedInData = $null
            ContentCandidates = @()
        }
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
        [Parameter()][AllowNull()][object]$PreflightAnalysisResult,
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

        $recordSource = ''
        if ($Record -is [System.Collections.IDictionary]) {
            if ($Record.Contains('Source')) {
                $recordSource = [string]$Record['Source']
            }
        }
        else {
            $sourceProperty = $Record.PSObject.Properties['Source']
            if ($null -ne $sourceProperty) {
                $recordSource = [string]$sourceProperty.Value
            }
        }

        $additionalContext = @{}
        if (-not [string]::IsNullOrWhiteSpace($recordSource)) {
            $additionalContext.Source = $recordSource
        }

        $getSiteExtractionRulesOperation = $Operations['GetSiteExtractionRules']
        if ($getSiteExtractionRulesOperation -is [scriptblock] -and -not [string]::IsNullOrWhiteSpace($SourceUrl)) {
            try {
                $rawSiteExtractionRules = @(& $getSiteExtractionRulesOperation -SourceUrl $SourceUrl)
                $validatedRules = ConvertTo-JatImportSiteExtractionRules -Rules $rawSiteExtractionRules -SourceUrl $SourceUrl
                if ($validatedRules.RejectedCount -gt 0) {
                    Write-Warning "[JAT Analysis] $($validatedRules.RejectedCount) invalid or unrelated site extraction rule(s) were ignored."
                }
                if (@($validatedRules.Rules).Count -gt 0) {
                    $additionalContext.SiteExtractionRules = @($validatedRules.Rules)
                }
            }
            catch {
                Write-Warning "[JAT Analysis] Site extraction rules could not be loaded: $($_.Exception.Message)"
            }
        }

        $getPublicApiEnrichmentOperation = $Operations['GetPublicApiEnrichment']
        if ($getPublicApiEnrichmentOperation -is [scriptblock] -and
            $recordSource -eq 'jenesuispasuncv' -and
            -not [string]::IsNullOrWhiteSpace($SourceUrl)) {
            try {
                $publicApiData = & $getPublicApiEnrichmentOperation -SourceUrl $SourceUrl -Source $recordSource
                if ($null -ne $publicApiData) {
                    $additionalContext.JenesuispasuncvApiData = $publicApiData
                }
            }
            catch {
                Write-Warning "[JAT Analysis] Public API enrichment could not be loaded: $($_.Exception.Message)"
            }
        }

        if ($additionalContext.Count -gt 0) {
            $analysisParameters.AdditionalContext = $additionalContext
        }

        if (-not [string]::IsNullOrWhiteSpace($ExternalHtml)) {
            $analysisParameters.ExternalHtml = $ExternalHtml
            $analysisParameters.ExternalSourcePath = $ExternalSourcePath
            $analysisParameters.ExternalSourceUrl = $ExternalSourceUrl
        }

        Write-Host "[JAT DEBUG] Invoke-JatAnalysisJob called at $(Get-Date -Format 'HH:mm:ss')"
        Write-Host "[JAT DEBUG] Current source URL: $SourceUrl"
        Write-Host "[JAT DEBUG] Secondary capture available: $(-not [string]::IsNullOrWhiteSpace($ExternalHtml))"

        if ([string]::IsNullOrWhiteSpace($ExternalHtml) -and $null -ne $PreflightAnalysisResult) {
            $analysisResult = $PreflightAnalysisResult
            Write-Verbose '[JAT Analysis] Reusing the LinkedIn preflight result because no secondary capture was found.'
        }else {
            $analysisResult = Invoke-JatImportOperation -Operations $Operations -Name 'InvokeEngineAnalysis' -Arguments @{ Parameters = $analysisParameters }
        }
        Write-Host "`n[JAT DEBUG] External association decision:" -ForegroundColor Cyan
        $externalAssociationResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Association.ExternalSource'
        }
        if ($null -ne $externalAssociationResult) {
            $externalAssociationResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }else {
            Write-Host 'No external association result.'
        }

        $linkedinResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Extraction.LinkedIn'
        }
        $externalAssociationResult = Invoke-JatImportOperation -Operations $Operations -Name 'GetAnalysisModuleResult' -Arguments @{
            AnalysisResult = $analysisResult
            ModuleId = 'Association.ExternalSource'
        }

        Write-Host "`n[JAT DEBUG] Complete LinkedIn data:" -ForegroundColor Cyan
        if ($null -ne $linkedinResult) {
            $linkedinResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }else {
            Write-Host 'No LinkedIn extraction result.'
        }

        Write-Host "`n[JAT DEBUG] External association data:" -ForegroundColor Cyan
        if ($null -ne $externalAssociationResult) {
            $externalAssociationResult.Data | ConvertTo-Json -Depth 20 | Write-Host
        }else {
            Write-Host 'No external association result.'
        }

        Write-Host '[JAT DEBUG] Analysis result:'
        $analysisResult | Format-List * | Out-String | Write-Host

        Write-Host "`n[JAT DEBUG] Full error details:" -ForegroundColor Yellow
        if ($null -ne $analysisResult.Error) {
            $analysisResult.Error | Format-List * -Force | Out-String | Write-Host
            Write-Host '[JAT DEBUG] Error type:'
            Write-Host $analysisResult.Error.GetType().FullName

            $analysisErrorException = $null
            if ($null -ne $analysisResult.Error) {
                $errorProperties = $analysisResult.Error.PSObject.Properties
                if ($null -ne $errorProperties['Exception']) {
                    $analysisErrorException = $analysisResult.Error.Exception
                }
            }
            if ($null -ne $analysisErrorException) {
                Write-Host '[JAT DEBUG] Exception details:'
                $analysisErrorException | Format-List * -Force | Out-String | Write-Host
            }
        }else {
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
                    }else {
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
        [Parameter()][object[]]$PreflightContentCandidates = @(),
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
                }else {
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
            $linkedInContentCandidates = @($PreflightContentCandidates)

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
                    }else {
                        Write-Warning "[JAT Analysis] External application archive not found: $candidatePath"
                    }
                }else {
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
    'New-JatImportTextPreview',
    'New-JatImportFilePreview',
    'Invoke-JatImportUrlPreview',
    'Invoke-JatImportPreparation',
    'New-JatImportApplicationRecord',
    'Get-JatImportDuplicateAssessment',
    'Resolve-JatImportAnalysisContext',
    'Resolve-JatImportPartnerEvidence',
    'Invoke-JatImportSaveWorkflow',
    'Invoke-JatImportCompletionWorkflow',
    'Invoke-JatImportPreflightExtraction',
    'Invoke-JatImportAnalysis',
    'Invoke-JatImportAssociationWorkflow',
    'Remove-JatTemporaryCaptureFile',
    'Clear-JatTemporaryCaptureFiles',
    'Invoke-JatManualApplicationSave',
    'Invoke-JatEditedApplicationSave',
    'Resolve-JatImportArchiveDestinationPath',
    'Save-JatImportCaptureArchive',
    'Add-JatImportCaptureMetadata',
    'ConvertTo-JatImportHttpUrl'
)
