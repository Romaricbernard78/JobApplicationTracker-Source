Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Extraction/LinkedIn/LinkedIn.psm1'

if (-not (Test-Path -LiteralPath $contractsPath -PathType Leaf)) {
    throw "Contracts module not found: $contractsPath"
}
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "LinkedIn module not found: $modulePath"
}

Import-Module -Name $contractsPath -Force -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop

# Exact legacy metadata helper copied from SuiviCandidatures.ps1.
function Get-MetaByName {
    param([string]$Html, [Parameter(Mandatory)][string]$Name)

    $escapedName = [regex]::Escape($Name)
    $metaTags = [regex]::Matches($Html, '<meta\b[^>]*>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($metaTag in $metaTags) {
        $tag = $metaTag.Value
        $nameMatch = [regex]::Match($tag, '(?i)\bname\s*=\s*["''](?<value>[^"'']+)["'']')
        if (-not $nameMatch.Success -or $nameMatch.Groups['value'].Value -ine $Name) { continue }
        $contentMatch = [regex]::Match($tag, '(?i)\bcontent\s*=\s*["''](?<value>[^"'']*)["'']')
        if ($contentMatch.Success) {
            return [System.Net.WebUtility]::HtmlDecode($contentMatch.Groups['value'].Value.Trim())
        }
    }
    return ''
}

# The supplemental helper only needs this result for ApplyUrl. URL association
# is tested separately; this parity harness isolates date/location/warning fields.
function Get-LinkedInExternalPartnerEvidence {
    param([string]$Html, [string]$LinkedInUrl = '')
    return [pscustomobject]@{
        PartnerUrl = ''
        PartnerUrlKey = ''
        PartnerHost = ''
        LinkedInUrl = $LinkedInUrl
    }
}

# Exact legacy implementation copied from SuiviCandidatures.ps1.
function Get-LinkedInSupplementalFields {
    param([string]$Html, [string]$Url = '')

    $result = [ordered]@{ ApplyUrl=''; LinkedInUrl=''; Republished=$false; Clic_postuler=$false; ExtractionWarning=''; PublishedDate=''; Location='' }
    if ($Url -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/') {
        try {
            $u = [uri]$Url
            if ($u.AbsolutePath -match '/jobs/view/\d+') {
                $result.LinkedInUrl = 'https://www.linkedin.com' + $u.AbsolutePath.TrimEnd('/') + '/'
            } else { $result.LinkedInUrl = $u.GetLeftPart([UriPartial]::Path) }
        } catch { }
    }

    $result.Clic_postuler = [regex]::IsMatch($Html, '(?is)Clic\s+de\s+candidature|Avez-vous\s+termin[eé]\s+de\s+postuler')

    $headerDate = [regex]::Match($Html, '(?is)<span[^>]*>(?<location>[^<]+)</span><span[^>]*>\s*</span>\s*·\s*<span[^>]*>\s*</span><span[^>]*>(?<date>(?:(?:Re)?[Pp]ublication\s+)?il\s+y\s+a[^<]+)</span>')
    if ($headerDate.Success) {
        $result.Location = [System.Net.WebUtility]::HtmlDecode($headerDate.Groups['location'].Value).Trim()
        $relativeText = [System.Net.WebUtility]::HtmlDecode($headerDate.Groups['date'].Value).Trim()
        $result.Republished = ($relativeText -match '(?i)^Republication\s+')
        if ($relativeText -match '(?i)il\s+y\s+a\s+(?<n>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)s?') {
            $n = [int]$matches.n
            $unit = [string]$matches.unit
            $captureText = Get-MetaByName -Html $Html -Name 'jat-captured-at'
            $captureDate = Get-Date
            if ($captureText) { try { $captureDate = ([datetimeoffset]::Parse($captureText)).LocalDateTime } catch { } }
            switch -Regex ($unit.ToLowerInvariant()) {
                '^minute$'  { $d = $captureDate.AddMinutes(-$n); break }
                '^heure$'   { $d = $captureDate.AddHours(-$n); break }
                '^jour$'    { $d = $captureDate.AddDays(-$n); break }
                '^semaine$' { $d = $captureDate.AddDays(-7 * $n); break }
                '^mois$'    { $d = $captureDate.AddMonths(-$n); break }
                '^an$'      { $d = $captureDate.AddYears(-$n); break }
            }
            if (-not $result.Republished) { $result.PublishedDate = $d.ToString('yyyy-MM-dd') }
        }
    }

    $externalEvidence = Get-LinkedInExternalPartnerEvidence -Html $Html -LinkedInUrl ([string]$result.LinkedInUrl)
    $result.ApplyUrl = [string]$externalEvidence.PartnerUrl

    if ($Html -match '(?i)Cette offre (?:d''emploi )?n''est plus disponible|job is no longer available|This job is no longer available') {
        $result.ExtractionWarning = 'Page LinkedIn expirée ou annonce indisponible.'
    }
    return [pscustomobject]$result
}

