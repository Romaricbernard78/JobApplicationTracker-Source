[CmdletBinding()]
param()

class JatFakeAssociationTransaction {
    [bool]$Committed = $false
    [bool]$RolledBack = $false
    [void] Commit() { $this.Committed = $true }
    [void] Rollback() { $this.RolledBack = $true }
}

class JatFakeAssociationParameters {
    [hashtable]$Values
    JatFakeAssociationParameters() { $this.Values = @{} }
    [void] AddWithValue([string]$Name,[object]$Value) { $this.Values[$Name] = $Value }
}

class JatFakeAssociationCommand {
    [string]$CommandText = ''
    [object]$Transaction
    [JatFakeAssociationParameters]$Parameters
    [int]$RowsAffected = 1
    JatFakeAssociationCommand() { $this.Parameters = [JatFakeAssociationParameters]::new() }
    [int] ExecuteNonQuery() { return $this.RowsAffected }
    [System.Data.IDataReader] ExecuteReader() {
        $table = [System.Data.DataTable]::new()
        [void]$table.Columns.Add('Company',[string])
        [void]$table.Columns.Add('Source',[string])
        $row = $table.NewRow()
        $row['Company'] = 'Employer'
        $row['Source'] = 'Company website'
        $table.Rows.Add($row)
        return $table.CreateDataReader()
    }
    [void] Dispose() {}
}

class JatFakeAssociationConnection {
    [JatFakeAssociationTransaction]$Transaction
    [System.Collections.Generic.List[object]]$Commands
    [bool]$FailLink = $false
    JatFakeAssociationConnection() {
        $this.Transaction = [JatFakeAssociationTransaction]::new()
        $this.Commands = [System.Collections.Generic.List[object]]::new()
    }
    [JatFakeAssociationTransaction] BeginTransaction() { return $this.Transaction }
    [JatFakeAssociationCommand] CreateCommand() {
        $command = [JatFakeAssociationCommand]::new()
        $command.Transaction = $this.Transaction
        $this.Commands.Add($command)
        if ($this.FailLink -and $this.Commands.Count -eq 4) { $command.RowsAffected = 0 }
        return $command
    }
    [void] Close() {}
    [void] Dispose() {}
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:ExistingEvidence = @()
$script:ExistingIds = @()
$script:PendingIds = @()
$script:ApplicationInfo = @()
$script:Rows = @()
$script:FailAssociationLink = $false
$script:LastTransactionConnection = $null
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Invoke-JatSqliteTransaction {
    [CmdletBinding()]
    param([string]$DataSource,[scriptblock]$Operations)
    $connection = [JatFakeAssociationConnection]::new()
    $connection.FailLink = $DataSource.EndsWith('.fail', [System.StringComparison]::OrdinalIgnoreCase)
    $script:LastTransactionConnection = $connection
    $transaction = $connection.BeginTransaction()
    try {
        $result = & $Operations -Connection $connection -Transaction $transaction
        $transaction.Commit()
        return $result
    } catch {
        $transaction.Rollback()
        throw
    }
}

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
    $transactionCommand = Get-Command -Name 'Invoke-JatSqliteTransaction' -CommandType Function -ErrorAction Stop
    $linkedinData = [PSCustomObject]@{
        Company = 'Employer'
        Location = 'Cluny'
        LinkedInUrl = 'https://linkedin.com/jobs/view/123'
    }
    $confirmation = & $commands['Confirm-JatLinkedInContentAssociation'] -DataSource $dbPath -TransactionCommand $transactionCommand.ScriptBlock -ApplicationId 22 -AnnouncementLinkId 33 -LinkedInData $linkedinData
    Assert-JatAssociationRepositoryTest -Name 'Manual LinkedIn content association updates the application and evidence in one transaction' -Test {
        if (-not $confirmation.Success -or $confirmation.ApplicationId -ne 22 -or $confirmation.AnnouncementLinkId -ne 33) {
            throw 'The manual association result is incorrect.'
        }
        if (-not $script:LastTransactionConnection.Transaction.Committed -or $script:LastTransactionConnection.Transaction.RolledBack) {
            throw 'The manual association transaction was not committed.'
        }
        if ($script:LastTransactionConnection.Commands.Count -ne 4) {
            throw 'The manual association did not execute all four expected SQL commands.'
        }
        $linkCommand = $script:LastTransactionConnection.Commands[3]
        if ($linkCommand.CommandText -notmatch "SecondarySource = 'LinkedIn'" -or $linkCommand.CommandText -notmatch 'ApplicationId IS NULL OR ApplicationId = @applicationId') {
            throw 'The manual association no longer prevents cross-application evidence reassignment.'
        }
    }

    $script:FailAssociationLink = $true
    $linkConflictCaught = $false
    try {
        $null = & $commands['Confirm-JatLinkedInContentAssociation'] -DataSource ($dbPath + '.fail') -TransactionCommand $transactionCommand.ScriptBlock -ApplicationId 22 -AnnouncementLinkId 33 -LinkedInData $linkedinData
    } catch {
        $linkConflictCaught = $_.Exception.Message -match 'could not be linked'
    }
    Assert-JatAssociationRepositoryTest -Name 'Manual association rolls back if evidence cannot be assigned to the selected application' -Test {
        if (-not $linkConflictCaught) { throw 'The conflicting evidence link was not rejected.' }
        if (-not $script:LastTransactionConnection.Transaction.RolledBack -or $script:LastTransactionConnection.Transaction.Committed) {
            throw 'A conflicting evidence association was not rolled back.'
        }
    }
    $script:FailAssociationLink = $false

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
