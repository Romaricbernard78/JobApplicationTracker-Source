Set-StrictMode -Version Latest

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
    $sqliteCommand = Get-Command -Name 'Invoke-SqliteQuery' -ErrorAction Stop

    if ($Parameters.Count -gt 0) {
        return & $sqliteCommand -DataSource $DataSource -Query $queryWithForeignKeys -SqlParameters $Parameters -ErrorAction Stop
    }

    return & $sqliteCommand -DataSource $DataSource -Query $queryWithForeignKeys -ErrorAction Stop
}

function Start-JatService {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Context = @{}
    )

    $null = Get-Command -Name 'Invoke-SqliteQuery' -ErrorAction Stop
    $registerCommand = $Context['OnDatabaseReady']
    if ($registerCommand -isnot [scriptblock]) {
        throw 'Persistence.SQLite requires the OnDatabaseReady Engine callback.'
    }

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
