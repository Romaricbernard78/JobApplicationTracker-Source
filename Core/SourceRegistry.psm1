Set-StrictMode -Version Latest

function Invoke-JatSourceRegistryQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )
    return & $QueryCommand -DataSource $DataSource -Query $Query -Parameters $Parameters
}

function Get-JatSourceDomainRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )
    return @(Invoke-JatSourceRegistryQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT sd.Domain, s.Name
FROM SourceDomains sd
INNER JOIN Sources s ON s.Id = sd.SourceId
WHERE sd.IsActive = 1 AND s.IsActive = 1
ORDER BY LENGTH(sd.Domain) DESC;
'@)
}

function Get-JatSourceFromUrl {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Url,
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    try {
        if ($Url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
            return 'Company website'
        }

        $hostName = ([uri]$Url).Host.TrimEnd('.').ToLowerInvariant()
        if ([string]::IsNullOrWhiteSpace($hostName)) { return '' }

        $domainRows = @(
            Invoke-JatSourceRegistryQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT sd.Domain, s.Name
FROM SourceDomains sd
INNER JOIN Sources s ON s.Id = sd.SourceId
WHERE sd.IsActive = 1 AND s.IsActive = 1
ORDER BY LENGTH(sd.Domain) DESC;
'@
        )
        foreach ($domainRow in $domainRows) {
            $domain = ([string]$domainRow.Domain).Trim().TrimEnd('.').ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($domain)) { continue }
            if (
                $hostName -eq $domain -or
                $hostName.EndsWith('.' + $domain, [System.StringComparison]::OrdinalIgnoreCase)
            ) {
                return [string]$domainRow.Name
            }
        }
        return 'Company website'
    } catch {
        return ''
    }
}

function Get-JatArchiveSourceFolderName {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Source,
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    if ([string]::IsNullOrWhiteSpace($Source)) { return 'source_inconnue' }

    $value = $Source.Trim().ToLowerInvariant()
    $lookupName = $Source.Trim()
    $sourceAliases = @{
        'france travail' = 'France Travail'
        'francetravail' = 'France Travail'
        'pôle emploi' = 'France Travail'
        'pole emploi' = 'France Travail'
        'pole-emploi' = 'France Travail'
        'wttj' = 'Welcome to the Jungle'
        'michaelpage' = 'Michael Page'
    }
    if ($sourceAliases.ContainsKey($value)) { $lookupName = $sourceAliases[$value] }

    try {
        $sourceRecord = Invoke-JatSourceRegistryQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT FolderName
FROM Sources
WHERE Name = @Name COLLATE NOCASE
LIMIT 1;
'@ -Parameters @{ Name = $lookupName }

        if ($sourceRecord -and -not [string]::IsNullOrWhiteSpace([string]$sourceRecord.FolderName)) {
            return [string]$sourceRecord.FolderName
        }
    } catch {
        # Continue with the legacy normalization fallback.
    }

    $normalized = $Source.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)
        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne '_') {
            [void]$builder.Append('_')
        }
    }
    $folder = $builder.ToString().Trim('_')
    if ([string]::IsNullOrWhiteSpace($folder)) { return 'source_inconnue' }
    return $folder
}


function Get-JatSourceHtmlMetaContent {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Pattern
    )
    if ([string]::IsNullOrWhiteSpace($Html)) { return '' }
    $match = [regex]::Match(
        $Html,
        $Pattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    if ($match.Success) {
        return [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value.Trim())
    }
    return ''
}

function Get-JatSourceFromHtml {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [AllowEmptyString()][string]$FallbackUrl = '',
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    if ($FallbackUrl -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        return 'Company website'
    }
    if ($FallbackUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?agrial\.csod\.com(?:/|$)') {
        return 'Agrial'
    }

    $siteName = Get-JatSourceHtmlMetaContent -Html $Html -Pattern '<meta\b[^>]*(?:property|name)=["'']og:site_name["''][^>]*content=["''](.*?)["'']'
    if (-not $siteName) {
        $siteName = Get-JatSourceHtmlMetaContent -Html $Html -Pattern '<meta\b[^>]*content=["''](.*?)["''][^>]*(?:property|name)=["'']og:site_name["'']'
    }
    if ($siteName) {
        $siteName = $siteName.Trim()
        if ($siteName -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            return 'Michael Page'
        }
        return $siteName
    }

    try {
        $domainRows = @(Get-JatSourceDomainRows -DataSource $DataSource -QueryCommand $QueryCommand)
        foreach ($domainRow in $domainRows) {
            $domain = ([string]$domainRow.Domain).Trim().TrimEnd('.').ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($domain)) { continue }
            if ($domain -eq 'saoneetloire.fr') {
                $pattern = '(?i)(?<![a-z0-9.-])emploi\.saoneetloire\.fr(?![a-z0-9.-])'
            } else {
                $escapedDomain = [regex]::Escape($domain)
                $pattern = '(?i)(?<![a-z0-9.-])(?:[a-z0-9-]+\.)*' + $escapedDomain + '(?![a-z0-9.-])'
            }
            if ([regex]::IsMatch($Html, $pattern)) {
                return [string]$domainRow.Name
            }
        }
    } catch {
        # Source detection continues with stable HTML markers and URL fallback.
    }

    if ($Html -match '(?i)data-testid=["'']company-info-metadata["'']') {
        return 'Indeed'
    }
    if (-not [string]::IsNullOrWhiteSpace($FallbackUrl)) {
        return Get-JatSourceFromUrl -Url $FallbackUrl -DataSource $DataSource -QueryCommand $QueryCommand
    }
    return ''
}

Export-ModuleMember -Function @(
    'Get-JatSourceFromUrl',
    'Get-JatSourceFromHtml',
    'Get-JatArchiveSourceFolderName',
    'Get-JatSourceDomainRows'
)
