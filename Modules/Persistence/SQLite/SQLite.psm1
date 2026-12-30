Set-StrictMode -Version Latest

if ($null -eq $script:JatSQLiteTransactions) {
    $script:JatSQLiteTransactions = @{}
}

function Assert-JatSQLiteDatabasePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DatabasePath)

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
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )

    $resolvedPath = Assert-JatSQLiteDatabasePath -DatabasePath $DatabasePath
    if ([string]::IsNullOrWhiteSpace($Query)) {
        throw 'A non-empty SQLite query must be supplied.'
    }
    $sqliteCommand = Get-Command -Name 'Invoke-SqliteQuery' -CommandType Function, Cmdlet -ErrorAction SilentlyContinue
    if ($null -eq $sqliteCommand) {
        throw 'PSSQLite is not loaded. Import the PSSQLite module before calling Invoke-JatSQLiteQuery.'
    }

    $queryWithForeignKeys = 'PRAGMA foreign_keys = ON;' + [Environment]::NewLine + $Query
    if ($Parameters.Count -gt 0) {
        return Invoke-SqliteQuery -DataSource $resolvedPath -Query $queryWithForeignKeys -SqlParameters $Parameters -ErrorAction Stop
    }else {
        return Invoke-SqliteQuery -DataSource $resolvedPath -Query $queryWithForeignKeys -ErrorAction Stop
    }
}

function New-JatSQLiteTransactionCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Connection,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{},
        [Parameter()][object]$Transaction
    )

    if ([string]::IsNullOrWhiteSpace($Query)) {
        throw 'A non-empty SQLite query must be supplied.'
    }
    $command = $Connection.CreateCommand()
    try {
        $command.CommandText = $Query
        if ($null -ne $Transaction) {
            $command.Transaction = $Transaction
        }
        foreach ($key in $Parameters.Keys) {
            $parameterName = [string]$key
            if ($parameterName -notmatch '^[@:$]') {
                $parameterName = "@$parameterName"
            }
            $value = $Parameters[$key]
            if ($null -eq $value) {
                $value = [DBNull]::Value
            }
            [void]$command.Parameters.AddWithValue($parameterName, $value)
        }
        return $command
    }
    catch {
        if ($null -ne $command) {
            try { $command.Dispose() } catch {}
        }
        throw
    }
}

function Get-JatSQLiteTransactionRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Context)

    $idProperty = $Context.PSObject.Properties['Id']
    if ($null -eq $idProperty -or [string]::IsNullOrWhiteSpace([string]$Context.Id)) {
        throw 'The supplied SQLite transaction context is invalid.'
    }
    $id = [string]$Context.Id
    if (-not $script:JatSQLiteTransactions.ContainsKey($id)) {
        throw "SQLite transaction context is no longer active (state: $($Context.State))."
    }
    $record = $script:JatSQLiteTransactions[$id]
    if ($record.State -ne 'Active' -or [string]$Context.State -ne 'Active') {
        throw "SQLite transaction is not active (state: $($Context.State))."
    }
    return $record
}

function Close-JatSQLiteTransactionResources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][object]$Record
    )
    if ($null -ne $Record.Transaction) {
        try { $Record.Transaction.Dispose() } catch {}
    }
    if ($null -ne $Record.Connection) {
        try { $Record.Connection.Dispose() } catch {}
    }
    [void]$script:JatSQLiteTransactions.Remove($Id)
}

function Stop-JatSQLiteTransactionAfterError {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Context)

    $id = [string]$Context.Id
    if (-not $script:JatSQLiteTransactions.ContainsKey($id)) {
        return
    }
    $record = $script:JatSQLiteTransactions[$id]
    try {
        if ($record.State -eq 'Active') {
            $record.Transaction.Rollback()
        }
    }
    catch {
        # Preserve the original query/command exception.
    }
    finally {
        $record.State = 'RolledBack'
        $Context.State = 'RolledBack'
        Close-JatSQLiteTransactionResources -Id $id -Record $record
    }
}

