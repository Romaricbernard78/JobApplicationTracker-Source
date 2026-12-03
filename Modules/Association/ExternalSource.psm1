Set-StrictMode -Version Latest

# ============================================================
# External Source Association Module
# ============================================================

function Get-JatExternalValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Object,

        [Parameter(Mandatory)]
        [string[]]$Names
    )

    if ($null -eq $Object) {
        return $null
    }

    foreach ($name in $Names) {
        if ($Object -is [System.Collections.IDictionary]) {
            if (-not $Object.Contains($name)) {
                continue
            }

            $value = $Object[$name]
        }
        else {
            $property = $Object.PSObject.Properties[$name]

            if ($null -eq $property) {
                continue
            }

            $value = $property.Value
        }

        if ($null -ne $value -and
            -not [string]::IsNullOrWhiteSpace([string]$value)) {
            return $value
        }
    }

    return $null
}

function ConvertTo-JatStableUrlKey {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$Url
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return ''
    }

    try {
        $decodedUrl = [System.Net.WebUtility]::HtmlDecode($Url.Trim())

        $parsedUri = $null

        if (-not [uri]::TryCreate(
            $decodedUrl,
            [UriKind]::Absolute,
            [ref]$parsedUri
        )) {
            return ''
        }

        if ($parsedUri.Scheme -notin @('http', 'https')) {
            return ''
        }

        $hostName = $parsedUri.IdnHost.ToLowerInvariant()

        if ($hostName.StartsWith('www.')) {
            $hostName = $hostName.Substring(4)
        }

        # Preserve non-default ports.
        if (-not $parsedUri.IsDefaultPort) {
            $hostName = "$hostName`:$($parsedUri.Port)"
        }

        $path = [uri]::UnescapeDataString($parsedUri.AbsolutePath)

        $path = [regex]::Replace(
            $path,
            '/+',
            '/'
        )

        $path = $path.TrimEnd('/')

        # Intervieweb language variants identify the same job page.
        if (
            $parsedUri.IdnHost -match '(?i)(^|\.)intervieweb\.it$'
        ) {
            $path = [regex]::Replace(
                $path,
                '(?i)/(fr|en|de|it|es|nl|pt|pl|ro|hu|cs|sk|sv|da|fi)$',
                ''
            )

            $path = $path.TrimEnd('/')
        }

        if ([string]::IsNullOrWhiteSpace($path)) {
            $path = '/'
        }

        return "$hostName$path"
    }
    catch {
        return ''
    }
}

function Get-JatExternalSourceDescriptor {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Source
    )

    $sourceName = [string](Get-JatExternalValue `
        -Object $Source `
        -Names @('Source', 'SourceName', 'Name'))

    $sourceUrl = [string](Get-JatExternalValue `
        -Object $Source `
        -Names @('SourceUrl', 'CanonicalUrl', 'Url', 'OriginalUrl'))

    $stableKey = [string](Get-JatExternalValue `
        -Object $Source `
        -Names @('StableUrlKey', 'PartnerUrlKey'))

    if ([string]::IsNullOrWhiteSpace($stableKey)) {
        $stableKey = ConvertTo-JatStableUrlKey -Url $sourceUrl
    }
    else {
        $stableKey = $stableKey.Trim()

        if ($stableKey -notmatch '^https?://') {
            $stableKey = "https://$stableKey"
        }

        $stableKey = ConvertTo-JatStableUrlKey -Url $stableKey
    }

	$archivePath = [string](Get-JatExternalValue `
		-Object $Source `
		-Names @('ArchivePath', 'HtmlArchivePath', 'CapturePath', 'SourcePath'))

    return [PSCustomObject]@{
        Source = $sourceName
        SourceUrl = $sourceUrl
        StableUrlKey = $stableKey
        ArchivePath = $archivePath
    }
}

function Get-JatLinkedInExternalTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$LinkedInSource
    )

    $partnerUrl = [string](Get-JatExternalValue `
        -Object $LinkedInSource `
        -Names @('PartnerUrl', 'ApplyUrl', 'ExternalUrl'))

    $partnerKey = [string](Get-JatExternalValue `
        -Object $LinkedInSource `
        -Names @('PartnerUrlKey', 'ExternalUrlKey', 'StableUrlKey'))

    if ([string]::IsNullOrWhiteSpace($partnerKey)) {
        $partnerKey = ConvertTo-JatStableUrlKey -Url $partnerUrl
    }
    else {
        $partnerKey = $partnerKey.Trim()

        if ($partnerKey -notmatch '^https?://') {
            $partnerKey = "https://$partnerKey"
        }

        $partnerKey = ConvertTo-JatStableUrlKey -Url $partnerKey
    }

    return [PSCustomObject]@{
        PartnerUrl = $partnerUrl
        PartnerUrlKey = $partnerKey
    }
}

