[CmdletBinding()]
param()

class JatFakeRepositoryTransaction {
    [bool]$Committed = $false
    [bool]$RolledBack = $false
    [void] Commit() { $this.Committed = $true }
    [void] Rollback() { $this.RolledBack = $true }
}

class JatFakeRepositoryParameters {
    [hashtable]$Values
    JatFakeRepositoryParameters() { $this.Values = @{} }
    [void] AddWithValue([string]$Name,[object]$Value) { $this.Values[$Name] = $Value }
}

class JatFakeRepositoryCommand {
    [string]$CommandText = ''
    [object]$Transaction
    [JatFakeRepositoryParameters]$Parameters
    [int]$RowsAffected = 1
    JatFakeRepositoryCommand() { $this.Parameters = [JatFakeRepositoryParameters]::new() }
    [int] ExecuteNonQuery() { return $this.RowsAffected }
    [void] Dispose() {}
}

class JatFakeRepositoryConnection {
    [JatFakeRepositoryTransaction]$Transaction
    [System.Collections.Generic.List[object]]$Commands
    [bool]$FailApplicationDelete = $false
    JatFakeRepositoryConnection() {
        $this.Transaction = [JatFakeRepositoryTransaction]::new()
        $this.Commands = [System.Collections.Generic.List[object]]::new()
    }
    [JatFakeRepositoryTransaction] BeginTransaction() { return $this.Transaction }
    [JatFakeRepositoryCommand] CreateCommand() {
        $command = [JatFakeRepositoryCommand]::new()
        $command.Transaction = $this.Transaction
        $this.Commands.Add($command)
        if ($this.FailApplicationDelete -and $this.Commands.Count -eq 2) { $command.RowsAffected = 0 }
        return $command
    }
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Rows = @()
$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:FailRepositoryDelete = $false
$script:LastRepositoryConnection = $null

function Invoke-JatSqliteTransaction {
    [CmdletBinding()]
    param([string]$DataSource,[scriptblock]$Operations)
    $connection = [JatFakeRepositoryConnection]::new()
    $connection.FailApplicationDelete = $DataSource.EndsWith('.fail', [System.StringComparison]::OrdinalIgnoreCase)
    $script:LastRepositoryConnection = $connection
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
    param(
        [string]$DataSource,
        [string]$Query,
        [hashtable]$Parameters = @{}
    )

    $script:Calls.Add([PSCustomObject]@{
        DataSource = $DataSource
        Query = $Query
        Parameters = $Parameters
    })

    if ($Query -match 'SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath') {
        return @($script:Rows)
    }
    if ($Query -match 'SELECT Id FROM Applications') {
        return @([PSCustomObject]@{ Id = 88 })
    }
    return $null
}

function Assert-JatRepositoryTest {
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
$modulePath = Join-Path $sourceRoot 'Core/ApplicationRepository.psm1'
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$queryCommand = Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
$dbPath = Join-Path ([System.IO.Path]::GetTempPath()) 'jat-repository-test.db'

try {
    $duplicateRow = [PSCustomObject]@{
        Id = 5; Company = ' Acme '; JobTitle = 'Support N2'; Location = 'Cluny'
        Reference = 'REF-1'; PublishedDate = '2026-12-01'; Source = 'LinkedIn'; HtmlFilePath = 'different.htm'
    }
    $script:Rows = @($duplicateRow)
    $candidate = [PSCustomObject]@{
        Company = 'acme'; JobTitle = 'support n2'; Location = 'Cluny'
        Reference = 'REF-1'; PublishedDate = '2026-12-01'; Source = 'linkedin'
    }
    $duplicate = & $commands['Find-JatApplicationDuplicate'] -DataSource $dbPath -QueryCommand $queryCommand -Data $candidate
    Assert-JatRepositoryTest -Name 'Exact duplicate comparison trims whitespace and ignores casing but not archive filename' -Test {
        if ($null -eq $duplicate -or $duplicate.Id -ne 5) { throw 'The exact duplicate was not detected.' }
    }

    $excluded = & $commands['Find-JatApplicationDuplicate'] -DataSource $dbPath -QueryCommand $queryCommand -Data $candidate -ExcludeId 5
    Assert-JatRepositoryTest -Name 'Duplicate lookup excludes the edited application ID' -Test {
        if ($null -ne $excluded) { throw 'The excluded row was returned as a duplicate.' }
    }

    $script:Rows = @([PSCustomObject]@{
        Id = 6; Company = ''; JobTitle = 'Technicien Support'; Location = 'Cluny'
        Reference = ''; PublishedDate = ''; Source = 'LinkedIn'; HtmlFilePath = ''
    })
    $potentialData = [PSCustomObject]@{
        Company = 'Example'; JobTitle = 'Technicien Support'; Location = 'Cluny'
        Reference = 'R-2'; PublishedDate = '2026-12-01'; Source = 'LinkedIn'
    }
    $potential = & $commands['Find-JatPotentialApplicationDuplicate'] -DataSource $dbPath -QueryCommand $queryCommand -Data $potentialData
    Assert-JatRepositoryTest -Name 'Potential duplicate is flagged when identifying fields are incomplete' -Test {
        if ($null -eq $potential -or $potential.Id -ne 6) { throw 'The incomplete candidate was not returned.' }
    }

    $script:Rows = @([PSCustomObject]@{
        Id = 7; Company = 'Company A'; JobTitle = 'Technicien Support'; Location = 'Cluny'
        Reference = 'R-1'; PublishedDate = '2026-12-01'; Source = 'LinkedIn'; HtmlFilePath = ''
    })
    $completeData = [PSCustomObject]@{
        Company = 'Company B'; JobTitle = 'Technicien Support'; Location = 'Macon'
        Reference = 'R-2'; PublishedDate = '2026-12-02'; Source = 'LinkedIn'
    }
    $notPotential = & $commands['Find-JatPotentialApplicationDuplicate'] -DataSource $dbPath -QueryCommand $queryCommand -Data $completeData
    Assert-JatRepositoryTest -Name 'Fully identified records with differing details are not treated as potential duplicates' -Test {
        if ($null -ne $notPotential) { throw 'A fully populated distinct record was incorrectly flagged.' }
    }

    $newData = [PSCustomObject]@{
        Company = 'O''Brien'; JobTitle = 'Admin systèmes'; Location = 'Cluny'; Reference = 'R-88'
        PublishedDate = '2026-12-02'; CandidateDate = '2026-12-06'; Source = 'Company website'
        Status = 'To review'; RefusalBy = ''; ImportMethod = 'URL'; HtmlFilePath = 'capture.htm'
        ApplyUrl = 'https://example.test/apply'; LinkedInUrl = ''; Republished = $false; Clic_postuler = $true
    }
    $null = & $commands['Add-JatApplication'] -DataSource $dbPath -QueryCommand $queryCommand -Data $newData -HasLegacyApplicationDate $false
    $nonLegacyInsert = @($script:Calls | Where-Object { $_.Query -match 'INSERT INTO Applications' })[-1]
    Assert-JatRepositoryTest -Name 'New application insert omits the legacy ApplicationDate column when unavailable' -Test {
        if ($nonLegacyInsert.Query -match 'ApplicationDate') { throw 'A non-existent legacy column was included in the insert.' }
        if ($nonLegacyInsert.Parameters.company -ne "O'Brien" -or $nonLegacyInsert.Parameters.clicPostuler -ne 1) {
            throw 'Insert parameters were not normalized or preserved.'
        }
    }

    $null = & $commands['Add-JatApplication'] -DataSource $dbPath -QueryCommand $queryCommand -Data $newData -HasLegacyApplicationDate $true
    $legacyInsert = @($script:Calls | Where-Object { $_.Query -match 'INSERT INTO Applications' })[-1]
    Assert-JatRepositoryTest -Name 'Legacy application insert preserves ApplicationDate compatibility' -Test {
        if ($legacyInsert.Query -notmatch 'ApplicationDate' -or $legacyInsert.Parameters.appDate -ne '2026-12-06') {
            throw 'The legacy ApplicationDate compatibility path failed.'
        }
    }

    $null = & $commands['Update-JatExistingApplication'] -DataSource $dbPath -QueryCommand $queryCommand -ApplicationId 88 -Data $newData
    $enrichmentUpdate = @($script:Calls | Where-Object { $_.Query -match 'UPDATE Applications' })[-1]
    Assert-JatRepositoryTest -Name 'Enrichment update fills only missing fields and preserves existing values' -Test {
        if ($enrichmentUpdate.Query -notmatch 'ELSE Company' -or $enrichmentUpdate.Query -notmatch 'ELSE ApplyUrl') {
            throw 'The enrichment-only update no longer protects existing values.'
        }
        if ($enrichmentUpdate.Parameters.id -ne 88) { throw 'The target application ID was not forwarded.' }
    }

    $null = & $commands['Update-JatApplicationStatus'] -DataSource $dbPath -QueryCommand $queryCommand -Id 88 -Status 'Interview' -RefusalBy ''
    $statusUpdate = @($script:Calls | Where-Object { $_.Query -match 'SET Status = @status' })[-1]
    Assert-JatRepositoryTest -Name 'Status update writes status and refusal metadata with parameters' -Test {
        if ($statusUpdate.Parameters.status -ne 'Interview' -or $statusUpdate.Parameters.id -ne 88) {
            throw 'Status update parameters are incorrect.'
        }
    }

    $null = & $commands['Update-JatApplicationFields'] -DataSource $dbPath -QueryCommand $queryCommand -Id 88 -Data $newData -HasLegacyApplicationDate $false
    $currentFieldsUpdate = @($script:Calls | Where-Object { $_.Query -match 'UPDATE Applications' })[-1]
    Assert-JatRepositoryTest -Name 'Editable fields update omits legacy date column for current databases' -Test {
        if ($currentFieldsUpdate.Query -match 'ApplicationDate') { throw 'Current database update referenced ApplicationDate.' }
    }

    $null = & $commands['Update-JatApplicationFields'] -DataSource $dbPath -QueryCommand $queryCommand -Id 88 -Data $newData -HasLegacyApplicationDate $true
    $legacyFieldsUpdate = @($script:Calls | Where-Object { $_.Query -match 'UPDATE Applications' })[-1]
    Assert-JatRepositoryTest -Name 'Editable fields update maintains legacy date column when present' -Test {
        if ($legacyFieldsUpdate.Query -notmatch 'ApplicationDate = @candidateDate') {
            throw 'The legacy date column was not synchronized.'
        }
    }

    $transactionCommand = (Get-Command -Name 'Invoke-JatSqliteTransaction' -CommandType Function -ErrorAction Stop).ScriptBlock
    $deletion = & $commands['Remove-JatApplication'] -DataSource $dbPath -TransactionExecutor $transactionCommand -ApplicationId 88
    Assert-JatRepositoryTest -Name 'Application deletion removes linked evidence atomically and preserves archives' -Test {
        if (-not $deletion.Success -or -not $deletion.ArchivesPreserved -or $deletion.ApplicationId -ne 88) {
            throw 'The deletion result did not preserve the archive contract.'
        }
        if (-not $script:LastRepositoryConnection.Transaction.Committed -or $script:LastRepositoryConnection.Transaction.RolledBack) {
            throw 'The deletion transaction was not committed.'
        }
        if ($script:LastRepositoryConnection.Commands.Count -ne 2) { throw 'Expected two database deletes.' }
        if ($script:LastRepositoryConnection.Commands[0].CommandText -notmatch 'DELETE FROM AnnouncementLinks' -or
            $script:LastRepositoryConnection.Commands[1].CommandText -notmatch 'DELETE FROM Applications') {
            throw 'The deletion order or targets changed.'
        }
    }

    $script:FailRepositoryDelete = $true
    $deleteFailureCaught = $false
    try {
        $null = & $commands['Remove-JatApplication'] -DataSource ($dbPath + '.fail') -TransactionExecutor $transactionCommand -ApplicationId 88
    } catch {
        $deleteFailureCaught = $_.Exception.Message -match 'was not deleted'
    }
    Assert-JatRepositoryTest -Name 'Application deletion rolls back when the application row is not deleted' -Test {
        if (-not $deleteFailureCaught -or -not $script:LastRepositoryConnection.Transaction.RolledBack -or $script:LastRepositoryConnection.Transaction.Committed) {
            throw 'The failed deletion was not rolled back.'
        }
    }
    $script:FailRepositoryDelete = $false

    $rows = & $commands['Get-JatApplicationRows'] -DataSource $dbPath -QueryCommand $queryCommand
    Assert-JatRepositoryTest -Name 'Application list query retains linked secondary-source evidence and date ordering' -Test {
        $listQuery = @($script:Calls | Where-Object { $_.Query -match 'SourceSecondary' })[-1]
        if ($listQuery.Query -notmatch 'SecondaryHtmlFilePath' -or $listQuery.Query -notmatch 'ORDER BY date\(a.CandidateDate\) DESC') {
            throw 'The list query lost secondary-source evidence or candidate-date ordering.'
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
