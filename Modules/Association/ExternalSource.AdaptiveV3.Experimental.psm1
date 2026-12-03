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
        [Parameter(Mandatory)][AllowEmptyString()][string]$FirstDescription,
        [Parameter(Mandatory)][AllowEmptyString()][string]$SecondDescription,
        [Parameter()][ValidateRange(1, 100)][int]$MinimumWords = 8
    )

    function ConvertTo-NormalizedTokens {
        param([AllowEmptyString()][string]$Text)
        if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
        $normalized = $Text.Normalize([System.Text.NormalizationForm]::FormD)
        $normalized = [regex]::Replace($normalized, '\p{Mn}', '')
        $normalized = $normalized.ToLowerInvariant()
        $normalized = [regex]::Replace($normalized, '[^a-z0-9]+', ' ')
        $normalized = [regex]::Replace($normalized, '\s+', ' ').Trim()
        if ([string]::IsNullOrWhiteSpace($normalized)) { return @() }
        return $normalized.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
    }

    $totalWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $firstTokens = @(ConvertTo-NormalizedTokens -Text $FirstDescription)
    $secondTokens = @(ConvertTo-NormalizedTokens -Text $SecondDescription)
    $firstCount = $firstTokens.Count
    $secondCount = $secondTokens.Count
    $matches = [System.Collections.Generic.List[object]]::new()

    if ($firstCount -eq 0 -or $secondCount -eq 0) {
        $totalWatch.Stop()
        return [PSCustomObject]@{
            FirstWordCount = $firstCount
            SecondWordCount = $secondCount
            CommonPassages = @()
            Strategy = 'Empty'
            CandidatePairDensityPercent = 0.0
            FrequencyIndexMs = 0.0
            DecisionMs = 0.0
            PositionIndexMs = 0.0
            DpMs = 0.0
            PostProcessingMs = 0.0
            TotalComparisonMs = $totalWatch.Elapsed.TotalMilliseconds
        }
    }

    $minimumCount = [math]::Min($firstCount, $secondCount)
    $sparseThresholdPercent = if ($minimumCount -le 1500) { 1.30 }else { 1.60 }
    [long]$totalCandidatePairs = [long]$firstCount * [long]$secondCount
    [long]$candidatePairs = 0

    # Phase 1: index frequencies from the shorter description to limit dictionary size.
    # Candidate-pair counting is symmetric, so the longer description can be scanned.
    $frequencyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ($firstCount -le $secondCount) {
        $frequencyTokens = $firstTokens
        $scanTokens = $secondTokens
    }else {
        $frequencyTokens = $secondTokens
        $scanTokens = $firstTokens
    }

    $frequencyByToken = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    foreach ($tokenValue in $frequencyTokens) {
        $token = [string]$tokenValue
        if ($frequencyByToken.ContainsKey($token)) {
            $frequencyByToken[$token] = $frequencyByToken[$token] + 1
        }else {
            $frequencyByToken.Add($token, 1)
        }
    }
    $frequencyWatch.Stop()

    # Phase 2: estimate pair density by scanning the longer description.
    # Abort as soon as TwoRow is clearly preferable.
    $decisionWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $useSparse = $true
    foreach ($tokenValue in $scanTokens) {
        $token = [string]$tokenValue
        if ($frequencyByToken.ContainsKey($token)) {
            $candidatePairs += $frequencyByToken[$token]
        }
        $currentDensity = 100.0 * [double]$candidatePairs / [double]$totalCandidatePairs
        if ($currentDensity -gt $sparseThresholdPercent) {
            $useSparse = $false
            break
        }
    }
    $decisionWatch.Stop()
    $candidateDensityPercent = 100.0 * [double]$candidatePairs / [double]$totalCandidatePairs

    $positionIndexMs = 0.0
    $dpWatch = [System.Diagnostics.Stopwatch]::StartNew()

    if ($useSparse) {
        $strategy = 'Sparse'

        # Build positional lists only after Sparse has been selected.
        $positionWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $positionsByToken = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
        for ($j = 0; $j -lt $secondCount; $j++) {
            $token = [string]$secondTokens[$j]
            if (-not $positionsByToken.ContainsKey($token)) {
                $positionsByToken.Add($token, [System.Collections.Generic.List[int]]::new())
            }
            $positionsByToken[$token].Add($j + 1)
        }
        $positionWatch.Stop()
        $positionIndexMs = $positionWatch.Elapsed.TotalMilliseconds

        $previousRow = [int[]]::new($secondCount + 1)
        $currentRow = [int[]]::new($secondCount + 1)
        $previousTouched = [System.Collections.Generic.List[int]]::new()
        $currentTouched = [System.Collections.Generic.List[int]]::new()

        for ($i = 1; $i -le $firstCount; $i++) {
            foreach ($position in $currentTouched) {
                $currentRow[$position] = 0
            }
            $currentTouched.Clear()

            $token = [string]$firstTokens[$i - 1]
            if ($positionsByToken.ContainsKey($token)) {
                foreach ($j in $positionsByToken[$token]) {
                    $length = $previousRow[$j - 1] + 1
                    $currentRow[$j] = $length
                    $currentTouched.Add($j)

                    if ($length -lt $MinimumWords) { continue }

                    $hasNextMatch = $false
                    if ($i -lt $firstCount -and $j -lt $secondCount) {
                        $hasNextMatch = ($firstTokens[$i] -ceq $secondTokens[$j])
                    }
                    if ($hasNextMatch) { continue }

                    $startIndex = $i - $length
                    $passage = [string]::Join(' ', [string[]]$firstTokens, $startIndex, $length)
                    $matches.Add([PSCustomObject]@{
                        WordCount = $length
                        Text = $passage
                        FirstStartIndex = $startIndex
                        SecondStartIndex = $j - $length
                    })
                }
            }

            $temporaryRow = $previousRow
            $previousRow = $currentRow
            $currentRow = $temporaryRow
            $temporaryTouched = $previousTouched
            $previousTouched = $currentTouched
            $currentTouched = $temporaryTouched
        }
    }else {
        $strategy = 'TwoRow'
        $previousRow = [int[]]::new($secondCount + 1)
        $currentRow = [int[]]::new($secondCount + 1)

        for ($i = 1; $i -le $firstCount; $i++) {
            for ($j = 1; $j -le $secondCount; $j++) {
                if ($firstTokens[$i - 1] -ceq $secondTokens[$j - 1]) {
                    $currentRow[$j] = $previousRow[$j - 1] + 1
                }else {
                    $currentRow[$j] = 0
                }

                $length = $currentRow[$j]
                if ($length -lt $MinimumWords) { continue }

                $hasNextMatch = $false
                if ($i -lt $firstCount -and $j -lt $secondCount) {
                    $hasNextMatch = ($firstTokens[$i] -ceq $secondTokens[$j])
                }
                if ($hasNextMatch) { continue }

                $startIndex = $i - $length
                $passage = [string]::Join(' ', [string[]]$firstTokens, $startIndex, $length)
                $matches.Add([PSCustomObject]@{
                    WordCount = $length
                    Text = $passage
                    FirstStartIndex = $startIndex
                    SecondStartIndex = $j - $length
                })
            }

            $temporaryRow = $previousRow
            $previousRow = $currentRow
            $currentRow = $temporaryRow
            [Array]::Clear($currentRow, 0, $currentRow.Length)
        }
    }

    $dpWatch.Stop()
    $postWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $uniqueMatches = @(
        $matches |
            Sort-Object -Property WordCount -Descending |
            Group-Object -Property Text |
            ForEach-Object { $_.Group[0] } |
            Sort-Object -Property WordCount -Descending
    )
    $postWatch.Stop()
    $totalWatch.Stop()

    return [PSCustomObject]@{
        FirstWordCount = $firstCount
        SecondWordCount = $secondCount
        CommonPassages = $uniqueMatches
        Strategy = $strategy
        CandidatePairDensityPercent = $candidateDensityPercent
        FrequencyIndexMs = $frequencyWatch.Elapsed.TotalMilliseconds
        DecisionMs = $decisionWatch.Elapsed.TotalMilliseconds
        PositionIndexMs = $positionIndexMs
        DpMs = $dpWatch.Elapsed.TotalMilliseconds
        PostProcessingMs = $postWatch.Elapsed.TotalMilliseconds
        TotalComparisonMs = $totalWatch.Elapsed.TotalMilliseconds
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
        ComparisonStrategy = $comparison.Strategy
        CandidatePairDensityPercent = $comparison.CandidatePairDensityPercent
        FrequencyIndexMs = $comparison.FrequencyIndexMs
        DecisionMs = $comparison.DecisionMs
        PositionIndexMs = $comparison.PositionIndexMs
        DpMs = $comparison.DpMs
        PostProcessingMs = $comparison.PostProcessingMs
        TotalComparisonMs = $comparison.TotalComparisonMs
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
        $linkedInData = Get-JatExternalValue `
			-Object $Context `
			-Names @('LinkedIn')

		$linkedInSource = Get-JatExternalValue `
			-Object $Context `
			-Names @('LinkedInSource')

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