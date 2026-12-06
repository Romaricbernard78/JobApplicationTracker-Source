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

Export-ModuleMember -Function @(
    'Get-JatSourceFromUrl',
    'Get-JatArchiveSourceFolderName',
    'Get-JatSourceDomainRows'
)
