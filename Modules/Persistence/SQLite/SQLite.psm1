Set-StrictMode -Version Latest

$script:SqliteQueryExecutor = $null
$script:SqliteConnectionFactory = $null

function Invoke-JatSqliteQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$DataSource,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Query,

        [Parameter()]
        [hashtable]$Parameters = @{}
    )

    if ([string]::IsNullOrWhiteSpace($DataSource)) {
        throw 'A SQLite data source path is required.'
    }
    if ([string]::IsNullOrWhiteSpace($Query)) {
        throw 'A SQLite query is required.'
    }

    $queryWithForeignKeys = "PRAGMA foreign_keys = ON;`n$Query"
    if ($null -eq $script:SqliteQueryExecutor) {
        throw 'The PSSQLite query executor has not been registered with Persistence.SQLite.'
    }

    if ($Parameters.Count -gt 0) {
        return & $script:SqliteQueryExecutor -DataSource $DataSource -Query $queryWithForeignKeys -SqlParameters $Parameters -ErrorAction Stop
    }

    return & $script:SqliteQueryExecutor -DataSource $DataSource -Query $queryWithForeignKeys -ErrorAction Stop
}

function Invoke-JatSqliteTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DataSource,
        [Parameter(Mandatory)][scriptblock]$Operations
    )

    if ($null -eq $script:SqliteConnectionFactory) {
        throw 'The PSSQLite connection factory has not been registered with Persistence.SQLite.'
    }

    $connection = $null
    $transaction = $null
    try {
        $connection = & $script:SqliteConnectionFactory -DataSource $DataSource
        if ($null -eq $connection) {
            throw 'PSSQLite did not return a SQLite connection.'
        }
        $transaction = $connection.BeginTransaction()
        if ($null -eq $transaction) {
            throw 'SQLite did not create a transaction.'
        }

        $result = & $Operations -Connection $connection -Transaction $transaction
        $transaction.Commit()
        return $result
    }
    catch {
        if ($null -ne $transaction) {
            try {
                $transaction.Rollback()
            }
            catch {
                Write-Warning "SQLite rollback failed: $($_.Exception.Message)"
            }
        }
        throw
    }
    finally {
        if ($null -ne $transaction) {
            try { $transaction.Dispose() } catch { }
        }
        if ($null -ne $connection) {
            try { $connection.Close() } catch { }
            try { $connection.Dispose() } catch { }
        }
    }
}

function Initialize-JatDatabase {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DataSource,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$SchemaPath,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$SourcesPath,
        [Parameter(Mandatory)][scriptblock]$ResolveSourceFromUrl
    )

    if (-not (Test-Path -LiteralPath $SchemaPath -PathType Leaf)) {
        throw "Database schema file not found: $SchemaPath"
    }
    try {
        $schemaConfig = Get-Content -LiteralPath $SchemaPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "Unable to load database schema file: $($_.Exception.Message)"
    }
    if ($schemaConfig.Version -ne 1) {
        throw "Unsupported database schema version: $($schemaConfig.Version)"
    }
    if (-not $schemaConfig.Database -or @($schemaConfig.Database.Tables).Count -eq 0 -or @($schemaConfig.Database.Indexes).Count -eq 0) {
        throw 'Database schema is incomplete: tables or indexes are missing.'
    }

    foreach ($pragma in @($schemaConfig.Database.Pragmas)) {
        if ([string]::IsNullOrWhiteSpace([string]$pragma)) { continue }
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query ([string]$pragma)
    }
    foreach ($table in @($schemaConfig.Database.Tables)) {
        if ([string]::IsNullOrWhiteSpace([string]$table.Name) -or [string]::IsNullOrWhiteSpace([string]$table.CreateSql)) {
            throw 'Invalid table definition in schema.json.'
        }
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query ([string]$table.CreateSql)
    }

    if (-not (Test-Path -LiteralPath $SourcesPath -PathType Leaf)) {
        throw "Source registry file not found: $SourcesPath"
    }
    try {
        $sourceConfig = Get-Content -LiteralPath $SourcesPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "Unable to load source registry file: $($_.Exception.Message)"
    }
    if ($sourceConfig.Version -ne 1) {
        throw "Unsupported source registry version: $($sourceConfig.Version)"
    }
    if (@($sourceConfig.Sources).Count -eq 0 -or @($sourceConfig.Domains).Count -eq 0) {
        throw 'Source registry is incomplete: sources or domains are missing.'
    }

    foreach ($source in @($sourceConfig.Sources)) {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query @'
INSERT OR IGNORE INTO Sources
(Name, FolderName, Category, IsActive)
VALUES
(@Name, @FolderName, @Category, 1);
'@ -Parameters @{
            Name = $source.Name
            FolderName = $source.FolderName
            Category = $source.Category
        }
    }
    foreach ($sourceDomain in @($sourceConfig.Domains)) {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query @'
INSERT OR IGNORE INTO SourceDomains
(SourceId, Domain, IsActive)
SELECT Id, @Domain, 1
FROM Sources
WHERE Name = @Source COLLATE NOCASE
LIMIT 1;
'@ -Parameters @{
            Source = $sourceDomain.Source
            Domain = $sourceDomain.Domain
        }
    }

    $existingColumns = @(
        Invoke-JatSqliteQuery -DataSource $DataSource -Query 'PRAGMA table_info(Applications);' |
            ForEach-Object { [string]$_.name }
    )
    if ($existingColumns -notcontains 'Reference') {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query 'ALTER TABLE Applications ADD COLUMN Reference TEXT;'
    }
    if ($existingColumns -notcontains 'PublishedDate') {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query 'ALTER TABLE Applications ADD COLUMN PublishedDate TEXT;'
    }
    if ($existingColumns -notcontains 'CandidateDate') {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query 'ALTER TABLE Applications ADD COLUMN CandidateDate TEXT;'
    }

    $hasLegacyApplicationDate = ($existingColumns -contains 'ApplicationDate')
    if ($hasLegacyApplicationDate) {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query "UPDATE Applications SET CandidateDate = ApplicationDate WHERE CandidateDate IS NULL OR TRIM(CandidateDate) = '';"
    }
    if ($existingColumns -notcontains 'HtmlFilePath') {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query 'ALTER TABLE Applications ADD COLUMN HtmlFilePath TEXT;'
    }
    foreach ($column in @(
        @{ Name = 'ApplyUrl'; Type = 'TEXT' },
        @{ Name = 'LinkedInUrl'; Type = 'TEXT' },
        @{ Name = 'Republished'; Type = 'INTEGER NOT NULL DEFAULT 0' },
        @{ Name = 'Clic_postuler'; Type = 'INTEGER NOT NULL DEFAULT 0' }
    )) {
        if ($existingColumns -notcontains $column.Name) {
            $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query ("ALTER TABLE Applications ADD COLUMN $($column.Name) $($column.Type);")
        }
    }

    # Legacy columns are intentionally retained; initialization only adds missing columns.
    foreach ($index in @($schemaConfig.Database.Indexes)) {
        if ([string]::IsNullOrWhiteSpace([string]$index.Name) -or [string]::IsNullOrWhiteSpace([string]$index.CreateSql)) {
            throw 'Invalid index definition in schema.json.'
        }
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query ([string]$index.CreateSql)
    }

    if ($existingColumns -contains 'Url') {
        $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query "CREATE UNIQUE INDEX IF NOT EXISTS UX_Applications_Url ON Applications(Url) WHERE Url IS NOT NULL AND TRIM(Url) <> '';"
        $legacyRows = @(
            Invoke-JatSqliteQuery -DataSource $DataSource -Query "SELECT Id, Url, Source FROM Applications WHERE Url IS NOT NULL AND TRIM(Url) <> '' AND (Source IS NULL OR TRIM(Source) = '' OR Source LIKE '%.%');"
        )
        foreach ($legacyRow in $legacyRows) {
            $legacySource = & $ResolveSourceFromUrl ([string]$legacyRow.Url)
            if ($legacySource) {
                $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query 'UPDATE Applications SET Source = @source WHERE Id = @id;' -Parameters @{
                    source = $legacySource
                    id = $legacyRow.Id
                }
            }
        }
    }

    $indeedRule = @{
        domain = 'indeed.com'
        field = 'Company'
        selectorType = 'Regex'
        selector = '(?is)data-testid=["'']company-info-metadata["''][^>]*>.*?<a\b[^>]*>(?<value>.*?)</a>'
        priority = 10
        notes = 'Indeed job page: first link inside data-testid=company-info-metadata.'
    }
    $null = Invoke-JatSqliteQuery -DataSource $DataSource -Query @'
