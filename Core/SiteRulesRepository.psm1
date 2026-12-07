Set-StrictMode -Version Latest

function Get-JatSiteExtractionRulesForUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [AllowEmptyString()][string]$Url,
        [AllowEmptyString()][string]$FieldName = ''
    )

    if ([string]::IsNullOrWhiteSpace($Url)) { return @() }
    try {
        $hostName = ([uri]$Url).Host.ToLowerInvariant()
        if ($hostName.StartsWith('www.')) { $hostName = $hostName.Substring(4) }
        if ([string]::IsNullOrWhiteSpace($hostName)) { return @() }
    } catch {
        return @()
    }

    $parameters = @{ host = $hostName }
    $fieldFilter = ''
    if (-not [string]::IsNullOrWhiteSpace($FieldName)) {
        $fieldFilter = 'AND FieldName = @field'
        $parameters.field = $FieldName
    }

    $query = @"
SELECT Domain, FieldName, SelectorType, Selector, Priority
FROM SiteExtractionRules
WHERE IsActive = 1
  AND (@host = Domain OR @host LIKE '%.' || Domain)
  $fieldFilter
ORDER BY length(Domain) DESC, Priority ASC;
"@
    return @( & $QueryCommand -DataSource $DataSource -Query $query -Parameters $parameters )
}


function Get-JatFieldFromSiteRules {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [AllowEmptyString()][string]$Url,
        [Parameter(Mandatory)][string]$FieldName,
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Url)) {
        return ''
    }

    $rules = @(Get-JatSiteExtractionRulesForUrl -DataSource $DataSource -QueryCommand $QueryCommand -Url $Url -FieldName $FieldName)
    foreach ($rule in $rules) {
        if ([string]$rule.SelectorType -ine 'Regex') { continue }
        try {
            $match = [regex]::Match($Html, [string]$rule.Selector)
            if (-not $match.Success) { continue }
            $value = if ($match.Groups['value'].Success) { $match.Groups['value'].Value } else { $match.Groups[1].Value }
            $value = [regex]::Replace($value, '(?is)<(script|style)\b.*?</\1>', ' ')
            $value = [regex]::Replace($value, '(?is)<[^>]+>', ' ')
            $value = [System.Net.WebUtility]::HtmlDecode($value)
            $value = [regex]::Replace($value, '\s+', ' ').Trim()
            if ($value) { return $value }
        }
        catch {
            # A malformed site rule is ignored so that the next valid rule can run.
        }
    }

    return ''
}

Export-ModuleMember -Function @('Get-JatSiteExtractionRulesForUrl', 'Get-JatFieldFromSiteRules')