function Get-JatHtmlDescription {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Html,

        [Parameter()]
        [ValidateSet('LinkedIn', 'External', 'Auto')]
        [string]$SourceType = 'Auto'
    )

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return ''
    }

    try {
        $description = ''

        # ------------------------------------------------
        # 1. Extract description from JobPosting JSON-LD
        # ------------------------------------------------

        $jsonScripts = [regex]::Matches(
            $Html,
            '(?is)<script\b[^>]*type\s*=\s*["'']application/ld\+json["''][^>]*>(.*?)</script\s*>'
        )

        foreach ($script in $jsonScripts) {
            try {
                $json = $script.Groups[1].Value

                $data = ConvertFrom-Json `
                    -InputObject $json `
                    -AsHashtable `
                    -ErrorAction Stop

                $items = [System.Collections.Generic.Queue[object]]::new()
                $items.Enqueue($data)

                while ($items.Count -gt 0) {
                    $item = $items.Dequeue()

                    if ($item -is [System.Collections.IDictionary]) {
                        $types = @($item['@type'])

                        if (
                            ($types -contains 'JobPosting') -and
                            -not [string]::IsNullOrWhiteSpace(
                                [string]$item['description']
                            )
                        ) {
                            $description = [string]$item['description']
                            break
                        }

                        foreach ($value in $item.Values) {
                            if (
                                $value -is [System.Collections.IDictionary] -or
                                $value -is [array]
                            ) {
                                $items.Enqueue($value)
                            }
                        }
                    }
                    elseif ($item -is [array]) {
                        foreach ($value in $item) {
                            $items.Enqueue($value)
                        }
                    }
                }

                if (-not [string]::IsNullOrWhiteSpace($description)) {
                    break
                }
            }
            catch {
                continue
            }
        }

        # ------------------------------------------------
        # 2. Extract LinkedIn expandable description
        # ------------------------------------------------

        if (
            [string]::IsNullOrWhiteSpace($description) -and
            $SourceType -in @('LinkedIn', 'Auto')
        ) {
            $linkedinMatch = [regex]::Match(
                $Html,
                '(?is)<(?<tag>[\w:-]+)\b(?=[^>]*\bdata-testid\s*=\s*["'']expandable-text-box["''])[^>]*>'
            )

            if ($linkedinMatch.Success) {
                $startIndex = $linkedinMatch.Index
                $openTagEnd = $linkedinMatch.Index + $linkedinMatch.Length

                $tagName = $linkedinMatch.Groups['tag'].Value

                $remainingHtml = $Html.Substring($openTagEnd)

                $tagPattern = [regex]::new(
                    "(?is)</?$([regex]::Escape($tagName))\b[^>]*>"
                )

                $depth = 1
                $endIndex = -1

                foreach ($tagMatch in $tagPattern.Matches($remainingHtml)) {
                    if ($tagMatch.Value -match '^</') {
                        $depth--
                    }
                    elseif ($tagMatch.Value -notmatch '/\s*>$') {
                        $depth++
                    }

                    if ($depth -eq 0) {
                        $endIndex = $tagMatch.Index
                        break
                    }
                }

                if ($endIndex -ge 0) {
                    $description = $remainingHtml.Substring(0, $endIndex)
                }
            }
        }

        # ------------------------------------------------
        # 3. Extract description from itemprop
        # ------------------------------------------------

        if (
            [string]::IsNullOrWhiteSpace($description) -and
            $SourceType -in @('External', 'Auto')
        ) {
            $itempropMatch = [regex]::Match(
                $Html,
                '(?is)<(?<tag>[\w:-]+)\b(?=[^>]*\bitemprop\s*=\s*["'']description["''])[^>]*>'
            )

            if ($itempropMatch.Success) {
                $openTagEnd = $itempropMatch.Index + $itempropMatch.Length
                $remainingHtml = $Html.Substring($openTagEnd)
                $tagName = $itempropMatch.Groups['tag'].Value

                $tagPattern = [regex]::new(
                    "(?is)</?$([regex]::Escape($tagName))\b[^>]*>"
                )

                $depth = 1
                $endIndex = -1

                foreach ($tagMatch in $tagPattern.Matches($remainingHtml)) {
                    if ($tagMatch.Value -match '^</') {
                        $depth--
                    }
                    elseif ($tagMatch.Value -notmatch '/\s*>$') {
                        $depth++
                    }

                    if ($depth -eq 0) {
                        $endIndex = $tagMatch.Index
                        break
                    }
                }

                if ($endIndex -ge 0) {
                    $description = $remainingHtml.Substring(0, $endIndex)
                }
            }
        }

        # ------------------------------------------------
        # 4. Clean extracted HTML
        # ------------------------------------------------

        if ([string]::IsNullOrWhiteSpace($description)) {
            return ''
        }

        $description = [System.Net.WebUtility]::HtmlDecode(
            $description
        )

        $description = [regex]::Replace(
            $description,
            '(?is)<(script|style|svg|noscript)\b[^>]*>.*?</\1\s*>',
            ' '
        )

        $description = [regex]::Replace(
            $description,
            '(?i)<br\s*/?>|</p\s*>|</div\s*>|</li\s*>|</h[1-6]\s*>',
            "`n"
        )

        $description = [regex]::Replace(
            $description,
            '<[^>]+>',
            ' '
        )

        $description = [regex]::Replace(
            $description,
            '[\t ]+',
            ' '
        )

        $description = [regex]::Replace(
            $description,
            '\s*\n\s*',
            "`n"
        )

        $description = [regex]::Replace(
            $description,
            '\n{3,}',
            "`n`n"
        )

        return $description.Trim()
    }
    catch {
        return ''
    }
}

