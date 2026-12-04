Set-StrictMode -Version Latest

function Get-JatSiteRuleText {
    [CmdletBinding()]
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $text = [System.Net.WebUtility]::HtmlDecode($Value)
    $text = [regex]::Replace($text, '(?is)<(script|style)\b.*?</\1>', ' ')
    $text = [regex]::Replace($text, '(?is)<[^>]+>', ' ')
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
        try {
            return ([datetimeoffset]::Parse($captureText)).LocalDateTime
        }
        catch {
            # Invalid capture timestamps fall back to the current local time.
        }
    }

    return [datetime]::Now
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

    if ($relative -match '(?i)^aujourd.hui
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $metadata = $Context['Metadata']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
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

        $ftTitle = ''
        $titleTag = [regex]::Match($html, '(?is)<title\b[^>]*>(?<value>.*?)</title>')
        if ($titleTag.Success) { $ftTitle = Get-JatSiteRuleText -Value $titleTag.Groups['value'].Value }
        if (-not $ftTitle) { $ftTitle = Get-JatSiteRulePageTitle -Html $html }
        $ftTitle = $ftTitle -replace '\s*\|\s*France Travail(?:\.fr)?\s*
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }

    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
  { $date = $captureDate.AddMinutes(-$count) }
            '^heure
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
   { $date = $captureDate.AddHours(-$count) }
            '^jour
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddDays(-$count) }
            '^semaine
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
 { $date = $captureDate.AddDays(-7 * $count) }
            '^mois
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddMonths(-$count) }
            '^an
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }

    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
