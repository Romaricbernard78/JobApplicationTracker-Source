Set-StrictMode -Version Latest

# ============================================================================
# JobApplicationTracker - LinkedIn Extraction Module
# Module ID: Extraction.LinkedIn
# Contract Version: 1
# ============================================================================

function Get-JatLinkedInContextValue {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Context,

        [Parameter(Mandatory)]
        [string[]]$Names,

        [object]$DefaultValue = $null
    )

    foreach ($name in $Names) {
        if (-not $Context.Contains($name)) {
            continue
        }

        $value = $Context[$name]

        if ($null -eq $value) {
            continue
        }

        if (
            $value -is [string] -and
            [string]::IsNullOrWhiteSpace($value)
        ) {
            continue
        }

        return $value
    }

    return $DefaultValue
}


function Get-JatLinkedInMetaContent {
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter(Mandatory)]
        [string]$Name
    )

    # Match complete meta tags, including quoted values containing ">".
    $metaPattern = '<meta\b(?<attributes>(?:"[^"]*"|''[^'']*''|[^''">])*)>'

    # Match individual HTML attributes.
    $attributePattern = '(?<name>[^\s=/>]+)\s*=\s*(?:"(?<double>[^"]*)"|''(?<single>[^'']*)''|(?<unquoted>[^\s>]+))'

    $metaTags = [regex]::Matches(
        $Html,
        $metaPattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    foreach ($metaTag in $metaTags) {

        $attributes = @{}

        $attributeMatches = [regex]::Matches(
            $metaTag.Groups['attributes'].Value,
            $attributePattern,
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
        )

        foreach ($attributeMatch in $attributeMatches) {

            $attributeName = $attributeMatch.Groups['name'].Value

            if ($attributeMatch.Groups['double'].Success) {
                $attributeValue = $attributeMatch.Groups['double'].Value
            }
            elseif ($attributeMatch.Groups['single'].Success) {
                $attributeValue = $attributeMatch.Groups['single'].Value
            }
            else {
                $attributeValue = $attributeMatch.Groups['unquoted'].Value
            }

            if (-not $attributes.ContainsKey($attributeName)) {
                $attributes[$attributeName] = $attributeValue
            }
        }

        # Match only the exact name or property attribute.
        $nameMatches = (
            ($attributes.ContainsKey('name') -and $attributes['name'] -ieq $Name) -or
            ($attributes.ContainsKey('property') -and $attributes['property'] -ieq $Name)
        )

        if (-not $nameMatches) {
            continue
        }

        if (-not $attributes.ContainsKey('content')) {
            continue
        }

        return [System.Net.WebUtility]::HtmlDecode(
            $attributes['content']
        ).Trim()
    }

    return ''
}

function Get-JatLinkedInNormalizedUrlKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
		[AllowEmptyString()]
		[string]$Url
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return ''
    }

    try {
        $decodedUrl = [System.Net.WebUtility]::HtmlDecode($Url.Trim())

        $uri = $null

        if (-not [uri]::TryCreate(
            $decodedUrl,
            [UriKind]::Absolute,
            [ref]$uri
        )) {
            return ''
        }

        if ($uri.Scheme -notin @('http', 'https')) {
            return ''
        }

        $hostName = $uri.IdnHost.ToLowerInvariant()

        if ($hostName.StartsWith('www.')) {
            $hostName = $hostName.Substring(4)
        }

        $path = [uri]::UnescapeDataString($uri.AbsolutePath).TrimEnd('/')

        # Keep the exact legacy key semantics during migration: only the
        # language suffixes already recognized by the application are removed.
        if ($hostName -match '(?i)(^|\.)intervieweb\.it$') {
            $path = $path -replace '(?i)/(fr|en|it|de|es|nl|pt)$', ''
        }

        if ([string]::IsNullOrWhiteSpace($path)) {
            $path = '/'
        }

        return ($hostName + $path).ToLowerInvariant()
    }
    catch {
        return ''
    }
}

function Get-JatLinkedInExternalEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [string]$LinkedInUrl = ''
    )

    $result = [ordered]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        PartnerHost = ''
        LinkedInUrl = $LinkedInUrl
    }

    # Match the legacy extractor: only the actual LinkedIn Apply button is
    # evidence. An unrelated external link must never become an ATS target.
    $anchorMatches = [regex]::Matches(
        $Html,
        '(?is)<a\b[^>]*>.*?</a>'
    )

    $applyDestinations = @{}

    foreach ($anchorMatch in $anchorMatches) {
        $anchorHtml = $anchorMatch.Value
        $linkText = [regex]::Replace($anchorHtml, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        $ariaMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']'
        )
        $ariaLabel = ''
        if ($ariaMatch.Success) {
            $ariaLabel = [System.Net.WebUtility]::HtmlDecode(
                $ariaMatch.Groups['value'].Value
            ).Trim()
        }

        $isApplyButton = (
            $linkText -eq 'Postuler' -or
            $ariaLabel -match '(?i)^Postuler sur\b'
        )
        if (-not $isApplyButton) { continue }

        $hrefMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']'
        )
        if (-not $hrefMatch.Success) { continue }

        $href = [System.Net.WebUtility]::HtmlDecode(
            $hrefMatch.Groups['href'].Value
        ).Trim()
        if (-not $href) { continue }

        try {
            $outerUri = [uri]$href
            if ($outerUri.Scheme -notin @('http', 'https')) { continue }
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') { continue }
            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') { continue }

            # Decode only the destination parameter, not the complete wrapper.
            $destinationMatch = [regex]::Match(
                $href,
                '(?i)(?:\?|&)url=(?<destination>[^&]*)'
            )
            if (
                -not $destinationMatch.Success -or
                [string]::IsNullOrWhiteSpace($destinationMatch.Groups['destination'].Value)
            ) { continue }

            $candidateUrl = [uri]::UnescapeDataString(
                $destinationMatch.Groups['destination'].Value
            )
            $uri = [uri]$candidateUrl
            if ($uri.Scheme -notin @('http', 'https')) { continue }
            if ($uri.Host -match '(?i)(^|\.)linkedin\.com$') { continue }

            # Reject static resources, session/form tokens and application forms.
            if ($uri.Host -match '(?i)(^|\.)(licdn\.com|licdn\.net|linkedinusercontent\.com|akamaihd\.net)$') { continue }
            if ($uri.Host -match '(?i)^(static|media|image|images|px)\.') { continue }
            if ($uri.AbsolutePath -match '(?i)\.(css|js|png|jpe?g|gif|svg|webp|woff2?|ttf|ico)(?:$|\?)') { continue }
            if ($uri.Query -match '(?i)(CSRFToken|CSRFHash|session|token)=') { continue }
            if ($uri.AbsolutePath -match '(?i)(candidateuser|applyform|application-form|/apply(?:/|$)|/login|/register)') { continue }

            $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + $uri.AbsolutePath.TrimEnd('/')
            if ($stableUrl -notmatch '^https?://[^/]+/.+') {
                $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + '/'
            }

            # Preserve Intervieweb's language query in the navigable URL.
            if ($uri.Host -match '(?i)(^|\.)intervieweb\.it$') {
                $languageMatch = [regex]::Match(
                    $uri.Query,
                    '(?i)(?:\?|&)l=(?<language>[A-Za-z-]+)'
                )
                if ($languageMatch.Success) {
                    $stableUrl += '?l=' + $languageMatch.Groups['language'].Value
                }
            }

            $key = Get-JatLinkedInNormalizedUrlKey -Url $stableUrl
            if ($key -and -not $applyDestinations.ContainsKey($key)) {
                $applyDestinations[$key] = [PSCustomObject]@{
                    PartnerUrl = $stableUrl
                    PartnerUrlKey = $key
                    PartnerHost = $uri.Host.ToLowerInvariant()
                }
            }
        }
        catch {
            continue
        }
    }

    # Ambiguous Apply buttons are not reliable association evidence.
    if ($applyDestinations.Count -ne 1) {
        return [PSCustomObject]$result
    }

    $destination = @($applyDestinations.Values)[0]
    $result.PartnerUrl = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost = $destination.PartnerHost

    return [PSCustomObject]$result
}

function Get-JatLinkedInCanonicalUrl {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$Html
    )

    $jobId = ''
    $uri = $null

    # --------------------------------------------------------------------
    # Validate the source URL
    # --------------------------------------------------------------------

    if (
        -not [string]::IsNullOrWhiteSpace($Url) -and
        [uri]::TryCreate(
            $Url,
            [System.UriKind]::Absolute,
            [ref]$uri
        )
    ) {
        $isHttp = $uri.Scheme -in @('http', 'https')

        $isLinkedInHost = (
            $uri.Host -ieq 'linkedin.com' -or
            $uri.Host.EndsWith(
                '.linkedin.com',
                [System.StringComparison]::OrdinalIgnoreCase
            )
        )

        if ($isHttp -and $isLinkedInHost) {

            if ($uri.AbsolutePath -match '(?i)/jobs/view/(?<id>\d+)') {
                $jobId = $matches.id
            }
        }
        else {
            $uri = $null
        }
    }

    # --------------------------------------------------------------------
    # Fallback 1: explicit capture metadata
    # --------------------------------------------------------------------

    if (
		-not $jobId -and
		-not [string]::IsNullOrWhiteSpace($Html)
	) {

		$metaJobId = Get-JatLinkedInMetaContent `
			-Html $Html `
			-Name 'jat-job-id'

		if ($metaJobId -match '^\d+$') {
			$jobId = $metaJobId
		}
	}

    # --------------------------------------------------------------------
    # Fallback 2: LinkedIn job URL found in HTML
    # --------------------------------------------------------------------

    if (-not $jobId) {

        $match = [regex]::Match(
            $Html,
            '(?i)linkedin\.com/jobs/view/(?<id>\d+)'
        )

        if ($match.Success) {
            $jobId = $match.Groups['id'].Value
        }
    }

    # --------------------------------------------------------------------
    # Build canonical URL
    # --------------------------------------------------------------------

    if ($jobId) {
        return "https://www.linkedin.com/jobs/view/$jobId/"
    }

    # --------------------------------------------------------------------
    # Fallback 3: preserve a valid LinkedIn URL without a job ID
    # --------------------------------------------------------------------

    if (
        $null -ne $uri -and
        $uri.Scheme -in @('http', 'https')
    ) {
        return $uri.GetLeftPart([System.UriPartial]::Path)
    }

    return ''
}