function Start-JatSQLiteTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DatabasePath)

    $resolvedPath = Assert-JatSQLiteDatabasePath -DatabasePath $DatabasePath
    $connectionFactory = Get-Command -Name 'New-SQLiteConnection' -CommandType Function, Cmdlet -ErrorAction SilentlyContinue
    if ($null -eq $connectionFactory) {
        throw 'PSSQLite is not loaded. Import the PSSQLite module before starting a SQLite transaction.'
    }

    $connection = $null
    $transaction = $null
    try {
        $connection = New-SQLiteConnection -DataSource $resolvedPath -ErrorAction Stop
        if ($null -eq $connection) {
            throw 'PSSQLite did not return a SQLite connection.'
        }
        $pragmaCommand = New-JatSQLiteTransactionCommand -Connection $connection -Query 'PRAGMA foreign_keys = ON;'
        try {
            [void]$pragmaCommand.ExecuteNonQuery()
        }
        finally {
            $pragmaCommand.Dispose()
        }
        $transaction = $connection.BeginTransaction()
        if ($null -eq $transaction) {
            throw 'SQLite did not return a transaction.'
        }

        $id = [guid]::NewGuid().ToString('N')
        $context = [PSCustomObject]@{
            Id = $id
            DatabasePath = $resolvedPath
            State = 'Active'
        }
        $script:JatSQLiteTransactions[$id] = @{
            Connection = $connection
            Transaction = $transaction
            State = 'Active'
        }
        $connection = $null
        $transaction = $null
        return $context
    }
    catch {
        if ($null -ne $transaction) {
            try { $transaction.Dispose() } catch {}
        }
        if ($null -ne $connection) {
            try { $connection.Dispose() } catch {}
        }
        throw
    }
}

function Invoke-JatSQLiteTransactionQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Context,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )

    $record = Get-JatSQLiteTransactionRecord -Context $Context
    $command = $null
    $reader = $null
    try {
        $command = New-JatSQLiteTransactionCommand -Connection $record.Connection -Transaction $record.Transaction -Query $Query -Parameters $Parameters
        $reader = $command.ExecuteReader()
        $rows = [System.Collections.Generic.List[object]]::new()
        while ($reader.Read()) {
            $row = [ordered]@{}
            for ($index = 0; $index -lt $reader.FieldCount; $index++) {
                $name = $reader.GetName($index)
                if ($reader.IsDBNull($index)) {
                    $row[$name] = $null
                }else {
                    $row[$name] = $reader.GetValue($index)
                }
            }
            $rows.Add([PSCustomObject]$row)
        }
        foreach ($row in $rows) {
            Write-Output $row
        }
    }
    catch {
        Stop-JatSQLiteTransactionAfterError -Context $Context
        throw
    }
    finally {
        if ($null -ne $reader) {
            try { $reader.Dispose() } catch {}
        }
        if ($null -ne $command) {
            try { $command.Dispose() } catch {}
        }
    }
}

function Invoke-JatSQLiteTransactionNonQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Context,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )

    $record = Get-JatSQLiteTransactionRecord -Context $Context
    $command = $null
    try {
        $command = New-JatSQLiteTransactionCommand -Connection $record.Connection -Transaction $record.Transaction -Query $Query -Parameters $Parameters
        return [int]$command.ExecuteNonQuery()
    }
    catch {
        Stop-JatSQLiteTransactionAfterError -Context $Context
        throw
    }
    finally {
        if ($null -ne $command) {
            try { $command.Dispose() } catch {}
        }
    }
}

function Complete-JatSQLiteTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Context)

    $record = Get-JatSQLiteTransactionRecord -Context $Context
    $id = [string]$Context.Id
    try {
        $record.Transaction.Commit()
        $record.State = 'Committed'
        $Context.State = 'Committed'
    }
    catch {
        $record.State = 'Failed'
        $Context.State = 'Failed'
        try { $record.Transaction.Rollback() } catch {}
        throw
    }
    finally {
        Close-JatSQLiteTransactionResources -Id $id -Record $record
    }
}

function Undo-JatSQLiteTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Context)

    $record = Get-JatSQLiteTransactionRecord -Context $Context
    $id = [string]$Context.Id
    try {
        $record.Transaction.Rollback()
        $record.State = 'RolledBack'
        $Context.State = 'RolledBack'
    }
    catch {
        $record.State = 'Failed'
        $Context.State = 'Failed'
        throw
    }
    finally {
        Close-JatSQLiteTransactionResources -Id $id -Record $record
    }
}

Export-ModuleMember -Function @(
    'Assert-JatSQLiteDatabasePath',
    'Invoke-JatSQLiteQuery',
    'Start-JatSQLiteTransaction',
    'Invoke-JatSQLiteTransactionQuery',
    'Invoke-JatSQLiteTransactionNonQuery',
    'Complete-JatSQLiteTransaction',
    'Undo-JatSQLiteTransaction'
)
