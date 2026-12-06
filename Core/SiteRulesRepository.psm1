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

Export-ModuleMember -Function @('Get-JatSiteExtractionRulesForUrl')