function Get-JatLinkedInRelativePublicationDate {
    param(
        [string]$Html,
        [string]$CaptureDate
    )

    $result = [ordered]@{
        Location = ''
        PublishedDate = ''
        Republished = $false
    }

    # Read the date only from the adjacent location/date header.
	$pattern = '(?is)<span[^>]*>(?<location>[^<]+)</span><span[^>]*>\s*</span>\s*·\s*<span[^>]*>\s*</span><span[^>]*>(?<date>[^<]+)</span>'
	
    $match = [regex]::Match($Html, $pattern)

    if (-not $match.Success) {
        return [PSCustomObject]$result
    }

    $result.Location = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['location'].Value
    ).Trim()

    $dateText = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['date'].Value
    ).Trim()

    $result.Republished = (
        $dateText -match '(?i)^(?:Republication|Reposted|Republiée)\s+'
    )

    if ($result.Republished) {
        return [PSCustomObject]$result
    }

    if ($dateText -match '(?i)il y a\s+(?<n>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)s?') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    elseif ($dateText -match '(?i)(?<n>\d+)\s+(?<unit>minute|hour|day|week|month|year)s?\s+ago') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    else {
        return [PSCustomObject]$result
    }

    $referenceDate = Get-Date

    if ($CaptureDate) {
        try {
            $referenceDate = (
                [DateTimeOffset]::Parse($CaptureDate)
            ).LocalDateTime
        }
        catch {
            # Keep the local current date when capture metadata is invalid.
        }
    }

    switch -Regex ($unit) {
        '^(minute|minutes)$' {
            $date = $referenceDate.AddMinutes(-$number)
            break
        }
        '^(heure|hour|hours)$' {
            $date = $referenceDate.AddHours(-$number)
            break
        }
        '^(jour|day|days)$' {
            $date = $referenceDate.AddDays(-$number)
            break
        }
        '^(semaine|week|weeks)$' {
            $date = $referenceDate.AddDays(-7 * $number)
            break
        }
        '^(mois|month|months)$' {
            $date = $referenceDate.AddMonths(-$number)
            break
        }
        '^(an|year|years)$' {
            $date = $referenceDate.AddYears(-$number)
            break
        }
    }

    $result.PublishedDate = $date.ToString('yyyy-MM-dd')

    return [PSCustomObject]$result
}


function Get-JatLinkedInJsonLdFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $result = [ordered]@{
        Company = ''
        JobTitle = ''
        Location = ''
        PublishedDate = ''
    }

    $scriptPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'

    $scripts = [regex]::Matches(
        $Html,
        $scriptPattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    foreach ($scriptTag in $scripts) {
        try {
            $jsonText = [System.Net.WebUtility]::HtmlDecode(
                $scriptTag.Groups['json'].Value.Trim()
            )

            $data = ConvertFrom-Json `
                -InputObject $jsonText `
                -AsHashtable `
                -ErrorAction Stop

            # Traverse every dictionary and collection, including nested @graph nodes.
            $pendingNodes = [System.Collections.Generic.Stack[object]]::new()

            if ($null -ne $data) {
                $pendingNodes.Push($data)
            }

            while ($pendingNodes.Count -gt 0) {
                $node = $pendingNodes.Pop()

                if ($null -eq $node) {
                    continue
                }

                if ($node -is [System.Collections.IDictionary]) {

                    $typeValues = @(
                        $node['@type'] | ForEach-Object {
                            [string]$_
                        }
                    )

                    $isJobPosting = $false

                    foreach ($typeValue in $typeValues) {
                        if ($typeValue -match '(?i)(^|/)JobPosting$') {
                            $isJobPosting = $true
                            break
                        }
                    }

                    if ($isJobPosting) {

                        if (-not $result.JobTitle -and $node['title']) {
                            $result.JobTitle = [string]$node['title']
                        }

                        if (-not $result.Company -and $node['hiringOrganization']) {
                            foreach ($organization in @($node['hiringOrganization'])) {

                                if ($organization -is [System.Collections.IDictionary]) {
                                    if ($organization['name']) {
                                        $result.Company = [string]$organization['name']
                                        break
                                    }
                                }
                                elseif ($organization -is [string]) {
                                    if (-not [string]::IsNullOrWhiteSpace($organization)) {
                                        $result.Company = $organization
                                        break
                                    }
                                }
                            }
                        }

                        if (-not $result.PublishedDate -and $node['datePosted']) {
                            try {
                                $result.PublishedDate = (
                                    [DateTimeOffset]::Parse(
                                        [string]$node['datePosted']
                                    )
                                ).ToString('yyyy-MM-dd')
                            }
                            catch {
                                # Preserve a valid ISO date prefix, matching the legacy extractor.
                                if ([string]$node['datePosted'] -match '^\d{4}-\d{2}-\d{2}') {
                                    $result.PublishedDate = $matches[0]
                                }
                            }
                        }

                        if (-not $result.Location -and $node['jobLocation']) {
                            $locationValues = [System.Collections.Generic.List[string]]::new()

                            foreach ($place in @($node['jobLocation'])) {
                                if ($place -isnot [System.Collections.IDictionary]) { continue }

                                $address = $place['address']
                                if ($address -is [string] -and -not [string]::IsNullOrWhiteSpace($address)) {
                                    $locationValues.Add($address.Trim())
                                    continue
                                }
                                if ($address -isnot [System.Collections.IDictionary]) { continue }

                                $city = [string]$address['addressLocality']
                                $region = [string]$address['addressRegion']
                                $postal = [string]$address['postalCode']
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
                                if ($city -and $postal) { $location = "$city ($postal)" }
                                elseif ($city) { $location = $city }
                                elseif ($postal) { $location = $postal }

                                $locationParts = [System.Collections.Generic.List[string]]::new()
                                if ($location) { $locationParts.Add($location) }
                                if ($region -and $region -ne $city) { $locationParts.Add($region) }

                                $location = $locationParts -join ', '
                                if (-not $location -and $country) { $location = $country }
                                if (
                                    $location -and $country -and
                                    $country -notin @('FR', 'France') -and
                                    $location -notmatch [regex]::Escape($country)
                                ) {
                                    $location = "$location, $country"
                                }

                                if ($location) { $locationValues.Add($location) }
                            }

                            if ($locationValues.Count -gt 0) {
                                $result.Location = @($locationValues | Select-Object -Unique) -join ' / '
                            }
                        }
                    }

                    # Continue traversing all dictionary values.
                    foreach ($value in $node.Values) {
                        if ($null -ne $value) {
                            $pendingNodes.Push($value)
                        }
                    }
                }
                elseif (
                    $node -is [System.Collections.IEnumerable] -and
                    $node -isnot [string]
                ) {
                    foreach ($item in $node) {
                        if ($null -ne $item) {
                            $pendingNodes.Push($item)
                        }
                    }
                }
            }
        }
        catch {
            # Invalid JSON-LD blocks are ignored.
            continue
        }
    }

    return [PSCustomObject]$result
}

function Invoke-JatModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context
    )

    $diagnostics = [System.Collections.Generic.List[string]]::new()

    try {

        # --------------------------------------------------------------------
        # Input
        # --------------------------------------------------------------------

        $html = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Html', 'RawHtml', 'Content') `
            -DefaultValue '')

        $sourceUrl = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('SourceUrl', 'Url', 'OriginalUrl') `
            -DefaultValue '')

        $source = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Source', 'CaptureSource') `
            -DefaultValue '')

        $captureDate = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('CaptureDate', 'CapturedAt') `
            -DefaultValue '')

        if (-not $html) {
            return New-JatModuleResult `
                -ModuleId 'Extraction.LinkedIn' `
                -Status 'Failed' `
                -Data $null `
                -Diagnostics @('HTML input is empty.') `
                -NeedsLegacyFallback $true
        }

        # --------------------------------------------------------------------
        # Source validation
        # --------------------------------------------------------------------

        $metadataUrl = Get-JatLinkedInMetaContent `
            -Html $html `
            -Name 'jat-source-url'

        if (-not $sourceUrl -and $metadataUrl) {
            $sourceUrl = $metadataUrl
        }

        if (-not $source) {
            $source = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-source'
        }

        # An explicitly declared capture source takes priority over the URL.
		if (-not [string]::IsNullOrWhiteSpace($source)) {
			if ($source -ine 'linkedin') {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}
		else {
			# When the source is missing, identify LinkedIn from the URL hostname.
			$isLinkedInUrl = $false

			if (-not [string]::IsNullOrWhiteSpace($sourceUrl)) {
				$parsedSourceUri = $null

				if ([System.Uri]::TryCreate(
					$sourceUrl,
					[System.UriKind]::Absolute,
					[ref]$parsedSourceUri
				)) {
					if (
						$parsedSourceUri.Scheme -in @('http', 'https') -and
						(
							$parsedSourceUri.IdnHost -ieq 'linkedin.com' -or
							$parsedSourceUri.IdnHost.EndsWith('.linkedin.com', [System.StringComparison]::OrdinalIgnoreCase)
						)
					) {
						$isLinkedInUrl = $true
					}
				}
			}

			if (-not $isLinkedInUrl) {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}

        # --------------------------------------------------------------------
        # Capture metadata
        # --------------------------------------------------------------------

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-captured-at'
        }

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-date'
        }

        # --------------------------------------------------------------------
        # LinkedIn URL
        # --------------------------------------------------------------------

        $linkedInUrl = Get-JatLinkedInCanonicalUrl `
            -Url $sourceUrl `
            -Html $html

        $jobId = ''

        if ($linkedInUrl -match '/jobs/view/(?<id>\d+)') {
            $jobId = $matches.id
        }

        # --------------------------------------------------------------------
        # Structured extraction
        # --------------------------------------------------------------------

        $jsonLd = Get-JatLinkedInJsonLdFields -Html $html

		$company = [string]$jsonLd.Company
		$location = [string]$jsonLd.Location
		$publishedDate = [string]$jsonLd.PublishedDate

        # Match the legacy precedence: JSON-LD first, then page metadata,
        # then visible page content. The details panel must not override JSON-LD.
        $jobTitle = [string]$jsonLd.JobTitle
        $company = [string]$jsonLd.Company

        $pageTitle = ''
        $titleTagMatch = [regex]::Match(
            $html,
            '(?is)<title\b[^>]*>(?<value>.*?)</title>'
        )
        if ($titleTagMatch.Success) {
            $pageTitle = [regex]::Replace($titleTagMatch.Groups['value'].Value, '<[^>]+>', ' ')
            $pageTitle = [System.Net.WebUtility]::HtmlDecode($pageTitle).Trim()
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'og:title'
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'twitter:title'
        }

        if ($pageTitle -match '(?is)^(?<job>.+?)\s*\|\s*(?<company>[^|]+?)\s*\|\s*LinkedIn(?:\.com)?$') {
            if (-not $jobTitle) { $jobTitle = $matches.job.Trim() }
            if (-not $company) { $company = $matches.company.Trim() }
        }

        if (-not $jobTitle -and $pageTitle) {
            $jobTitle = $pageTitle -replace '\s*[|–—-]\s*LinkedIn\s*$', ''
        }

        # Fallback to the title in the LinkedIn details panel.
        if (-not $jobTitle) {
            $detailsPanelMatch = [regex]::Match(
                $html,
                '(?is)data-testid\s*=\s*["'']lazy-column["'']'
            )
            if ($detailsPanelMatch.Success) {
                $panelStart = $detailsPanelMatch.Index + $detailsPanelMatch.Length
                $aboutHeadingMatch = [regex]::Match(
                    $html.Substring($panelStart),
                    "(?is)<h2\b[^>]*>\s*À\s*propos\s+de\s+l['’]offre\s+d['’]emploi\s*</h2>"
                )
                if ($aboutHeadingMatch.Success) {
                    $panelHeaderHtml = $html.Substring($panelStart, $aboutHeadingMatch.Index)
                    $titleParagraphMatch = [regex]::Match(
                        $panelHeaderHtml,
                        '(?is)<p\b[^>]*>\s*(?<title>[^<]+)'
                    )
                    if ($titleParagraphMatch.Success) {
                        $jobTitle = [System.Net.WebUtility]::HtmlDecode(
                            $titleParagraphMatch.Groups['title'].Value
                        ).Trim()
                    }
                }
            }
        }

        # Last visible fallback: H1.
        if (-not $jobTitle) {
            $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
            if ($titleMatch.Success) {
                $jobTitle = [regex]::Replace($titleMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $jobTitle = [System.Net.WebUtility]::HtmlDecode($jobTitle)
                $jobTitle = [regex]::Replace($jobTitle, '\s+', ' ').Trim()
            }
        }

        # Legacy company fallback from the first non-UI aria-label.
        if (-not $company) {
            $ariaMatches = [regex]::Matches(
                $html,
                '(?is)aria-label\s*=\s*["''](?<value>[^"'']+)["'']'
            )
            foreach ($ariaMatch in $ariaMatches) {
                $candidate = [System.Net.WebUtility]::HtmlDecode(
                    $ariaMatch.Groups['value'].Value
                ).Trim()
                if (
                    $candidate -and
                    $candidate -notmatch '(?i)LinkedIn|Postuler|Apply|^(Menu|Accueil|Home|Search|Recherche|Close|Fermer)$'
                ) {
                    $company = $candidate
                    break
                }
            }
        }

        # Additional structured page fallback from company links.
        if (-not $company) {
            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )
            if ($companyMatch.Success) {
                $company = [regex]::Replace($companyMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $company = [System.Net.WebUtility]::HtmlDecode($company)
                $company = [regex]::Replace($company, '\s+', ' ').Trim()
            }
        }

        # Company fallback from LinkedIn company links.
        if (-not $company) {

            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )

            if ($companyMatch.Success) {

                $company = [regex]::Replace(
                    $companyMatch.Groups['value'].Value,
                    '<[^>]+>',
                    ' '
                )

                $company = [System.Net.WebUtility]::HtmlDecode(
                    $company
                )

                $company = [regex]::Replace(
                    $company,
                    '\s+',
                    ' '
                ).Trim()
            }
        }

        # Location and relative publication date.
        $relativeDate = Get-JatLinkedInRelativePublicationDate `
            -Html $html `
            -CaptureDate $captureDate

        if ($relativeDate.Republished) {
            $publishedDate = ''
        }
        elseif ($relativeDate.PublishedDate) {
            $publishedDate = $relativeDate.PublishedDate
        }

        # The legacy extractor gives LinkedIn's adjacent header location priority
        # over JSON-LD location when that header is present.
        if ($relativeDate.Location) {
            $location = $relativeDate.Location
        }

        # --------------------------------------------------------------------
        # Application click detection
        # --------------------------------------------------------------------

        $clickedApply = [regex]::IsMatch(
            $html,
            '(?is)Clic\s+de\s+candidature|Avez-vous\s+termin[eé]\s+de\s+postuler'
        )

        # --------------------------------------------------------------------
        # External partner evidence
        # --------------------------------------------------------------------

        $externalEvidence = Get-JatLinkedInExternalEvidence `
            -Html $html `
            -LinkedInUrl $linkedInUrl

        # --------------------------------------------------------------------
        # Page availability
        # --------------------------------------------------------------------

        $extractionWarning = ''

        if ($html -match '(?i)Cette offre (?:d''emploi )?n''est plus disponible|job is no longer available|This job is no longer available') {
            $extractionWarning = 'Page LinkedIn expirée ou annonce indisponible.'
        }
		
		# --------------------------------------------------------------------
        # Reference
        # --------------------------------------------------------------------
		$ref = ''
		#if (-not [string]::IsNullOrWhiteSpace(
		#		[string]$externalEvidence.PartnerUrl
		#	)) {
		#		$ref = $jobId
		#	}

        # --------------------------------------------------------------------
        # Final data
        # --------------------------------------------------------------------

        $data = [ordered]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $ref
            PublishedDate = $publishedDate
            Source = 'LinkedIn'

            LinkedInJobId = $jobId
            LinkedInUrl = $linkedInUrl

            ApplyUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrlKey = [string]$externalEvidence.PartnerUrlKey
            PartnerHost = [string]$externalEvidence.PartnerHost

            Republished = [bool]$relativeDate.Republished
            Clic_postuler = $clickedApply
            ExtractionWarning = $extractionWarning
        }

        # --------------------------------------------------------------------
        # Diagnostics
        # --------------------------------------------------------------------

        if (-not $jobTitle) {
            $diagnostics.Add('Job title was not extracted.')
        }

        if (-not $company) {
            $diagnostics.Add('Hiring company was not identified.')
        }

        if (-not $linkedInUrl) {
            $diagnostics.Add('Canonical LinkedIn URL was not identified.')
        }

        if (-not $externalEvidence.PartnerUrl) {
            $diagnostics.Add('No stable external job listing URL was identified.')
        }

        # The legacy extractor remains enabled until full parity is validated.
        $diagnostics.Add(
            'Legacy fallback is intentionally enabled during the migration phase.'
        )

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Partial' `
            -Data $data `
            -Diagnostics @($diagnostics.ToArray()) `
            -NeedsLegacyFallback $true
    }
    catch {

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Failed' `
            -Data $null `
            -Diagnostics @(
                "LinkedIn extraction failed: $($_.Exception.Message)"
            ) `
            -NeedsLegacyFallback $true
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatModule'
)) {
            $path = $path -replace '(?i)/(fr|en|it|de|es|nl|pt)
    }
    catch {
        return ''
    }
}

