Set-StrictMode -Version Latest

$script:JatHttpRequestExecutor = $null
$script:JatHttpAllowedHosts = @()

function Invoke-JatHttpRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter()][ValidateSet('Get')][string]$Method = 'Get',
        [Parameter()][ValidateRange(1,30)][int]$TimeoutSec = 15,
        [Parameter()][hashtable]$Headers = @{}
    )

    if (-not $Uri.IsAbsoluteUri -or $Uri.Scheme -ine 'https' -or $Uri.Port -ne 443) {
        throw 'Communication.Http only permits absolute HTTPS requests.'
    }
    if (-not [string]::IsNullOrWhiteSpace($Uri.UserInfo) -or -not [string]::IsNullOrWhiteSpace($Uri.Fragment)) {
        throw 'HTTP request URLs cannot contain user information or fragments.'
    }
    if ($script:JatHttpAllowedHosts -notcontains $Uri.DnsSafeHost.ToLowerInvariant()) {
        throw "HTTP request host is not allowlisted: $($Uri.DnsSafeHost)"
    }
    if ($null -eq $script:JatHttpRequestExecutor) {
        throw 'Communication.Http has not been started.'
    }

    $requestParameters = @{
        Uri = $Uri.AbsoluteUri
        Method = $Method
        TimeoutSec = $TimeoutSec
        Headers = $Headers
    }
    return & $script:JatHttpRequestExecutor @requestParameters
}

function Start-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $registerCommand = $Context['OnHttpReady']
    if ($registerCommand -isnot [scriptblock]) {
        throw 'Communication.Http requires the OnHttpReady Engine callback.'
    }

    $configuredHosts = @($Context['AllowedHosts'])
    if ($configuredHosts.Count -eq 0) {
        $configuredHosts = @('api.jenesuispasuncv.fr')
    }
    $allowedHosts = [System.Collections.Generic.List[string]]::new()
    foreach ($hostValue in $configuredHosts) {
        $hostName = ([string]$hostValue).Trim().ToLowerInvariant()
        if ([string]::IsNullOrWhiteSpace($hostName) -or $hostName -notmatch '^(?=.{1,253}$)[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$' -or $hostName.Contains('..')) {
            throw "Invalid HTTP allowlist host: $hostName"
        }
        if (-not $allowedHosts.Contains($hostName)) {
            $allowedHosts.Add($hostName)
        }
    }

    $executor = $Context['HttpRequestExecutor']
    if ($null -ne $executor -and $executor -isnot [scriptblock]) {
        throw 'HttpRequestExecutor must be a script block when supplied.'
    }
    if ($null -eq $executor) {
        $executor = {
            param($Uri, $Method, $TimeoutSec, $Headers)
            Invoke-RestMethod -Uri $Uri -Method $Method -TimeoutSec $TimeoutSec -Headers $Headers -MaximumRedirection 0 -ErrorAction Stop
        }.GetNewClosure()
    }

    $script:JatHttpAllowedHosts = @($allowedHosts.ToArray())
    $script:JatHttpRequestExecutor = $executor
    $requestCommand = Get-Command -Name 'Invoke-JatHttpRequest' -CommandType Function -ErrorAction Stop
    $null = & $registerCommand -RequestCommand $requestCommand

    return [PSCustomObject]@{
        ServiceId = 'Communication.Http'
        Status = 'Started'
        AllowedHosts = @($script:JatHttpAllowedHosts)
    }
}

function Stop-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $script:JatHttpRequestExecutor = $null
    $script:JatHttpAllowedHosts = @()
    $unregisterCommand = $Context['OnHttpStopped']
    if ($unregisterCommand -is [scriptblock]) {
        $null = & $unregisterCommand
    }

    return [PSCustomObject]@{
        ServiceId = 'Communication.Http'
        Status = 'Stopped'
    }
}

Export-ModuleMember -Function @('Start-JatService','Stop-JatService','Invoke-JatHttpRequest')
