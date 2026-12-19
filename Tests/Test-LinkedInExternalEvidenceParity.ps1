Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "LinkedIn module not found: $modulePath"
}

$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop

function Get-JatLegacyNormalizedAnnouncementUrlKey {
    param([AllowNull()][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    try {
        $decoded = [System.Net.WebUtility]::HtmlDecode($Url.Trim())
        $uri = [uri]$decoded
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @('http', 'https')) { return '' }
        $hostName = $uri.Host.ToLowerInvariant() -replace '^www\.', ''
        $path = [uri]::UnescapeDataString($uri.AbsolutePath).TrimEnd('/')
        if (-not $path) { $path = '/' }
        if ($hostName -match '(?i)(^|\.)intervieweb\.it$') {
            $path = $path -replace '(?i)/(fr|en|it|de|es|nl|pt)$', ''
            if (-not $path) { $path = '/' }
        }
        return ($hostName + $path).ToLowerInvariant()
    }
    catch { return '' }
}

# Legacy implementation copied from SuiviCandidatures.ps1.
function Get-JatLegacyLinkedInExternalPartnerEvidence {
    param(
        [Parameter(Mandatory)][string]$Html,
        [AllowEmptyString()][string]$LinkedInUrl = ''
    )

    $result = [pscustomobject]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        LinkedInUrl = $LinkedInUrl
        PartnerHost = ''
    }

    $hrefMatches = [regex]::Matches($Html, '(?is)<a\b[^>]*>.*?</a>')
    $applyDestinations = @{}

    foreach ($hm in $hrefMatches) {
        $tag = $hm.Value
        $linkText = [regex]::Replace($tag, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        $ariaMatch = [regex]::Match($tag, '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']')
        $ariaLabel = ''
        if ($ariaMatch.Success) {
            $ariaLabel = [System.Net.WebUtility]::HtmlDecode($ariaMatch.Groups['value'].Value).Trim()
        }

        $isApplyButton = ($linkText -eq 'Postuler' -or $ariaLabel -match '(?i)^Postuler sur\b')
        if (-not $isApplyButton) { continue }

        $hrefMatch = [regex]::Match($tag, '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']')
        if (-not $hrefMatch.Success) { continue }

        $href = [System.Net.WebUtility]::HtmlDecode($hrefMatch.Groups['href'].Value).Trim()
        if (-not $href) { continue }

        try {
            $outerUri = [uri]$href
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') { continue }
            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') { continue }

            $destinationMatch = [regex]::Match($href, '(?i)(?:\?|&)url=(?<dest>[^&]*)')
            if (-not $destinationMatch.Success -or -not $destinationMatch.Groups['dest'].Value) { continue }

            $candidateUrl = [uri]::UnescapeDataString($destinationMatch.Groups['dest'].Value)
            $u = [uri]$candidateUrl
            if ($u.Scheme -notin @('http', 'https')) { continue }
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
                $lParam = [regex]::Match($u.Query, '(?i)(?:\?|&)l=(?<v>[A-Za-z-]+)')
                if ($lParam.Success) { $stable += '?l=' + $lParam.Groups['v'].Value }
            }

            $key = Get-JatLegacyNormalizedAnnouncementUrlKey -Url $stable
            if ($key -and -not $applyDestinations.ContainsKey($key)) {
                $applyDestinations[$key] = [pscustomobject]@{
                    PartnerUrl = $stable
                    PartnerUrlKey = $key
                    PartnerHost = $u.Host.ToLowerInvariant()
                }
            }
        }
        catch { continue }
    }

    if ($applyDestinations.Count -ne 1) { return $result }
    $destination = @($applyDestinations.Values)[0]
    $result.PartnerUrl = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost = $destination.PartnerHost
    return $result
}

function New-JatSafetyHref {
    param([Parameter(Mandatory)][string]$Destination)
    $encoded = [uri]::EscapeDataString($Destination)
    return "https://www.linkedin.com/safety/go?url=$encoded&trk=public_jobs_apply-link-offsite"
}

function Get-JatSchema2Evidence {
    param([Parameter(Mandatory)][string]$Html)
    return & $module {
        param($CaptureHtml)
        Get-JatLinkedInExternalEvidence -Html $CaptureHtml
    } $Html
}

