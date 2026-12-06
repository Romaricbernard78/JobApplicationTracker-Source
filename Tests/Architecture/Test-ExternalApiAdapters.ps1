[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:ApiResponse = $null
$script:FailApi = $false
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Invoke-RestMethod {
    [CmdletBinding()]
    param([string]$Uri,[string]$Method,[int]$TimeoutSec,[hashtable]$Headers)
    $script:Calls.Add([PSCustomObject]@{Uri=$Uri;Method=$Method;TimeoutSec=$TimeoutSec;Headers=$Headers})
    if ($script:FailApi) { throw 'Simulated API outage.' }
    return $script:ApiResponse
}
function Assert-JatExternalApiTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/ExternalApiAdapters.psm1') -Force -PassThru -ErrorAction Stop
$command=$module.ExportedCommands['Get-JatJenesuispasuncvApiFields']
$restCommand=Get-Command -Name 'Invoke-RestMethod' -CommandType Function -ErrorAction Stop
$uuid='123e4567-e89b-12d3-a456-426614174000'
$validUrl="https://www.jenesuispasuncv.fr/recruitment/$uuid"
$script:ApiResponse=[PSCustomObject]@{
    data=[PSCustomObject]@{
        organizationName="O'Brien";jobTitle='Technicien support';city='Paris';zipCode='75001'
        id='REF-123';publicationDate='2026-12-01T10:00:00+01:00'
    }
}
try {
    $fields=& $command -Url $validUrl -RestMethodCommand $restCommand
    Assert-JatExternalApiTest -Name 'Valid ATS page URL is resolved to the public recruitment API and normalized fields' -Test {
        if ($fields.Company -ne "O'Brien" -or $fields.JobTitle -ne 'Technicien support' -or $fields.Location -ne 'Paris (75001)' -or $fields.Reference -ne 'REF-123' -or $fields.PublishedDate -ne '2026-12-01' -or $fields.Source -ne 'jenesuispasuncv') {
            throw 'The API fields were not normalized as expected.'
        }
        if ($script:Calls.Count -ne 1 -or $script:Calls[0].Uri -notmatch [regex]::Escape($uuid) -or $script:Calls[0].TimeoutSec -ne 15 -or $script:Calls[0].Headers['Accept'] -ne 'application/json') {
            throw 'The API request contract changed.'
        }
    }

    $cached=& $command -Url $validUrl -RestMethodCommand $restCommand
    Assert-JatExternalApiTest -Name 'Successful API responses are cached for repeated capture URLs' -Test {
        if ($script:Calls.Count -ne 1 -or $cached.Company -ne "O'Brien") { throw 'The success cache did not prevent a duplicate request.' }
    }

    $before=$script:Calls.Count
    $wrongHost=& $command -Url "https://example.com/recruitment/$uuid" -RestMethodCommand $restCommand
    $missingUuid=& $command -Url 'https://jenesuispasuncv.fr/recruitment/no-id' -RestMethodCommand $restCommand
    Assert-JatExternalApiTest -Name 'Unrelated hosts and URLs without a recruitment UUID are ignored' -Test {
        if ($null -ne $wrongHost -or $null -ne $missingUuid -or $script:Calls.Count -ne $before) {
            throw 'An invalid ATS URL triggered an API request.'
        }
    }

    $script:FailApi=$true
    $failureUrl="https://jenesuispasuncv.fr/recruitment/223e4567-e89b-12d3-a456-426614174000"
    $before=$script:Calls.Count
    $firstFailure=& $command -Url $failureUrl -RestMethodCommand $restCommand
    $secondFailure=& $command -Url $failureUrl -RestMethodCommand $restCommand
    Assert-JatExternalApiTest -Name 'API failures are optional and briefly cached to avoid repeated fallback requests' -Test {
        if ($null -ne $firstFailure -or $null -ne $secondFailure -or $script:Calls.Count -ne $before + 1) {
            throw 'API failure handling or short cache changed.'
        }
    }
}
finally { Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue }
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
