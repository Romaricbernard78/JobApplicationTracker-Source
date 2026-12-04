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