function Get-JatLinkedInExternalEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [string]$LinkedInUrl = ''
    )

    $result = [ordered]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        PartnerHost = ''
        LinkedInUrl = $LinkedInUrl
    }

    # Match the legacy extractor: only the actual LinkedIn Apply button is
    # evidence. An unrelated external link must never become an ATS target.
    $anchorMatches = [regex]::Matches(
        $Html,
        '(?is)<a\b[^>]*>.*?</a>'
    )

    $applyDestinations = @{}

    foreach ($anchorMatch in $anchorMatches) {
        $anchorHtml = $anchorMatch.Value
        $linkText = [regex]::Replace($anchorHtml, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        $ariaMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']'
        )
        $ariaLabel = ''
        if ($ariaMatch.Success) {
            $ariaLabel = [System.Net.WebUtility]::HtmlDecode(
                $ariaMatch.Groups['value'].Value
            ).Trim()
        }

        $isApplyButton = (
            $linkText -eq 'Postuler' -or
            $ariaLabel -match '(?i)^Postuler sur\b'
        )
        if (-not $isApplyButton) { continue }

        $hrefMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']'
        )
        if (-not $hrefMatch.Success) { continue }

        $href = [System.Net.WebUtility]::HtmlDecode(
            $hrefMatch.Groups['href'].Value
        ).Trim()
        if (-not $href) { continue }

        try {
            $outerUri = [uri]$href
            if ($outerUri.Scheme -notin @('http', 'https')) { continue }
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') { continue }
            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') { continue }

            # Decode only the destination parameter, not the complete wrapper.
            $destinationMatch = [regex]::Match(
                $href,
                '(?i)(?:\?|&)url=(?<destination>[^&]*)'
            )
            if (
                -not $destinationMatch.Success -or
                [string]::IsNullOrWhiteSpace($destinationMatch.Groups['destination'].Value)
            ) { continue }

            $candidateUrl = [uri]::UnescapeDataString(
                $destinationMatch.Groups['destination'].Value
            )
            $uri = [uri]$candidateUrl
            if ($uri.Scheme -notin @('http', 'https')) { continue }
            if ($uri.Host -match '(?i)(^|\.)linkedin\.com$') { continue }

            # Reject static resources, session/form tokens and application forms.
            if ($uri.Host -match '(?i)(^|\.)(licdn\.com|licdn\.net|linkedinusercontent\.com|akamaihd\.net)$') { continue }
            if ($uri.Host -match '(?i)^(static|media|image|images|px)\.') { continue }
            if ($uri.AbsolutePath -match '(?i)\.(css|js|png|jpe?g|gif|svg|webp|woff2?|ttf|ico)(?:$|\?)') { continue }
            if ($uri.Query -match '(?i)(CSRFToken|CSRFHash|session|token)=') { continue }
            if ($uri.AbsolutePath -match '(?i)(candidateuser|applyform|application-form|/apply(?:/|$)|/login|/register)') { continue }

            $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + $uri.AbsolutePath.TrimEnd('/')
            if ($stableUrl -notmatch '^https?://[^/]+/.+') {
                $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + '/'
            }

            # Preserve Intervieweb's language query in the navigable URL.
            if ($uri.Host -match '(?i)(^|\.)intervieweb\.it$') {
                $languageMatch = [regex]::Match(
                    $uri.Query,
                    '(?i)(?:\?|&)l=(?<language>[A-Za-z-]+)'
                )
                if ($languageMatch.Success) {
                    $stableUrl += '?l=' + $languageMatch.Groups['language'].Value
                }
            }

            $key = Get-JatLinkedInNormalizedUrlKey -Url $stableUrl
            if ($key -and -not $applyDestinations.ContainsKey($key)) {
                $applyDestinations[$key] = [PSCustomObject]@{
                    PartnerUrl = $stableUrl
                    PartnerUrlKey = $key
                    PartnerHost = $uri.Host.ToLowerInvariant()
                }
            }
        }
        catch {
            continue
        }
    }

    # Ambiguous Apply buttons are not reliable association evidence.
    if ($applyDestinations.Count -ne 1) {
        return [PSCustomObject]$result
    }

    $destination = @($applyDestinations.Values)[0]
    $result.PartnerUrl = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost = $destination.PartnerHost

    return [PSCustomObject]$result
}

function Get-JatLinkedInCanonicalUrl {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$Html
    )

    $jobId = ''
    $uri = $null

    # --------------------------------------------------------------------
    # Validate the source URL
    # --------------------------------------------------------------------

    if (
        -not [string]::IsNullOrWhiteSpace($Url) -and
        [uri]::TryCreate(
            $Url,
            [System.UriKind]::Absolute,
            [ref]$uri
        )
    ) {
        $isHttp = $uri.Scheme -in @('http', 'https')

        $isLinkedInHost = (
            $uri.Host -ieq 'linkedin.com' -or
            $uri.Host.EndsWith(
                '.linkedin.com',
                [System.StringComparison]::OrdinalIgnoreCase
            )
        )

        if ($isHttp -and $isLinkedInHost) {

            if ($uri.AbsolutePath -match '(?i)/jobs/view/(?<id>\d+)') {
                $jobId = $matches.id
            }
        }
        else {
            $uri = $null
        }
    }

    # --------------------------------------------------------------------
    # Fallback 1: explicit capture metadata
    # --------------------------------------------------------------------

    if (
		-not $jobId -and
		-not [string]::IsNullOrWhiteSpace($Html)
	) {

		$metaJobId = Get-JatLinkedInMetaContent `
			-Html $Html `
			-Name 'jat-job-id'

		if ($metaJobId -match '^\d+$') {
			$jobId = $metaJobId
		}
	}

    # --------------------------------------------------------------------
    # Fallback 2: LinkedIn job URL found in HTML
    # --------------------------------------------------------------------

    if (-not $jobId) {

        $match = [regex]::Match(
            $Html,
            '(?i)linkedin\.com/jobs/view/(?<id>\d+)'
        )

        if ($match.Success) {
            $jobId = $match.Groups['id'].Value
        }
    }

    # --------------------------------------------------------------------
    # Build canonical URL
    # --------------------------------------------------------------------

    if ($jobId) {
        return "https://www.linkedin.com/jobs/view/$jobId/"
    }

    # --------------------------------------------------------------------
    # Fallback 3: preserve a valid LinkedIn URL without a job ID
    # --------------------------------------------------------------------

    if (
        $null -ne $uri -and
        $uri.Scheme -in @('http', 'https')
    ) {
        return $uri.GetLeftPart([System.UriPartial]::Path)
    }

    return ''
}

function Get-JatLinkedInRelativePublicationDate {
    param(
        [string]$Html,
        [string]$CaptureDate
    )

    $result = [ordered]@{
        Location = ''
        PublishedDate = ''
        Republished = $false
    }

    # Read the date only from the adjacent location/date header.
	$pattern = '(?is)<span[^>]*>(?<location>[^<]+)</span><span[^>]*>\s*</span>\s*·\s*<span[^>]*>\s*</span><span[^>]*>(?<date>[^<]+)</span>'
	
    $match = [regex]::Match($Html, $pattern)

    if (-not $match.Success) {
        return [PSCustomObject]$result
    }

    $result.Location = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['location'].Value
    ).Trim()

    $dateText = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['date'].Value
    ).Trim()

    $result.Republished = (
        $dateText -match '(?i)^(?:Republication|Reposted|Republiée)\s+'
    )

    if ($result.Republished) {
        return [PSCustomObject]$result
    }

    if ($dateText -match '(?i)il y a\s+(?<n>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)s?') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    elseif ($dateText -match '(?i)(?<n>\d+)\s+(?<unit>minute|hour|day|week|month|year)s?\s+ago') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    else {
        return [PSCustomObject]$result
    }

    $referenceDate = Get-Date

    if ($CaptureDate) {
        try {
            $referenceDate = (
                [DateTimeOffset]::Parse($CaptureDate)
            ).LocalDateTime
        }
        catch {
            # Keep the local current date when capture metadata is invalid.
        }
    }

    switch -Regex ($unit) {
        '^(minute|minutes)$' {
            $date = $referenceDate.AddMinutes(-$number)
            break
        }
        '^(heure|hour|hours)$' {
            $date = $referenceDate.AddHours(-$number)
            break
        }
        '^(jour|day|days)$' {
            $date = $referenceDate.AddDays(-$number)
            break
        }
        '^(semaine|week|weeks)$' {
            $date = $referenceDate.AddDays(-7 * $number)
            break
        }
        '^(mois|month|months)$' {
            $date = $referenceDate.AddMonths(-$number)
            break
        }
        '^(an|year|years)$' {
            $date = $referenceDate.AddYears(-$number)
            break
        }
    }

    $result.PublishedDate = $date.ToString('yyyy-MM-dd')

    return [PSCustomObject]$result
}


function Get-JatLinkedInJsonLdFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $result = [ordered]@{
        Company = ''
        JobTitle = ''
        Location = ''
        PublishedDate = ''
    }

    $scriptPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'

    $scripts = [regex]::Matches(
        $Html,
        $scriptPattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    foreach ($scriptTag in $scripts) {
        try {
            $jsonText = [System.Net.WebUtility]::HtmlDecode(
                $scriptTag.Groups['json'].Value.Trim()
            )

            $data = ConvertFrom-Json `
                -InputObject $jsonText `
                -AsHashtable `
                -ErrorAction Stop

            # Traverse every dictionary and collection, including nested @graph nodes.
            $pendingNodes = [System.Collections.Generic.Stack[object]]::new()

            if ($null -ne $data) {
                $pendingNodes.Push($data)
            }

            while ($pendingNodes.Count -gt 0) {
                $node = $pendingNodes.Pop()

                if ($null -eq $node) {
                    continue
                }

                if ($node -is [System.Collections.IDictionary]) {

                    $typeValues = @(
                        $node['@type'] | ForEach-Object {
                            [string]$_
                        }
                    )

                    $isJobPosting = $false

                    foreach ($typeValue in $typeValues) {
                        if ($typeValue -match '(?i)(^|/)JobPosting$') {
                            $isJobPosting = $true
                            break
                        }
                    }

                    if ($isJobPosting) {

                        if (-not $result.JobTitle -and $node['title']) {
                            $result.JobTitle = [string]$node['title']
                        }

                        if (-not $result.Company -and $node['hiringOrganization']) {
                            foreach ($organization in @($node['hiringOrganization'])) {

                                if ($organization -is [System.Collections.IDictionary]) {
                                    if ($organization['name']) {
                                        $result.Company = [string]$organization['name']
                                        break
                                    }
                                }
                                elseif ($organization -is [string]) {
                                    if (-not [string]::IsNullOrWhiteSpace($organization)) {
                                        $result.Company = $organization
                                        break
                                    }
                                }
                            }
                        }

                        if (-not $result.PublishedDate -and $node['datePosted']) {
                            try {
                                $result.PublishedDate = (
                                    [DateTimeOffset]::Parse(
                                        [string]$node['datePosted']
                                    )
                                ).ToString('yyyy-MM-dd')
                            }
                            catch {
                                # Preserve a valid ISO date prefix, matching the legacy extractor.
                                if ([string]$node['datePosted'] -match '^\d{4}-\d{2}-\d{2}') {
                                    $result.PublishedDate = $matches[0]
                                }
                            }
                        }

                        if (-not $result.Location -and $node['jobLocation']) {
                            $locationValues = [System.Collections.Generic.List[string]]::new()

                            foreach ($place in @($node['jobLocation'])) {
                                if ($place -isnot [System.Collections.IDictionary]) { continue }

                                $address = $place['address']
                                if ($address -is [string] -and -not [string]::IsNullOrWhiteSpace($address)) {
                                    $locationValues.Add($address.Trim())
                                    continue
                                }
                                if ($address -isnot [System.Collections.IDictionary]) { continue }

                                $city = [string]$address['addressLocality']
                                $region = [string]$address['addressRegion']
                                $postal = [string]$address['postalCode']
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
                                if ($city -and $postal) { $location = "$city ($postal)" }
                                elseif ($city) { $location = $city }
                                elseif ($postal) { $location = $postal }

                                $locationParts = [System.Collections.Generic.List[string]]::new()
                                if ($location) { $locationParts.Add($location) }
                                if ($region -and $region -ne $city) { $locationParts.Add($region) }

                                $location = $locationParts -join ', '
                                if (-not $location -and $country) { $location = $country }
                                if (
                                    $location -and $country -and
                                    $country -notin @('FR', 'France') -and
                                    $location -notmatch [regex]::Escape($country)
                                ) {
                                    $location = "$location, $country"
                                }

                                if ($location) { $locationValues.Add($location) }
                            }

                            if ($locationValues.Count -gt 0) {
                                $result.Location = @($locationValues | Select-Object -Unique) -join ' / '
                            }
                        }
                    }

                    # Continue traversing all dictionary values.
                    foreach ($value in $node.Values) {
                        if ($null -ne $value) {
                            $pendingNodes.Push($value)
                        }
                    }
                }
                elseif (
                    $node -is [System.Collections.IEnumerable] -and
                    $node -isnot [string]
                ) {
                    foreach ($item in $node) {
                        if ($null -ne $item) {
                            $pendingNodes.Push($item)
                        }
                    }
                }
            }
        }
        catch {
            # Invalid JSON-LD blocks are ignored.
            continue
        }
    }

    return [PSCustomObject]$result
}

function Invoke-JatModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context
    )

    $diagnostics = [System.Collections.Generic.List[string]]::new()

    try {

        # --------------------------------------------------------------------
        # Input
        # --------------------------------------------------------------------

        $html = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Html', 'RawHtml', 'Content') `
            -DefaultValue '')

        $sourceUrl = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('SourceUrl', 'Url', 'OriginalUrl') `
            -DefaultValue '')

        $source = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Source', 'CaptureSource') `
            -DefaultValue '')

        $captureDate = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('CaptureDate', 'CapturedAt') `
            -DefaultValue '')

        if (-not $html) {
            return New-JatModuleResult `
                -ModuleId 'Extraction.LinkedIn' `
                -Status 'Failed' `
                -Data $null `
                -Diagnostics @('HTML input is empty.') `
                -NeedsLegacyFallback $true
        }

        # --------------------------------------------------------------------
        # Source validation
        # --------------------------------------------------------------------

        $metadataUrl = Get-JatLinkedInMetaContent `
            -Html $html `
            -Name 'jat-source-url'

        if (-not $sourceUrl -and $metadataUrl) {
            $sourceUrl = $metadataUrl
        }

        if (-not $source) {
            $source = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-source'
        }

        # An explicitly declared capture source takes priority over the URL.
		if (-not [string]::IsNullOrWhiteSpace($source)) {
			if ($source -ine 'linkedin') {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}
		else {
			# When the source is missing, identify LinkedIn from the URL hostname.
			$isLinkedInUrl = $false

			if (-not [string]::IsNullOrWhiteSpace($sourceUrl)) {
				$parsedSourceUri = $null

				if ([System.Uri]::TryCreate(
					$sourceUrl,
					[System.UriKind]::Absolute,
					[ref]$parsedSourceUri
				)) {
					if (
						$parsedSourceUri.Scheme -in @('http', 'https') -and
						(
							$parsedSourceUri.IdnHost -ieq 'linkedin.com' -or
							$parsedSourceUri.IdnHost.EndsWith('.linkedin.com', [System.StringComparison]::OrdinalIgnoreCase)
						)
					) {
						$isLinkedInUrl = $true
					}
				}
			}

			if (-not $isLinkedInUrl) {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}

        # --------------------------------------------------------------------
        # Capture metadata
        # --------------------------------------------------------------------

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-captured-at'
        }

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-date'
        }

        # --------------------------------------------------------------------
        # LinkedIn URL
        # --------------------------------------------------------------------

        $linkedInUrl = Get-JatLinkedInCanonicalUrl `
            -Url $sourceUrl `
            -Html $html

        $jobId = ''

        if ($linkedInUrl -match '/jobs/view/(?<id>\d+)') {
            $jobId = $matches.id
        }

        # --------------------------------------------------------------------
        # Structured extraction
        # --------------------------------------------------------------------

        $jsonLd = Get-JatLinkedInJsonLdFields -Html $html

		$company = [string]$jsonLd.Company
		$location = [string]$jsonLd.Location
		$publishedDate = [string]$jsonLd.PublishedDate

        # Match the legacy precedence: JSON-LD first, then page metadata,
        # then visible page content. The details panel must not override JSON-LD.
        $jobTitle = [string]$jsonLd.JobTitle
        $company = [string]$jsonLd.Company

        $pageTitle = ''
        $titleTagMatch = [regex]::Match(
            $html,
            '(?is)<title\b[^>]*>(?<value>.*?)</title>'
        )
        if ($titleTagMatch.Success) {
            $pageTitle = [regex]::Replace($titleTagMatch.Groups['value'].Value, '<[^>]+>', ' ')
            $pageTitle = [System.Net.WebUtility]::HtmlDecode($pageTitle).Trim()
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'og:title'
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'twitter:title'
        }

        if ($pageTitle -match '(?is)^(?<job>.+?)\s*\|\s*(?<company>[^|]+?)\s*\|\s*LinkedIn(?:\.com)?$') {
            if (-not $jobTitle) { $jobTitle = $matches.job.Trim() }
            if (-not $company) { $company = $matches.company.Trim() }
        }

        if (-not $jobTitle -and $pageTitle) {
            $jobTitle = $pageTitle -replace '\s*[|–—-]\s*LinkedIn\s*$', ''
        }

        # Fallback to the title in the LinkedIn details panel.
        if (-not $jobTitle) {
            $detailsPanelMatch = [regex]::Match(
                $html,
                '(?is)data-testid\s*=\s*["'']lazy-column["'']'
            )
            if ($detailsPanelMatch.Success) {
                $panelStart = $detailsPanelMatch.Index + $detailsPanelMatch.Length
                $aboutHeadingMatch = [regex]::Match(
                    $html.Substring($panelStart),
                    "(?is)<h2\b[^>]*>\s*À\s*propos\s+de\s+l['’]offre\s+d['’]emploi\s*</h2>"
                )
                if ($aboutHeadingMatch.Success) {
                    $panelHeaderHtml = $html.Substring($panelStart, $aboutHeadingMatch.Index)
                    $titleParagraphMatch = [regex]::Match(
                        $panelHeaderHtml,
                        '(?is)<p\b[^>]*>\s*(?<title>[^<]+)'
                    )
                    if ($titleParagraphMatch.Success) {
                        $jobTitle = [System.Net.WebUtility]::HtmlDecode(
                            $titleParagraphMatch.Groups['title'].Value
                        ).Trim()
                    }
                }
            }
        }

        # Last visible fallback: H1.
        if (-not $jobTitle) {
            $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
            if ($titleMatch.Success) {
                $jobTitle = [regex]::Replace($titleMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $jobTitle = [System.Net.WebUtility]::HtmlDecode($jobTitle)
                $jobTitle = [regex]::Replace($jobTitle, '\s+', ' ').Trim()
            }
        }

        # Legacy company fallback from the first non-UI aria-label.
        if (-not $company) {
            $ariaMatches = [regex]::Matches(
                $html,
                '(?is)aria-label\s*=\s*["''](?<value>[^"'']+)["'']'
            )
            foreach ($ariaMatch in $ariaMatches) {
                $candidate = [System.Net.WebUtility]::HtmlDecode(
                    $ariaMatch.Groups['value'].Value
                ).Trim()
                if (
                    $candidate -and
                    $candidate -notmatch '(?i)LinkedIn|Postuler|Apply|^(Menu|Accueil|Home|Search|Recherche|Close|Fermer)$'
                ) {
                    $company = $candidate
                    break
                }
            }
        }

        # Additional structured page fallback from company links.
        if (-not $company) {
            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )
            if ($companyMatch.Success) {
                $company = [regex]::Replace($companyMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $company = [System.Net.WebUtility]::HtmlDecode($company)
                $company = [regex]::Replace($company, '\s+', ' ').Trim()
            }
        }

        # Company fallback from LinkedIn company links.
        if (-not $company) {

            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )

            if ($companyMatch.Success) {

                $company = [regex]::Replace(
                    $companyMatch.Groups['value'].Value,
                    '<[^>]+>',
                    ' '
                )

                $company = [System.Net.WebUtility]::HtmlDecode(
                    $company
                )

                $company = [regex]::Replace(
                    $company,
                    '\s+',
                    ' '
                ).Trim()
            }
        }

        # Location and relative publication date.
        $relativeDate = Get-JatLinkedInRelativePublicationDate `
            -Html $html `
            -CaptureDate $captureDate

        if ($relativeDate.Republished) {
            $publishedDate = ''
        }
        elseif ($relativeDate.PublishedDate) {
            $publishedDate = $relativeDate.PublishedDate
        }

        # The legacy extractor gives LinkedIn's adjacent header location priority
        # over JSON-LD location when that header is present.
        if ($relativeDate.Location) {
            $location = $relativeDate.Location
        }

        # --------------------------------------------------------------------
        # Application click detection
        # --------------------------------------------------------------------

        $clickedApply = [regex]::IsMatch(
            $html,
            '(?is)Clic\s+de\s+candidature|Avez-vous\s+termin[eé]\s+de\s+postuler'
        )

        # --------------------------------------------------------------------
        # External partner evidence
        # --------------------------------------------------------------------

        $externalEvidence = Get-JatLinkedInExternalEvidence `
            -Html $html `
            -LinkedInUrl $linkedInUrl

        # --------------------------------------------------------------------
        # Page availability
        # --------------------------------------------------------------------

        $extractionWarning = ''

        if ($html -match '(?i)Cette offre (?:d''emploi )?n''est plus disponible|job is no longer available|This job is no longer available') {
            $extractionWarning = 'Page LinkedIn expirée ou annonce indisponible.'
        }
		
		# --------------------------------------------------------------------
        # Reference
        # --------------------------------------------------------------------
		$ref = ''
		#if (-not [string]::IsNullOrWhiteSpace(
		#		[string]$externalEvidence.PartnerUrl
		#	)) {
		#		$ref = $jobId
		#	}

        # --------------------------------------------------------------------
        # Final data
        # --------------------------------------------------------------------

        $data = [ordered]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $ref
            PublishedDate = $publishedDate
            Source = 'LinkedIn'

            LinkedInJobId = $jobId
            LinkedInUrl = $linkedInUrl

            ApplyUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrlKey = [string]$externalEvidence.PartnerUrlKey
            PartnerHost = [string]$externalEvidence.PartnerHost

            Republished = [bool]$relativeDate.Republished
            Clic_postuler = $clickedApply
            ExtractionWarning = $extractionWarning
        }

        # --------------------------------------------------------------------
        # Diagnostics
        # --------------------------------------------------------------------

        if (-not $jobTitle) {
            $diagnostics.Add('Job title was not extracted.')
        }

        if (-not $company) {
            $diagnostics.Add('Hiring company was not identified.')
        }

        if (-not $linkedInUrl) {
            $diagnostics.Add('Canonical LinkedIn URL was not identified.')
        }

        if (-not $externalEvidence.PartnerUrl) {
            $diagnostics.Add('No stable external job listing URL was identified.')
        }

        # The legacy extractor remains enabled until full parity is validated.
        $diagnostics.Add(
            'Legacy fallback is intentionally enabled during the migration phase.'
        )

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Partial' `
            -Data $data `
            -Diagnostics @($diagnostics.ToArray()) `
            -NeedsLegacyFallback $true
    }
    catch {

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Failed' `
            -Data $null `
            -Diagnostics @(
                "LinkedIn extraction failed: $($_.Exception.Message)"
            ) `
            -NeedsLegacyFallback $true
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatModule'
), ''
            if (-not $path) {
                $path = '/'
            }
        }

        return ($hostName + $path).ToLowerInvariant()
    }
    catch {
        return ''
    }
}

