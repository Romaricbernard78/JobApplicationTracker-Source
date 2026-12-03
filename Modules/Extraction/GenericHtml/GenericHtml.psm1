Set-StrictMode -Version Latest

# ============================================================
# Generic HTML Extraction Module
# ============================================================

function Get-JatGenericContextValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context,

        [Parameter(Mandatory)]
        [string[]]$Names
    )

    foreach ($name in $Names) {
        if ($Context.ContainsKey($name)) {
            $value = $Context[$name]

            if ($null -ne $value -and
                -not [string]::IsNullOrWhiteSpace([string]$value)) {
                return $value
            }
        }
    }

    return $null
}

function ConvertFrom-JatGenericHtmlText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }

    $text = [System.Net.WebUtility]::HtmlDecode($Value)

    $text = [regex]::Replace(
        $text,
        '(?is)<script\b[^>]*>.*?</script>',
        ' '
    )

    $text = [regex]::Replace(
        $text,
        '(?is)<style\b[^>]*>.*?</style>',
        ' '
    )

    $text = [regex]::Replace(
        $text,
        '(?is)<[^>]+>',
        ' '
    )

    $text = [regex]::Replace(
        $text,
        '\s+',
        ' '
    )

    return $text.Trim()
}

function Get-JatGenericHtmlAttribute {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Tag,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $escapedName = [regex]::Escape($Name)

    $pattern = "(?is)\b$escapedName\s*=\s*(?:""(?<value>[^""]*)""|'(?<value>[^']*)'|(?<value>[^\s>]+))"

    $match = [regex]::Match($Tag, $pattern)

    if (-not $match.Success) {
        return $null
    }

    return [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['value'].Value
    )
}

function Get-JatGenericMetaContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter(Mandatory)]
        [string[]]$Names,

        [Parameter()]
        [ValidateSet('name', 'property', 'itemprop')]
        [string[]]$Attributes = @('property', 'name', 'itemprop')
    )

    $metaTags = [regex]::Matches(
        $Html,
        '(?is)<meta\b[^>]*>'
    )

    foreach ($name in $Names) {
        foreach ($tagMatch in $metaTags) {
            $tag = $tagMatch.Value

            foreach ($attribute in $Attributes) {
                $attributeValue = Get-JatGenericHtmlAttribute `
                    -Tag $tag `
                    -Name $attribute

                if ($attributeValue -ieq $name) {
                    $content = Get-JatGenericHtmlAttribute `
                        -Tag $tag `
                        -Name 'content'

                    if (-not [string]::IsNullOrWhiteSpace($content)) {
                        return $content.Trim()
                    }
                }
            }
        }
    }

    return $null
}