function Compare-JatHtmlDescriptions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$FirstDescription,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$SecondDescription,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int]$MinimumWords = 8
    )

    function ConvertTo-NormalizedTokens {
		param(
			[AllowEmptyString()]
			[string]$Text
		)

		if ([string]::IsNullOrWhiteSpace($Text)) {
			return @()
		}

		$normalized = $Text.Normalize(
			[System.Text.NormalizationForm]::FormD
		)

		$normalized = [regex]::Replace(
			$normalized,
			'\p{Mn}',
			''
		)

		$normalized = $normalized.ToLowerInvariant()

		$normalized = [regex]::Replace(
			$normalized,
			'[^a-z0-9]+',
			' '
		)

		$normalized = [regex]::Replace(
			$normalized,
			'\s+',
			' '
		).Trim()

		if ([string]::IsNullOrWhiteSpace($normalized)) {
			return @()
		}

		return $normalized.Split(
			' ',
			[System.StringSplitOptions]::RemoveEmptyEntries
		)
	}
    $firstTokens = @(ConvertTo-NormalizedTokens -Text $FirstDescription)
    $secondTokens = @(ConvertTo-NormalizedTokens -Text $SecondDescription)

    $firstCount = $firstTokens.Count
    $secondCount = $secondTokens.Count

    $matches = [System.Collections.Generic.List[object]]::new()

    if ($firstCount -eq 0 -or $secondCount -eq 0) {
        return [PSCustomObject]@{
            FirstWordCount = $firstCount
            SecondWordCount = $secondCount
            CommonPassages = @()
        }
    }

    $matrixRows = [int]($firstCount + 1)
	$matrixColumns = [int]($secondCount + 1)

	$matrix = [int[,]]::new(
		$matrixRows,
		$matrixColumns
	)

    # ------------------------------------------------
    # Build the longest common contiguous sequence matrix
    # ------------------------------------------------

    for ($i = 1; $i -le $firstCount; $i++) {
        for ($j = 1; $j -le $secondCount; $j++) {

            if ($firstTokens[$i - 1] -ceq $secondTokens[$j - 1]) {
                $previousLength = [int]$matrix.GetValue(
                    ($i - 1),
                    ($j - 1)
                )

                $matrix.SetValue(
                    ($previousLength + 1),
                    $i,
                    $j
                )
            }
        }
    }

    # ------------------------------------------------
    # Extract common passages
    # ------------------------------------------------

    for ($i = 1; $i -le $firstCount; $i++) {
        for ($j = 1; $j -le $secondCount; $j++) {

            $length = [int]$matrix.GetValue($i, $j)

            if ($length -lt $MinimumWords) {
                continue
            }

            $hasNextMatch = $false

            if ($i -lt $firstCount -and $j -lt $secondCount) {
                $hasNextMatch = (
                    $firstTokens[$i] -ceq $secondTokens[$j]
                )
            }

            if ($hasNextMatch) {
                continue
            }

            $startIndex = $i - $length

            $passageTokens = [System.Collections.Generic.List[string]]::new()

            for (
                $tokenIndex = $startIndex;
                $tokenIndex -lt $i;
                $tokenIndex++
            ) {
                $passageTokens.Add(
                    [string]$firstTokens[$tokenIndex]
                )
            }

            $passage = [string]::Join(
                ' ',
                $passageTokens.ToArray()
            )

            $matches.Add(
                [PSCustomObject]@{
                    WordCount = $length
                    Text = $passage
                    FirstStartIndex = $startIndex
                    SecondStartIndex = $j - $length
                }
            )
        }
    }

    $uniqueMatches = @(
        $matches |
            Sort-Object -Property WordCount -Descending |
            Group-Object -Property Text |
            ForEach-Object {
                $_.Group[0]
            } |
            Sort-Object -Property WordCount -Descending
    )

    return [PSCustomObject]@{
        FirstWordCount = $firstCount
        SecondWordCount = $secondCount
        CommonPassages = $uniqueMatches
    }
}

