[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-CaptureFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Capture file not found: $Path"
    }

    $resolvedPath = (Resolve-Path -LiteralPath $Path).Path
    $html = [System.IO.File]::ReadAllText($resolvedPath)
    $decodedHtml = [System.Net.WebUtility]::HtmlDecode($html)

    [PSCustomObject]@{
        Path        = $resolvedPath
        Html        = $html
        DecodedHtml = $decodedHtml
        Size        = (Get-Item -LiteralPath $resolvedPath).Length
    }
}

function Get-CaptureMetadata {
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $metadata = [ordered]@{}

    $patterns = [ordered]@{
        Title       = '(?is)<title[^>]*>(.*?)</title>'
        OgTitle     = '(?is)<meta[^>]+property\s*=\s*["'']og:title["''][^>]+content\s*=\s*["''](.*?)["'']'
        Description = '(?is)<meta[^>]+name\s*=\s*["'']description["''][^>]+content\s*=\s*["''](.*?)["'']'
        Canonical   = '(?is)<link[^>]+rel\s*=\s*["'']canonical["''][^>]+href\s*=\s*["''](.*?)["'']'
    }

    foreach ($name in $patterns.Keys) {
        $match = [regex]::Match($Html, $patterns[$name])

        if ($match.Success) {
            $metadata[$name] = [System.Net.WebUtility]::HtmlDecode(
                $match.Groups[1].Value.Trim()
            )
        }
        else {
            $metadata[$name] = ''
        }
    }

    return [PSCustomObject]$metadata
}

function Get-CaptureUrls {
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $urls = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )

    $pattern = '(?i)https?://[^\s"''<>\\]+'

    foreach ($match in [regex]::Matches($Html, $pattern)) {
        $url = $match.Value.TrimEnd(
            ')', ']', '}', ',', ';', '.', ':'
        )

        try {
            $uri = [uri]$url

            if ($uri.Scheme -in @('http', 'https')) {
                [void]$urls.Add($uri.GetLeftPart([System.UriPartial]::Path))
            }
        }
        catch {
            continue
        }
    }

    return @($urls | Sort-Object)
}

function Get-CaptureIdentifiers {
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $identifiers = @{}

    # Numeric identifiers: references, job IDs and internal offer IDs.
    foreach ($match in [regex]::Matches(
        $Html,
        '(?<!\d)\d{5,12}(?!\d)'
    )) {
        $value = $match.Value

        if (-not $identifiers.ContainsKey($value)) {
            $identifiers[$value] = 0
        }

        $identifiers[$value]++
    }

    # Alphanumeric references such as REF-123456 or JOB_123456.
    foreach ($match in [regex]::Matches(
        $Html,
        '(?i)\b[A-Z]{1,8}[-_ ]?\d{3,12}\b'
    )) {
        $value = $match.Value.Trim()

        if (-not $identifiers.ContainsKey($value)) {
            $identifiers[$value] = 0
        }

        $identifiers[$value]++
    }

    return $identifiers
}

function Get-IdentifierContexts {
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter(Mandatory)]
        [string[]]$Identifiers,

        [int]$ContextLength = 100
    )

    foreach ($identifier in $Identifiers) {
        $escaped = [regex]::Escape($identifier)

        $matches = [regex]::Matches(
            $Html,
            "(?i).{0,$ContextLength}$escaped.{0,$ContextLength}"
        )

        $count = 0

        foreach ($match in $matches) {
            if ($count -ge 5) {
                break
            }

            $context = $match.Value -replace '\s+', ' '
            $context = $context.Trim()

            [PSCustomObject]@{
                Identifier = $identifier
                Context    = $context
            }

            $count++
        }
    }
}

function Get-JobPostingJsonLd {
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $results = [System.Collections.Generic.List[object]]::new()

    $scripts = [regex]::Matches(
        $Html,
        '(?is)<script[^>]*type\s*=\s*["'']application/ld\+json["''][^>]*>(.*?)</script>'
    )

    foreach ($script in $scripts) {
        $jsonText = $script.Groups[1].Value.Trim()

        try {
            $json = $jsonText | ConvertFrom-Json -AsHashtable -ErrorAction Stop
            $items = @($json)

            foreach ($item in $items) {
                if ($item -is [System.Collections.IDictionary]) {
                    if ($item['@type'] -eq 'JobPosting') {
                        $results.Add([PSCustomObject]@{
                            Title      = $item['title']
                            Identifier = $item['identifier']
                            Company    = $item['hiringOrganization']
                            Url        = $item['url']
                            DatePosted = $item['datePosted']
                        })
                    }

                    if ($item.ContainsKey('@graph')) {
                        foreach ($graphItem in @($item['@graph'])) {
                            if (
                                $graphItem -is [System.Collections.IDictionary] -and
                                $graphItem['@type'] -eq 'JobPosting'
                            ) {
                                $results.Add([PSCustomObject]@{
                                    Title      = $graphItem['title']
                                    Identifier = $graphItem['identifier']
                                    Company    = $graphItem['hiringOrganization']
                                    Url        = $graphItem['url']
                                    DatePosted = $graphItem['datePosted']
                                })
                            }
                        }
                    }
                }
            }
        }
        catch {
            Write-Verbose "Invalid JSON-LD block ignored."
        }
    }

    return $results.ToArray()
}