$destinationA = 'https://careers.example.com/jobs/101?utm_source=linkedin'
$destinationB = 'https://jobs.example.org/openings/202'
$hrefA = New-JatSafetyHref -Destination $destinationA
$hrefB = New-JatSafetyHref -Destination $destinationB

$cases = @(
    [pscustomobject]@{
        Name = 'Visible text exactly Postuler with LinkedIn safety/go'
        Html = ('<a href="' + $hrefA + '">Postuler</a>')
        LegacyExpected = 'careers.example.com/jobs/101'
        Schema2Expected = 'careers.example.com/jobs/101'
    },
    [pscustomobject]@{
        Name = 'aria-label starts with Postuler sur'
        Html = ('<a aria-label="Postuler sur le site de l&#39;entreprise" href="' + $hrefA + '">Consulter</a>')
        LegacyExpected = 'careers.example.com/jobs/101'
        Schema2Expected = 'careers.example.com/jobs/101'
    },
    [pscustomobject]@{
        Name = 'Unrelated link is not application evidence'
        Html = ('<a href="' + $hrefA + '">Découvrir la société</a>')
        LegacyExpected = ''
        Schema2Expected = 'careers.example.com/jobs/101'
    },
    [pscustomobject]@{
        Name = 'Two distinct application destinations are ambiguous'
        Html = ('<a href="' + $hrefA + '">Postuler</a><a href="' + $hrefB + '">Postuler</a>')
        LegacyExpected = ''
        Schema2Expected = 'careers.example.com/jobs/101'
    },
    [pscustomobject]@{
        Name = 'Two application buttons with the same destination are deduplicated'
        Html = ('<a href="' + $hrefA + '">Postuler</a><a href="' + $hrefA + '">Postuler</a>')
        LegacyExpected = 'careers.example.com/jobs/101'
        Schema2Expected = 'careers.example.com/jobs/101'
    },
    [pscustomobject]@{
        Name = 'Malformed safety/go URL without a url parameter'
        Html = '<a href="https://www.linkedin.com/safety/go?trk=apply">Postuler</a>'
        LegacyExpected = ''
        Schema2Expected = ''
    },
    [pscustomobject]@{
        Name = 'Direct external URL is not accepted without LinkedIn safety/go'
        Html = '<a href="https://careers.example.com/jobs/101">Postuler</a>'
        LegacyExpected = ''
        Schema2Expected = 'careers.example.com/jobs/101'
    }
)

$passed = 0
$failed = 0
$divergences = 0

Write-Host ''
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host ' LinkedIn external evidence - Legacy / Schema2' -ForegroundColor Cyan
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host ''

try {
    foreach ($case in $cases) {
        $legacy = Get-JatLegacyLinkedInExternalPartnerEvidence -Html $case.Html
        $schema2 = Get-JatSchema2Evidence -Html $case.Html
        $legacyKey = [string]$legacy.PartnerUrlKey
        $schema2Key = [string]$schema2.PartnerUrlKey

        $legacyMatches = $legacyKey -eq $case.LegacyExpected
        $schema2Matches = $schema2Key -eq $case.Schema2Expected

        if ($legacyMatches -and $schema2Matches) {
            $passed++
            Write-Host "[PASS] $($case.Name)" -ForegroundColor Green
        }
        else {
            $failed++
            Write-Host "[FAIL] $($case.Name)" -ForegroundColor Red
        }

        if ($legacyKey -ne $schema2Key) {
            $divergences++
            Write-Host '       [DIFF] Legacy and Schema 2 return different results.' -ForegroundColor Yellow
        }

        $legacyDisplay = if ($legacyKey) { $legacyKey } else { '<empty>' }
        $schema2Display = if ($schema2Key) { $schema2Key } else { '<empty>' }
        Write-Host "       Legacy : $legacyDisplay"
        Write-Host "       Schema2: $schema2Display"
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host '---------------- Summary ----------------' -ForegroundColor Cyan
Write-Host "Cases checked : $($cases.Count)"
Write-Host "Passed        : $passed" -ForegroundColor Green
Write-Host "Failed        : $failed" -ForegroundColor Red
Write-Host "Divergences   : $divergences" -ForegroundColor Yellow
Write-Host ''

if ($failed -gt 0) {
    Write-Host 'Unexpected behavior detected. Review the failing cases.' -ForegroundColor Red
    exit 1
}

Write-Host 'Comparison completed. Divergences are reported above and are not automatically treated as test failures.' -ForegroundColor Green
exit 0
