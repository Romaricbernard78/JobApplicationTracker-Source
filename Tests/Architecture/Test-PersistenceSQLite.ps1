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
$script:SqliteCalls = [System.Collections.Generic.List[object]]::new()

function Invoke-SqliteQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$SqlParameters
    )

    $script:SqliteCalls.Add([PSCustomObject]@{
        DataSource = $DataSource
        Query = $Query
        SqlParameters = $SqlParameters
    })

    return [PSCustomObject]@{ MockResult = $true }
}

function Assert-JatSQLiteTest {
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

function Assert-JatSQLiteThrows {
    param([Parameter(Mandatory)][scriptblock]$Test)
    $caught = $false
    try { & $Test } catch { $caught = $true }
    if (-not $caught) { throw 'An exception was expected but was not raised.' }
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("JAT-SQLite-Contract-" + [guid]::NewGuid().ToString('N'))
$databasePath = Join-Path $tempRoot 'contract-only.db'
$module = $null

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    # This is an empty placeholder file. All provider calls are mocked; no SQLite
    # database is opened or modified by this contract test.
    [System.IO.File]::WriteAllText($databasePath, '')

    $module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
    $queryCommand = $module.ExportedCommands['Invoke-JatSQLiteQuery']
    $pathCommand = $module.ExportedCommands['Assert-JatSQLiteDatabasePath']

    Assert-JatSQLiteTest -Name 'Database path must be explicit and resolve to an existing file' -Test {
        $resolved = & $pathCommand -DatabasePath $databasePath
        if ($resolved -ne [System.IO.Path]::GetFullPath($databasePath)) {
            throw 'The database path was not normalized.'
        }
    }

    Assert-JatSQLiteTest -Name 'A missing database file is rejected without creating it' -Test {
        $missingPath = Join-Path $tempRoot 'must-not-be-created.db'
        Assert-JatSQLiteThrows -Test { & $queryCommand -DatabasePath $missingPath -Query 'SELECT 1;' }
        if (Test-Path -LiteralPath $missingPath) {
            throw 'The module unexpectedly created a database file.'
        }
    }

    Assert-JatSQLiteTest -Name 'Parameterized queries pass the explicit path and enable foreign keys' -Test {
        $script:SqliteCalls.Clear()
        $parameters = @{ Company = 'Example'; Reference = 'JAT-001' }
        $result = & $queryCommand -DatabasePath $databasePath -Query 'SELECT @Company, @Reference;' -Parameters $parameters
        if ($script:SqliteCalls.Count -ne 1) { throw 'Expected exactly one provider call.' }
        $call = $script:SqliteCalls[0]
        if ($call.DataSource -ne [System.IO.Path]::GetFullPath($databasePath)) { throw 'The explicit database path was not forwarded.' }
        if ($call.Query -notmatch '^PRAGMA foreign_keys = ON;') { throw 'Foreign-key enforcement pragma was not prepended.' }
        if ($call.Query -notmatch 'SELECT @Company, @Reference;') { throw 'The original query was altered.' }
        if ($call.SqlParameters.Company -ne 'Example' -or $call.SqlParameters.Reference -ne 'JAT-001') { throw 'SQL parameters were not forwarded unchanged.' }
        if (-not $result.MockResult) { throw 'Provider output was not returned.' }
    }

    Assert-JatSQLiteTest -Name 'Queries without parameters omit SqlParameters' -Test {
        $script:SqliteCalls.Clear()
        & $queryCommand -DatabasePath $databasePath -Query 'SELECT 1;' | Out-Null
        if ($script:SqliteCalls.Count -ne 1) { throw 'Expected exactly one provider call.' }
        if ($null -ne $script:SqliteCalls[0].SqlParameters) { throw 'Unexpected SQL parameters were supplied.' }
    }

    Assert-JatSQLiteTest -Name 'An empty SQL statement is rejected before provider invocation' -Test {
        $script:SqliteCalls.Clear()
        Assert-JatSQLiteThrows -Test { & $queryCommand -DatabasePath $databasePath -Query ' ' }
        if ($script:SqliteCalls.Count -ne 0) { throw 'The provider was called for an empty query.' }
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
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