function New-ParityHtml {
    param(
        [string]$DateText = '',
        [string]$HeaderLocation = 'Lyon, France',
        [string]$CaptureMeta = '2026-12-22T10:00:00+01:00',
        [string]$JsonLdLocation = '',
        [switch]$OmitHeaderBlock,
        [switch]$Unavailable,
        [switch]$Clicked
    )

    $html = @"
<!DOCTYPE html>
<html lang="fr">
<head>
<meta name="jat-capture-source" content="linkedin">
<meta name="jat-captured-at" content="$CaptureMeta">
</head>
<body>
"@

    if (-not $OmitHeaderBlock) {
        $html += @"
<div class="job-details">
<span>$HeaderLocation</span><span></span> · <span></span><span>$DateText</span>
</div>
"@
    }
    if ($JsonLdLocation) {
        $jsonLd = @{
            '@context' = 'https://schema.org'
            '@type' = 'JobPosting'
            jobLocation = @(@{
                address = @{
                    addressLocality = $JsonLdLocation
                    addressCountry = 'France'
                }
            })
        } | ConvertTo-Json -Depth 8 -Compress
        $html += '<script type="application/ld+json">' + $jsonLd + '</script>'
    }
    if ($Clicked) { $html += '<div>Clic de candidature</div>' }
    if ($Unavailable) { $html += '<div>Cette offre n''est plus disponible</div>' }
    $html += '</body></html>'
    return $html
}

function Get-Schema2Data {
    param(
        [Parameter(Mandatory)][string]$Html,
        [string]$CaptureDate = '2026-12-22T10:00:00+01:00'
    )

    $context = @{
        Html = $Html
        SourceUrl = 'https://www.linkedin.com/jobs/view/123456789/?trk=public_jobs'
        Source = 'linkedin'
        CaptureDate = $CaptureDate
    }

    $result = & $module {
        param($AnalysisContext)
        Invoke-JatModule -Context $AnalysisContext
    } $context

    if ($null -eq $result -or $null -eq $result.Data) {
        throw 'Schema 2 LinkedIn module did not return extraction data.'
    }
    return $result.Data
}