, ''
        $ftTitle = $ftTitle -replace "^Offre d'emploi\s+", ''

        if ($ftTitle -match '^(?<job>.+?)\s+-\s*(?<dept>\d{2,3})\s*-\s*(?<city>.+?)\s*-\s*(?<ref>(?=[A-Z0-9]*[A-Z])[A-Z0-9]{5,}|\d{5,})
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }

    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
  { $date = $captureDate.AddMinutes(-$count) }
            '^heure
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
   { $date = $captureDate.AddHours(-$count) }
            '^jour
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddDays(-$count) }
            '^semaine
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
 { $date = $captureDate.AddDays(-7 * $count) }
            '^mois
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddMonths(-$count) }
            '^an
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }

    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) {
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
                    if ($company) {
                        $fields.Company = $company
                        break
                    }
                }
            }
        }

        if (-not $fields.PublishedDate) {
            $visibleDate = [regex]::Match(
                $html,
                '(?is)(?:Publiée|Publié|Date de publication)\s*(?:le)?\s*[:\-]?\s*(?<date>\d{1,2}/\d{1,2}/\d{4})'
            )
            if ($visibleDate.Success) {
                $parsedDate = [datetime]::MinValue
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                if ([datetime]::TryParseExact(
                    $visibleDate.Groups['date'].Value,
                    @('dd/MM/yyyy', 'd/M/yyyy'),
                    $culture,
                    [System.Globalization.DateTimeStyles]::None,
                    [ref]$parsedDate
                )) {
                    $fields.PublishedDate = $parsedDate.ToString('yyyy-MM-dd')
                }
            }
        }
    }

    # Indeed - title parsing plus the structured company/location panel.
    if ($source -eq 'Indeed') {
        $ruleIds.Add('Indeed.CompanyLocationPanel')

        $indeedTitle = ''
        $titleTag = [regex]::Match($html, '(?is)<title\b[^>]*>(?<value>.*?)</title>')
        if ($titleTag.Success) { $indeedTitle = Get-JatSiteRuleText -Value $titleTag.Groups['value'].Value }
        if (-not $indeedTitle) { $indeedTitle = Get-JatSiteRulePageTitle -Html $html }

        if ($indeedTitle -match '^(?<job>.+?)\s*-\s*(?<location>\d{5}\s+.+?)\s+-\s+Indeed(?:\.com|\.fr)?
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }

    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
  { $date = $captureDate.AddMinutes(-$count) }
            '^heure
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
   { $date = $captureDate.AddHours(-$count) }
            '^jour
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddDays(-$count) }
            '^semaine
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
 { $date = $captureDate.AddDays(-7 * $count) }
            '^mois
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddMonths(-$count) }
            '^an
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }

    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) {
            $fields.JobTitle = $matches.job.Trim().TrimEnd('-').Trim()
            $fields.Location = $matches.location.Trim()
        }elseif ($indeedTitle -match '^(?<job>.+?)\s+-\s+(?<location>.+?)\s+-\s+Indeed(?:\.com|\.fr)?
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }

    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
  { $date = $captureDate.AddMinutes(-$count) }
            '^heure
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
   { $date = $captureDate.AddHours(-$count) }
            '^jour
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddDays(-$count) }
            '^semaine
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
 { $date = $captureDate.AddDays(-7 * $count) }
            '^mois
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddMonths(-$count) }
            '^an
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }

    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) {
            $fields.JobTitle = $matches.job.Trim()
            $fields.Location = $matches.location.Trim()
        }

        $companyMarker = [regex]::Match(
            $html,
            '(?is)<div\b(?=[^>]*data-testid=["'']company-info-metadata["''])[^>]*>'
        )
        if ($companyMarker.Success) {
            $tail = $html.Substring($companyMarker.Index, [Math]::Min($html.Length - $companyMarker.Index, 12000))
            $companyMatch = [regex]::Match($tail, '(?is)<a\b[^>]*>(?<value>.*?)</a>')
            if ($companyMatch.Success) {
                $company = Get-JatSiteRuleText -Value $companyMatch.Groups['value'].Value
                if ($company) { $fields.Company = $company }
            }

            $locationMatch = [regex]::Match(
                $tail,
                '(?is)<div\b(?=[^>]*\bdir=["'']ltr["''])[^>]*>\s*(?<value>[^<]*?\(\d{2,3}\))\s*</div>'
            )
            if ($locationMatch.Success) {
                $fields.Location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
) { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }

    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        $date = $captureDate
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
  { $date = $captureDate.AddMinutes(-$count) }
            '^heure
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
   { $date = $captureDate.AddHours(-$count) }
            '^jour
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddDays(-$count) }
            '^semaine
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
 { $date = $captureDate.AddDays(-7 * $count) }
            '^mois
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
    { $date = $captureDate.AddMonths(-$count) }
            '^an
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
      { $date = $captureDate.AddYears(-$count) }
        }
        return $date.ToString('yyyy-MM-dd')
    }

    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $html = [string]$Context['Html']
    $url = [string]$Context['SourceUrl']
    $source = [string]$Context['Source']
    $genericData = $Context['GenericData']

    if ([string]::IsNullOrWhiteSpace($html) -or [string]::IsNullOrWhiteSpace($url)) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('Site-specific extraction requires both HTML and source URL.') -NeedsLegacyFallback $false
    }

    $fields = [ordered]@{}
    $clearFields = [System.Collections.Generic.List[string]]::new()
    $ruleIds = [System.Collections.Generic.List[string]]::new()

    # Gestmax - Département de Saône-et-Loire.
    if ($url -match '(?i)^https?://(?:www\.)?emploi\.saoneetloire\.fr(?:/|$)') {
        $ruleIds.Add('Gestmax.SaoneEtLoire')

        $titleMatch = [regex]::Match($html, '(?is)<h1\b[^>]*>(?<value>.*?)</h1>')
        if ($titleMatch.Success) {
            $title = Get-JatSiteRuleText -Value $titleMatch.Groups['value'].Value
            if ($title) { $fields.JobTitle = $title }
        }

        $referenceMatch = [regex]::Match(
            $html,
            '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<value>[^<]+)'
        )
        if ($referenceMatch.Success) {
            $fields.Reference = $referenceMatch.Groups['value'].Value.Trim()
        }

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<value>.*?)</[^>]+>'
        )
        if ($locationMatch.Success) {
            $location = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $location = $location -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
            $location = $location -replace '(?i)^SECTEUR', 'Secteur'
            if ($location) { $fields.Location = $location }
        }

        $fields.Company = 'Département de Saône-et-Loire'
    }

    # Davidson - official job pages intentionally have no single confirmed location.
    $davidsonUrl = $url
    if ($davidsonUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') {
        $ruleIds.Add('Davidson.OfficialCareers')
        $fields.Company = 'Davidson'
        $davidsonTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $davidsonTitle -and $genericData) { $davidsonTitle = [string]$genericData.JobTitle }
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $fields.JobTitle = $davidsonTitle.Trim() }
        $clearFields.Add('Location')
    }

    # REEL - company-specific Intervieweb tenant, not the ATS platform.
    if ($url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $ruleIds.Add('REEL.Intervieweb')
        $fields.Company = 'REEL'
        $clearFields.Add('Reference')
        $reelTitle = Get-JatSiteRulePageTitle -Html $html
        if (-not $reelTitle -and $genericData) { $reelTitle = [string]$genericData.JobTitle }
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
    }

    # Bouygues Telecom SuccessFactors careers pages.
    if (
        $source -eq 'Company website' -and
        $url -match '(?i)^https?://careers\.bouyguestelecom\.fr/'
    ) {
        $ruleIds.Add('BouyguesTelecom.SuccessFactors')
        $fields.Company = 'Bouygues Telecom'

        $locationMatch = [regex]::Match(
            $html,
            '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
        )
        if ($locationMatch.Success) {
            $locationText = Get-JatSiteRuleText -Value $locationMatch.Groups['value'].Value
            $locationParts = @($locationText -split '\s*,\s*')
            if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                $fields.Location = "$city, $($locationParts[3]), France"
            }
        }

        $dateMatch = [regex]::Match(
            $html,
            '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
        )
        if ($dateMatch.Success) {
            $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '
            $culture = [System.Globalization.CultureInfo]::InvariantCulture
            try {
                $date = [datetime]::ParseExact(
                    $dateText,
                    'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
                    $culture,
                    [System.Globalization.DateTimeStyles]::AssumeUniversal -bor
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal
                )
                $fields.PublishedDate = $date.ToString('yyyy-MM-dd')
            }
            catch {
                # An unrecognized SuccessFactors date is left for the legacy fallback.
            }
        }
    }

    # Michael Page is the publisher, not necessarily the hiring company.
    if ($source -eq 'Michael Page') {
        $ruleIds.Add('MichaelPage.PublisherNormalization')
        $existingCompany = ''
        if ($genericData) { $existingCompany = [string]$genericData.Company }
        if ($existingCompany -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            $clearFields.Add('Company')
        }
        if ($url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
            if (-not $genericData -or [string]::IsNullOrWhiteSpace([string]$genericData.Reference)) {
                $fields.Reference = $matches.ref.ToUpperInvariant()
            }
        }
    }

    # Hellowork identifiers can be internal ATS identifiers, not employer references.
    if ($source -eq 'Hellowork') {
        $ruleIds.Add('Hellowork.InternalIdentifier')
        $clearFields.Add('Reference')
    }

    if ($ruleIds.Count -eq 0) {
        return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Skipped' -Data $null -Diagnostics @('No migrated site-specific extraction rule matched this capture.') -NeedsLegacyFallback $false
    }

    return New-JatModuleResult -ModuleId 'Extraction.SiteRules' -Status 'Partial' -Data @{
        Matched = $true
        RuleIds = @($ruleIds.ToArray())
        Fields = $fields
        ClearFields = @($clearFields.ToArray() | Select-Object -Unique)
    } -Diagnostics @("Migrated site-specific rules applied: $($ruleIds -join ', ').") -NeedsLegacyFallback $true
}

Export-ModuleMember -Function @('Invoke-JatModule')