function Compare-JatExternalHtmlCaptures {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$LinkedInHtml,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$ExternalHtml,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int]$MinimumWords = 8
    )

    $linkedinDescription = Get-JatHtmlDescription `
        -Html $LinkedInHtml `
        -SourceType LinkedIn

    $externalDescription = Get-JatHtmlDescription `
        -Html $ExternalHtml `
        -SourceType External

    $comparison = Compare-JatHtmlDescriptions `
        -FirstDescription $linkedinDescription `
        -SecondDescription $externalDescription `
        -MinimumWords $MinimumWords

    return [PSCustomObject]@{
        LinkedInWordCount = $comparison.FirstWordCount
        ExternalWordCount = $comparison.SecondWordCount

        LinkedInDescription = $linkedinDescription
        ExternalDescription = $externalDescription

        HasCommonPassages = ($comparison.CommonPassages.Count -gt 0)
        CommonPassages = @($comparison.CommonPassages)
    }
}

function New-JatExternalAssociationDecision {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [bool]$IsMatch,

        [Parameter(Mandatory)]
        [string]$Decision,

        [Parameter()]
        [AllowNull()]
        [object]$LinkedInSource,

        [Parameter()]
        [AllowNull()]
        [object]$ExternalSource,

        [Parameter()]
        [string]$MatchedKey = '',

        [Parameter()]
        [string]$Diagnostic = ''
    )

    $linkedInDescriptor = $null
    $externalDescriptor = $null

    if ($null -ne $LinkedInSource) {
        $linkedInDescriptor = Get-JatExternalSourceDescriptor `
            -Source $LinkedInSource
    }

    if ($null -ne $ExternalSource) {
        $externalDescriptor = Get-JatExternalSourceDescriptor `
            -Source $ExternalSource
    }

    $primarySource = $null
    $secondarySource = $null

    if ($IsMatch) {
        $primarySource = $externalDescriptor
        $secondarySource = $linkedInDescriptor
    }

    $data = [ordered]@{
        IsMatch = $IsMatch
        Decision = $Decision
        MatchMethod = 'ExactStableExternalUrl'
        MatchedKey = $MatchedKey

        PrimarySource = $primarySource
        SecondarySource = $secondarySource

        LinkedInSource = $linkedInDescriptor
        ExternalSource = $externalDescriptor

        PreserveBothArchives = $IsMatch
        CreateNewApplication = $false
        UpdateExistingApplication = $false

        RequiresCoreValidation = $true
    }

    return $data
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
        $operation = [string](Get-JatExternalValue -Object $Context -Names @('Operation'))
        if ($operation -eq 'FindContentCandidates') {
            $linkedInHtml = [string](Get-JatExternalValue -Object $Context -Names @('LinkedInHtml', 'Html'))
            $externalCandidates = @(
                Get-JatExternalValue -Object $Context -Names @('ExternalCandidates')
            )
            if ([string]::IsNullOrWhiteSpace($linkedInHtml)) {
                throw 'LinkedIn HTML is required for content-candidate discovery.'
            }

            $matches = [System.Collections.Generic.List[object]]::new()
            $diagnostics = [System.Collections.Generic.List[string]]::new()

            foreach ($candidate in $externalCandidates) {
                $externalHtml = [string](Get-JatExternalValue -Object $candidate -Names @('Html'))
                $candidateId = [int](Get-JatExternalValue -Object $candidate -Names @('ApplicationId'))

                if ([string]::IsNullOrWhiteSpace($externalHtml) -or $candidateId -le 0) {
                    continue
                }

                try {
                    $comparison = Compare-JatExternalHtmlCaptures -LinkedInHtml $linkedInHtml -ExternalHtml $externalHtml
                    if (-not $comparison.HasCommonPassages) {
                        continue
                    }

                    $matches.Add([PSCustomObject]@{
                        ApplicationId = $candidateId
                        Company = [string](Get-JatExternalValue -Object $candidate -Names @('Company'))
                        JobTitle = [string](Get-JatExternalValue -Object $candidate -Names @('JobTitle'))
                        Location = [string](Get-JatExternalValue -Object $candidate -Names @('Location'))
                        ApplyUrl = [string](Get-JatExternalValue -Object $candidate -Names @('ApplyUrl'))
                        HtmlFilePath = [string](Get-JatExternalValue -Object $candidate -Names @('HtmlFilePath'))
                        LinkedInWordCount = $comparison.LinkedInWordCount
                        ExternalWordCount = $comparison.ExternalWordCount
                        CommonPassages = @($comparison.CommonPassages)
                        MatchMethod = 'DescriptionContent'
                        Decision = 'ContentMatchCandidate'
                    })
                }
                catch {
                    $diagnostics.Add("Could not compare external application ID ${candidateId}: $($_.Exception.Message)")
                }
            }

            $decision = if ($matches.Count -gt 0) { 'ContentMatchCandidates' } else { 'NoAssociationCandidate' }
            $diagnostics.Add("Content candidate comparison completed. Matches: $($matches.Count).")

            return New-JatModuleResult -ModuleId 'Association.ExternalSource' -Status 'Partial' -Data @{
                Decision = $decision
                Candidates = @($matches.ToArray())
                MatchMethod = 'DescriptionContent'
                RequiresCoreValidation = $true
                AutoAssociationAllowed = $false
            } -Diagnostics $diagnostics.ToArray() -NeedsLegacyFallback $false
        }

        $linkedInData = Get-JatExternalValue `
			-Object $Context `
			-Names @('LinkedIn')

		$linkedInSource = Get-JatExternalValue `
			-Object $Context `
			-Names @('LinkedInSource')

        # Legacy flat plans provide previous results through the generic
        # ModuleResults dictionary. Resolve LinkedIn data here, not in Engine.
        if ($null -eq $linkedInData) {
            $moduleResults = Get-JatExternalValue -Object $Context -Names @('ModuleResults')
            if ($moduleResults -is [System.Collections.IDictionary] -and $moduleResults.Contains('Extraction.LinkedIn')) {
                $linkedinResult = $moduleResults['Extraction.LinkedIn']
                $linkedInData = Get-JatExternalValue -Object $linkedinResult -Names @('Data')
            }
        }

        if ($null -eq $linkedInSource -and $null -ne $linkedInData) {
            $sourceUrl = [string](Get-JatExternalValue -Object $Context -Names @('SourceUrl'))
            $sourcePath = [string](Get-JatExternalValue -Object $Context -Names @('SourcePath'))
            $sourceMetadata = Get-JatExternalValue -Object $Context -Names @('Metadata')
            $linkedInSource = @{
                Source = 'LinkedIn'
                SourceUrl = $sourceUrl
                StableUrlKey = ConvertTo-JatStableUrlKey -Url $sourceUrl
                ArchivePath = $sourcePath
                Metadata = $sourceMetadata
            }
        }

		$externalSource = Get-JatExternalValue `
			-Object $Context `
			-Names @('ExternalSource', 'External')

		if ($null -eq $linkedInData) {
			throw 'LinkedIn extraction data is missing.'
		}

		if ($null -eq $linkedInSource) {
			# Compatibility fallback for contexts without a separate capture descriptor.
			$linkedInSource = $linkedInData
		}

		if ($null -eq $externalSource) {
			throw 'External source information is missing.'
		}

        # ----------------------------------------------------
        # Extract LinkedIn external target
        # ----------------------------------------------------

        $linkedInTarget = Get-JatLinkedInExternalTarget `
			-LinkedInSource $linkedInData

        # ----------------------------------------------------
        # Extract external source descriptor
        # ----------------------------------------------------

        $externalDescriptor = Get-JatExternalSourceDescriptor `
            -Source $externalSource

                # ----------------------------------------------------
        # Validate explicit stable URL evidence
        # ----------------------------------------------------

        $diagnostics = [System.Collections.Generic.List[string]]::new()

        $hasLinkedInExternalUrl = -not (
            [string]::IsNullOrWhiteSpace(
                $linkedInTarget.PartnerUrlKey
            )
        )

        $hasExternalStableUrl = -not (
            [string]::IsNullOrWhiteSpace(
                $externalDescriptor.StableUrlKey
            )
        )

        if (-not $hasLinkedInExternalUrl) {
            $diagnostics.Add(
                'LinkedIn capture does not contain an explicit external URL. Content comparison will be used.'
            )
        }

        if (-not $hasExternalStableUrl) {
            $diagnostics.Add(
                'External source does not contain a valid stable URL. Content comparison will be used.'
            )
        }

        # ----------------------------------------------------
        # Exact URL comparison
        # ----------------------------------------------------

        $isMatch = $hasLinkedInExternalUrl -and `
            $hasExternalStableUrl -and `
            (
                $linkedInTarget.PartnerUrlKey -ceq `
                $externalDescriptor.StableUrlKey
            )

        if ($isMatch) {
            $decisionName = 'ExplicitExternalMatch'
            $matchMethod = 'ExactStableExternalUrl'

            $diagnostics.Add(
                'Exact stable external URL match confirmed.'
            )
        }
        else {
            # ------------------------------------------------
            # Content comparison
            # ------------------------------------------------

            $linkedinHtml = [string](
                Get-JatExternalValue `
                    -Object $Context `
                    -Names @('Html', 'RawHtml', 'Content')
            )

            $externalHtml = [string](
                Get-JatExternalValue `
                    -Object $externalSource `
                    -Names @('Html', 'RawHtml', 'Content')
            )

            $linkedinDescription = Get-JatHtmlDescription `
                -Html $linkedinHtml `
                -SourceType LinkedIn

            $externalDescription = Get-JatHtmlDescription `
                -Html $externalHtml `
                -SourceType External

            $comparison = Compare-JatHtmlDescriptions `
                -FirstDescription $linkedinDescription `
                -SecondDescription $externalDescription `
                -MinimumWords 8

            if ($comparison.CommonPassages.Count -gt 0) {
                $decisionName = 'ContentMatchCandidate'
                $matchMethod = 'DescriptionContent'

                $diagnostics.Add(
                    'Common passages found in LinkedIn and external descriptions.'
                )

                $diagnostics.Add(
                    'Manual validation is required before association.'
                )
            }
            else {
                $decisionName = 'NoAssociationCandidate'
                $matchMethod = 'NoMatch'

                $diagnostics.Add(
                    'No sufficiently long common passage was found.'
                )
            }
        }

        # ----------------------------------------------------
        # Build association decision
        # ----------------------------------------------------

        $decision = New-JatExternalAssociationDecision `
            -IsMatch $isMatch `
            -Decision $decisionName `
            -LinkedInSource $linkedInSource `
            -ExternalSource $externalSource `
            -MatchedKey $(if ($isMatch) {
                $linkedInTarget.PartnerUrlKey
            }
            else {
                ''
            }) `
            -Diagnostic ($diagnostics -join ' ')

        $decision['MatchMethod'] = $matchMethod

        if (-not $isMatch -and $decisionName -eq 'ContentMatchCandidate') {
            $decision['PrimarySource'] = $decision['ExternalSource']
            $decision['SecondarySource'] = $decision['LinkedInSource']
            $decision['PreserveBothArchives'] = $true
            $decision['RequiresCoreValidation'] = $true
        }

        if (-not $isMatch) {
            $decision['IsMatch'] = $false
            $decision['ContentComparison'] = $comparison
            $decision['CommonPassages'] = @(
                $comparison.CommonPassages
            )
        }

        if ($decisionName -eq 'ExplicitExternalMatch') {
            $diagnostics.Add(
                'External source selected as primary source.'
            )

            $diagnostics.Add(
                'LinkedIn selected as secondary source.'
            )

            $diagnostics.Add(
                'Both HTML archives must be preserved.'
            )
        }

        # ----------------------------------------------------
        # Return contract result
        # ----------------------------------------------------

        return New-JatModuleResult `
            -ModuleId 'Association.ExternalSource' `
            -Status 'Partial' `
            -Data $decision `
            -Diagnostics $diagnostics.ToArray() `
            -NeedsLegacyFallback $false
    }
    catch {
        return New-JatModuleResult `
            -ModuleId 'Association.ExternalSource' `
            -Status 'Failed' `
            -Data $null `
            -Diagnostics @($_.Exception.Message) `
            -NeedsLegacyFallback $true
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatModule',
    'Compare-JatExternalHtmlCaptures'
)