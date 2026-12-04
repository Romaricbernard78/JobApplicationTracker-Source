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

function Repair-JatGenericMojibake {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    # Keep the legacy repair table identical while expressing broken UTF-8
    # sequences as code points, so the module source remains encoding-safe.
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A9), [string][char]0x00E9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A8), [string][char]0x00E8)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AA), [string][char]0x00EA)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AB), [string][char]0x00EB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A0), [string][char]0x00E0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A2), [string][char]0x00E2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AE), [string][char]0x00EE)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AF), [string][char]0x00EF)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B4), [string][char]0x00F4)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B6), [string][char]0x00F6)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B9), [string][char]0x00F9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BB), [string][char]0x00FB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BC), [string][char]0x00FC)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A7), [string][char]0x00E7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2030), [string][char]0x00C9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x20AC), [string][char]0x00C0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2021), [string][char]0x00C7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201A), [string][char]0x00C2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201D), [string][char]0x00D4)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x2122), [string][char]0x2019)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x0153), [string][char]0x201C)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x009D), [string][char]0x201D)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201C), [string][char]0x2013)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201D), [string][char]0x2014)

    return $Text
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

    return (Repair-JatGenericMojibake -Text $text).Trim()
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

            if (@($types | Where-Object {
                ([string]$_ -replace '^.*/', '') -eq 'JobPosting'
            }).Count -gt 0) {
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
        $locationValues = [System.Collections.Generic.List[string]]::new()

        foreach ($locationItem in @($jobLocation)) {
            if ($locationItem -isnot [System.Collections.IDictionary]) {
                continue
            }

            $address = $locationItem['address']
            if ($address -is [string] -and -not [string]::IsNullOrWhiteSpace($address)) {
                $locationValues.Add($address.Trim())
                continue
            }

            if ($address -isnot [System.Collections.IDictionary]) {
                continue
            }

            $city = [string]$address['addressLocality']
            $postal = [string]$address['postalCode']
            $region = [string]$address['addressRegion']
            $country = $address['addressCountry']

            if ($country -is [System.Collections.IDictionary]) {
                $countryName = [string]$country['name']
                if (-not $countryName) { $countryName = [string]$country['value'] }
                if (-not $countryName) { $countryName = [string]$country['@value'] }
                $country = $countryName
            }else {
                $country = [string]$country
            }

            $location = ''
            if ($city -and $postal) {
                $location = "$city ($postal)"
            }elseif ($city) {
                $location = $city
            }elseif ($postal) {
                $location = $postal
            }

            $locationParts = [System.Collections.Generic.List[string]]::new()
            if ($location) {
                $locationParts.Add($location)
            }
            if ($region -and $region -ne $city) {
                $locationParts.Add($region)
            }

            $location = $locationParts -join ', '
            if (-not $location -and $country) {
                $location = $country
            }

            if ($location -and $country -and $country -notin @('FR', 'France') -and
                $location -notmatch [regex]::Escape($country)) {
                $location = "$location, $country"
            }

            if ($location) {
                $locationValues.Add($location)
            }
        }

        if ($locationValues.Count -gt 0) {
            return (@($locationValues | Select-Object -Unique) -join ' / ')
        }
    }

    $metaLocation = Get-JatGenericMetaContent `
        -Html $Html `
        -Names @(
            'jobLocation',
            'location',
            'og:locality',
            'geo.placename'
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
                'datePosted',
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

    if ($rawDate -match '^\d{4}-\d{2}-\d{2}') {
        return $Matches[0]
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
            if ([string]::IsNullOrWhiteSpace($value)) {
                $value = [string]$identifier['name']
            }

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
            'job:identifier',
            'identifier',
            'reference'
        )

    if (-not [string]::IsNullOrWhiteSpace($metaReference)) {
        return $metaReference.Trim()
    }

    return ''
}