INSERT OR IGNORE INTO SiteExtractionRules
(Domain, FieldName, SelectorType, Selector, Priority, IsActive, Notes)
VALUES (@domain, @field, @selectorType, @selector, @priority, 1, @notes);
'@ -Parameters $indeedRule

    return [PSCustomObject]@{
        Success = $true
        HasLegacyApplicationDate = $hasLegacyApplicationDate
        DataSource = $DataSource
    }
}

function Start-JatService {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Context = @{}
    )

    $sqliteExecutor = $Context['SqliteQueryExecutor']
    if ($sqliteExecutor -isnot [System.Management.Automation.CommandInfo]) {
        throw 'Persistence.SQLite requires a PSSQLite Invoke-SqliteQuery command supplied by the host.'
    }
    $connectionFactory = $Context['SqliteConnectionFactory']
    if ($connectionFactory -isnot [System.Management.Automation.CommandInfo]) {
        throw 'Persistence.SQLite requires a PSSQLite New-SQLiteConnection command supplied by the host.'
    }

    $registerCommand = $Context['OnDatabaseReady']
    if ($registerCommand -isnot [scriptblock]) {
        throw 'Persistence.SQLite requires the OnDatabaseReady Engine callback.'
    }

    $script:SqliteQueryExecutor = $sqliteExecutor
    $script:SqliteConnectionFactory = $connectionFactory
    $queryCommand = Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
    $initializeCommand = Get-Command -Name 'Initialize-JatDatabase' -CommandType Function -ErrorAction Stop
    $transactionCommand = Get-Command -Name 'Invoke-JatSqliteTransaction' -CommandType Function -ErrorAction Stop
    & $registerCommand -QueryCommand $queryCommand -InitializeCommand $initializeCommand -TransactionCommand $transactionCommand

    return [PSCustomObject]@{
        ServiceId = 'Persistence.SQLite'
        Status = 'Started'
        QueryCommand = $queryCommand.Name
        InitializeCommand = $initializeCommand.Name
        TransactionCommand = $transactionCommand.Name
    }
}

function Stop-JatService {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Context = @{}
    )

    $script:SqliteQueryExecutor = $null
    $script:SqliteConnectionFactory = $null
    $unregisterCommand = $Context['OnDatabaseStopped']
    if ($unregisterCommand -is [scriptblock]) {
        & $unregisterCommand
    }

    return [PSCustomObject]@{
        ServiceId = 'Persistence.SQLite'
        Status = 'Stopped'
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatSqliteQuery',
    'Initialize-JatDatabase',
    'Invoke-JatSqliteTransaction',
    'Start-JatService',
    'Stop-JatService'
)
