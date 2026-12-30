[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$DatabasePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$resolvedPath = [System.IO.Path]::GetFullPath($DatabasePath)
if ([System.IO.Path]::GetFileName($resolvedPath) -ne 'candidatures_test.db') {
    throw 'Safety guard: DatabasePath must point to candidatures_test.db.'
}
if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
    throw "TEST database does not exist: $resolvedPath"
}

Import-Module PSSQLite -ErrorAction Stop
$assembly = [System.Data.SQLite.SQLiteConnection].Assembly
if ($assembly.GetName().Version.ToString() -ne '1.0.112.0') {
    throw "Unexpected System.Data.SQLite version: $($assembly.GetName().Version). Expected 1.0.112.0."
}

function Invoke-LockProbe {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$FirstTransactionImmediate
    )

    $connectionString = "Data Source=$resolvedPath;Version=3;FailIfMissing=True;Default Timeout=1;Pooling=False;"
    $first = $null
    $second = $null
    $firstTransaction = $null
    $secondTransaction = $null
    $secondAcquired = $false
    $secondError = $null

    try {
        $first = [System.Data.SQLite.SQLiteConnection]::new($connectionString)
        $second = [System.Data.SQLite.SQLiteConnection]::new($connectionString)
        $first.Open()
        $second.Open()

        if ($FirstTransactionImmediate) {
            $firstTransaction = $first.BeginTransaction($false)
        }else {
            $firstTransaction = $first.BeginTransaction()
        }

        try {
            $secondTransaction = $second.BeginTransaction($false)
            $secondAcquired = $true
        }
        catch {
            $secondError = $_.Exception.GetBaseException().Message
        }

        [PSCustomObject]@{
            Scenario = $Name
            FirstTransaction = if ($FirstTransactionImmediate) { 'BeginTransaction(false)' }else { 'BeginTransaction()' }
            SecondTransaction = 'BeginTransaction(false)'
            SecondAcquired = $secondAcquired
            ContentionObserved = (-not $secondAcquired)
            SecondError = $secondError
        }
    }
    finally {
        if ($null -ne $secondTransaction) {
            try { $secondTransaction.Rollback() } catch {}
            try { $secondTransaction.Dispose() } catch {}
        }
        if ($null -ne $firstTransaction) {
            try { $firstTransaction.Rollback() } catch {}
            try { $firstTransaction.Dispose() } catch {}
        }
        if ($null -ne $second) {
            try { $second.Dispose() } catch {}
        }
        if ($null -ne $first) {
            try { $first.Dispose() } catch {}
        }
    }
}

Write-Host '=============================================='
Write-Host ' SQLite transaction lock probe'
Write-Host ' TEST DATABASE ONLY — NO DML OR DDL'
Write-Host '=============================================='
Write-Host "Database: $resolvedPath"
Write-Host "Provider: $($assembly.FullName)"
Write-Host 'Each scenario opens two connections, begins transactions, then rolls both back.'
Write-Host 'No INSERT, UPDATE, DELETE, CREATE, ALTER or DROP statement is executed.'

$defaultResult = Invoke-LockProbe -Name 'Default transaction behavior' -FirstTransactionImmediate $false
$immediateResult = Invoke-LockProbe -Name 'Explicit immediate transaction behavior' -FirstTransactionImmediate $true

$defaultResult
$immediateResult

if ($immediateResult.SecondAcquired) {
    throw 'FAIL: The second connection acquired a transaction while the first explicit immediate transaction was active.'
}

Write-Host '[PASS] Explicit BeginTransaction(false) prevents a second immediate transaction from starting.'
Write-Host '[INFO] Default transaction behavior is reported above; infer its lock mode from SecondAcquired.'
Write-Host 'Lock probe complete. All opened transactions were rolled back and connections disposed.'
