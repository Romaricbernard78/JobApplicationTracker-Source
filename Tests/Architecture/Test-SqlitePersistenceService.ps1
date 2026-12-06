[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Calls = [System.Collections.Generic.List[object]]::new()
$script:RegisteredQueryCommand = $null
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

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
    $registeredCallback = {
        param($QueryCommand)
        $registeredQueryCommandReference.Value = $QueryCommand
    }.GetNewClosure()

    $sqliteExecutor = Get-Command -Name 'Invoke-SqliteQuery' -CommandType Function -ErrorAction Stop
    $startResult = & $start -Context @{
        SqliteQueryExecutor = $sqliteExecutor
        OnDatabaseReady = $registeredCallback
    }

    Assert-JatSqliteServiceTest -Name 'Service starts and registers its query command with Engine' -Test {
        if ($startResult.Status -ne 'Started' -or $null -eq $script:RegisteredQueryCommand) {
            throw 'The service did not register a usable query command.'
        }
        if ($script:RegisteredQueryCommand.Name -ne 'Invoke-JatSqliteQuery') {
            throw 'The registered command has an unexpected name.'
        }
    }

    $databasePath = Join-Path ([System.IO.Path]::GetTempPath()) ('jat-persistence-' + [Guid]::NewGuid().ToString('N') + '.db')
    $parameters = @{ ApplicationId = 42; Company = "O'Brien" }
    $null = & $script:RegisteredQueryCommand -DataSource $databasePath -Query 'SELECT @ApplicationId, @Company;' -Parameters $parameters

    Assert-JatSqliteServiceTest -Name 'Parameterized query is delegated with foreign keys enabled' -Test {
        if ($script:Calls.Count -ne 1) { throw 'Expected exactly one SQLite call.' }
        $call = $script:Calls[0]
        if ($call.DataSource -ne $databasePath) { throw 'The active database path was not forwarded.' }
        if ($call.Query -notmatch '^PRAGMA foreign_keys = ON;') { throw 'Foreign-key enforcement was not prepended.' }
        if ($call.Query -notmatch 'SELECT @ApplicationId, @Company;') { throw 'The SQL query was altered.' }
        if ($call.Parameters.Company -ne "O'Brien" -or $call.Parameters.ApplicationId -ne 42) {
            throw 'Parameterized values were not preserved.'
        }
    }

    $null = & $script:RegisteredQueryCommand -DataSource $databasePath -Query 'SELECT 1;'
    Assert-JatSqliteServiceTest -Name 'Queries without parameters are supported' -Test {
        if ($script:Calls.Count -ne 2 -or $script:Calls[1].Parameters.Count -ne 0) {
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
        OnDatabaseStopped = { $registeredQueryCommandReference.Value = $null }.GetNewClosure()
    }
    Assert-JatSqliteServiceTest -Name 'Service shutdown unregisters its query command' -Test {
        if ($stopResult.Status -ne 'Stopped') { throw 'The service did not stop cleanly.' }
        if ($null -ne $script:RegisteredQueryCommand) { throw 'The query command remained registered after shutdown.' }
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