$sourceUrl = 'https://www.linkedin.com/jobs/view/123456789/?trk=public_jobs'
$cases = @(
    [pscustomobject]@{
        Name = 'French relative date baseline'
        Html = (New-ParityHtml -DateText 'il y a 2 jours')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $false
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'English relative date'
        Html = (New-ParityHtml -DateText '2 days ago')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = ''
    },
    [pscustomobject]@{
        Name = 'French republication'
        Html = (New-ParityHtml -DateText 'Republication il y a 3 jours')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $false
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'English reposted marker'
        Html = (New-ParityHtml -DateText 'Reposted 3 days ago')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = ''
    },
    [pscustomobject]@{
        Name = 'French republished marker'
        Html = (New-ParityHtml -DateText 'Republiée il y a 3 jours')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = ''
    },
    [pscustomobject]@{
        Name = 'Location present without a recognized date'
        Html = (New-ParityHtml -DateText '')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = ''
    },
    [pscustomobject]@{
        Name = 'JSON-LD location versus LinkedIn header location'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -HeaderLocation 'Lyon, France' -JsonLdLocation 'Paris')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'JSON-LD and header locations identical'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -HeaderLocation 'Lyon, France' -JsonLdLocation 'Lyon')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $false
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'JSON-LD location absent with recognized header date'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -HeaderLocation 'Lyon, France')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $false
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'Header date absent with JSON-LD location'
        Html = (New-ParityHtml -HeaderLocation 'Lyon, France' -JsonLdLocation 'Paris')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Paris, France'
    },
    [pscustomobject]@{
        Name = 'Header date unrecognized with JSON-LD location'
        Html = (New-ParityHtml -DateText 'Publié récemment' -HeaderLocation 'Lyon, France' -JsonLdLocation 'Paris')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Paris, France'
    },
    [pscustomobject]@{
        Name = 'Header location absent with JSON-LD location'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -OmitHeaderBlock -JsonLdLocation 'Paris')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Paris, France'
    },
    [pscustomobject]@{
        Name = 'Header location empty with JSON-LD location'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -HeaderLocation '' -JsonLdLocation 'Paris')
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Paris, France'
    },
    [pscustomobject]@{
        Name = 'CaptureDate context differs from jat-captured-at metadata'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -CaptureMeta '2026-12-22T10:00:00+01:00')
        CaptureDate = '2026-12-20T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'Unavailable posting warning wording'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -Unavailable)
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $true
        ExpectedLocation = 'Lyon, France'
    },
    [pscustomobject]@{
        Name = 'Application click detection'
        Html = (New-ParityHtml -DateText 'il y a 2 jours' -Clicked)
        CaptureDate = '2026-12-22T10:00:00+01:00'
        ExpectedDivergence = $false
        ExpectedLocation = 'Lyon, France'
    }
)

$divergenceCount = 0
$unexpectedCount = 0
$locationPolicyFailures = 0
$checkedFields = @('LinkedInUrl','PublishedDate','Location','Republished','Clic_postuler','ExtractionWarning')

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' LinkedIn supplemental fields - Legacy / Schema 2' -ForegroundColor Cyan
Write-Host '====================================================' -ForegroundColor Cyan

try {
    foreach ($case in $cases) {
        $legacy = Get-LinkedInSupplementalFields -Html $case.Html -Url $sourceUrl
        $schema = Get-Schema2Data -Html $case.Html -CaptureDate $case.CaptureDate
        $caseDivergences = @()

        foreach ($field in $checkedFields) {
            $legacyValue = [string]$legacy.$field
            $schemaValue = [string]$schema.$field
            if ($legacyValue -cne $schemaValue) {
                $caseDivergences += ('{0}: Legacy="{1}" / Schema2="{2}"' -f $field,$legacyValue,$schemaValue)
            }
        }

        $expectedLocation = [string]$case.ExpectedLocation
        $actualLocation = [string]$schema.Location
        $locationPolicyOk = ($actualLocation -ceq $expectedLocation)
        if (-not $locationPolicyOk) {
            $locationPolicyFailures++
            Write-Host ("       LOCATION POLICY FAIL: expected \"{0}\" / actual \"{1}\"" -f $expectedLocation,$actualLocation) -ForegroundColor Red
        }

        if ($caseDivergences.Count -eq 0) {
            Write-Host "[SAME] $($case.Name)" -ForegroundColor Green
        }
        else {
            $divergenceCount++
            $color = if ($case.ExpectedDivergence) { 'Yellow' } else { 'Red' }
            Write-Host "[DIFF] $($case.Name)" -ForegroundColor $color
            foreach ($difference in $caseDivergences) {
                Write-Host "       $difference"
            }
            if (-not $case.ExpectedDivergence) { $unexpectedCount++ }
        }
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host '---------------- Summary ----------------' -ForegroundColor Cyan
Write-Host "Scenarios checked       : $($cases.Count)"
Write-Host "Scenarios with divergence: $divergenceCount"
Write-Host "Unexpected divergences  : $unexpectedCount"
Write-Host "Location policy failures: $locationPolicyFailures"
Write-Host ''
Write-Host 'Legacy differences remain diagnostic; location policy is asserted independently.' -ForegroundColor Cyan

if ($unexpectedCount -gt 0 -or $locationPolicyFailures -gt 0) {
    exit 1
}
exit 0