Write-Host ''
Write-Host '=== PARTNER CAPTURE COMPARISON ===' -ForegroundColor Cyan
Write-Host ''

$linkedinPath = Read-Host 'Path to the LinkedIn HTML capture'
$partnerPath = Read-Host 'Path to the Bouygues Telecom HTML capture'

$linkedin = Read-CaptureFile -Path $linkedinPath
$partner = Read-CaptureFile -Path $partnerPath

Write-Host ''
Write-Host '=== FILE INFORMATION ===' -ForegroundColor Cyan

[PSCustomObject]@{
    Capture = 'LinkedIn'
    Path    = $linkedin.Path
    Size    = $linkedin.Size
},
[PSCustomObject]@{
    Capture = 'Partner'
    Path    = $partner.Path
    Size    = $partner.Size
} | Format-List

Write-Host ''
Write-Host '=== HTML METADATA ===' -ForegroundColor Cyan

Write-Host ''
Write-Host 'LinkedIn:'
Get-CaptureMetadata -Html $linkedin.Html | Format-List

Write-Host 'Partner:'
Get-CaptureMetadata -Html $partner.Html | Format-List

Write-Host ''
Write-Host '=== JOBPOSTING JSON-LD ===' -ForegroundColor Cyan

Write-Host ''
Write-Host 'LinkedIn:'
Get-JobPostingJsonLd -Html $linkedin.Html | Format-List

Write-Host 'Partner:'
Get-JobPostingJsonLd -Html $partner.Html | Format-List

Write-Host ''
Write-Host '=== COMMON IDENTIFIERS ===' -ForegroundColor Cyan

$linkedinIds = Get-CaptureIdentifiers -Html $linkedin.DecodedHtml
$partnerIds = Get-CaptureIdentifiers -Html $partner.DecodedHtml

$commonIds = @(
    $linkedinIds.Keys |
        Where-Object { $partnerIds.ContainsKey($_) } |
        Sort-Object
)

if ($commonIds.Count -eq 0) {
    Write-Host 'No common identifiers detected.' -ForegroundColor Yellow
}
else {
$commonIdentifierResults = foreach ($id in $commonIds) {
    [PSCustomObject]@{
        Identifier    = $id
        LinkedInCount = $linkedinIds[$id]
        PartnerCount  = $partnerIds[$id]
    }
}

$commonIdentifierResults | Format-Table -AutoSize
}

Write-Host ''
Write-Host '=== LINKEDIN IDENTIFIERS ONLY ===' -ForegroundColor Cyan

$onlyLinkedIn = @(
    $linkedinIds.Keys |
        Where-Object { -not $partnerIds.ContainsKey($_) } |
        Sort-Object
)

$onlyLinkedIn | Select-Object -First 100

Write-Host ''
Write-Host '=== PARTNER IDENTIFIERS ONLY ===' -ForegroundColor Cyan

$onlyPartner = @(
    $partnerIds.Keys |
        Where-Object { -not $linkedinIds.ContainsKey($_) } |
        Sort-Object
)

$onlyPartner | Select-Object -First 100

Write-Host ''
Write-Host '=== CONTEXT OF COMMON IDENTIFIERS ===' -ForegroundColor Cyan

if ($commonIds.Count -gt 0) {
    Write-Host ''
    Write-Host 'LinkedIn contexts:'

    Get-IdentifierContexts `
        -Html $linkedin.DecodedHtml `
        -Identifiers $commonIds `
        | Format-List

    Write-Host ''
    Write-Host 'Partner contexts:'

    Get-IdentifierContexts `
        -Html $partner.DecodedHtml `
        -Identifiers $commonIds `
        | Format-List
}

Write-Host ''
Write-Host '=== URLS FOUND IN LINKEDIN CAPTURE ===' -ForegroundColor Cyan

Get-CaptureUrls -Html $linkedin.Html |
    Select-Object -First 50

Write-Host ''
Write-Host '=== URLS FOUND IN PARTNER CAPTURE ===' -ForegroundColor Cyan

Get-CaptureUrls -Html $partner.Html |
    Select-Object -First 50

Write-Host ''
Write-Host '=== ANALYSIS COMPLETED ===' -ForegroundColor Green