[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:ExistingEvidence = @()
$script:ExistingIds = @()
$script:PendingIds = @()
$script:ApplicationInfo = @()
$script:Rows = @()
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Invoke-JatSqliteQuery {
    [CmdletBinding()]
    param([string]$DataSource,[string]$Query,[hashtable]$Parameters = @{})
    $script:Calls.Add([PSCustomObject]@{ DataSource=$DataSource; Query=$Query; Parameters=$Parameters })
    if ($Query -match 'SELECT Id, ApplicationId, Status') { return @($script:ExistingEvidence) }
    if ($Query -match 'SELECT Source, Company FROM Applications') { return @($script:ApplicationInfo) }
    if ($Query -match 'SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey') { return @($script:PendingIds) }
    if ($Query -match 'SELECT Id FROM AnnouncementLinks') { return @($script:ExistingIds) }
    if ($Query -match 'SELECT Id, Source, Company, JobTitle, Location, ApplyUrl, HtmlFilePath') { return @($script:Rows) }
    if ($Query -match 'SELECT Id, HtmlFilePath FROM Applications') { return @($script:Rows) }
    if ($Query -match 'SELECT Id, ApplicationId, Status, SecondaryUrl, PartnerUrl, EvidenceHtmlPath') { return @($script:Rows) }
    return $null
}

function Assert-JatAssociationRepositoryTest {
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
$module = Import-Module -Name (Join-Path $sourceRoot 'Core/AssociationRepository.psm1') -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$queryCommand = Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
$dbPath = Join-Path ([System.IO.Path]::GetTempPath()) 'jat-association-repository-test.db'

try {
    $rows = & $commands['Get-JatExternalLinkedInTargetRows'] -DataSource $dbPath -QueryCommand $queryCommand
    $contentRows = & $commands['Get-JatExternalLinkedInContentCandidateRows'] -DataSource $dbPath -QueryCommand $queryCommand
    $evidenceRows = & $commands['Get-JatLinkedInEvidenceRows'] -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatAssociationRepositoryTest -Name 'Association candidate and evidence queries preserve their filters and limits' -Test {
        if ($script:Calls[0].Query -notmatch "Source <> 'LinkedIn'" -or $script:Calls[1].Query -notmatch 'LIMIT 100') {
            throw 'External application candidate filters changed.'
        }
        if ($script:Calls[2].Query -notmatch "SecondarySource = 'LinkedIn'") {
            throw 'LinkedIn evidence query lost its source filter.'
        }
    }

    $evidence = [PSCustomObject]@{
        PartnerUrlKey='https://employer.example/jobs/1'
        PartnerUrl='https://employer.example/jobs/1'
        LinkedInUrl='https://linkedin.com/jobs/view/123'
    }
    $script:ExistingEvidence = @([PSCustomObject]@{ Id=10; ApplicationId=[DBNull]::Value; Status='Pending' })
    $before = $script:Calls.Count
    & $commands['Save-JatLinkedInExternalEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -Evidence $evidence -ArchivedHtmlPath 'linkedin.htm' -Application $null
    Assert-JatAssociationRepositoryTest -Name 'Pending LinkedIn evidence is refreshed without creating a duplicate row' -Test {
        $newCalls = @($script:Calls | Select-Object -Skip $before)
        if (-not ($newCalls | Where-Object { $_.Query -match 'UPDATE AnnouncementLinks' })) { throw 'Pending evidence was not updated.' }
        if ($newCalls | Where-Object { $_.Query -match 'INSERT INTO AnnouncementLinks' }) { throw 'A duplicate evidence row was inserted.' }
    }

    $script:ExistingEvidence = @([PSCustomObject]@{ Id=11; ApplicationId=22; Status='Linked' })
    $before = $script:Calls.Count
    & $commands['Save-JatLinkedInExternalEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -Evidence $evidence -ArchivedHtmlPath 'new.htm' -Application $null
    Assert-JatAssociationRepositoryTest -Name 'Already linked LinkedIn evidence is never overwritten by a later capture' -Test {
        if ($script:Calls.Count -ne $before + 1) { throw 'A linked evidence record was modified.' }
    }

    $script:ExistingEvidence = @()
    $before = $script:Calls.Count
    & $commands['Save-JatLinkedInExternalEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -Evidence $evidence -ArchivedHtmlPath 'new.htm' -Application ([PSCustomObject]@{ Id=22; Source='Company website'; Company='Employer' })
    Assert-JatAssociationRepositoryTest -Name 'New LinkedIn evidence is inserted with explicit application metadata' -Test {
        $insert = @($script:Calls | Select-Object -Skip $before | Where-Object { $_.Query -match 'INSERT INTO AnnouncementLinks' })[-1]
        if ($insert.Parameters.applicationId -ne 22 -or $insert.Parameters.status -ne 'Linked') {
            throw 'The linked evidence metadata is incorrect.'
        }
    }

    $script:ExistingIds = @()
    $davidsonEvidence = [PSCustomObject]@{ PartnerUrlKey='https://davidson.fr/nos-offres/1'; PartnerUrl='https://davidson.fr/nos-offres/1'; LinkedInUrl='https://linkedin.com/jobs/view/1' }
    $before = $script:Calls.Count
    & $commands['Save-JatLinkedInDavidsonEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -Evidence $davidsonEvidence -ArchivedHtmlPath 'davidson.htm' -Application $null
    Assert-JatAssociationRepositoryTest -Name 'Davidson evidence uses its dedicated EmployerListing relationship type' -Test {
        $insert = @($script:Calls | Select-Object -Skip $before | Where-Object { $_.Query -match 'INSERT INTO AnnouncementLinks' })[-1]
        if ($insert.Query -notmatch "'EmployerListing'" -or $insert.Parameters.partnerName -ne 'Davidson') {
            throw 'Davidson evidence metadata changed.'
        }
    }

    $ftEvidence = [PSCustomObject]@{ PartnerUrl='https://hellowork.com/redirect/1'; FranceTravailReference='FT-1'; PartnerName='Employer' }
    $script:ExistingIds = @()
    $before = $script:Calls.Count
    & $commands['Save-JatFranceTravailPartnerEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -Evidence $ftEvidence -FranceTravailUrl 'https://francetravail.fr/offre/1' -ArchivedHtmlPath 'france-travail.htm' -Application $null -PartnerUrlKey 'https://hellowork.com/redirect/1'
    Assert-JatAssociationRepositoryTest -Name 'France Travail evidence stores its reference and PartnerRedirect relationship' -Test {
        $insert = @($script:Calls | Select-Object -Skip $before | Where-Object { $_.Query -match 'INSERT INTO AnnouncementLinks' })[-1]
        if ($insert.Query -notmatch "'PartnerRedirect'" -or $insert.Parameters.reference -ne 'FT-1') {
            throw 'France Travail evidence metadata changed.'
        }
    }

    $script:PendingIds = @([PSCustomObject]@{ Id=31 },[PSCustomObject]@{ Id=32 })
    $script:ApplicationInfo = @([PSCustomObject]@{ Source='Company website'; Company='Employer' })
    $before = $script:Calls.Count
    $linkedCount = & $commands['Link-JatPendingLinkedInExternalEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -ApplicationId 22 -PartnerUrlKey 'https://employer.example/jobs/1'
    Assert-JatAssociationRepositoryTest -Name 'Pending external LinkedIn evidence is linked with primary source and company metadata' -Test {
        $updates = @($script:Calls | Select-Object -Skip $before | Where-Object { $_.Query -match 'UPDATE AnnouncementLinks' })
        if ($linkedCount -ne 2 -or $updates.Count -ne 2 -or $updates[0].Parameters.partnerName -ne 'Employer') {
            throw 'Pending LinkedIn evidence linking failed.'
        }
    }

    $before = $script:Calls.Count
    $davidsonCount = & $commands['Link-JatPendingLinkedInEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -ApplicationId 22 -PartnerUrlKey 'https://davidson.fr/nos-offres/1'
    Assert-JatAssociationRepositoryTest -Name 'Pending Davidson LinkedIn evidence links only LinkedIn records' -Test {
        $newCalls = @($script:Calls | Select-Object -Skip $before)
        $selection = @($newCalls | Where-Object { $_.Query -match "SecondarySource = 'LinkedIn' AND Status = 'Pending'" })[-1]
        $updates = @($newCalls | Where-Object { $_.Query -match 'UPDATE AnnouncementLinks' })
        if ($davidsonCount -ne 2 -or $updates.Count -ne 2 -or $null -eq $selection) {
            throw 'Davidson pending evidence linking changed.'
        }
    }

    $before = $script:Calls.Count
    $ftCount = & $commands['Link-JatPendingFranceTravailEvidence'] -DataSource $dbPath -QueryCommand $queryCommand -ApplicationId 22 -PartnerUrlKey 'https://hellowork.com/redirect/1'
    Assert-JatAssociationRepositoryTest -Name 'Pending France Travail evidence links against the partner URL key' -Test {
        $update = @($script:Calls | Select-Object -Skip $before | Where-Object { $_.Query -match 'UPDATE AnnouncementLinks' })[-1]
        if ($ftCount -ne 2 -or $update.Parameters.appId -ne 22) {
            throw 'France Travail pending evidence linking changed.'
        }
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