function Get-JatGenericHtmlElementText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter(Mandatory)]
        [string]$TagName
    )

    $escapedTag = [regex]::Escape($TagName)

    $pattern = "(?is)<$escapedTag\b[^>]*>(?<content>.*?)</$escapedTag\s*>"

    $match = [regex]::Match($Html, $pattern)

    if (-not $match.Success) {
        return ''
    }

    return ConvertFrom-JatGenericHtmlText `
        -Value $match.Groups['content'].Value
}

function Get-JatGenericJsonLdObjects {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $objects = [System.Collections.Generic.List[object]]::new()

    $scripts = [regex]::Matches(
        $Html,
        '(?is)<script\b(?=[^>]*type\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'
    )

    foreach ($script in $scripts) {
        $jsonText = [System.Net.WebUtility]::HtmlDecode(
            $script.Groups['json'].Value
        ).Trim()

        if ([string]::IsNullOrWhiteSpace($jsonText)) {
            continue
        }

        try {
            $jsonObject = ConvertFrom-Json `
                -InputObject $jsonText `
                -AsHashtable `
                -Depth 64 `
                -ErrorAction Stop

            $objects.Add($jsonObject)
        }
        catch {
            # Invalid JSON-LD blocks are ignored.
        }
    }

    return ,@($objects.ToArray())
}

function Find-JatGenericJobPosting {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$InputObject
    )

    if ($null -eq $InputObject) {
        return $null
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        $type = $InputObject['@type']

        if ($null -ne $type) {
            $types = @($type)

            if ($types -contains 'JobPosting') {
                return $InputObject
            }
        }

        if ($InputObject.Contains('@graph')) {
            foreach ($item in @($InputObject['@graph'])) {
                $found = Find-JatGenericJobPosting -InputObject $item

                if ($null -ne $found) {
                    return $found
                }
            }
        }

        foreach ($value in $InputObject.Values) {
            if ($value -is [System.Collections.IDictionary] -or
                ($value -is [System.Collections.IEnumerable] -and
                 $value -isnot [string])) {

                $found = Find-JatGenericJobPosting -InputObject $value

                if ($null -ne $found) {
                    return $found
                }
            }
        }
    }
    elseif ($InputObject -is [System.Collections.IEnumerable] -and
            $InputObject -isnot [string]) {

        foreach ($item in $InputObject) {
            $found = Find-JatGenericJobPosting -InputObject $item

            if ($null -ne $found) {
                return $found
            }
        }
    }

    return $null
}

function Get-JatGenericJsonValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Object,

        [Parameter(Mandatory)]
        [string[]]$Path
    )

    $current = $Object

    foreach ($part in $Path) {
        if ($null -eq $current) {
            return $null
        }

        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($part)) {
                return $null
            }

            $current = $current[$part]
        }
        else {
            return $null
        }
    }

    return $current
}

function Get-JatGenericCompany {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$JobPosting,

        [Parameter(Mandatory)]
        [string]$Html
    )

    if ($null -ne $JobPosting) {
        $organization = $JobPosting['hiringOrganization']

        if ($organization -is [System.Collections.IDictionary]) {
            $name = [string]$organization['name']

            if (-not [string]::IsNullOrWhiteSpace($name)) {
                return $name.Trim()
            }
        }
        elseif ($organization -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($organization)) {
                return $organization.Trim()
            }
        }
    }

    $metaCompany = Get-JatGenericMetaContent `
        -Html $Html `
        -Names @(
            'company',
            'og:site_name',
            'employer'
        )

    if (-not [string]::IsNullOrWhiteSpace($metaCompany)) {
        return $metaCompany.Trim()
    }

    return ''
}

function Get-JatGenericLocation {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$JobPosting,

        [Parameter(Mandatory)]
        [string]$Html
    )

    if ($null -ne $JobPosting) {
        $jobLocation = $JobPosting['jobLocation']

        foreach ($locationItem in @($jobLocation)) {
            if ($locationItem -isnot [System.Collections.IDictionary]) {
                continue
            }

            $address = $locationItem['address']

            if ($address -isnot [System.Collections.IDictionary]) {
                continue
            }

            $parts = [System.Collections.Generic.List[string]]::new()

            foreach ($field in @(
                'addressLocality',
                'addressRegion',
                'postalCode',
                'addressCountry'
            )) {
                $value = $address[$field]

                if ($value -is [System.Collections.IDictionary]) {
                    if ($value.Contains('name')) {
                        $value = $value['name']
                    }
                    elseif ($value.Contains('value')) {
                        $value = $value['value']
                    }
                    elseif ($value.Contains('@value')) {
                        $value = $value['@value']
                    }
                    else {
                        $value = $null
                    }
                }

                if ($null -ne $value -and
                    -not [string]::IsNullOrWhiteSpace([string]$value)) {
                    $parts.Add([string]$value)
                }
            }

            if ($parts.Count -gt 0) {
                return ($parts.ToArray() -join ', ')
            }
        }
    }

    $metaLocation = Get-JatGenericMetaContent `
        -Html $Html `
        -Names @(
            'jobLocation',
            'location',
            'og:locality'
        )

    if (-not [string]::IsNullOrWhiteSpace($metaLocation)) {
        return $metaLocation.Trim()
    }

    return ''
}

function Get-JatGenericPublicationDate {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$JobPosting,

        [Parameter(Mandatory)]
        [string]$Html
    )

    $rawDate = $null

    if ($null -ne $JobPosting) {
        $rawDate = [string]$JobPosting['datePosted']
    }

    if ([string]::IsNullOrWhiteSpace($rawDate)) {
        $rawDate = Get-JatGenericMetaContent `
            -Html $Html `
            -Names @(
                'article:published_time',
                'datePublished',
                'date'
            )
    }

    if ([string]::IsNullOrWhiteSpace($rawDate)) {
        return ''
    }

    $parsedDate = [DateTimeOffset]::MinValue

    $success = [DateTimeOffset]::TryParse(
        $rawDate,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeUniversal,
        [ref]$parsedDate
    )

    if ($success) {
        return $parsedDate.ToString('yyyy-MM-dd')
    }

    return ''
}

function Get-JatGenericReference {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$JobPosting,

        [Parameter(Mandatory)]
        [string]$Html
    )

    if ($null -ne $JobPosting) {
        $identifier = $JobPosting['identifier']

        if ($identifier -is [System.Collections.IDictionary]) {
            $value = [string]$identifier['value']

            if (-not [string]::IsNullOrWhiteSpace($value)) {
                return $value.Trim()
            }
        }
        elseif ($identifier -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($identifier)) {
                return $identifier.Trim()
            }
        }
    }

    $metaReference = Get-JatGenericMetaContent `
        -Html $Html `
        -Names @(
            'jobReference',
            'identifier',
            'reference'
        )

    if (-not [string]::IsNullOrWhiteSpace($metaReference)) {
        return $metaReference.Trim()
    }

    return ''
}

function Get-JatGenericCanonicalUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter()]
        [AllowNull()]
        [string]$SourceUrl
    )

    $canonicalMatch = [regex]::Match(
        $Html,
        '(?is)<link\b(?=[^>]*rel\s*=\s*["'']canonical["''])[^>]*>'
    )

    if ($canonicalMatch.Success) {
        $canonical = Get-JatGenericHtmlAttribute `
            -Tag $canonicalMatch.Value `
            -Name 'href'

        if (-not [string]::IsNullOrWhiteSpace($canonical)) {
            try {
                if ([uri]::IsWellFormedUriString(
                    $canonical,
                    [UriKind]::Absolute
                )) {
                    return $canonical
                }

                if (-not [string]::IsNullOrWhiteSpace($SourceUrl)) {
                    return ([uri]::new(
                        [uri]$SourceUrl,
                        $canonical
                    )).AbsoluteUri
                }
            }
            catch {
                # Invalid canonical URLs are ignored.
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($SourceUrl)) {
        return $SourceUrl
    }

    return ''
}

# ============================================================
# Public module entry point
# ============================================================

function Invoke-JatModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context
    )

    try {
        $html = Get-JatGenericContextValue `
            -Context $Context `
            -Names @('Html', 'RawHtml', 'Content')

        if ($null -eq $html) {
            throw 'No HTML content was supplied.'
        }

        $html = [string]$html

        if ([string]::IsNullOrWhiteSpace($html)) {
            throw 'HTML content is empty.'
        }

        $sourceUrl = Get-JatGenericContextValue `
            -Context $Context `
            -Names @('SourceUrl', 'Url', 'OriginalUrl')

        $source = Get-JatGenericContextValue `
            -Context $Context `
            -Names @('Source', 'CaptureSource')

        if ([string]::IsNullOrWhiteSpace([string]$source)) {
            $source = 'GenericHtml'
        }

        # ----------------------------------------------------
        # JSON-LD extraction
        # ----------------------------------------------------

        $jsonObjects = @(
            Get-JatGenericJsonLdObjects -Html $html
        )

        $jobPosting = $null

        foreach ($jsonObject in $jsonObjects) {
            $jobPosting = Find-JatGenericJobPosting `
                -InputObject $jsonObject

            if ($null -ne $jobPosting) {
                break
            }
        }

        # ----------------------------------------------------
        # Job title
        # ----------------------------------------------------

        $jobTitle = ''

        if ($null -ne $jobPosting) {
            $jobTitle = [string]$jobPosting['title']
        }

        if ([string]::IsNullOrWhiteSpace($jobTitle)) {
            $jobTitle = Get-JatGenericMetaContent `
                -Html $html `
                -Names @(
                    'og:title',
                    'twitter:title'
                )
        }

        if ([string]::IsNullOrWhiteSpace($jobTitle)) {
            $jobTitle = Get-JatGenericHtmlElementText `
                -Html $html `
                -TagName 'h1'
        }

        if ([string]::IsNullOrWhiteSpace($jobTitle)) {
            $jobTitle = Get-JatGenericHtmlElementText `
                -Html $html `
                -TagName 'title'
        }

        $jobTitle = ConvertFrom-JatGenericHtmlText -Value $jobTitle

        # ----------------------------------------------------
        # Remaining fields
        # ----------------------------------------------------

        $company = Get-JatGenericCompany `
            -JobPosting $jobPosting `
            -Html $html

        $location = Get-JatGenericLocation `
            -JobPosting $jobPosting `
            -Html $html

        $publishedDate = Get-JatGenericPublicationDate `
            -JobPosting $jobPosting `
            -Html $html

        $reference = Get-JatGenericReference `
            -JobPosting $jobPosting `
            -Html $html

        $canonicalUrl = Get-JatGenericCanonicalUrl `
            -Html $html `
            -SourceUrl ([string]$sourceUrl)

        $description = ''

        if ($null -ne $jobPosting) {
            $description = ConvertFrom-JatGenericHtmlText `
                -Value ([string]$jobPosting['description'])
        }

        if ([string]::IsNullOrWhiteSpace($description)) {
            $description = Get-JatGenericMetaContent `
                -Html $html `
                -Names @('og:description', 'description')
        }

        # ----------------------------------------------------
        # Diagnostics
        # ----------------------------------------------------

        $diagnostics = [System.Collections.Generic.List[string]]::new()

        if ([string]::IsNullOrWhiteSpace($jobTitle)) {
            $diagnostics.Add('Job title could not be identified.')
        }

        if ([string]::IsNullOrWhiteSpace($company)) {
            $diagnostics.Add('Company could not be identified reliably.')
        }

        if ([string]::IsNullOrWhiteSpace($location)) {
            $diagnostics.Add('Location could not be identified.')
        }

        if ($null -eq $jobPosting) {
            $diagnostics.Add('No JobPosting JSON-LD object was found.')
        }

        $diagnostics.Add(
            'Generic extraction is in migration mode. Legacy fallback remains enabled.'
        )

        # ----------------------------------------------------
        # Result
        # ----------------------------------------------------

        $data = [ordered]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $reference
            PublishedDate = $publishedDate
            Source = [string]$source

            CanonicalUrl = $canonicalUrl
            Description = $description

            ExtractionModule = 'Extraction.GenericHtml'
            ExtractionWarning = ($diagnostics.ToArray() -join ' ')
        }

        return New-JatModuleResult `
            -ModuleId 'Extraction.GenericHtml' `
            -Status 'Partial' `
            -Data $data `
            -Diagnostics $diagnostics.ToArray() `
            -NeedsLegacyFallback $true
    }
    catch {
        return New-JatModuleResult `
            -ModuleId 'Extraction.GenericHtml' `
            -Status 'Failed' `
            -Data $null `
            -Diagnostics @($_.Exception.Message) `
            -NeedsLegacyFallback $true
    }
}

Export-ModuleMember -Function @('Invoke-JatModule')