[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Invoke-JatSqliteQuery {
    [CmdletBinding()]
    param([string]$DataSource,[string]$Query,[hashtable]$Parameters=@{})
    $script:Calls.Add([PSCustomObject]@{DataSource=$DataSource;Query=$Query;Parameters=$Parameters})
    return @([PSCustomObject]@{Domain='example.com';FieldName='Company';SelectorType='Regex';Selector='company';Priority=10})
}
function Assert-JatSiteRulesRepositoryTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/SiteRulesRepository.psm1') -Force -PassThru -ErrorAction Stop
$command=$module.ExportedCommands['Get-JatSiteExtractionRulesForUrl']
$queryCommand=Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
$dbPath=Join-Path ([System.IO.Path]::GetTempPath()) 'jat-site-rules-test.db'
try {
    $rules=& $command -DataSource $dbPath -QueryCommand $queryCommand -Url 'https://www.example.com/jobs/1' -FieldName 'Company'
    Assert-JatSiteRulesRepositoryTest -Name 'Site rule lookup normalizes www and filters the requested field' -Test {
        if ($rules.Count -ne 1 -or $script:Calls[-1].Parameters.host -ne 'example.com' -or $script:Calls[-1].Parameters.field -ne 'Company') {
            throw 'Site rule lookup parameters are incorrect.'
        }
        if ($script:Calls[-1].Query -notmatch 'ORDER BY length\(Domain\) DESC, Priority ASC') {
            throw 'Site rule specificity and priority ordering changed.'
        }
    }

    $before=$script:Calls.Count
    $empty=@(& $command -DataSource $dbPath -QueryCommand $queryCommand -Url '' -FieldName 'Company')
    $invalid=@(& $command -DataSource $dbPath -QueryCommand $queryCommand -Url 'not a valid absolute URL')
    Assert-JatSiteRulesRepositoryTest -Name 'Empty and invalid URLs do not issue site-rule database queries' -Test {
        if ($empty.Count -ne 0 -or $invalid.Count -ne 0 -or $script:Calls.Count -ne $before) {
            throw 'Invalid site-rule URL handling changed.'
        }
    }
} finally { Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue }
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
