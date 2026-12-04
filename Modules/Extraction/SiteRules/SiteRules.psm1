Set-StrictMode -Version Latest

function Repair-JatSiteRuleMojibake {
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }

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

function Get-JatSiteRuleText {
    [CmdletBinding()]
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $text = [System.Net.WebUtility]::HtmlDecode($Value)
    $text = [regex]::Replace($text, '(?is)<(script|style)\b.*?</\1>', ' ')
    $text = [regex]::Replace($text, '(?is)<[^>]+>', ' ')
    return [regex]::Replace($text, '\s+', ' ').Trim()
}

function Get-JatSiteRulePlainText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html)
    $text = [regex]::Replace($Html, '(?is)<(script|style)\b.*?</\1>', ' ')
    $text = [regex]::Replace($text, '(?is)<[^>]+>', ' ')
    $text = [System.Net.WebUtility]::HtmlDecode($text)
    return [regex]::Replace($text, '\s+', ' ').Trim()
}

function Get-JatSiteRuleMetaContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter(Mandatory)][string[]]$Names
    )
    foreach ($tagMatch in [regex]::Matches($Html, '(?is)<meta\b[^>]*>')) {
        $tag = $tagMatch.Value
        foreach ($name in $Names) {
            $nameMatch = [regex]::Match(
                $tag,
                '(?is)(?:\bname|\bproperty|\bitemprop)\s*=\s*["'']' + [regex]::Escape($name) + '["'']'
            )
            if (-not $nameMatch.Success) { continue }
            $contentPattern = "(?is)\bcontent\s*=\s*(?:""(?<value>[^""]*)""|'(?<value>[^']*)'|(?<value>[^\s>]+))"
            $contentMatch = [regex]::Match($tag, $contentPattern)
            if ($contentMatch.Success) {
                return [System.Net.WebUtility]::HtmlDecode($contentMatch.Groups['value'].Value).Trim()
            }
        }
    }
    return ''
}

function Get-JatSiteRulePageTitle {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html)
    $value = Get-JatSiteRuleMetaContent -Html $Html -Names @('og:title')
    if (-not $value) {
        $match = [regex]::Match($Html, '(?is)<title\b[^>]*>(?<value>.*?)</title>')
        if ($match.Success) { $value = Get-JatSiteRuleText -Value $match.Groups['value'].Value }
    }
    return $value
}

function Get-JatSiteRuleTitleTag {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html)
    $match = [regex]::Match($Html, '(?is)<title\b[^>]*>(?<value>.*?)</title>')
    if (-not $match.Success) { return '' }
    return Get-JatSiteRuleText -Value $match.Groups['value'].Value
}

function Get-JatSiteRuleBreadcrumbJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html)
    $jsonLdPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'
    foreach ($scriptTag in [regex]::Matches($Html, $jsonLdPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)) {
        try {
            $node = ConvertFrom-Json -InputObject ([System.Net.WebUtility]::HtmlDecode($scriptTag.Groups['json'].Value)) -AsHashtable -ErrorAction Stop
            foreach ($candidate in @($node)) {
                if ($candidate -is [System.Collections.IDictionary] -and [string]$candidate['@type'] -eq 'BreadcrumbList') {
                    $items = @($candidate['itemListElement'])
                    if ($items.Count -gt 0) {
                        $lastItem = $items[-1]
                        if ($lastItem -is [System.Collections.IDictionary] -and $lastItem['name']) {
                            return [string]$lastItem['name']
                        }
                    }
                }
            }
        }
        catch {
            continue
        }
    }
    return ''
}

function Get-JatSiteRuleDataCyText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter(Mandatory)][string]$Name
    )
    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-cy\s*=\s*["'']?' + $escapedName + '(?:["'']|(?=\s|>)))[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }
    return Get-JatSiteRuleText -Value $match.Groups['value'].Value
}

function Get-JatSiteRuleDataTagText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter(Mandatory)][string]$Name
    )
    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-tag\s*=\s*["'']' + $escapedName + '["''])[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }
    return Get-JatSiteRuleText -Value $match.Groups['value'].Value
}

