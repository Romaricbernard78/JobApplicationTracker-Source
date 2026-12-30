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
$module = $null

try {
    Import-Module PSSQLite -ErrorAction Stop
    $module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
    $queryCommand = $module.ExportedCommands['Invoke-JatSQLiteQuery']

    try {
        $probeValue = 'JAT-READONLY-PROVIDER-CHECK'
        $result = & $queryCommand -DatabasePath $resolvedDatabasePath -Query 'SELECT @ProbeValue AS ProbeValue, sqlite_version() AS SQLiteVersion;' -Parameters @{ ProbeValue = $probeValue }
        $rows = @($result)

        if ($rows.Count -lt 1) {
            throw 'PSSQLite returned no rows for the read-only SELECT.'
        }

        $row = $rows[0]
        if ($null -eq $row.PSObject.Properties['ProbeValue']) {
            throw 'The result does not expose the ProbeValue column.'
        }
        if ([string]$row.ProbeValue -ne $probeValue) {
            throw 'The SQL parameter was not bound or returned correctly.'
        }
        if ($null -eq $row.PSObject.Properties['SQLiteVersion'] -or [string]::IsNullOrWhiteSpace([string]$row.SQLiteVersion)) {
            throw 'The SQLite engine version was not returned.'
        }

        $passed++
        Write-Host '[PASS] Real PSSQLite executes a parameterized read-only query against the explicitly supplied TEST database' -ForegroundColor Green
        Write-Host "[INFO] Database: $resolvedDatabasePath"
        Write-Host "[INFO] SQLite version: $($row.SQLiteVersion)"
    }
    catch {
        $failed++
        Write-Host "[FAIL] Real PSSQLite provider query: $($_.Exception.Message)" -ForegroundColor Red
    }
}
finally {
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failed -gt 0) {
    exit 1
}
exit 0
