Set-StrictMode -Version Latest

function Assert-JatSQLiteDatabasePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DatabasePath
    )

    if ([string]::IsNullOrWhiteSpace($DatabasePath)) {
        throw 'A SQLite database path must be supplied explicitly.'
    }

    $resolvedPath = [System.IO.Path]::GetFullPath($DatabasePath)
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "SQLite database file does not exist: $resolvedPath"
    }

    return $resolvedPath
}

function Invoke-JatSQLiteQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DatabasePath,

        [Parameter(Mandatory)]
        [string]$Query,

        [Parameter()]
        [hashtable]$Parameters = @{}
    )

    $resolvedPath = Assert-JatSQLiteDatabasePath -DatabasePath $DatabasePath

    if ([string]::IsNullOrWhiteSpace($Query)) {
        throw 'A non-empty SQLite query must be supplied.'
    }

    $sqliteCommand = Get-Command -Name 'Invoke-SqliteQuery' -CommandType Function, Cmdlet -ErrorAction SilentlyContinue
    if ($null -eq $sqliteCommand) {
        throw 'PSSQLite is not loaded. Import the PSSQLite module before calling Invoke-JatSQLiteQuery.'
    }

    # Keep the existing application's foreign-key behavior unchanged.
    $queryWithForeignKeys = "PRAGMA foreign_keys = ON;`n$Query"

    if ($Parameters.Count -gt 0) {
        return Invoke-SqliteQuery -DataSource $resolvedPath -Query $queryWithForeignKeys -SqlParameters $Parameters -ErrorAction Stop
    }else {
        return Invoke-SqliteQuery -DataSource $resolvedPath -Query $queryWithForeignKeys -ErrorAction Stop
    }
}

Export-ModuleMember -Function @(
    'Assert-JatSQLiteDatabasePath',
    'Invoke-JatSQLiteQuery'
)
