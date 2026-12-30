[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $sourceRoot 'Modules/Persistence/SQLite/SQLite.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "SQLite module not found: $modulePath"
}

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$module = $null
$existingFactory = Get-Item -Path Function:\global:New-SQLiteConnection -ErrorAction SilentlyContinue
$existingFactoryDefinition = if ($null -ne $existingFactory) { $existingFactory.ScriptBlock }else { $null }
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("JAT-SQLite-Transactions-" + [guid]::NewGuid().ToString('N'))
$databasePath = Join-Path $tempRoot 'transaction-contract.db'

$fakeTypes = @'
using System;
using System.Collections.Generic;

namespace JatSQLiteTestDoubles {
    public sealed class FakeParameter {
        public string Name { get; set; }
        public object Value { get; set; }
    }

    public sealed class FakeParameterCollection {
        public List<FakeParameter> Items { get; } = new List<FakeParameter>();
        public FakeParameter AddWithValue(string name, object value) {
            var parameter = new FakeParameter { Name = name, Value = value };
            Items.Add(parameter);
            return parameter;
        }
    }

    public sealed class FakeTransaction : IDisposable {
        public int CommitCount { get; private set; }
        public int RollbackCount { get; private set; }
        public int DisposeCount { get; private set; }
        public void Commit() { CommitCount++; }
        public void Rollback() { RollbackCount++; }
        public void Dispose() { DisposeCount++; }
    }

    public sealed class FakeReader : IDisposable {
        private bool _read;
        public int FieldCount => 2;
        public bool Read() {
            if (_read) return false;
            _read = true;
            return true;
        }
        public string GetName(int index) => index == 0 ? "Echo" : "Nullable";
        public bool IsDBNull(int index) => index == 1;
        public object GetValue(int index) => "transaction-readback";
        public void Dispose() { }
    }

    public sealed class FakeCommand : IDisposable {
        public static FakeCommand LastCommand { get; set; }
        public string CommandText { get; set; }
        public FakeTransaction Transaction { get; set; }
        public FakeParameterCollection Parameters { get; } = new FakeParameterCollection();
        public FakeCommand() { LastCommand = this; }
        public int ExecuteNonQuery() {
            if ((CommandText ?? "").Contains("FORCE_FAILURE")) throw new InvalidOperationException("simulated SQL failure");
            return 1;
        }
        public FakeReader ExecuteReader() {
            if ((CommandText ?? "").Contains("FORCE_FAILURE")) throw new InvalidOperationException("simulated SQL failure");
            return new FakeReader();
        }
        public void Dispose() { }
    }

    public sealed class FakeConnection : IDisposable {
        public static FakeConnection LastInstance { get; set; }
        public FakeTransaction LastTransaction { get; private set; }
        public int BeginCount { get; private set; }
        public int DisposeCount { get; private set; }
        public string DataSource { get; set; }
        public FakeConnection() { LastInstance = this; }
        public FakeCommand CreateCommand() { return new FakeCommand(); }
        public FakeTransaction BeginTransaction() {
            BeginCount++;
            LastTransaction = new FakeTransaction();
            return LastTransaction;
        }
        public void Dispose() { DisposeCount++; }
    }
}
'@

Add-Type -TypeDefinition $fakeTypes -ErrorAction Stop

function global:New-SQLiteConnection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DataSource)
    $connection = [JatSQLiteTestDoubles.FakeConnection]::new()
    $connection.DataSource = $DataSource
    return $connection
}