function Get-JatLinkedInExternalEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [string]$LinkedInUrl = ''
    )

    $result = [ordered]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        PartnerHost = ''
        LinkedInUrl = $LinkedInUrl
    }

    # Match the legacy extractor: only the actual LinkedIn Apply button is
    # evidence. An unrelated external link must never become an ATS target.
    $anchorMatches = [regex]::Matches(
        $Html,
        '(?is)<a\b[^>]*>.*?</a>'
    )

    $applyDestinations = @{}

    foreach ($anchorMatch in $anchorMatches) {
        $anchorHtml = $anchorMatch.Value
        $linkText = [regex]::Replace($anchorHtml, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        $ariaMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']'
        )
        $ariaLabel = ''
        if ($ariaMatch.Success) {
            $ariaLabel = [System.Net.WebUtility]::HtmlDecode(
                $ariaMatch.Groups['value'].Value
            ).Trim()
        }

        $isApplyButton = (
            $linkText -eq 'Postuler' -or
            $ariaLabel -match '(?i)^Postuler sur\b'
        )
        if (-not $isApplyButton) { continue }

        $hrefMatch = [regex]::Match(
            $anchorHtml,
            '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']'
        )
        if (-not $hrefMatch.Success) { continue }

        $href = [System.Net.WebUtility]::HtmlDecode(
            $hrefMatch.Groups['href'].Value
        ).Trim()
        if (-not $href) { continue }

        try {
            $outerUri = [uri]$href
            if ($outerUri.Scheme -notin @('http', 'https')) { continue }
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') { continue }
            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') { continue }

            # Decode only the destination parameter, not the complete wrapper.
            $destinationMatch = [regex]::Match(
                $href,
                '(?i)(?:\?|&)url=(?<destination>[^&]*)'
            )
            if (
                -not $destinationMatch.Success -or
                [string]::IsNullOrWhiteSpace($destinationMatch.Groups['destination'].Value)
            ) { continue }

            $candidateUrl = [uri]::UnescapeDataString(
                $destinationMatch.Groups['destination'].Value
            )
            $uri = [uri]$candidateUrl
            if ($uri.Scheme -notin @('http', 'https')) { continue }
            if ($uri.Host -match '(?i)(^|\.)linkedin\.com$') { continue }

            # Reject static resources, session/form tokens and application forms.
            if ($uri.Host -match '(?i)(^|\.)(licdn\.com|licdn\.net|linkedinusercontent\.com|akamaihd\.net)$') { continue }
            if ($uri.Host -match '(?i)^(static|media|image|images|px)\.') { continue }
            if ($uri.AbsolutePath -match '(?i)\.(css|js|png|jpe?g|gif|svg|webp|woff2?|ttf|ico)(?:$|\?)') { continue }
            if ($uri.Query -match '(?i)(CSRFToken|CSRFHash|session|token)=') { continue }
            if ($uri.AbsolutePath -match '(?i)(candidateuser|applyform|application-form|/apply(?:/|$)|/login|/register)') { continue }

            $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + $uri.AbsolutePath.TrimEnd('/')
            if ($stableUrl -notmatch '^https?://[^/]+/.+') {
                $stableUrl = $uri.GetLeftPart([System.UriPartial]::Authority) + '/'
            }

            # Preserve Intervieweb's language query in the navigable URL.
            if ($uri.Host -match '(?i)(^|\.)intervieweb\.it$') {
                $languageMatch = [regex]::Match(
                    $uri.Query,
                    '(?i)(?:\?|&)l=(?<language>[A-Za-z-]+)'
                )
                if ($languageMatch.Success) {
                    $stableUrl += '?l=' + $languageMatch.Groups['language'].Value
                }
            }

            $key = Get-JatLinkedInNormalizedUrlKey -Url $stableUrl
            if ($key -and -not $applyDestinations.ContainsKey($key)) {
                $applyDestinations[$key] = [PSCustomObject]@{
                    PartnerUrl = $stableUrl
                    PartnerUrlKey = $key
                    PartnerHost = $uri.Host.ToLowerInvariant()
                }
            }
        }
        catch {
            continue
        }
    }

    # Ambiguous Apply buttons are not reliable association evidence.
    if ($applyDestinations.Count -ne 1) {
        return [PSCustomObject]$result
    }

    $destination = @($applyDestinations.Values)[0]
    $result.PartnerUrl = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost = $destination.PartnerHost

    return [PSCustomObject]$result
}

function Get-JatLinkedInCanonicalUrl {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$Html
    )

    $jobId = ''
    $uri = $null

    # --------------------------------------------------------------------
    # Validate the source URL
    # --------------------------------------------------------------------

    if (
        -not [string]::IsNullOrWhiteSpace($Url) -and
        [uri]::TryCreate(
            $Url,
            [System.UriKind]::Absolute,
            [ref]$uri
        )
    ) {
        $isHttp = $uri.Scheme -in @('http', 'https')

        $isLinkedInHost = (
            $uri.Host -ieq 'linkedin.com' -or
            $uri.Host.EndsWith(
                '.linkedin.com',
                [System.StringComparison]::OrdinalIgnoreCase
            )
        )

        if ($isHttp -and $isLinkedInHost) {

            if ($uri.AbsolutePath -match '(?i)/jobs/view/(?<id>\d+)') {
                $jobId = $matches.id
            }
        }
        else {
            $uri = $null
        }
    }

    # --------------------------------------------------------------------
    # Fallback 1: explicit capture metadata
    # --------------------------------------------------------------------

    if (
		-not $jobId -and
		-not [string]::IsNullOrWhiteSpace($Html)
	) {

		$metaJobId = Get-JatLinkedInMetaContent `
			-Html $Html `
			-Name 'jat-job-id'

		if ($metaJobId -match '^\d+$') {
			$jobId = $metaJobId
		}
	}

    # --------------------------------------------------------------------
    # Fallback 2: LinkedIn job URL found in HTML
    # --------------------------------------------------------------------

    if (-not $jobId) {

        $match = [regex]::Match(
            $Html,
            '(?i)linkedin\.com/jobs/view/(?<id>\d+)'
        )

        if ($match.Success) {
            $jobId = $match.Groups['id'].Value
        }
    }

    # --------------------------------------------------------------------
    # Build canonical URL
    # --------------------------------------------------------------------

    if ($jobId) {
        return "https://www.linkedin.com/jobs/view/$jobId/"
    }

    # --------------------------------------------------------------------
    # Fallback 3: preserve a valid LinkedIn URL without a job ID
    # --------------------------------------------------------------------

    if (
        $null -ne $uri -and
        $uri.Scheme -in @('http', 'https')
    ) {
        return $uri.GetLeftPart([System.UriPartial]::Path)
    }

    return ''
}

