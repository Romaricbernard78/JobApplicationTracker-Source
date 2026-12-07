Set-StrictMode -Version Latest

function Get-JatNormalizedAnnouncementUrlKey {
    [CmdletBinding()]
    param([AllowNull()][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    try {
        $decoded = [System.Net.WebUtility]::HtmlDecode($Url.Trim())
        $uri = [uri]$decoded
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @('http','https')) { return '' }

        $hostName = $uri.Host.ToLowerInvariant() -replace '^www\.', ''
        $path = [uri]::UnescapeDataString($uri.AbsolutePath).TrimEnd('/')
        if (-not $path) { $path = '/' }
        if ($hostName -match '(?i)(^|\.)intervieweb\.it$') {
            $path = $path -replace '(?i)/(fr|en|it|de|es|nl|pt)$', ''
            if (-not $path) { $path = '/' }
        }
        return ($hostName + $path).ToLowerInvariant()
    } catch { return '' }
}

function Get-JatFranceTravailPartnerEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html)
    $result = [pscustomobject]@{ PartnerName=''; PartnerUrl=''; FranceTravailReference='' }
    $anchorPattern = '(?is)<a\b(?=[^>]*\bid=["'']idLienPartenaire["''])(?=[^>]*\bdata-value=["'']HELLOWORK["''])[^>]*\bhref=["''](?<url>[^"'']+)["''][^>]*>'
    $match = [regex]::Match($Html, $anchorPattern)
    if ($match.Success) {
        $result.PartnerName = 'HELLOWORK'
        $result.PartnerUrl = [System.Net.WebUtility]::HtmlDecode($match.Groups['url'].Value)
    }
    $referenceMatch = [regex]::Match($Html, '(?is)id=["'']detail-apply["''][^>]*href=["''][^"'']*?[?&]t:ac=(?<ref>[A-Za-z0-9]+)')
    if (-not $referenceMatch.Success) {
        $referenceMatch = [regex]::Match($Html, '(?is)href=["''][^"'']*?[?&]t:ac=(?<ref>[A-Za-z0-9]+)[^"'']*["''][^>]*id=["'']detail-apply["'']')
    }
    if ($referenceMatch.Success) { $result.FranceTravailReference = $referenceMatch.Groups['ref'].Value }
    return $result
}

function Get-JatLinkedInExternalPartnerEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [AllowEmptyString()][string]$LinkedInUrl = ''
    )

    $result = [pscustomobject]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        PartnerHost = ''
        LinkedInUrl = $LinkedInUrl
    }

    $hrefMatches = [regex]::Matches($Html,'(?is)<a\b[^>]*>.*?</a>')
    $applyDestinations = @{}
    foreach ($hm in $hrefMatches) {
        $tag = $hm.Value
        $linkText = [regex]::Replace($tag, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()
        $ariaMatch = [regex]::Match($tag,'(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']')
        $ariaLabel = ''
        if ($ariaMatch.Success) { $ariaLabel = [System.Net.WebUtility]::HtmlDecode($ariaMatch.Groups['value'].Value).Trim() }
        $isApplyButton = ($linkText -eq 'Postuler' -or $ariaLabel -match '(?i)^Postuler sur\b')
        if (-not $isApplyButton) { continue }

        $hrefMatch = [regex]::Match($tag,'(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']')
        if (-not $hrefMatch.Success) { continue }
        $href = [System.Net.WebUtility]::HtmlDecode($hrefMatch.Groups['href'].Value).Trim()
        if (-not $href) { continue }

        try {
            $outerUri = [uri]$href
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') { continue }
            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') { continue }
            $destinationMatch = [regex]::Match($href,'(?i)(?:\?|&)url=(?<dest>[^&]*)')
            if (-not $destinationMatch.Success -or -not $destinationMatch.Groups['dest'].Value) { continue }
            $candidateUrl = [uri]::UnescapeDataString($destinationMatch.Groups['dest'].Value)
            $u = [uri]$candidateUrl
            if ($u.Scheme -notin @('http','https')) { continue }
            if ($u.Host -match '(?i)(^|\.)linkedin\.com$') { continue }
            if ($u.Host -match '(?i)(^|\.)(licdn\.com|licdn\.net|linkedinusercontent\.com|akamaihd\.net)$') { continue }
            if ($u.Host -match '(?i)^(static|media|image|images|px)\.') { continue }
            if ($u.AbsolutePath -match '(?i)\.(css|js|png|jpe?g|gif|svg|webp|woff2?|ttf|ico)(?:$|\?)') { continue }
            if ($u.Query -match '(?i)(CSRFToken|CSRFHash|session|token)=') { continue }
            if ($u.AbsolutePath -match '(?i)(candidateuser|applyform|application-form|/apply(?:/|$)|/login|/register)') { continue }

            $path = $u.AbsolutePath.TrimEnd('/')
            if (-not $path) { $path = '/' }
            $stable = $u.GetLeftPart([UriPartial]::Authority) + $path
            if ($u.Host -match '(?i)intervieweb\.it') {
                $lParam = [regex]::Match($u.Query,'(?i)(?:\?|&)l=(?<v>[A-Za-z-]+)')
                if ($lParam.Success) { $stable += '?l=' + $lParam.Groups['v'].Value }
            }
            $key = Get-JatNormalizedAnnouncementUrlKey -Url $stable
            if ($key -and -not $applyDestinations.ContainsKey($key)) {
                $applyDestinations[$key] = [pscustomobject]@{
                    PartnerUrl = $stable
                    PartnerUrlKey = $key
                    PartnerHost = $u.Host.ToLowerInvariant()
                }
            }
        } catch {
            continue
        }
    }

    if ($applyDestinations.Count -ne 1) { return $result }
    $destination = @($applyDestinations.Values)[0]
    $result.PartnerUrl = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost = $destination.PartnerHost
    return $result
}

function Get-JatLinkedInDavidsonPartnerEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Html,[AllowEmptyString()][string]$LinkedInUrl = '')

    $result = [pscustomobject]@{ PartnerUrl=''; PartnerUrlKey=''; LinkedInUrl=$LinkedInUrl }
    $hrefMatches = [regex]::Matches($Html, '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']')
    foreach ($hrefMatch in $hrefMatches) {
        $candidate = [System.Net.WebUtility]::HtmlDecode($hrefMatch.Groups['href'].Value)
        for ($decodePass = 0; $decodePass -lt 3; $decodePass++) {
            $targetMatch = [regex]::Match($candidate, '(?i)https?://(?:www\.)?davidson\.fr/nos-offres/[A-Za-z0-9._~%/-]+')
            if ($targetMatch.Success) {
                try {
                    $target = [uri]$targetMatch.Value
                    $cleanUrl = 'https://www.davidson.fr' + $target.AbsolutePath.TrimEnd('/')
                    if ($target.AbsolutePath -match '(?i)^/nos-offres/.+') {
                        $result.PartnerUrl = $cleanUrl
                        $result.PartnerUrlKey = Get-JatNormalizedAnnouncementUrlKey -Url $cleanUrl
                        return $result
                    }
                } catch { }
            }
            try {
                $decodedCandidate = [uri]::UnescapeDataString($candidate)
                if ($decodedCandidate -eq $candidate) { break }
                $candidate = $decodedCandidate
            } catch { break }
        }
    }

    $decodedHtml = $Html
    for ($decodePass = 0; $decodePass -lt 2; $decodePass++) {
        $targetMatch = [regex]::Match($decodedHtml, '(?i)https?://(?:www\.)?davidson\.fr/nos-offres/[A-Za-z0-9._~%/-]+')
        if ($targetMatch.Success) {
            try {
                $target = [uri]$targetMatch.Value
                $cleanUrl = 'https://www.davidson.fr' + $target.AbsolutePath.TrimEnd('/')
                $result.PartnerUrl = $cleanUrl
                $result.PartnerUrlKey = Get-JatNormalizedAnnouncementUrlKey -Url $cleanUrl
                return $result
            } catch { }
        }
        try {
            $decodedHtml = [uri]::UnescapeDataString($decodedHtml)
        } catch { break }
    }
    return $result
}

Export-ModuleMember -Function @('Get-JatNormalizedAnnouncementUrlKey','Get-JatFranceTravailPartnerEvidence','Get-JatLinkedInExternalPartnerEvidence','Get-JatLinkedInDavidsonPartnerEvidence')
