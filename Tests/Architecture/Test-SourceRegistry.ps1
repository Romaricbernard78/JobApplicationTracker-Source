[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DomainRows = @()
$script:SourceRecord = $null
$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:ThrowDomainQuery = $false
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Invoke-JatSqliteQuery {
    [CmdletBinding()]
    param([string]$DataSource,[string]$Query,[hashtable]$Parameters = @{})
    $script:Calls.Add([PSCustomObject]@{ DataSource=$DataSource; Query=$Query; Parameters=$Parameters })
    if ($script:ThrowDomainQuery -and $Query -match 'FROM SourceDomains') { throw 'Simulated source-domain query failure.' }
    if ($Query -match 'FROM SourceDomains') { return @($script:DomainRows) }
    if ($Query -match 'FROM Sources') { return $script:SourceRecord }
    return $null
}

function Assert-JatSourceRegistryTest {
    param([string]$Name,[scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } catch {
        $script:Failed++
        $script:Failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module = Import-Module -Name (Join-Path $sourceRoot 'Core/SourceRegistry.psm1') -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$queryCommand = Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
$dbPath = Join-Path ([System.IO.Path]::GetTempPath()) 'jat-source-registry-test.db'

try {
    $script:DomainRows = @(
        [PSCustomObject]@{ Domain='jobs.example.com'; Name='Specific ATS' },
        [PSCustomObject]@{ Domain='example.com'; Name='General Board' }
    )
    $specific = & $commands['Get-JatSourceFromUrl'] -Url 'https://apply.jobs.example.com/role/1' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Longest matching source domain is preferred for subdomains' -Test {
        if ($specific -ne 'Specific ATS') { throw 'The most specific domain did not win.' }
        if ($script:Calls[-1].Query -notmatch 'ORDER BY LENGTH\(sd.Domain\) DESC') {
            throw 'The source-domain query no longer orders by domain specificity.'
        }
    }

    $script:DomainRows = @([PSCustomObject]@{ Domain='linkedin.com'; Name='LinkedIn' })
    $linkedin = & $commands['Get-JatSourceFromUrl'] -Url 'https://www.linkedin.com/jobs/view/123' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Known source domains match exact hosts and subdomains' -Test {
        if ($linkedin -ne 'LinkedIn') { throw 'LinkedIn domain resolution failed.' }
    }

    $companyWebsite = & $commands['Get-JatSourceFromUrl'] -Url 'https://careers.unknown-employer.test/jobs/1' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Unknown domains default to Company website' -Test {
        if ($companyWebsite -ne 'Company website') { throw 'Unknown domain fallback changed.' }
    }

    $callCount = $script:Calls.Count
    $reel = & $commands['Get-JatSourceFromUrl'] -Url 'https://inrecruitingfr.intervieweb.it/reel/jobs/123' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'REEL special handling bypasses source-domain lookup' -Test {
        if ($reel -ne 'Company website' -or $script:Calls.Count -ne $callCount) {
            throw 'REEL special handling changed or performed an unnecessary lookup.'
        }
    }

    $empty = & $commands['Get-JatSourceFromUrl'] -Url '' -DataSource $dbPath -QueryCommand $queryCommand
    $invalid = & $commands['Get-JatSourceFromUrl'] -Url 'not a valid absolute URL' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Empty and invalid URLs retain safe empty-source behavior' -Test {
        if ($empty -ne '' -or $invalid -ne '') { throw 'Invalid source URL handling changed.' }
    }

    $script:SourceRecord = [PSCustomObject]@{ FolderName='france_travail' }
    $folder = & $commands['Get-JatArchiveSourceFolderName'] -Source 'Pôle emploi' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Historical source aliases resolve through the central folder registry' -Test {
        if ($folder -ne 'france_travail' -or $script:Calls[-1].Parameters.Name -ne 'France Travail') {
            throw 'Pôle emploi alias resolution changed.'
        }
    }

    $script:SourceRecord = $null
    $fallback = & $commands['Get-JatArchiveSourceFolderName'] -Source 'Département de Saône-et-Loire' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Unknown archive source names are normalized safely' -Test {
        if ($fallback -ne 'departement_de_saone_et_loire') { throw "Unexpected fallback folder '$fallback'." }
    }

    $unknown = & $commands['Get-JatArchiveSourceFolderName'] -Source '' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Empty archive source maps to the unknown-source folder' -Test {
        if ($unknown -ne 'source_inconnue') { throw 'Empty source fallback changed.' }
    }

    $script:DomainRows = @()
    $callCount = $script:Calls.Count
    $reelHtmlSource = & $commands['Get-JatSourceFromHtml'] -Html '<html></html>' -FallbackUrl 'https://inrecruitingfr.intervieweb.it/reel/jobs/123' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'HTML source detection preserves the REEL employer-site exception without a database lookup' -Test {
        if ($reelHtmlSource -ne 'Company website' -or $script:Calls.Count -ne $callCount) {
            throw 'REEL HTML source detection changed or queried the source registry.'
        }
    }

    $agrialHtmlSource = & $commands['Get-JatSourceFromHtml'] -Html '<html></html>' -FallbackUrl 'https://agrial.csod.com/ux/ats/careersite/1/home' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'HTML source detection identifies the Agrial CSOD career site' -Test {
        if ($agrialHtmlSource -ne 'Agrial') { throw 'Agrial CSOD source detection changed.' }
    }

    $michaelPage = & $commands['Get-JatSourceFromHtml'] -Html '<meta property="og:site_name" content="Michael Page France">' -DataSource $dbPath -QueryCommand $queryCommand
    $reverseMeta = & $commands['Get-JatSourceFromHtml'] -Html '<meta content="Welcome to the employer" property="og:site_name">' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Open Graph site name is preferred and Michael Page is normalized' -Test {
        if ($michaelPage -ne 'Michael Page' -or $reverseMeta -ne 'Welcome to the employer') {
            throw 'Open Graph source-name precedence changed.'
        }
    }

    $script:DomainRows = @(
        [PSCustomObject]@{ Domain='jobs.example.com'; Name='Specific ATS' },
        [PSCustomObject]@{ Domain='example.com'; Name='General Board' }
    )
    $htmlDomainSource = & $commands['Get-JatSourceFromHtml'] -Html '<a href="https://apply.jobs.example.com/role/1">Job</a>' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'HTML source detection prefers the longest registered domain' -Test {
        if ($htmlDomainSource -ne 'Specific ATS') { throw 'The most specific HTML domain did not win.' }
    }

    $script:DomainRows = @([PSCustomObject]@{ Domain='saoneetloire.fr'; Name='Département de Saône-et-Loire' })
    $saoneSpecific = & $commands['Get-JatSourceFromHtml'] -Html '<a href="https://emploi.saoneetloire.fr/offre/1">Job</a>' -DataSource $dbPath -QueryCommand $queryCommand
    $saonePlain = & $commands['Get-JatSourceFromHtml'] -Html '<a href="https://www.saoneetloire.fr/">Site</a>' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Saône-et-Loire HTML detection retains its restrictive employment-subdomain rule' -Test {
        if ($saoneSpecific -ne 'Département de Saône-et-Loire' -or $saonePlain -ne '') {
            throw 'The restricted Saône-et-Loire domain rule changed.'
        }
    }

    $script:DomainRows = @([PSCustomObject]@{ Domain='linkedin.com'; Name='LinkedIn' })
    $indeedSource = & $commands['Get-JatSourceFromHtml'] -Html '<div data-testid="company-info-metadata"></div>' -DataSource $dbPath -QueryCommand $queryCommand
    $fallbackSource = & $commands['Get-JatSourceFromHtml'] -Html '<html><body>No source marker</body></html>' -FallbackUrl 'https://www.linkedin.com/jobs/view/123' -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatSourceRegistryTest -Name 'Indeed marker and fallback URL retain their source-detection precedence' -Test {
        if ($indeedSource -ne 'Indeed' -or $fallbackSource -ne 'LinkedIn') {
            throw 'Indeed or fallback URL source detection changed.'
        }
    }

    $script:ThrowDomainQuery = $true
    $queryFailureFallback = & $commands['Get-JatSourceFromHtml'] -Html '<div data-testid="company-info-metadata"></div>' -DataSource $dbPath -QueryCommand $queryCommand
    $script:ThrowDomainQuery = $false
    Assert-JatSourceRegistryTest -Name 'Source-domain query failures still allow stable HTML markers to resolve the source' -Test {
        if ($queryFailureFallback -ne 'Indeed') { throw 'Source detection did not recover from a registry query failure.' }
    }
}
finally {
    Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
