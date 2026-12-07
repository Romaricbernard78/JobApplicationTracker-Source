Set-StrictMode -Version Latest
$script:JatJenesuispasuncvApiCache = @{}

function Get-JatJenesuispasuncvApiFields {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Url,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$HttpRequestCommand
    )

    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }

    if ($script:JatJenesuispasuncvApiCache.ContainsKey($Url)) {
        $cacheEntry = $script:JatJenesuispasuncvApiCache[$Url]
        if ($cacheEntry.ExpiresAt -gt [datetime]::UtcNow) {
            return $cacheEntry.Data
        }
        $script:JatJenesuispasuncvApiCache.Remove($Url)
    }

    try {
        $uri = [uri]$Url
        if ($uri.Host -notmatch '(?i)(^|\.)jenesuispasuncv\.fr$') { return $null }
        $uuidMatch = [regex]::Match($uri.AbsolutePath, '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
        if (-not $uuidMatch.Success) { return $null }

        $apiUrl = 'https://api.jenesuispasuncv.fr/api/odas/public/recruitment/' + $uuidMatch.Value
        $apiResponse = & $HttpRequestCommand -Uri $apiUrl -Method Get -TimeoutSec 15 -Headers @{
            'Accept' = 'application/json'
            'User-Agent' = 'JobApplicationTracker/0.4.32'
        }

        $data = $apiResponse
        foreach ($wrapper in @('data', 'result', 'recruitment', 'offer')) {
            if ($data -is [System.Collections.IDictionary]) {
                if ($data.Contains($wrapper) -and
                    ($data[$wrapper] -is [System.Collections.IDictionary] -or $data[$wrapper] -is [PSCustomObject])) {
                    $data = $data[$wrapper]
                    break
                }
            }else {
                $wrapperProperty = $data.PSObject.Properties[$wrapper]
                if ($null -ne $wrapperProperty -and
                    ($wrapperProperty.Value -is [System.Collections.IDictionary] -or $wrapperProperty.Value -is [PSCustomObject])) {
                    $data = $wrapperProperty.Value
                    break
                }
            }
        }

        $getValue = {
            param($Object, [string[]]$Names)
            foreach ($name in $Names) {
                if ($Object -is [System.Collections.IDictionary] -and $Object.Contains($name) -and $null -ne $Object[$name] -and [string]$Object[$name] -ne '') {
                    return [string]$Object[$name]
                }
                $property = $Object.PSObject.Properties[$name]
                if ($property -and $null -ne $property.Value -and [string]$property.Value -ne '') {
                    return [string]$property.Value
                }
            }
            return ''
        }

        $company = & $getValue $data @('organizationName')
        $jobTitle = & $getValue $data @('jobTitle')
        $city = & $getValue $data @('city')
        $zipCode = & $getValue $data @('zipCode')
        $reference = & $getValue $data @('id', 'code')
        $publishedDate = & $getValue $data @('publicationDate')

        $location = ''
        if ($city -and $zipCode) {
            $location = "$city ($zipCode)"
        }elseif ($city) {
            $location = $city
        }elseif ($zipCode) {
            $location = $zipCode
        }

        if ($publishedDate) {
            try {
                $publishedDate = ([datetimeoffset]::Parse($publishedDate)).ToString('yyyy-MM-dd')
            }
            catch {
                if ($publishedDate -match '^\d{4}-\d{2}-\d{2}') {
                    $publishedDate = $matches[0]
                }
            }
        }

        $apiFields = [PSCustomObject]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $reference
            PublishedDate = $publishedDate
            Source = 'jenesuispasuncv'
        }
        $script:JatJenesuispasuncvApiCache[$Url] = [PSCustomObject]@{
            ExpiresAt = [datetime]::UtcNow.AddMinutes(2)
            Data = $apiFields
        }
        return $apiFields
    }
    catch {
        # API enrichment is optional. Cache failures briefly to avoid duplicate fallback requests.
        $script:JatJenesuispasuncvApiCache[$Url] = [PSCustomObject]@{
            ExpiresAt = [datetime]::UtcNow.AddSeconds(30)
            Data = $null
        }
        return $null
    }
}

Export-ModuleMember -Function @('Get-JatJenesuispasuncvApiFields')