function Get-JatGenericApplyUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter()]
        [AllowNull()]
        [string]$SourceUrl
    )

    if ([string]::IsNullOrWhiteSpace($SourceUrl)) { return '' }

    $anchorPattern = '(?is)<a\b(?<attrs>[^>]*)>(?<text>.*?)</a>'
    foreach ($anchor in [regex]::Matches($Html, $anchorPattern)) {
        $attributes = $anchor.Groups['attrs'].Value
        $linkText = [regex]::Replace($anchor.Groups['text'].Value, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        $hrefMatch = [regex]::Match(
            $attributes,
            '(?i)\bhref\s*=\s*["''](?<url>[^"'']+)["'']'
        )
        if (-not $hrefMatch.Success) { continue }

        $classMatch = [regex]::Match(
            $attributes,
            '(?i)\bclass\s*=\s*["''](?<value>[^"'']*)["'']'
        )
        $className = $classMatch.Groups['value'].Value

        $isApplyLink = (
            $linkText -match '(?i)\b(postuler|candidater|apply|apply now|submit application)\b' -or
            $className -match '(?i)\b(apply|application|postuler)\b'
        )
        if (-not $isApplyLink) { continue }

        $candidateUrl = [System.Net.WebUtility]::HtmlDecode(
            $hrefMatch.Groups['url'].Value
        ).Trim()
        if ($candidateUrl -match '^(?i)(javascript:|mailto:|tel:)') { continue }

        try {
            $baseUri = [uri]$SourceUrl
            if ($baseUri.Scheme -notin @('http', 'https')) { continue }
            $resolvedUri = [uri]::new($baseUri, $candidateUrl)
            if ($resolvedUri.Scheme -in @('http', 'https')) {
                return $resolvedUri.AbsoluteUri
            }
        }
        catch {
            continue
        }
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

    $openGraphUrl = Get-JatGenericMetaContent -Html $Html -Names @('og:url')
    if (-not [string]::IsNullOrWhiteSpace($openGraphUrl)) {
        try {
            if ([uri]::IsWellFormedUriString($openGraphUrl, [UriKind]::Absolute)) {
                $openGraphUri = [uri]$openGraphUrl
                if ($openGraphUri.Scheme -in @('http', 'https')) {
                    return $openGraphUri.AbsoluteUri
                }
            }
            elseif (-not [string]::IsNullOrWhiteSpace($SourceUrl)) {
                $resolvedOpenGraphUri = [uri]::new([uri]$SourceUrl, $openGraphUrl)
                if ($resolvedOpenGraphUri.Scheme -in @('http', 'https')) {
                    return $resolvedOpenGraphUri.AbsoluteUri
                }
            }
        }
        catch {
            # Invalid Open Graph canonical URLs are ignored.
        }
    }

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
                -TagName 'title'
        }

        if ([string]::IsNullOrWhiteSpace($jobTitle)) {
            $jobTitle = Get-JatGenericHtmlElementText `
                -Html $html `
                -TagName 'h1'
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

        $applyUrl = Get-JatGenericApplyUrl `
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

        # Apply the same final text repair used by the legacy extractor.
        $company = Repair-JatGenericMojibake -Text ([string]$company)
        $jobTitle = Repair-JatGenericMojibake -Text ([string]$jobTitle)
        $location = Repair-JatGenericMojibake -Text ([string]$location)
        $reference = Repair-JatGenericMojibake -Text ([string]$reference)
        $publishedDate = Repair-JatGenericMojibake -Text ([string]$publishedDate)
        $source = Repair-JatGenericMojibake -Text ([string]$source)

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
        $diagnostics.Add(
            'Remaining legacy parity blockers: public ATS API transport still uses the host-side legacy HTTP helper and needs an Engine-managed HTTP service, plus full parity validation on real captured pages. Database-driven SiteExtractionRules and API response mapping are handled through host context operations and Extraction.SiteRules; Generic Apply URL extraction and LinkedIn supplemental metadata run in their dedicated children.'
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
            ApplyUrl = $applyUrl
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