function Get-JatLinkedInRelativePublicationDate {
    param(
        [string]$Html,
        [string]$CaptureDate
    )

    $result = [ordered]@{
        Location = ''
        PublishedDate = ''
        Republished = $false
    }

    # Read the date only from the adjacent location/date header.
	$pattern = '(?is)<span[^>]*>(?<location>[^<]+)</span><span[^>]*>\s*</span>\s*·\s*<span[^>]*>\s*</span><span[^>]*>(?<date>[^<]+)</span>'
	
    $match = [regex]::Match($Html, $pattern)

    if (-not $match.Success) {
        return [PSCustomObject]$result
    }

    $result.Location = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['location'].Value
    ).Trim()

    $dateText = [System.Net.WebUtility]::HtmlDecode(
        $match.Groups['date'].Value
    ).Trim()

    $result.Republished = (
        $dateText -match '(?i)^(?:Republication|Reposted|Republiée)\s+'
    )

    if ($result.Republished) {
        return [PSCustomObject]$result
    }

    if ($dateText -match '(?i)il y a\s+(?<n>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)s?') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    elseif ($dateText -match '(?i)(?<n>\d+)\s+(?<unit>minute|hour|day|week|month|year)s?\s+ago') {
        $number = [int]$matches.n
        $unit = $matches.unit.ToLowerInvariant()
    }
    else {
        return [PSCustomObject]$result
    }

    $referenceDate = Get-Date

    if ($CaptureDate) {
        try {
            $referenceDate = (
                [DateTimeOffset]::Parse($CaptureDate)
            ).LocalDateTime
        }
        catch {
            # Keep the local current date when capture metadata is invalid.
        }
    }

    switch -Regex ($unit) {
        '^(minute|minutes)$' {
            $date = $referenceDate.AddMinutes(-$number)
            break
        }
        '^(heure|hour|hours)$' {
            $date = $referenceDate.AddHours(-$number)
            break
        }
        '^(jour|day|days)$' {
            $date = $referenceDate.AddDays(-$number)
            break
        }
        '^(semaine|week|weeks)$' {
            $date = $referenceDate.AddDays(-7 * $number)
            break
        }
        '^(mois|month|months)$' {
            $date = $referenceDate.AddMonths(-$number)
            break
        }
        '^(an|year|years)$' {
            $date = $referenceDate.AddYears(-$number)
            break
        }
    }

    $result.PublishedDate = $date.ToString('yyyy-MM-dd')

    return [PSCustomObject]$result
}


function Get-JatLinkedInJsonLdFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $result = [ordered]@{
        Company = ''
        JobTitle = ''
        Location = ''
        PublishedDate = ''
    }

    $scriptPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'

    $scripts = [regex]::Matches(
        $Html,
        $scriptPattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    foreach ($scriptTag in $scripts) {
        try {
            $jsonText = [System.Net.WebUtility]::HtmlDecode(
                $scriptTag.Groups['json'].Value.Trim()
            )

            $data = ConvertFrom-Json `
                -InputObject $jsonText `
                -AsHashtable `
                -ErrorAction Stop

            # Traverse every dictionary and collection, including nested @graph nodes.
            $pendingNodes = [System.Collections.Generic.Stack[object]]::new()

            if ($null -ne $data) {
                $pendingNodes.Push($data)
            }

            while ($pendingNodes.Count -gt 0) {
                $node = $pendingNodes.Pop()

                if ($null -eq $node) {
                    continue
                }

                if ($node -is [System.Collections.IDictionary]) {

                    $typeValues = @(
                        $node['@type'] | ForEach-Object {
                            [string]$_
                        }
                    )

                    $isJobPosting = $false

                    foreach ($typeValue in $typeValues) {
                        if ($typeValue -match '(?i)(^|/)JobPosting$') {
                            $isJobPosting = $true
                            break
                        }
                    }

                    if ($isJobPosting) {

                        if (-not $result.JobTitle -and $node['title']) {
                            $result.JobTitle = [string]$node['title']
                        }

                        if (-not $result.Company -and $node['hiringOrganization']) {
                            foreach ($organization in @($node['hiringOrganization'])) {

                                if ($organization -is [System.Collections.IDictionary]) {
                                    if ($organization['name']) {
                                        $result.Company = [string]$organization['name']
                                        break
                                    }
                                }
                                elseif ($organization -is [string]) {
                                    if (-not [string]::IsNullOrWhiteSpace($organization)) {
                                        $result.Company = $organization
                                        break
                                    }
                                }
                            }
                        }

                        if (-not $result.PublishedDate -and $node['datePosted']) {
                            try {
                                $result.PublishedDate = (
                                    [DateTimeOffset]::Parse(
                                        [string]$node['datePosted']
                                    )
                                ).ToString('yyyy-MM-dd')
                            }
                            catch {
                                # Preserve a valid ISO date prefix, matching the legacy extractor.
                                if ([string]$node['datePosted'] -match '^\d{4}-\d{2}-\d{2}') {
                                    $result.PublishedDate = $matches[0]
                                }
                            }
                        }

                        if (-not $result.Location -and $node['jobLocation']) {
                            $locationValues = [System.Collections.Generic.List[string]]::new()

                            foreach ($place in @($node['jobLocation'])) {
                                if ($place -isnot [System.Collections.IDictionary]) { continue }

                                $address = $place['address']
                                if ($address -is [string] -and -not [string]::IsNullOrWhiteSpace($address)) {
                                    $locationValues.Add($address.Trim())
                                    continue
                                }
                                if ($address -isnot [System.Collections.IDictionary]) { continue }

                                $city = [string]$address['addressLocality']
                                $region = [string]$address['addressRegion']
                                $postal = [string]$address['postalCode']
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
                                if ($city -and $postal) { $location = "$city ($postal)" }
                                elseif ($city) { $location = $city }
                                elseif ($postal) { $location = $postal }

                                $locationParts = [System.Collections.Generic.List[string]]::new()
                                if ($location) { $locationParts.Add($location) }
                                if ($region -and $region -ne $city) { $locationParts.Add($region) }

                                $location = $locationParts -join ', '
                                if (-not $location -and $country) { $location = $country }
                                if (
                                    $location -and $country -and
                                    $country -notin @('FR', 'France') -and
                                    $location -notmatch [regex]::Escape($country)
                                ) {
                                    $location = "$location, $country"
                                }

                                if ($location) { $locationValues.Add($location) }
                            }

                            if ($locationValues.Count -gt 0) {
                                $result.Location = @($locationValues | Select-Object -Unique) -join ' / '
                            }
                        }
                    }

                    # Continue traversing all dictionary values.
                    foreach ($value in $node.Values) {
                        if ($null -ne $value) {
                            $pendingNodes.Push($value)
                        }
                    }
                }
                elseif (
                    $node -is [System.Collections.IEnumerable] -and
                    $node -isnot [string]
                ) {
                    foreach ($item in $node) {
                        if ($null -ne $item) {
                            $pendingNodes.Push($item)
                        }
                    }
                }
            }
        }
        catch {
            # Invalid JSON-LD blocks are ignored.
            continue
        }
    }

    return [PSCustomObject]$result
}

function Invoke-JatModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context
    )

    $diagnostics = [System.Collections.Generic.List[string]]::new()

    try {

        # --------------------------------------------------------------------
        # Input
        # --------------------------------------------------------------------

        $html = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Html', 'RawHtml', 'Content') `
            -DefaultValue '')

        $sourceUrl = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('SourceUrl', 'Url', 'OriginalUrl') `
            -DefaultValue '')

        $source = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('Source', 'CaptureSource') `
            -DefaultValue '')

        $captureDate = [string](Get-JatLinkedInContextValue `
            -Context $Context `
            -Names @('CaptureDate', 'CapturedAt') `
            -DefaultValue '')

        if (-not $html) {
            return New-JatModuleResult `
                -ModuleId 'Extraction.LinkedIn' `
                -Status 'Failed' `
                -Data $null `
                -Diagnostics @('HTML input is empty.') `
                -NeedsLegacyFallback $true
        }

        # --------------------------------------------------------------------
        # Source validation
        # --------------------------------------------------------------------

        $metadataUrl = Get-JatLinkedInMetaContent `
            -Html $html `
            -Name 'jat-source-url'

        if (-not $sourceUrl -and $metadataUrl) {
            $sourceUrl = $metadataUrl
        }

        if (-not $source) {
            $source = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-source'
        }

        # An explicitly declared capture source takes priority over the URL.
		if (-not [string]::IsNullOrWhiteSpace($source)) {
			if ($source -ine 'linkedin') {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}
		else {
			# When the source is missing, identify LinkedIn from the URL hostname.
			$isLinkedInUrl = $false

			if (-not [string]::IsNullOrWhiteSpace($sourceUrl)) {
				$parsedSourceUri = $null

				if ([System.Uri]::TryCreate(
					$sourceUrl,
					[System.UriKind]::Absolute,
					[ref]$parsedSourceUri
				)) {
					if (
						$parsedSourceUri.Scheme -in @('http', 'https') -and
						(
							$parsedSourceUri.IdnHost -ieq 'linkedin.com' -or
							$parsedSourceUri.IdnHost.EndsWith('.linkedin.com', [System.StringComparison]::OrdinalIgnoreCase)
						)
					) {
						$isLinkedInUrl = $true
					}
				}
			}

			if (-not $isLinkedInUrl) {
				return New-JatModuleResult -ModuleId 'Extraction.LinkedIn' -Status 'Skipped' -Data $null -Diagnostics @('The source is not identified as LinkedIn.') -NeedsLegacyFallback $false
			}
		}

        # --------------------------------------------------------------------
        # Capture metadata
        # --------------------------------------------------------------------

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-captured-at'
        }

        if (-not $captureDate) {
            $captureDate = Get-JatLinkedInMetaContent `
                -Html $html `
                -Name 'jat-capture-date'
        }

        # --------------------------------------------------------------------
        # LinkedIn URL
        # --------------------------------------------------------------------

        $linkedInUrl = Get-JatLinkedInCanonicalUrl `
            -Url $sourceUrl `
            -Html $html

        $jobId = ''

        if ($linkedInUrl -match '/jobs/view/(?<id>\d+)') {
            $jobId = $matches.id
        }

        # --------------------------------------------------------------------
        # Structured extraction
        # --------------------------------------------------------------------

        $jsonLd = Get-JatLinkedInJsonLdFields -Html $html

		$company = [string]$jsonLd.Company
		$location = [string]$jsonLd.Location
		$publishedDate = [string]$jsonLd.PublishedDate

        # Match the legacy precedence: JSON-LD first, then page metadata,
        # then visible page content. The details panel must not override JSON-LD.
        $jobTitle = [string]$jsonLd.JobTitle
        $company = [string]$jsonLd.Company

        $pageTitle = ''
        $titleTagMatch = [regex]::Match(
            $html,
            '(?is)<title\b[^>]*>(?<value>.*?)</title>'
        )
        if ($titleTagMatch.Success) {
            $pageTitle = [regex]::Replace($titleTagMatch.Groups['value'].Value, '<[^>]+>', ' ')
            $pageTitle = [System.Net.WebUtility]::HtmlDecode($pageTitle).Trim()
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'og:title'
        }
        if (-not $pageTitle) {
            $pageTitle = Get-JatLinkedInMetaContent -Html $html -Name 'twitter:title'
        }

        if ($pageTitle -match '(?is)^(?<job>.+?)\s*\|\s*(?<company>[^|]+?)\s*\|\s*LinkedIn(?:\.com)?$') {
            if (-not $jobTitle) { $jobTitle = $matches.job.Trim() }
            if (-not $company) { $company = $matches.company.Trim() }
        }

        if (-not $jobTitle -and $pageTitle) {
            $jobTitle = $pageTitle -replace '\s*[|–—-]\s*LinkedIn\s*$', ''
        }

        # Fallback to the title in the LinkedIn details panel.
        if (-not $jobTitle) {
            $detailsPanelMatch = [regex]::Match(
                $html,
                '(?is)data-testid\s*=\s*["'']lazy-column["'']'
            )
            if ($detailsPanelMatch.Success) {
                $panelStart = $detailsPanelMatch.Index + $detailsPanelMatch.Length
                $aboutHeadingMatch = [regex]::Match(
                    $html.Substring($panelStart),
                    "(?is)<h2\b[^>]*>\s*À\s*propos\s+de\s+l['’]offre\s+d['’]emploi\s*</h2>"
                )
                if ($aboutHeadingMatch.Success) {
                    $panelHeaderHtml = $html.Substring($panelStart, $aboutHeadingMatch.Index)
                    $titleParagraphMatch = [regex]::Match(
                        $panelHeaderHtml,
                        '(?is)<p\b[^>]*>\s*(?<title>[^<]+)'
                    )
                    if ($titleParagraphMatch.Success) {
                        $jobTitle = [System.Net.WebUtility]::HtmlDecode(
                            $titleParagraphMatch.Groups['title'].Value
                        ).Trim()
                    }
                }
            }
        }

        # Last visible fallback: H1.
        if (-not $jobTitle) {
            $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
            if ($titleMatch.Success) {
                $jobTitle = [regex]::Replace($titleMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $jobTitle = [System.Net.WebUtility]::HtmlDecode($jobTitle)
                $jobTitle = [regex]::Replace($jobTitle, '\s+', ' ').Trim()
            }
        }

        # Legacy company fallback from the first non-UI aria-label.
        if (-not $company) {
            $ariaMatches = [regex]::Matches(
                $html,
                '(?is)aria-label\s*=\s*["''](?<value>[^"'']+)["'']'
            )
            foreach ($ariaMatch in $ariaMatches) {
                $candidate = [System.Net.WebUtility]::HtmlDecode(
                    $ariaMatch.Groups['value'].Value
                ).Trim()
                if (
                    $candidate -and
                    $candidate -notmatch '(?i)LinkedIn|Postuler|Apply|^(Menu|Accueil|Home|Search|Recherche|Close|Fermer)$'
                ) {
                    $company = $candidate
                    break
                }
            }
        }

        # Additional structured page fallback from company links.
        if (-not $company) {
            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )
            if ($companyMatch.Success) {
                $company = [regex]::Replace($companyMatch.Groups['value'].Value, '<[^>]+>', ' ')
                $company = [System.Net.WebUtility]::HtmlDecode($company)
                $company = [regex]::Replace($company, '\s+', ' ').Trim()
            }
        }

        # Company fallback from LinkedIn company links.
        if (-not $company) {

            $companyMatch = [regex]::Match(
                $html,
                '(?is)<a\b(?=[^>]*href=["''][^"'']*/company/[^"'']*["''])[^>]*>(?<value>.*?)</a>'
            )

            if ($companyMatch.Success) {

                $company = [regex]::Replace(
                    $companyMatch.Groups['value'].Value,
                    '<[^>]+>',
                    ' '
                )

                $company = [System.Net.WebUtility]::HtmlDecode(
                    $company
                )

                $company = [regex]::Replace(
                    $company,
                    '\s+',
                    ' '
                ).Trim()
            }
        }

        # Location and relative publication date.
        $relativeDate = Get-JatLinkedInRelativePublicationDate `
            -Html $html `
            -CaptureDate $captureDate

        if ($relativeDate.Republished) {
            $publishedDate = ''
        }
        elseif ($relativeDate.PublishedDate) {
            $publishedDate = $relativeDate.PublishedDate
        }

        # The legacy extractor gives LinkedIn's adjacent header location priority
        # over JSON-LD location when that header is present.
        if ($relativeDate.Location) {
            $location = $relativeDate.Location
        }

        # --------------------------------------------------------------------
        # Application click detection
        # --------------------------------------------------------------------

        $clickedApply = [regex]::IsMatch(
            $html,
            '(?is)Clic\s+de\s+candidature|Avez-vous\s+termin[eé]\s+de\s+postuler'
        )

        # --------------------------------------------------------------------
        # External partner evidence
        # --------------------------------------------------------------------

        $externalEvidence = Get-JatLinkedInExternalEvidence `
            -Html $html `
            -LinkedInUrl $linkedInUrl

        # --------------------------------------------------------------------
        # Page availability
        # --------------------------------------------------------------------

        $extractionWarning = ''

        if ($html -match '(?i)Cette offre (?:d''emploi )?n''est plus disponible|job is no longer available|This job is no longer available') {
            $extractionWarning = 'Page LinkedIn expirée ou annonce indisponible.'
        }
		
		# --------------------------------------------------------------------
        # Reference
        # --------------------------------------------------------------------
		$ref = ''
		#if (-not [string]::IsNullOrWhiteSpace(
		#		[string]$externalEvidence.PartnerUrl
		#	)) {
		#		$ref = $jobId
		#	}

        # --------------------------------------------------------------------
        # Final data
        # --------------------------------------------------------------------

        $data = [ordered]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $ref
            PublishedDate = $publishedDate
            Source = 'LinkedIn'

            LinkedInJobId = $jobId
            LinkedInUrl = $linkedInUrl

            ApplyUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrl = [string]$externalEvidence.PartnerUrl
            PartnerUrlKey = [string]$externalEvidence.PartnerUrlKey
            PartnerHost = [string]$externalEvidence.PartnerHost

            Republished = [bool]$relativeDate.Republished
            Clic_postuler = $clickedApply
            ExtractionWarning = $extractionWarning
        }

        # --------------------------------------------------------------------
        # Diagnostics
        # --------------------------------------------------------------------

        if (-not $jobTitle) {
            $diagnostics.Add('Job title was not extracted.')
        }

        if (-not $company) {
            $diagnostics.Add('Hiring company was not identified.')
        }

        if (-not $linkedInUrl) {
            $diagnostics.Add('Canonical LinkedIn URL was not identified.')
        }

        if (-not $externalEvidence.PartnerUrl) {
            $diagnostics.Add('No stable external job listing URL was identified.')
        }

        # The legacy extractor remains enabled until full parity is validated.
        $diagnostics.Add(
            'Legacy fallback is intentionally enabled during the migration phase.'
        )

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Partial' `
            -Data $data `
            -Diagnostics @($diagnostics.ToArray()) `
            -NeedsLegacyFallback $true
    }
    catch {

        return New-JatModuleResult `
            -ModuleId 'Extraction.LinkedIn' `
            -Status 'Failed' `
            -Data $null `
            -Diagnostics @(
                "LinkedIn extraction failed: $($_.Exception.Message)"
            ) `
            -NeedsLegacyFallback $true
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatModule'
)