function Get-JatSiteRuleCaptureDate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter()][AllowNull()][object]$Metadata
    )
    $captureText = Get-JatSiteRuleMetaContent -Html $Html -Names @('jat-captured-at')
    if (-not $captureText -and $Metadata -is [System.Collections.IDictionary]) {
        $captureText = [string]$Metadata['jat-captured-at']
    }
    if ($captureText) {
        try { return ([datetimeoffset]::Parse($captureText)).LocalDateTime }
        catch { }
    }
    return [datetime]::Now
}

function Get-JatSiteRulePropertyValue {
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

function Get-JatFranceTravailRelativeDate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter()][AllowNull()][object]$Metadata
    )
    $description = Get-JatSiteRuleMetaContent -Html $Html -Names @('description')
    if (-not $description) { return '' }
    $match = [regex]::Match(
        $description,
        '(?i)offre\s+publiée\s+(?<relative>aujourd.hui|hier|il\s+y\s+a\s+\d+\s+(?:minute|heure|jour|semaine|mois|an)s?)'
    )
    if (-not $match.Success) { return '' }
    $captureDate = Get-JatSiteRuleCaptureDate -Html $Html -Metadata $Metadata
    $relative = $match.Groups['relative'].Value
    if ($relative -match '(?i)^aujourd.hui$') { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier$') { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute$'  { $date = $captureDate.AddMinutes(-$count) }
            '^heure$'   { $date = $captureDate.AddHours(-$count) }
            '^jour$'    { $date = $captureDate.AddDays(-$count) }
            '^semaine$' { $date = $captureDate.AddDays(-7 * $count) }
            '^mois$'    { $date = $captureDate.AddMonths(-$count) }
            '^an$'      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }
    return ''
}

function Get-JatJenesuispasuncvApiFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][hashtable]$Context
    )

    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -notin @('http', 'https') -or
        $uri.Host -notmatch '(?i)(^|\.)jenesuispasuncv\.fr$') {
        return $null
    }

    $uuidMatch = [regex]::Match(
        $uri.AbsolutePath,
        '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
    )
    if (-not $uuidMatch.Success) { return $null }

    try {
        if ($Context.ContainsKey('PublicApiResponse')) {
            $apiResponse = $Context['PublicApiResponse']
        }else {
            $apiUrl = 'https://api.jenesuispasuncv.fr/api/odas/public/recruitment/' + $uuidMatch.Value
            $apiResponse = Invoke-RestMethod -Uri $apiUrl -Method Get -TimeoutSec 15 -Headers @{
                Accept = 'application/json'
                'User-Agent' = 'JobApplicationTracker/0.4.32'
            } -ErrorAction Stop
        }

        if ($null -eq $apiResponse) { return $null }
        $data = $apiResponse
        foreach ($wrapper in @('data', 'result', 'recruitment', 'offer')) {
            $wrappedData = Get-JatSiteRulePropertyValue -Rule $data -Names @($wrapper)
            if ($null -ne $wrappedData) {
                $data = $wrappedData
                break
            }
        }

        $company = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('organizationName'))
        $jobTitle = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('jobTitle'))
        $city = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('city'))
        $zipCode = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('zipCode'))
        $reference = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('id'))
        if (-not $reference) { $reference = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('code')) }
        $publishedDate = [string](Get-JatSiteRulePropertyValue -Rule $data -Names @('publicationDate'))

        $location = ''
        if ($city -and $zipCode) { $location = "$city ($zipCode)" }
        elseif ($city) { $location = $city }
        elseif ($zipCode) { $location = $zipCode }

        if ($publishedDate) {
            try {
                $publishedDate = ([datetimeoffset]::Parse($publishedDate)).ToString('yyyy-MM-dd')
            }
            catch {
                if ($publishedDate -match '^\d{4}-\d{2}-\d{2}') {
                    $publishedDate = $matches[0]
                }
            }
        }

        $fields = [ordered]@{}
        foreach ($entry in @(
            @{ Name = 'Company'; Value = $company },
            @{ Name = 'JobTitle'; Value = $jobTitle },
            @{ Name = 'Location'; Value = $location },
            @{ Name = 'Reference'; Value = $reference },
            @{ Name = 'PublishedDate'; Value = $publishedDate }
        )) {
            if (-not [string]::IsNullOrWhiteSpace([string]$entry.Value)) {
                $fields[$entry.Name] = [string]$entry.Value
            }
        }

        if ($fields.Count -eq 0) { return $null }
        return $fields
    }
    catch {
        # API enrichment is optional; the generic HTML result remains available.
        return $null
    }
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = Repair-JatSiteRuleMojibake -Text ([string]$Context['Html'])
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $metadata = $Context['Metadata']
    $genericData = $Context['GenericData']
    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $clearFieldsAfterRules = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')
        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }
        $referenceMatch = [regex]::Match($html, '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)')
        if ($referenceMatch.Success) { $fields.Reference = $referenceMatch.Groups['value'].Value.Trim() }
        $locationMatch = [regex]::Match($html, '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>')
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }
        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    if ($url -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFieldsAfterRules.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFieldsAfterRules.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if ($source -eq 'Company website' -and $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/') {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'
        $locationMatch = [regex]::Match($html, '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>')
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }
        $dateMatch = [regex]::Match($html, '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>')
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch { }
        }
    }

    # France Travail - stable data-cy fields and page-level publication metadata.
    if ($source -eq 'France Travail') {
        $ruleIds.Add('FranceTravail.DataCy')
        $ftCompany = Get-JatSiteRuleDataCyText -Html $html -Name 'nom-etablissement'
        $ftJobTitle = Get-JatSiteRuleDataCyText -Html $html -Name 'intituleOffre'
        $ftLocation = Get-JatSiteRuleDataCyText -Html $html -Name 'lieuTravail_entete'
        $ftReference = Get-JatSiteRuleDataCyText -Html $html -Name 'numeroOffre'
        if ($ftCompany) { $fields.Company = $ftCompany }
        if ($ftJobTitle) { $fields.JobTitle = $ftJobTitle }
        if ($ftLocation) { $fields.Location = $ftLocation }
        if ($ftReference) { $fields.Reference = $ftReference -replace '^Offre\s+n[°º]\s*', '' }
        $relativeDate = Get-JatFranceTravailRelativeDate -Html $html -Metadata $metadata
        if ($relativeDate) { $fields.PublishedDate = $relativeDate }

        $ftTitle = Get-JatSiteRuleTitleTag -Html $html
        if (-not $ftTitle) { $ftTitle = Get-JatSiteRulePageTitle -Html $html }
        $ftTitle = $ftTitle -replace '\s*\|\s*France Travail(?:\.fr)?\s*$', ''
        $ftTitle = $ftTitle -replace "^Offre d'emploi\s+", ''
        if ($ftTitle -match '^(?<job>.+?)\s+-\s*(?<dept>\d{2,3})\s*-\s*(?<city>.+?)\s*-\s*(?<ref>(?=[A-Z0-9]*[A-Z])[A-Z0-9]{5,}|\d{5,})$') {
            if (-not $fields.JobTitle) { $fields.JobTitle = $matches.job.Trim() }
            if (-not $fields.Location) { $fields.Location = "$($matches.city.Trim()) ($($matches.dept))" }
            if (-not $fields.Reference) { $fields.Reference = $matches.ref.Trim() }
        }

        if (-not $fields.Company) {
            $companyPatterns = @(
                '(?is)data-cy\s*=\s*["'']nom-etablissement["''][^>]*>(?<value>.*?)</[^>]+>',
                '(?is)data-testid\s*=\s*["'']company-name["''][^>]*>(?<value>.*?)</[^>]+>',
                '(?is)itemprop\s*=\s*["'']hiringOrganization["''][^>]*>(?<value>.*?)</[^>]+>'
            )
            foreach ($companyPattern in $companyPatterns) {
                $companyMatch = [regex]::Match($html, $companyPattern)
                if ($companyMatch.Success) {
                    $company = Get-JatSiteRuleText -Value $companyMatch.Groups['value'].Value
                    if ($company) { $fields.Company = $company; break }
                }
            }
        }
        if (-not $fields.PublishedDate) {
            $visibleDate = [regex]::Match($html, '(?is)(?:Publiée|Publié|Date de publication)\s*(?:le)?\s*[:\-]?\s*(?<date>\d{1,2}/\d{1,2}/\d{4})')
            if ($visibleDate.Success) {
                $parsedDate = [datetime]::MinValue
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                if ([datetime]::TryParseExact($visibleDate.Groups['date'].Value, @('dd/MM/yyyy', 'd/M/yyyy'), $culture, [System.Globalization.DateTimeStyles]::None, [ref]$parsedDate)) {
                    $fields.PublishedDate = $parsedDate.ToString('yyyy-MM-dd')
                }
            }
        }
    }

    # Indeed - title parsing plus the structured company/location panel.
    if ($source -eq 'Indeed') {
        $ruleIds.Add('Indeed.CompanyLocationPanel')
        $indeedTitle = Get-JatSiteRuleTitleTag -Html $html
        if (-not $indeedTitle) { $indeedTitle = Get-JatSiteRulePageTitle -Html $html }
        if ($indeedTitle -match '^(?<job>.+?)\s*-\s*(?<location>\d{5}\s+.+?)\s+-\s+Indeed(?:\.com|\.fr)?$') {
            $fields.JobTitle = $matches.job.Trim().TrimEnd('-').Trim()
            $fields.Location = $matches.location.Trim()
        }elseif ($indeedTitle -match '^(?<job>.+?)\s+-\s+(?<location>.+?)\s+-\s+Indeed(?:\.com|\.fr)?$') {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Location = $matches.location.Trim()
        }
        $companyMarker = [regex]::Match($html, '(?is)<div\b(?=[^>]*data-testid=["'']company-info-metadata["''])[^>]*>')
        if ($companyMarker.Success) {
            $tail = $html.Substring($companyMarker.Index, [Math]::Min($html.Length - $companyMarker.Index, 12000))
            $companyMatch = [regex]::Match($tail, '(?is)<a\b[^>]*>(?<value>.*?)</a>')
            if ($companyMatch.Success) {
                $company = Get-JatSiteRuleText -Value $companyMatch.Groups['value'].Value
                if ($company) { $fields.Company = $company }
            }
            $locationMatch = [regex]::Match($tail, '(?is)<div\b(?=[^>]*\bdir=["'']ltr["''])[^>]*>\s*(?<value>[^<]*?\(\d{2,3}\))\s*</div>')
            if ($locationMatch.Success) { $fields.Location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value }
        }
    }

    # Agrial - CSOD data-tag fields and recruiting-entity normalization.
    if ($source -eq 'Agrial') {
        $ruleIds.Add('Agrial.CSOD')
        $agrialTitle = Get-JatSiteRuleDataTagText -Html $html -Name 'ReqTitle'
        if ($agrialTitle) { $fields.JobTitle = $agrialTitle }
        $agrialLocation = Get-JatSiteRuleDataTagText -Html $html -Name 'displayLocationMessage'
        if ($agrialLocation -match '^(?<city>.+?),\s*(?<department>\d{2,3})(?:,|$)') {
            $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $city = $culture.TextInfo.ToTitleCase($matches.city.Trim().ToLower($culture))
            $fields.Location = "$city ($($matches.department))"
        }elseif ($agrialLocation) {
            $fields.Location = $agrialLocation
        }
        $agrialReference = Get-JatSiteRuleDataTagText -Html $html -Name 'ReqId'
        if ($agrialReference) { $fields.Reference = $agrialReference }

        $postingDate = ''
        $postingDateTag = [regex]::Match($html, '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-tag\s*=\s*["'']postingDates["''])[^>]*>')
        if ($postingDateTag.Success) {
            $ariaLabel = [regex]::Match($postingDateTag.Value, '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']')
            if ($ariaLabel.Success) { $postingDate = [System.Net.WebUtility]::HtmlDecode($ariaLabel.Groups['value'].Value) }
        }
        if (-not $postingDate) { $postingDate = Get-JatSiteRuleDataTagText -Html $html -Name 'postingDates' }
        $dateMatch = [regex]::Match($postingDate, '(?i)(?<date>\d{1,2}/\d{1,2}/\d{4}|\d{1,2}\s+[\p{L}.]+\s+\d{4})')
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['date'].Value.Trim()
            $parsedDate = [datetime]::MinValue
            $cultures = @(
                [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR'),
                [System.Globalization.CultureInfo]::GetCultureInfo('en-US'),
                [System.Globalization.CultureInfo]::InvariantCulture
            )
            foreach ($culture in $cultures) {
                if ([datetime]::TryParse($dateText, $culture, [System.Globalization.DateTimeStyles]::None, [ref]$parsedDate)) { break }
            }
            if ($parsedDate -ne [datetime]::MinValue) { $fields.PublishedDate = $parsedDate.ToString('yyyy-MM-dd') }
        }
        $plainAd = Get-JatSiteRulePlainText -Html $html
        if ($plainAd -match '(?i)La Maison des Charcutiers' -and $plainAd -match '(?i)Entité\s*:\s*LMDC') {
            $fields.Company = 'La Maison des Charcutiers (LMDC)'
        }
    }

    # Welljob - visible title, location icon and explicit reference.
    if ($source -eq 'Welljob') {
        $ruleIds.Add('Welljob.VisibleFields')
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title) { $fields.JobTitle = $title }
        $locationIcon = [regex]::Match($html, '(?is)fa-map-marker-alt[^>]*></i>\s*(?<value>[^<]+)')
        if ($locationIcon.Success -and $locationIcon.Groups['value'].Value -match '(?<postal>\d{5})\s*,\s*(?<city>[^,]+)') {
            $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $city = $culture.TextInfo.ToTitleCase($matches.city.Trim().ToLower($culture))
            $city = $city -replace '(?i)^St\s+', 'Saint-'
            $fields.Location = "$city ($($matches.postal))"
        }
        $referenceMatch = [regex]::Match($html, '(?is)Référence\s+de\s+l''annonce\s*:\s*<b[^>]*>(?<value>[^<]+)</b>')
        if ($referenceMatch.Success) { $fields.Reference = $referenceMatch.Groups['value'].Value.Trim() }
    }

    # Cadremploi - role and location are encoded in the document title.
    if ($source -eq 'Cadremploi') {
        $ruleIds.Add('Cadremploi.PageTitle')
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title -match '^Offre\s+emploi\s+(?<job>.+?)(?:\s+en\s+(?:CDI|CDD|Intérim|Stage|Alternance))?\s*;\s*(?<location>.+?)\s*-\s*Cadremploi$') {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Location = $matches.location.Trim()
        }
    }

    # Apec - page title contains the role, city and department.
    if ($source -eq 'Apec') {
        $ruleIds.Add('Apec.PageTitle')
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title -match "^(?<job>.+?)\s+(?<city>[\p{L}][\p{L}’'.-]*(?:-[\p{L}’'.-]+)*)\s*-\s*(?<department>\d{2,3})\s*\|\s*Apec$") {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Location = "$($matches.city.Trim()) ($($matches.department))"
        }
    }

    # Meteojob - title provides the job, town/postcode and employer.
    if ($source -eq 'Meteojob') {
        $ruleIds.Add('Meteojob.PageTitle')
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title -match '^Annonce\s+Emploi\s+(?:CDI|CDD|Intérim|Stage|Alternance)\s+(?<job>.+?)\s+(?<location>[\p{L}][\p{L} .-]*?)\s+\((?<postal>\d{5})\)\s+-\s+(?<company>.+?)(?:\s+Recrute\s+en\s+(?:CDI|CDD))?\s*\|\s*Meteojob\.com$') {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Location = "$($matches.location.Trim()) ($($matches.postal))"
            $fields.Company = $matches.company.Trim()
        }
    }

    # LesJeudis - title and Open Graph description provide complementary fields.
    if ($source -eq 'LesJeudis') {
        $ruleIds.Add('LesJeudis.PageMetadata')
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title -match '^(?<job>.+?)\s+—\s+(?<company>.+?)\s*\|\s*LesJeudis$') {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Company = $matches.company.Trim()
        }
        $openGraphDescription = Get-JatSiteRuleMetaContent -Html $html -Names @('og:description')
        if ($openGraphDescription -match '^(?<job>.+?)\s+chez\s+(?<company>.+?)\s*[·•]\s*(?<location>.+?)\s*[·•]') {
            if (-not $fields.JobTitle) { $fields.JobTitle = $matches.job.Trim() }
            if (-not $fields.Company) { $fields.Company = $matches.company.Trim() }
            $fields.Location = $matches.location.Trim()
        }
    }

    # Hellowork - parse the title with the final BreadcrumbList item when available.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.TitleLocation')
        $clearFields.Add('Reference')
        $title = Get-JatSiteRuleTitleTag -Html $html
        $breadcrumbJob = Get-JatSiteRuleBreadcrumbJob -Html $html
        $titleParts = [regex]::Match(
            $title,
            '^Offre\s+Emploi\s+(?:(?:CDI|CDD|CDI/\s*CDD|Intérim|Stage|Alternance)\s+)?(?<middle>.+?)\s+\((?<department>\d{2,3})\)\s+-\s+Recrutement par\s+(?<company>.+?)\s*\|\s*Hellowork$'
        )
        if ($titleParts.Success) {
            $middle = $titleParts.Groups['middle'].Value.Trim()
            $fields.Company = $titleParts.Groups['company'].Value.Trim()
            $fields.Location = "($($titleParts.Groups['department'].Value))"
            if ($breadcrumbJob) {
                $jobName = $breadcrumbJob -replace '\s+(?:H/F|F/H|H/F/X|F/H/X)$', ''
                if ($middle.StartsWith($jobName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $fields.JobTitle = $jobName
                    $city = $middle.Substring($jobName.Length).Trim()
                    if ($city) { $fields.Location = "$city ($($titleParts.Groups['department'].Value))" }
                }
            }
            if (-not $fields.JobTitle -and $middle -match '^(?<job>.+?)\s+(?<location>.+)$') {
                $fields.JobTitle = $matches.job.Trim()
                $fields.Location = "$($matches.location.Trim()) ($($titleParts.Groups['department'].Value))"
            }
        }
        $publication = [regex]::Match($html, '(?is)Publiée\s+le\s+(?<date>\d{2}/\d{2}/\d{4})\s*-\s*Réf\s*:\s*(?<reference>[A-Z0-9]+)')
        if ($publication.Success) {
            $fields.PublishedDate = $publication.Groups['date'].Value
            $fields.Reference = $publication.Groups['reference'].Value
        }
    }

    # Some employer pages use a common title convention rather than a platform-specific layout.
    if ($source -in @('Sanofi', 'Company website')) {
        $title = Get-JatSiteRuleTitleTag -Html $html
        if ($title -match "^Offre d'emploi pour le poste\s+(.+?)\s+chez\s+(.+?)$") {
            $ruleIds.Add('Employer.TitleConvention')
            $fields.JobTitle = $matches[1].Trim()
            $fields.Company = $matches[2].Trim()
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') { $clearFields.Add('Company') }
        $candidateTitle = Get-JatSiteRuleMetaContent -Html $html -Names @('og:title')
        if (-not $candidateTitle) { $candidateTitle = Get-JatSiteRuleTitleTag -Html $html }
        $candidateTitle = $candidateTitle -replace '\s*[|–—-]\s*Michael Page(?: France)?\s*$', ''
        if ($candidateTitle) { $fields.JobTitle = $candidateTitle.Trim() }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # jenesuispasuncv exposes an optional public recruitment API.
    # Its structured values are authoritative over HTML guesses, as in the legacy flow.
    if ($source -eq 'jenesuispasuncv') {
        $apiFields = Get-JatJenesuispasuncvApiFields -Url $url -Context $Context
        if ($null -ne $apiFields -and $apiFields.Count -gt 0) {
            $ruleIds.Add('Jenesuispasuncv.PublicApi')
            foreach ($fieldName in $apiFields.Keys) {
                $fields[[string]$fieldName] = [string]$apiFields[$fieldName]
            }
        }
    }

    # Public API enrichment is fetched by the host and passed in as validated data.
    if ($source -eq 'jenesuispasuncv' -and $null -ne $Context['JenesuispasuncvApiData']) {
        $apiData = $Context['JenesuispasuncvApiData']
        $apiFieldMap = @{
            Company = 'Company'
            JobTitle = 'JobTitle'
            Location = 'Location'
            Reference = 'Reference'
            PublishedDate = 'PublishedDate'
        }
        foreach ($fieldName in $apiFieldMap.Keys) {
            $apiValue = Get-JatSiteRulePropertyValue -Rule $apiData -Names @($apiFieldMap[$fieldName])
            if ($null -ne $apiValue -and -not [string]::IsNullOrWhiteSpace([string]$apiValue)) {
                $fields[$fieldName] = Repair-JatSiteRuleMojibake -Text ([string]$apiValue)
            }
        }
        $fields.Source = 'jenesuispasuncv'
        $ruleIds.Add('jenesuispasuncv.PublicApi')
    }

    # Database-configured rules are supplied by the host as read-only context.
    $siteExtractionRules = @()
    if ($null -ne $Context['SiteExtractionRules']) {
        $siteExtractionRules = @($Context['SiteExtractionRules'] | Where-Object { $null -ne $_ })
    }
    if ($siteExtractionRules.Count -gt 0) {
        try {
            $hostName = ([uri]$url).Host.ToLowerInvariant()
            if ($hostName.StartsWith('www.')) { $hostName = $hostName.Substring(4) }
        }
        catch {
            $hostName = ''
        }

        if ($hostName) {
            foreach ($fieldName in @('Company', 'JobTitle', 'Location', 'Reference', 'PublishedDate')) {
                if ($fields.Contains($fieldName) -and -not [string]::IsNullOrWhiteSpace([string]$fields[$fieldName])) {
                    continue
                }

                $existingValue = ''
                if ($genericData -is [System.Collections.IDictionary]) {
                    if ($genericData.Contains($fieldName)) {
                        $existingValue = [string]$genericData[$fieldName]
                    }
                }
                elseif ($null -ne $genericData) {
                    $existingProperty = $genericData.PSObject.Properties[$fieldName]
                    if ($null -ne $existingProperty) { $existingValue = [string]$existingProperty.Value }
                }

                # Legacy Hellowork processing clears JSON-LD identifiers before database rules.
                if ($source -eq 'Hellowork' -and $fieldName -eq 'Reference') {
                    $existingValue = ''
                }
                if (-not [string]::IsNullOrWhiteSpace($existingValue)) { continue }

                foreach ($rule in $siteExtractionRules) {
                    $ruleFieldName = [string](Get-JatSiteRulePropertyValue -Rule $rule -Names @('FieldName', 'Field'))
                    if ($ruleFieldName -ine $fieldName) { continue }
                    $ruleSelectorType = [string](Get-JatSiteRulePropertyValue -Rule $rule -Names @('SelectorType'))
                    if ($ruleSelectorType -ine 'Regex') { continue }

                    $domain = ([string](Get-JatSiteRulePropertyValue -Rule $rule -Names @('Domain'))).Trim().ToLowerInvariant()
                    if (-not $domain) { continue }
                    if ($hostName -ne $domain -and -not $hostName.EndsWith('.' + $domain, [System.StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }

                    try {
                        $selector = [string](Get-JatSiteRulePropertyValue -Rule $rule -Names @('Selector'))
                        if ([string]::IsNullOrWhiteSpace($selector)) { continue }
                        $match = [regex]::Match($html, $selector)
                        if (-not $match.Success) { continue }
                        $value = if ($match.Groups['value'].Success) { $match.Groups['value'].Value } else { $match.Groups[1].Value }
                        $value = [regex]::Replace($value, '(?is)<(script|style)\b.*?</\1>', ' ')
                        $value = [regex]::Replace($value, '(?is)<[^>]+>', ' ')
                        $value = [System.Net.WebUtility]::HtmlDecode($value)
                        $value = [regex]::Replace($value, '\s+', ' ').Trim()
                        $value = Repair-JatSiteRuleMojibake -Text $value
                        if (-not [string]::IsNullOrWhiteSpace($value)) {
                            $fields[$fieldName] = $value
                            if (-not $ruleIds.Contains('Database.SiteExtractionRules')) {
                                $ruleIds.Add('Database.SiteExtractionRules')
                            }
                            break
                        }
                    }
                    catch {
                        # A malformed database rule is ignored, matching the legacy fallback behavior.
                    }
                }
            }
        }
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
        ClearFieldsAfterRules = @($clearFieldsAfterRules.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
