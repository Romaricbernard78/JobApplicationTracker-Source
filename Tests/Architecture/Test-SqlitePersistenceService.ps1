[CmdletBinding()]
param()

class JatTestSqliteTransaction {
    [bool]$Committed = $false
    [bool]$RolledBack = $false
    [bool]$Disposed = $false
    [void] Commit() { $this.Committed = $true }
    [void] Rollback() { $this.RolledBack = $true }
    [void] Dispose() { $this.Disposed = $true }
}

class JatTestSqliteConnection {
    [JatTestSqliteTransaction]$Transaction
    [bool]$Closed = $false
    [bool]$Disposed = $false
    JatTestSqliteConnection() { $this.Transaction = [JatTestSqliteTransaction]::new() }
    [JatTestSqliteTransaction] BeginTransaction() { return $this.Transaction }
    [void] Close() { $this.Closed = $true }
    [void] Dispose() { $this.Disposed = $true }
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:RegisteredQueryCommand = $null
$script:RegisteredInitializeCommand = $null
$script:RegisteredTransactionCommand = $null
$script:FakeConnection = $null
$script:FactoryDataSource = ''
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function New-SQLiteConnection {
    [CmdletBinding()]
    param([string]$DataSource)
    $script:FactoryDataSource = $DataSource
    return $script:FakeConnection
}

function Invoke-SqliteQuery {
    [CmdletBinding()]
    param(
        [string]$DataSource,
        [string]$Query,
        [hashtable]$SqlParameters = @{}
    )

    $script:Calls.Add([PSCustomObject]@{
        DataSource = $DataSource
        Query = $Query
        Parameters = $SqlParameters
    })
    if ($Query -match 'THROW_TEST_ERROR') {
        throw 'Simulated SQLite failure.'
    }
    if ($Query.Contains('PRAGMA table_info(Applications)')) {
        return @(
            [PSCustomObject]@{ name = 'ApplicationDate' },
            [PSCustomObject]@{ name = 'Url' }
        )
    }
    if ($Query.Contains('SELECT Id, Url, Source FROM Applications')) {
        return @([PSCustomObject]@{ Id = 7; Url = 'https://linkedin.com/jobs/view/123'; Source = '' })
    }
    return [PSCustomObject]@{ Executed = $true }
}

function Assert-JatSqliteServiceTest {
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
$modulePath = Join-Path $sourceRoot 'Modules/Persistence/SQLite/SQLite.psm1'
$module = $null

try {
    $module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
    $start = $module.ExportedCommands['Start-JatService']
    $stop = $module.ExportedCommands['Stop-JatService']
    $registeredQueryCommandReference = [ref]$script:RegisteredQueryCommand
    $registeredInitializeCommandReference = [ref]$script:RegisteredInitializeCommand
    $registeredTransactionCommandReference = [ref]$script:RegisteredTransactionCommand
    $registeredCallback = {
        param($QueryCommand, $InitializeCommand, $TransactionCommand)
        $registeredQueryCommandReference.Value = $QueryCommand
        $registeredInitializeCommandReference.Value = $InitializeCommand
        $registeredTransactionCommandReference.Value = $TransactionCommand
    }.GetNewClosure()

    $sqliteExecutor = Get-Command -Name 'Invoke-SqliteQuery' -CommandType Function -ErrorAction Stop
    $connectionFactory = Get-Command -Name 'New-SQLiteConnection' -CommandType Function -ErrorAction Stop
    $startResult = & $start -Context @{
        SqliteQueryExecutor = $sqliteExecutor
        SqliteConnectionFactory = $connectionFactory
        OnDatabaseReady = $registeredCallback
    }

    Assert-JatSqliteServiceTest -Name 'Service starts and registers its query command with Engine' -Test {
        if ($startResult.Status -ne 'Started' -or $null -eq $script:RegisteredQueryCommand) {
            throw 'The service did not register a usable query command.'
        }
        if ($script:RegisteredQueryCommand.Name -ne 'Invoke-JatSqliteQuery') {
            throw 'The registered query command has an unexpected name.'
        }
        if ($script:RegisteredInitializeCommand.Name -ne 'Initialize-JatDatabase') {
            throw 'The database initialization command was not registered.'
        }
        if ($script:RegisteredTransactionCommand.Name -ne 'Invoke-JatSqliteTransaction') {
            throw 'The transaction command was not registered.'
        }
    }

    $databasePath = Join-Path ([System.IO.Path]::GetTempPath()) ('jat-persistence-' + [Guid]::NewGuid().ToString('N') + '.db')
    $script:FakeConnection = [JatTestSqliteConnection]::new()
    $successTransactionResult = & $script:RegisteredTransactionCommand -DataSource $databasePath -Operations {
        param($Connection, $Transaction)
        if ($null -eq $Connection -or $null -eq $Transaction) { throw 'Transaction context was not provided.' }
        return 'transaction-success'
    }
    Assert-JatSqliteServiceTest -Name 'Transaction service commits and disposes a successful transaction' -Test {
        if ($successTransactionResult -ne 'transaction-success') { throw 'The transaction result was not returned.' }
        if (-not $script:FakeConnection.Transaction.Committed -or $script:FakeConnection.Transaction.RolledBack) {
            throw 'The transaction was not committed exactly as expected.'
        }
        if (-not $script:FakeConnection.Transaction.Disposed -or -not $script:FakeConnection.Closed -or -not $script:FakeConnection.Disposed) {
            throw 'Transaction or connection resources were not disposed.'
        }
        if ($script:FactoryDataSource -ne $databasePath) { throw 'The transaction used the wrong database path.' }
    }

    $script:FakeConnection = [JatTestSqliteConnection]::new()
    $transactionFailureCaught = $false
    try {
        $null = & $script:RegisteredTransactionCommand -DataSource $databasePath -Operations {
            param($Connection, $Transaction)
            throw 'Simulated transaction failure.'
        }
    } catch {
        $transactionFailureCaught = $_.Exception.Message -match 'Simulated transaction failure'
    }
    Assert-JatSqliteServiceTest -Name 'Transaction service rolls back on failure and still disposes resources' -Test {
        if (-not $transactionFailureCaught) { throw 'The transaction error was not propagated.' }
        if (-not $script:FakeConnection.Transaction.RolledBack -or $script:FakeConnection.Transaction.Committed) {
            throw 'The failed transaction was not rolled back.'
        }
        if (-not $script:FakeConnection.Transaction.Disposed -or -not $script:FakeConnection.Closed -or -not $script:FakeConnection.Disposed) {
            throw 'Failed transaction resources were not disposed.'
        }
    }

    $fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('jat-init-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fixtureRoot -Force | Out-Null
    $schemaPath = Join-Path $fixtureRoot 'schema.json'
    $sourcesPath = Join-Path $fixtureRoot 'Sources.json'
    @{
        Version = 1
        Database = @{
            Pragmas = @('PRAGMA foreign_keys = ON;')
            Tables = @(@{ Name = 'Applications'; CreateSql = 'CREATE TABLE IF NOT EXISTS Applications (Id INTEGER PRIMARY KEY);' })
            Indexes = @(@{ Name = 'IX_Test'; CreateSql = 'CREATE INDEX IF NOT EXISTS IX_Test ON Applications(Id);' })
        }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $schemaPath -Encoding UTF8
    @{
        Version = 1
        Sources = @(@{ Name = 'LinkedIn'; FolderName = 'linkedin'; Category = 'JobBoard' })
        Domains = @(@{ Source = 'LinkedIn'; Domain = 'linkedin.com' })
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $sourcesPath -Encoding UTF8

    $resolvedSourceUrls = [System.Collections.Generic.List[string]]::new()
    $resolveSource = {
        param([string]$Url)
        $resolvedSourceUrls.Add($Url)
        return 'LinkedIn'
    }.GetNewClosure()
    $initialization = & $script:RegisteredInitializeCommand -DataSource $databasePath -SchemaPath $schemaPath -SourcesPath $sourcesPath -ResolveSourceFromUrl $resolveSource

    Assert-JatSqliteServiceTest -Name 'Database schema, source registry and legacy migrations are owned by the service' -Test {
        if (-not $initialization.Success -or -not $initialization.HasLegacyApplicationDate) {
            throw 'The service did not report the expected legacy schema migration.'
        }
        if ($resolvedSourceUrls.Count -ne 1 -or $resolvedSourceUrls[0] -ne 'https://linkedin.com/jobs/view/123') {
            throw 'The legacy URL source resolver callback was not invoked.'
        }
        $queries = @($script:Calls | ForEach-Object { [string]$_.Query })
        if (-not ($queries | Where-Object { $_ -match 'CREATE TABLE IF NOT EXISTS Applications' })) {
            throw 'The configured table definition was not applied.'
        }
        if (-not ($queries | Where-Object { $_ -match 'INSERT OR IGNORE INTO Sources' })) {
            throw 'The central source registry was not seeded.'
        }
        if (-not ($queries | Where-Object { $_ -match 'ALTER TABLE Applications ADD COLUMN CandidateDate' })) {
            throw 'The CandidateDate migration was not applied.'
        }
        if (-not ($queries | Where-Object { $_ -match 'UPDATE Applications SET Source = @source' })) {
            throw 'Legacy source migration did not persist its resolved source.'
        }
        if (-not ($queries | Where-Object { $_ -match 'INSERT OR IGNORE INTO SiteExtractionRules' })) {
            throw 'The default Indeed extraction rule was not seeded.'
        }
    }
    Remove-Item -LiteralPath $fixtureRoot -Recurse -Force

    $parameters = @{ ApplicationId = 42; Company = "O'Brien" }
    $queryCallStart = $script:Calls.Count
    $null = & $script:RegisteredQueryCommand -DataSource $databasePath -Query 'SELECT @ApplicationId, @Company;' -Parameters $parameters

    Assert-JatSqliteServiceTest -Name 'Parameterized query is delegated with foreign keys enabled' -Test {
        if ($script:Calls.Count -ne ($queryCallStart + 1)) { throw 'Expected exactly one additional SQLite call.' }
        $call = $script:Calls[$queryCallStart]
        if ($call.DataSource -ne $databasePath) { throw 'The active database path was not forwarded.' }
        if ($call.Query -notmatch '^PRAGMA foreign_keys = ON;') { throw 'Foreign-key enforcement was not prepended.' }
        if ($call.Query -notmatch 'SELECT @ApplicationId, @Company;') { throw 'The SQL query was altered.' }
        if ($call.Parameters.Company -ne "O'Brien" -or $call.Parameters.ApplicationId -ne 42) {
            throw 'Parameterized values were not preserved.'
        }
    }

    $alternateDatabasePath = Join-Path ([System.IO.Path]::GetTempPath()) ('jat-persistence-test-' + [Guid]::NewGuid().ToString('N') + '.db')
    $null = & $script:RegisteredQueryCommand -DataSource $alternateDatabasePath -Query 'SELECT 1;'
    Assert-JatSqliteServiceTest -Name 'The active TEST/PRODUCTION database path is supplied per query' -Test {
        if ($script:Calls.Count -ne ($queryCallStart + 2)) { throw 'The second SQLite call was not recorded.' }
        if ($script:Calls[$queryCallStart + 1].DataSource -ne $alternateDatabasePath) {
            throw 'The service retained a stale database path after an environment switch.'
        }
        if ($script:Calls[$queryCallStart + 1].Parameters.Count -ne 0) {
            throw 'The parameterless query path failed.'
        }
    }

    Assert-JatSqliteServiceTest -Name 'SQLite execution errors propagate to the caller' -Test {
        $thrown = $false
        try {
            $null = & $script:RegisteredQueryCommand -DataSource $databasePath -Query 'THROW_TEST_ERROR'
        } catch {
            $thrown = $_.Exception.Message -match 'Simulated SQLite failure'
        }
        if (-not $thrown) { throw 'The SQLite error was swallowed or changed.' }
    }

    $stopResult = & $stop -Context @{
        OnDatabaseStopped = {
            $registeredQueryCommandReference.Value = $null
            $registeredInitializeCommandReference.Value = $null
            $registeredTransactionCommandReference.Value = $null
        }.GetNewClosure()
    }
    Assert-JatSqliteServiceTest -Name 'Service shutdown unregisters its persistence commands' -Test {
        if ($stopResult.Status -ne 'Stopped') { throw 'The service did not stop cleanly.' }
        if ($null -ne $script:RegisteredQueryCommand -or $null -ne $script:RegisteredInitializeCommand -or $null -ne $script:RegisteredTransactionCommand) {
            throw 'A persistence command remained registered after shutdown.'
        }
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
