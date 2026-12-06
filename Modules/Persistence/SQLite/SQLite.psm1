Set-StrictMode -Version Latest

$script:SqliteQueryExecutor = $null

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

    $registerCommand = $Context['OnDatabaseReady']
    if ($registerCommand -isnot [scriptblock]) {
        throw 'Persistence.SQLite requires the OnDatabaseReady Engine callback.'
    }

    $script:SqliteQueryExecutor = $sqliteExecutor
    $queryCommand = Get-Command -Name 'Invoke-JatSqliteQuery' -CommandType Function -ErrorAction Stop
    & $registerCommand -QueryCommand $queryCommand

    return [PSCustomObject]@{
        ServiceId = 'Persistence.SQLite'
        Status = 'Started'
        QueryCommand = $queryCommand.Name
    }
}

function Stop-JatService {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Context = @{}
    )

    $script:SqliteQueryExecutor = $null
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
    'Start-JatService',
    'Stop-JatService'
)
