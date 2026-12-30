[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$DatabasePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $sourceRoot 'Modules/Persistence/SQLite/SQLite.psm1'

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "SQLite module not found: $modulePath"
}

$resolvedDatabasePath = [System.IO.Path]::GetFullPath($DatabasePath)
if ([System.IO.Path]::GetFileName($resolvedDatabasePath) -ine 'candidatures_test.db') {
    throw 'Safety check failed: DatabasePath must identify candidatures_test.db.'
}
if (-not (Test-Path -LiteralPath $resolvedDatabasePath -PathType Leaf)) {
    throw "The explicitly supplied TEST database does not exist: $resolvedDatabasePath"
}

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
$module = $null
$activeContext = $null

function Assert-JatSQLiteTransactionProvider {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        $script:failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

try {
    Import-Module PSSQLite -ErrorAction Stop
    $module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
    $commands = $module.ExportedCommands
    $start = $commands['Start-JatSQLiteTransaction']
    $query = $commands['Invoke-JatSQLiteTransactionQuery']
    $complete = $commands['Complete-JatSQLiteTransaction']
    $undo = $commands['Undo-JatSQLiteTransaction']

    Assert-JatSQLiteTransactionProvider -Name 'Real PSSQLite opens an explicit transaction on the supplied TEST database' -Test {
        $script:activeContext = & $start -DatabasePath $resolvedDatabasePath
        if ($script:activeContext.State -ne 'Active') {
            throw "Unexpected transaction state: $($script:activeContext.State)"
        }
    }

    Assert-JatSQLiteTransactionProvider -Name 'A parameterized SELECT executes through the real SQLite transaction and foreign keys are enabled' -Test {
        if ($null -eq $script:activeContext -or $script:activeContext.State -ne 'Active') {
            throw 'No active transaction context is available.'
        }
        $rows = @(& $query -Context $script:activeContext -Query 'SELECT @ProbeValue AS ProbeValue, sqlite_version() AS SQLiteVersion, (SELECT foreign_keys FROM pragma_foreign_keys) AS ForeignKeys;' -Parameters @{ ProbeValue = 'JAT-TRANSACTION-READONLY-CHECK' })
        if ($rows.Count -ne 1) {
            throw "Expected one row, received $($rows.Count)."
        }
        if ([string]$rows[0].ProbeValue -ne 'JAT-TRANSACTION-READONLY-CHECK') {
            throw 'The parameterized value did not round-trip.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$rows[0].SQLiteVersion)) {
            throw 'SQLite version was not returned.'
        }
        if ([int]$rows[0].ForeignKeys -ne 1) {
            throw 'Foreign-key enforcement is not enabled on the transaction connection.'
        }
        Write-Host "[INFO] SQLite version: $($rows[0].SQLiteVersion)"
    }

    Assert-JatSQLiteTransactionProvider -Name 'COMMIT succeeds on the real provider after read-only work' -Test {
        & $complete -Context $script:activeContext
        if ($script:activeContext.State -ne 'Committed') {
            throw "COMMIT left unexpected state: $($script:activeContext.State)"
        }
        $script:activeContext = $null
    }

    Assert-JatSQLiteTransactionProvider -Name 'A second real transaction can execute a read-only SELECT and ROLLBACK' -Test {
        $context = & $start -DatabasePath $resolvedDatabasePath
        try {
            $rows = @(& $query -Context $context -Query 'SELECT @ProbeValue AS ProbeValue;' -Parameters @{ ProbeValue = 'JAT-ROLLBACK-READONLY-CHECK' })
            if ($rows.Count -ne 1 -or [string]$rows[0].ProbeValue -ne 'JAT-ROLLBACK-READONLY-CHECK') {
                throw 'The read-only SELECT did not return the expected value.'
            }
            & $undo -Context $context
            if ($context.State -ne 'RolledBack') {
                throw "ROLLBACK left unexpected state: $($context.State)"
            }
        }
        catch {
            if ($context.State -eq 'Active') {
                try { & $undo -Context $context } catch {}
            }
            throw
        }
    }

    Assert-JatSQLiteTransactionProvider -Name 'A SQL error automatically rolls back the real transaction and invalidates its context' -Test {
        $errorContext = & $start -DatabasePath $resolvedDatabasePath
        $expectedFailure = $false
        try {
            $null = @(& $query -Context $errorContext -Query 'SELECT * FROM JAT_TABLE_THAT_DOES_NOT_EXIST;')
        }
        catch {
            $expectedFailure = $true
            Write-Host "[INFO] Expected SQL error: $($_.Exception.Message)"
        }
        if (-not $expectedFailure) {
            throw 'The deliberately invalid SELECT unexpectedly succeeded.'
        }
        if ($errorContext.State -ne 'RolledBack') {
            throw "SQL failure did not automatically roll back the transaction (state: $($errorContext.State))."
        }

        $contextRejected = $false
        try {
            $null = @(& $query -Context $errorContext -Query 'SELECT 1 AS MustNotRun;')
        }
        catch {
            $contextRejected = $true
        }
        if (-not $contextRejected) {
            throw 'The failed transaction context was unexpectedly reusable.'
        }
    }

    Assert-JatSQLiteTransactionProvider -Name 'A fresh real transaction can open and complete after automatic rollback cleanup' -Test {
        $recoveryContext = & $start -DatabasePath $resolvedDatabasePath
        try {
            $rows = @(& $query -Context $recoveryContext -Query 'SELECT 1 AS RecoveryProbe;')
            if ($rows.Count -ne 1 -or [int]$rows[0].RecoveryProbe -ne 1) {
                throw 'A fresh transaction could not execute its read-only recovery query.'
            }
            & $complete -Context $recoveryContext
            if ($recoveryContext.State -ne 'Committed') {
                throw "Recovery transaction did not commit (state: $($recoveryContext.State))."
            }
        }
        catch {
            if ($recoveryContext.State -eq 'Active') {
                try { & $undo -Context $recoveryContext } catch {}
            }
            throw
        }
    }
}
finally {
    if ($null -ne $activeContext -and $activeContext.State -eq 'Active' -and $null -ne $module) {
        try { & $module.ExportedCommands['Undo-JatSQLiteTransaction'] -Context $activeContext } catch {}
    }
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure }
}
if ($failed -gt 0) {
    exit 1
}
exit 0
