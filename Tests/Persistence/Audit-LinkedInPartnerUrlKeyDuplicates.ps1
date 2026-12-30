[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationRoot,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DatabasePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Strictly read-only audit. This script never imports or invokes application code.
$resolvedApplicationRoot = [System.IO.Path]::GetFullPath($ApplicationRoot)
$expectedDatabasePath = [System.IO.Path]::GetFullPath(
    (Join-Path (Join-Path $resolvedApplicationRoot 'Database') 'candidatures_test.db')
)
$productionDatabasePath = [System.IO.Path]::GetFullPath(
    (Join-Path (Join-Path $resolvedApplicationRoot 'Database') 'candidatures.db')
)
$resolvedDatabasePath = [System.IO.Path]::GetFullPath($DatabasePath)

if (-not [string]::Equals($resolvedDatabasePath, $expectedDatabasePath, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Safety check failed. DatabasePath must be exactly the TEST database: $expectedDatabasePath"
}
if ([string]::Equals($resolvedDatabasePath, $productionDatabasePath, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Safety check failed. The production database is never an allowed target.'
}
if (-not (Test-Path -LiteralPath $resolvedDatabasePath -PathType Leaf)) {
    throw "The explicitly supplied TEST database does not exist: $resolvedDatabasePath"
}

Import-Module PSSQLite -ErrorAction Stop

$connection = $null
$command = $null
$reader = $null
try {
    # Use an actual read-only SQLite connection. Do not fall back to a writable connection.
    $builderType = 'System.Data.SQLite.SQLiteConnectionStringBuilder' -as [type]
    $connectionType = 'System.Data.SQLite.SQLiteConnection' -as [type]
    if ($null -eq $builderType -or $null -eq $connectionType) {
        throw 'PSSQLite did not expose the expected System.Data.SQLite provider types. No database connection was opened.'
    }

    $builder = [System.Data.SQLite.SQLiteConnectionStringBuilder]::new()
    $builder.DataSource = $resolvedDatabasePath
    $builder.ReadOnly = $true
    $builder.FailIfMissing = $true

    $connection = [System.Data.SQLite.SQLiteConnection]::new($builder.ConnectionString)
    $connection.Open()

    # Defense in depth: SQLite rejects writes on this connection even if a later
    # query is accidentally changed. The script below contains SELECT statements only.
    $command = $connection.CreateCommand()
    $command.CommandText = 'PRAGMA query_only = ON;'
    [void]$command.ExecuteNonQuery()
    $command.Dispose()
    $command = $null

    $command = $connection.CreateCommand()
    $command.CommandText = @'
SELECT
    COUNT(*) AS LinkedInEvidenceCount,
    COUNT(DISTINCT PartnerUrlKey) AS DistinctPartnerUrlKeyCount
FROM AnnouncementLinks
WHERE SecondarySource = 'LinkedIn'
  AND RelationshipType = 'ExternalJobListing'
  AND PartnerUrlKey IS NOT NULL
  AND TRIM(PartnerUrlKey) <> '';
'@
    $reader = $command.ExecuteReader()
    if (-not $reader.Read()) {
        throw 'The LinkedIn evidence summary query returned no result.'
    }
    $totalCount = [int]$reader['LinkedInEvidenceCount']
    $distinctCount = [int]$reader['DistinctPartnerUrlKeyCount']
    $reader.Close()
    $reader.Dispose()
    $reader = $null
    $command.Dispose()
    $command = $null

    $command = $connection.CreateCommand()
    $command.CommandText = @'
SELECT
    PartnerUrlKey,
    COUNT(*) AS RowCount,
    GROUP_CONCAT(Id, ',') AS EvidenceIds,
    GROUP_CONCAT(Status, ',') AS Statuses,
    GROUP_CONCAT(COALESCE(CAST(ApplicationId AS TEXT), 'NULL'), ',') AS ApplicationIds
FROM AnnouncementLinks
WHERE SecondarySource = 'LinkedIn'
  AND RelationshipType = 'ExternalJobListing'
  AND PartnerUrlKey IS NOT NULL
  AND TRIM(PartnerUrlKey) <> ''
GROUP BY PartnerUrlKey
HAVING COUNT(*) > 1
ORDER BY COUNT(*) DESC, PartnerUrlKey;
'@
    $reader = $command.ExecuteReader()
    $duplicateGroups = [System.Collections.Generic.List[object]]::new()
    while ($reader.Read()) {
        $duplicateGroups.Add([PSCustomObject]@{
            PartnerUrlKey = [string]$reader['PartnerUrlKey']
            RowCount = [int]$reader['RowCount']
            EvidenceIds = [string]$reader['EvidenceIds']
            Statuses = [string]$reader['Statuses']
            ApplicationIds = [string]$reader['ApplicationIds']
        })
    }

    Write-Host '=============================================='
    Write-Host ' LinkedIn PartnerUrlKey duplicate audit'
    Write-Host ' READ ONLY — TEST DATABASE ONLY'
    Write-Host '=============================================='
    Write-Host "Database: $resolvedDatabasePath"
    Write-Host "LinkedIn ExternalJobListing evidence rows: $totalCount"
    Write-Host "Distinct non-empty PartnerUrlKey values: $distinctCount"
    Write-Host "Duplicate key groups: $($duplicateGroups.Count)"
    Write-Host ''

    if ($duplicateGroups.Count -eq 0) {
        Write-Host '[PASS] No duplicate PartnerUrlKey groups were found in LinkedIn ExternalJobListing evidence.'
    }else {
        Write-Host '[REVIEW] Duplicate key groups were found. No rows were changed.'
        $duplicateGroups | Format-Table -AutoSize | Out-String -Width 240 | Write-Host
    }

    Write-Host ''
    Write-Host 'Read-only audit complete. No INSERT, UPDATE, DELETE, DDL, archive or configuration operation was performed.'
    [PSCustomObject]@{
        DatabasePath = $resolvedDatabasePath
        LinkedInEvidenceCount = $totalCount
        DistinctPartnerUrlKeyCount = $distinctCount
        DuplicateGroupCount = $duplicateGroups.Count
        DuplicateGroups = @($duplicateGroups)
        ReadOnly = $true
    }
}
finally {
    if ($null -ne $reader) {
        try { $reader.Dispose() } catch {}
    }
    if ($null -ne $command) {
        try { $command.Dispose() } catch {}
    }
    if ($null -ne $connection) {
        try { $connection.Close() } catch {}
        try { $connection.Dispose() } catch {}
    }
}