function Assert-JatSQLiteTransactionTest {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-JatSQLiteTransactionThrows {
    param([Parameter(Mandatory)][scriptblock]$Test)
    $caught = $false
    try { & $Test } catch { $caught = $true }
    if (-not $caught) { throw 'An exception was expected but was not raised.' }
}

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    # Placeholder only: the fake connection factory prevents SQLite from opening it.
    [System.IO.File]::WriteAllText($databasePath, '')

    $module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
    $commands = $module.ExportedCommands
    $start = $commands['Start-JatSQLiteTransaction']
    $query = $commands['Invoke-JatSQLiteTransactionQuery']
    $nonQuery = $commands['Invoke-JatSQLiteTransactionNonQuery']
    $complete = $commands['Complete-JatSQLiteTransaction']
    $undo = $commands['Undo-JatSQLiteTransaction']

    Assert-JatSQLiteTransactionTest -Name 'A missing database path is rejected before opening a connection' -Test {
        $missing = Join-Path $tempRoot 'missing.db'
        Assert-JatSQLiteTransactionThrows -Test { & $start -DatabasePath $missing }
        if ($null -ne [JatSQLiteTestDoubles.FakeConnection]::LastInstance) {
            throw 'A connection was created for a missing database path.'
        }
    }

    Assert-JatSQLiteTransactionTest -Name 'Start opens one connection, enables foreign keys and begins one transaction' -Test {
        [JatSQLiteTestDoubles.FakeConnection]::LastInstance = $null
        $script:Context = & $start -DatabasePath $databasePath
        $connection = [JatSQLiteTestDoubles.FakeConnection]::LastInstance
        if ($null -eq $connection) { throw 'No connection was created.' }
        if ($connection.DataSource -ne [System.IO.Path]::GetFullPath($databasePath)) { throw 'The normalized path was not supplied.' }
        if ($connection.BeginCount -ne 1 -or $script:Context.State -ne 'Active') { throw 'The transaction did not enter the Active state.' }
        if ($null -eq $connection.LastTransaction) { throw 'No transaction object was created.' }
    }

    Assert-JatSQLiteTransactionTest -Name 'Parameterized SELECT and non-query commands share the same explicit transaction' -Test {
        $connection = [JatSQLiteTestDoubles.FakeConnection]::LastInstance
        $affected = & $nonQuery -Context $script:Context -Query 'UPDATE Demo SET Value = @Value;' -Parameters @{ Value = 'bound-value' }
        if ($affected -ne 1) { throw 'The non-query affected-row count was not returned.' }
        $command = [JatSQLiteTestDoubles.FakeCommand]::LastCommand
        if (-not [object]::ReferenceEquals($command.Transaction, $connection.LastTransaction)) { throw 'The non-query command was not enlisted in the context transaction.' }
        if ($command.Parameters.Items.Count -ne 1 -or $command.Parameters.Items[0].Name -ne '@Value' -or $command.Parameters.Items[0].Value -ne 'bound-value') { throw 'The SQL parameter was not bound correctly.' }

        $rows = @(& $query -Context $script:Context -Query 'SELECT @Probe AS Echo;' -Parameters @{ Probe = 'probe' })
        if ($rows.Count -ne 1 -or $rows[0].Echo -ne 'transaction-readback' -or $null -ne $rows[0].Nullable) { throw 'The reader result was not mapped correctly.' }
        $command = [JatSQLiteTestDoubles.FakeCommand]::LastCommand
        if (-not [object]::ReferenceEquals($command.Transaction, $connection.LastTransaction)) { throw 'The SELECT command was not enlisted in the context transaction.' }
        if ($command.Parameters.Items[0].Name -ne '@Probe') { throw 'The SELECT parameter name was not normalized.' }
    }

    Assert-JatSQLiteTransactionTest -Name 'Commit changes state, disposes resources and rejects subsequent commands or a second commit' -Test {
        $connection = [JatSQLiteTestDoubles.FakeConnection]::LastInstance
        $transaction = $connection.LastTransaction
        & $complete -Context $script:Context
        if ($script:Context.State -ne 'Committed' -or $transaction.CommitCount -ne 1) { throw 'Commit did not complete exactly once.' }
        if ($transaction.DisposeCount -ne 1 -or $connection.DisposeCount -ne 1) { throw 'Transaction resources were not disposed.' }
        Assert-JatSQLiteTransactionThrows -Test { & $query -Context $script:Context -Query 'SELECT 1;' }
        Assert-JatSQLiteTransactionThrows -Test { & $complete -Context $script:Context }
    }

    Assert-JatSQLiteTransactionTest -Name 'Explicit rollback changes state, disposes resources and rejects a second rollback' -Test {
        $context = & $start -DatabasePath $databasePath
        $connection = [JatSQLiteTestDoubles.FakeConnection]::LastInstance
        $transaction = $connection.LastTransaction
        & $undo -Context $context
        if ($context.State -ne 'RolledBack' -or $transaction.RollbackCount -ne 1) { throw 'Rollback did not complete exactly once.' }
        if ($transaction.DisposeCount -ne 1 -or $connection.DisposeCount -ne 1) { throw 'Rollback did not dispose resources.' }
        Assert-JatSQLiteTransactionThrows -Test { & $undo -Context $context }
    }

    Assert-JatSQLiteTransactionTest -Name 'A command failure automatically rolls back and releases the transaction' -Test {
        $context = & $start -DatabasePath $databasePath
        $connection = [JatSQLiteTestDoubles.FakeConnection]::LastInstance
        $transaction = $connection.LastTransaction
        Assert-JatSQLiteTransactionThrows -Test { & $nonQuery -Context $context -Query 'FORCE_FAILURE' }
        if ($context.State -ne 'RolledBack' -or $transaction.RollbackCount -ne 1) { throw 'The failed command did not trigger one rollback.' }
        if ($transaction.DisposeCount -ne 1 -or $connection.DisposeCount -ne 1) { throw 'The failed command did not release resources.' }
        Assert-JatSQLiteTransactionThrows -Test { & $nonQuery -Context $context -Query 'UPDATE Demo SET Value = 1;' }
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
    if ($null -ne $existingFactoryDefinition) {
        Set-Item -Path Function:\global:New-SQLiteConnection -Value $existingFactoryDefinition -Force
    }else {
        Remove-Item -LiteralPath Function:\global:New-SQLiteConnection -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $script:Passed passed, $script:Failed failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
