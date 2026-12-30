[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationRoot,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DatabasePath,
    [Parameter(Mandatory)][switch]$ExecuteWrites
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $sourceRoot 'Modules/Persistence/Applications/Applications.psm1'
$resolvedRoot = [System.IO.Path]::GetFullPath($ApplicationRoot)
$expectedPath = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $resolvedRoot 'Database') 'candidatures_test.db'))
$resolvedPath = [System.IO.Path]::GetFullPath($DatabasePath)
$productionPath = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $resolvedRoot 'Database') 'candidatures.db'))

if (-not [string]::Equals($resolvedPath, $expectedPath, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Safety check failed. DatabasePath must be exactly: $expectedPath"
}
if ([string]::Equals($resolvedPath, $productionPath, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Safety check failed. Production database is never an allowed target.'
}
if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
    throw "The explicitly supplied TEST database does not exist: $resolvedPath"
}
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "Applications module not found: $modulePath"
}

Import-Module PSSQLite -ErrorAction Stop
$providerPath = Join-Path $sourceRoot 'Modules/Persistence/SQLite/SQLite.psm1'
$provider = Import-Module -Name $providerPath -PassThru -ErrorAction Stop
$delete = $provider.ExportedCommands['Invoke-JatSQLiteQuery']
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$findExact = $commands['Find-JatApplicationDuplicate']
$findPotential = $commands['Find-JatPotentialApplicationDuplicate']
$add = $commands['Add-JatApplication']

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
$marker = 'JAT-NEW-APPLICATION-MODULE-' + [guid]::NewGuid().ToString('N')
$createdId = 0

function Assert-JatApplicationsTest {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }catch {
        $script:failed++
        $script:failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

$data = [PSCustomObject]@{
    Company = 'JAT Persistence Module Test'
    JobTitle = $marker
    Location = 'Lyon'
    Reference = "$marker-REF"
    PublishedDate = '2026-12-30'
    CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
    Source = 'JAT Persistence Module Test'
    Status = 'To review'
    RefusalBy = ''
    ImportMethod = 'Persistence.Applications test'
    HtmlFilePath = "$marker-main.html"
    ApplyUrl = "https://example.invalid/$marker"
    LinkedInUrl = ''
    Republished = $false
    Clic_postuler = $false
}

try {
    Assert-JatApplicationsTest -Name 'Exact duplicate lookup is read-only and returns no row before the fixture exists' -Test {
        $found = & $findExact -DatabasePath $resolvedPath -Data $data
        if ($null -ne $found) { throw 'A duplicate was returned before this test created its uniquely marked fixture.' }
    }

    if ($ExecuteWrites) {
        Assert-JatApplicationsTest -Name 'Application creation returns the ID generated on the same transaction' -Test {
            $result = & $add -DatabasePath $resolvedPath -Data $data
            if ($null -ne $result -and $null -ne $result.PSObject.Properties['ApplicationId']) {
                $script:createdId = [int]$result.ApplicationId
            }
            if ($null -eq $result -or -not $result.Success -or -not $result.Created -or $script:createdId -le 0) {
                throw 'Add-JatApplication did not return a successful creation result with a valid ID.'
            }
            $rows = @(& $delete -DatabasePath $resolvedPath -Query 'SELECT Id, JobTitle, Republished, Clic_postuler FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:createdId })
            if ($rows.Count -ne 1 -or [string]$rows[0].JobTitle -ne $marker) {
                throw 'The returned ID does not identify the inserted application.'
            }
            if ([int]$rows[0].Republished -ne 0 -or [int]$rows[0].Clic_postuler -ne 0) {
                throw 'False Boolean input values were not persisted as zero.'
            }
        }

        Assert-JatApplicationsTest -Name 'Exact duplicate lookup matches the six identity fields using Trim and case-insensitive comparison' -Test {
            $variant = $data.PSObject.Copy()
            $variant.Company = '  jat persistence module TEST  '
            $variant.JobTitle = " $marker "
            $variant.Location = ' lyon '
            $variant.Reference = " $marker-REF "
            $variant.PublishedDate = ' 2026-12-30 '
            $variant.Source = ' jat persistence MODULE test '
            $found = & $findExact -DatabasePath $resolvedPath -Data $variant
            if ($null -eq $found -or [int]$found.Id -ne $script:createdId) {
                throw 'The exact duplicate lookup did not return the expected row.'
            }
        }

        Assert-JatApplicationsTest -Name 'Exact duplicate lookup honours ExcludeId' -Test {
            $found = & $findExact -DatabasePath $resolvedPath -Data $data -ExcludeId $script:createdId
            if ($null -ne $found) { throw 'ExcludeId did not exclude the fixture row.' }
        }

        Assert-JatApplicationsTest -Name 'Potential duplicate lookup detects matching title/source with incomplete incoming details' -Test {
            $incomplete = $data.PSObject.Copy()
            $incomplete.Location = ''
            $found = & $findPotential -DatabasePath $resolvedPath -Data $incomplete
            if ($null -eq $found -or [int]$found.Id -ne $script:createdId) {
                throw 'The potential duplicate lookup did not identify the incomplete match.'
            }
        }

        Assert-JatApplicationsTest -Name 'Potential duplicate lookup ignores fully populated records with differing identity details' -Test {
            $completeDifferent = $data.PSObject.Copy()
            $completeDifferent.Location = 'Grenoble'
            $found = & $findPotential -DatabasePath $resolvedPath -Data $completeDifferent
            if ($null -ne $found) { throw 'A fully populated differing record was incorrectly flagged as a potential duplicate.' }
        }
    }else {
        Write-Warning 'ExecuteWrites was not supplied. Only the pre-fixture read-only assertion was run; creation and parity assertions were skipped.'
    }
}
finally {
    if ($null -ne $delete) {
        try {
            if ($createdId -gt 0) {
                & $delete -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE Id = @id AND JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ id = $createdId; jobTitle = $marker; importMethod = 'Persistence.Applications test' } | Out-Null
            }else {
                & $delete -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ jobTitle = $marker; importMethod = 'Persistence.Applications test' } | Out-Null
            }
            Write-Host '[CLEANUP] Removed only uniquely marked application row(s) created by this test run, if any.'
        }catch {
            Write-Warning "Cleanup failed for this test run marker : $($_.Exception.Message)"
        }
    }
    if ($null -ne $module) {
        Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure }
    exit 1
}
exit 0
