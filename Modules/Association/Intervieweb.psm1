Set-StrictMode -Version Latest

$script:ModuleId = "Association.Intervieweb"
$script:ContractVersion = 1

function Get-JatInterviewebValue {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string[]]$Names
    )

    if ($null -eq $Object) {
        return $null
    }

    foreach ($name in $Names) {
        if ($Object -is [System.Collections.IDictionary]) {
            if ($Object.Contains($name)) {
                return $Object[$name]
            }
        }
        else {
            $property = $Object.PSObject.Properties[$name]
            if ($null -ne $property) {
                return $property.Value
            }
        }
    }

    return $null
}

function ConvertTo-JatInterviewebUrl {
    param(
        [AllowNull()][string]$Url
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $null
    }

    try {
        $decodedUrl = [System.Net.WebUtility]::HtmlDecode($Url.Trim())
        $uri = [uri]$decodedUrl

        if (-not $uri.IsAbsoluteUri) {
            return $null
        }

        if ($uri.Scheme -notin @("http", "https")) {
            return $null
        }

        $hostName = $uri.Host.ToLowerInvariant()
        $path = [uri]::UnescapeDataString($uri.AbsolutePath)

        $path = $path -replace "/+", "/"
        $path = $path.TrimEnd("/")

        if ([string]::IsNullOrWhiteSpace($path)) {
            $path = "/"
        }

        $normalizedUrl = "$($uri.Scheme.ToLowerInvariant())://$hostName$path"

        return [pscustomobject]@{
            OriginalUrl = $uri.AbsoluteUri
            NormalizedUrl = $normalizedUrl
            Host = $hostName
            Path = $path
        }
    }
    catch {
        return $null
    }
}

function Get-JatInterviewebDescriptor {
    param(
        [AllowNull()][string]$Url
    )

    $parsedUrl = ConvertTo-JatInterviewebUrl -Url $Url

    if ($null -eq $parsedUrl) {
        return $null
    }

    if ($parsedUrl.Host -notmatch "(?i)(^|\.)intervieweb\.it$") {
        return $null
    }

    $tenant = ""
    $company = ""
    $offerIdentifier = ""
    $language = ""

    # REEL has a confirmed company-specific route on the shared Intervieweb ATS.
    if (
        $parsedUrl.Host -eq "inrecruitingfr.intervieweb.it" -and
        $parsedUrl.Path -match "(?i)^/reel/jobs/(?<offer>[^/]+)(?:/(?<language>[a-z]{2}))?$"
    ) {

        $tenant = "reel"
        $company = "REEL"
        $offerIdentifier = $matches["offer"]
        $language = $matches["language"]
    }

    $stablePath = $parsedUrl.Path

    # Language suffixes are presentation variants, not separate job listings.
    if ($stablePath -match "(?i)/(?<language>fr|en|it|de|es|nl|pt|pl|ro|hu|cs|sk|sv|da|fi)$") {
        $stablePath = $stablePath -replace "(?i)/(?<language>fr|en|it|de|es|nl|pt|pl|ro|hu|cs|sk|sv|da|fi)$", ""
    }

    $stableKey = "$($parsedUrl.Host)$stablePath".ToLowerInvariant()

    return [pscustomobject]@{
        Platform = "Intervieweb"
        Host = $parsedUrl.Host
        Tenant = $tenant
        Company = $company
        OfferIdentifier = $offerIdentifier
        Language = $language
        OriginalUrl = $parsedUrl.OriginalUrl
        NormalizedUrl = $parsedUrl.NormalizedUrl
        StableKey = $stableKey
        IsKnownTenant = [bool]$tenant
    }
}

function New-JatInterviewebResult {
    param(
        [Parameter(Mandatory)][string]$Status,
        [AllowNull()][object]$Descriptor,
        [Parameter(Mandatory)][string]$Decision,
        [string[]]$Diagnostics = @(),
        [bool]$NeedsLegacyFallback = $false
    )

    return [pscustomobject]@{
        ContractVersion = $script:ContractVersion
        ModuleId = $script:ModuleId
        Status = $Status
        Data = [pscustomobject]@{
            Descriptor = $Descriptor
            Platform = "Intervieweb"
            Tenant = if ($Descriptor) { $Descriptor.Tenant } else { "" }
            Company = if ($Descriptor) { $Descriptor.Company } else { "" }
            OfferIdentifier = if ($Descriptor) { $Descriptor.OfferIdentifier } else { "" }
            StableKey = if ($Descriptor) { $Descriptor.StableKey } else { "" }
            Decision = $Decision
        }
        Diagnostics = @($Diagnostics)
        NeedsLegacyFallback = $NeedsLegacyFallback
    }
}

function Invoke-JatModule {
    param(
        [Parameter(Mandatory)][object]$Context
    )

    $source = Get-JatInterviewebValue -Object $Context -Names @(
        "ExternalSource",
        "Source",
        "External"
    )

    $url = Get-JatInterviewebValue -Object $source -Names @(
        "SourceUrl",
        "CanonicalUrl",
        "OriginalUrl",
        "Url",
        "ApplyUrl"
    )

    if ([string]::IsNullOrWhiteSpace([string]$url)) {
        $url = Get-JatInterviewebValue -Object $Context -Names @(
            "SourceUrl",
            "CanonicalUrl",
            "OriginalUrl",
            "Url"
        )
    }

    if ([string]::IsNullOrWhiteSpace([string]$url)) {
        return New-JatInterviewebResult `
            -Status "Skipped" `
            -Descriptor $null `
            -Decision "NoSourceUrl" `
            -Diagnostics @("No explicit source URL was provided.") `
            -NeedsLegacyFallback $true
    }

    $descriptor = Get-JatInterviewebDescriptor -Url ([string]$url)

    if ($null -eq $descriptor) {
        return New-JatInterviewebResult `
            -Status "Skipped" `
            -Descriptor $null `
            -Decision "NotIntervieweb" `
            -Diagnostics @("The source URL does not belong to an Intervieweb host.") `
            -NeedsLegacyFallback $true
    }

    if (-not $descriptor.IsKnownTenant) {
        return New-JatInterviewebResult `
            -Status "Partial" `
            -Descriptor $descriptor `
            -Decision "UnknownInterviewebTenant" `
            -Diagnostics @(
                "Intervieweb host recognized.",
                "Tenant and recruiting company could not be identified with certainty."
            ) `
            -NeedsLegacyFallback $false
    }

    return New-JatInterviewebResult `
        -Status "Partial" `
        -Descriptor $descriptor `
        -Decision "KnownInterviewebTenant" `
        -Diagnostics @(
            "Intervieweb host recognized.",
            "REEL tenant identified from its company-specific URL path.",
            "The numeric or textual ATS offer identifier is not treated as an employer reference."
        ) `
        -NeedsLegacyFallback $false
}

Export-ModuleMember -Function @(
    'Invoke-JatModule'
    'Get-JatInterviewebDescriptor'
)