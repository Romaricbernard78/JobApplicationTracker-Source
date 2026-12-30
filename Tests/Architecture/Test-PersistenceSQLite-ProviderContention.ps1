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

$resolvedPath = [System.IO.Path]::GetFullPath($DatabasePath)
if ([System.IO.Path]::GetFileName($resolvedPath) -ine 'candidatures_test.db') {
    throw 'Safety check failed: DatabasePath must identify candidatures_test.db.'
}
if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
    throw "The explicitly supplied TEST database does not exist: $resolvedPath"
}

Import-Module PSSQLite -ErrorAction Stop
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$start = $commands['Start-JatSQLiteTransaction']
$undo = $commands['Undo-JatSQLiteTransaction']
$complete = $commands['Complete-JatSQLiteTransaction']

$firstContext = $null
$secondContext = $null
$recoveryContext = $null
$secondStartFailedAsExpected = $false

try {
    Write-Host '=============================================='
    Write-Host ' SQLite provider transaction contention test'
    Write-Host ' TEST DATABASE ONLY — NO DML OR DDL'
    Write-Host '=============================================='
    Write-Host "Database: $resolvedPath"
    Write-Host "Provider module: $modulePath"
    Write-Host 'No INSERT, UPDATE, DELETE, CREATE, ALTER or DROP statement is executed.'

    $firstContext = & $start -DatabasePath $resolvedPath
    if ($firstContext.State -ne 'Active') {
        throw "First transaction did not become Active (state: $($firstContext.State))."
    }
    Write-Host '[PASS] First provider transaction started and remains active.'

    try {
        $secondContext = & $start -DatabasePath $resolvedPath
        if ($null -ne $secondContext -and $secondContext.State -eq 'Active') {
            throw 'Second provider transaction unexpectedly acquired the write lock while the first was active.'
        }
    }
    catch {
        if ($_.Exception.Message -match '(?i)locked|busy') {
            $secondStartFailedAsExpected = $true
            Write-Host "[PASS] Second provider transaction was rejected by SQLite contention: $($_.Exception.GetBaseException().Message)"
        }else {
            throw
        }
    }

    if (-not $secondStartFailedAsExpected) {
        throw 'Second provider transaction did not report a SQLite locked/busy error.'
    }

    & $undo -Context $firstContext
    if ($firstContext.State -ne 'RolledBack') {
        throw "First provider transaction did not roll back (state: $($firstContext.State))."
    }
    $firstContext = $null
    Write-Host '[PASS] First provider transaction rolled back and released its resources.'

    $recoveryContext = & $start -DatabasePath $resolvedPath
    if ($recoveryContext.State -ne 'Active') {
        throw "A new transaction could not start after contention cleanup (state: $($recoveryContext.State))."
    }
    & $complete -Context $recoveryContext
    if ($recoveryContext.State -ne 'Committed') {
        throw "Recovery transaction did not complete (state: $($recoveryContext.State))."
    }
    $recoveryContext = $null
    Write-Host '[PASS] A fresh provider transaction started and completed after contention cleanup.'
    Write-Host 'Provider contention test complete.'
}
finally {
    if ($null -ne $recoveryContext -and $recoveryContext.State -eq 'Active') {
        try { & $undo -Context $recoveryContext } catch {}
    }
    if ($null -ne $firstContext -and $firstContext.State -eq 'Active') {
        try { & $undo -Context $firstContext } catch {}
    }
    if ($null -ne $secondContext -and $secondContext.State -eq 'Active') {
        try { & $undo -Context $secondContext } catch {}
    }
    Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
}
