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

Export-ModuleMember -Function @(
    'Invoke-JatImportPreparation',
    'New-JatImportApplicationRecord',
    'Get-JatImportDuplicateAssessment',
    'Save-JatImportCaptureArchive',
    'Add-JatImportCaptureMetadata',
    'ConvertTo-JatImportHttpUrl'
)
