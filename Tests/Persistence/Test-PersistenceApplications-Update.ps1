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
$sourceProviderPath = Join-Path $sourceRoot 'Modules/Persistence/SQLite/SQLite.psm1'
$provider = Import-Module -Name $sourceProviderPath -PassThru -ErrorAction Stop
$invokeQuery = $provider.ExportedCommands['Invoke-JatSQLiteQuery']
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$add = $commands['Add-JatApplication']
$update = $commands['Update-JatExistingApplication']

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
$marker = 'JAT-UPDATE-APPLICATION-MODULE-' + [guid]::NewGuid().ToString('N')
$createdId = 0

function Assert-JatApplicationUpdateTest {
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

try {
    if (-not $ExecuteWrites) {
        throw 'This test performs a real INSERT and UPDATE in the TEST database. Supply -ExecuteWrites to continue.'
    }

    $initialData = [PSCustomObject]@{
        Company = 'Existing Company'
        JobTitle = $marker
        Location = '   '
        Reference = ''
        PublishedDate = $null
        CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
        Source = 'JAT Persistence Update Test'
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = 'Persistence.Applications update test'
        HtmlFilePath = "$marker-main.html"
        ApplyUrl = ' '
        LinkedInUrl = 'https://linkedin.example/existing'
        Republished = $false
        Clic_postuler = $false
    }

    Assert-JatApplicationUpdateTest -Name 'Fixture creation returns a valid TEST application ID' -Test {
        $created = & $add -DatabasePath $resolvedPath -Data $initialData
        if ($null -ne $created -and $null -ne $created.PSObject.Properties['ApplicationId']) {
            $script:createdId = [int]$created.ApplicationId
        }
        if ($null -eq $created -or -not $created.Success -or -not $created.Created -or $script:createdId -le 0) {
            throw 'The fixture application was not created with a valid ID.'
        }
    }

    if ($createdId -gt 0) {
        $incoming = [PSCustomObject]@{
            Company = 'New Company must not replace'
            Location = '  Lyon  '
            Reference = '  REF-UPDATE-123  '
            PublishedDate = ' 2026-12-29 '
            ApplyUrl = ' https://jobs.example/apply/update '
            LinkedInUrl = 'https://linkedin.example/new-must-not-replace'
        }

        Assert-JatApplicationUpdateTest -Name 'Enrichment fills only empty fields and reports the exact updated field list' -Test {
            $result = & $update -DatabasePath $resolvedPath -ApplicationId $createdId -Data $incoming
            $expected = @('Location', 'Reference', 'PublishedDate', 'ApplyUrl')
            if ($null -eq $result -or -not $result.Success -or -not $result.Updated) {
                throw 'Update-JatExistingApplication did not report a successful update.'
            }
            if ((@($result.UpdatedFields) -join ',') -ne ($expected -join ',')) {
                throw "Unexpected UpdatedFields: $(@($result.UpdatedFields) -join ', ')."
            }
        }

        Assert-JatApplicationUpdateTest -Name 'Existing values and non-target application fields remain unchanged' -Test {
            $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query @'
SELECT Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, Status, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl
FROM Applications
WHERE Id = @id;
'@ -Parameters @{ id = $createdId })
            if ($rows.Count -ne 1) { throw 'The fixture row could not be read back.' }
            $row = $rows[0]
            if ($row.Company -ne 'Existing Company') { throw 'Company was overwritten.' }
            if ($row.Location -ne 'Lyon' -or $row.Reference -ne 'REF-UPDATE-123' -or $row.PublishedDate -ne '2026-12-29' -or $row.ApplyUrl -ne 'https://jobs.example/apply/update') {
                throw 'One or more empty fields were not filled with trimmed incoming values.'
            }
            if ($row.LinkedInUrl -ne 'https://linkedin.example/existing') { throw 'LinkedInUrl was overwritten.' }
            if ($row.JobTitle -ne $marker -or $row.Source -ne 'JAT Persistence Update Test' -or $row.Status -ne 'To review' -or $row.ImportMethod -ne 'Persistence.Applications update test' -or $row.HtmlFilePath -ne "$marker-main.html") {
                throw 'A field outside the enrichment contract was modified.'
            }
        }

        Assert-JatApplicationUpdateTest -Name 'A repeated enrichment is idempotent and reports no updated fields' -Test {
            $result = & $update -DatabasePath $resolvedPath -ApplicationId $createdId -Data $incoming
            if ($null -eq $result -or -not $result.Success -or $result.Updated -or @($result.UpdatedFields).Count -ne 0) {
                throw 'A repeated enrichment changed data or reported fields as updated.'
            }
        }

        Assert-JatApplicationUpdateTest -Name 'A nonexistent application ID is rejected without creating a row' -Test {
            $missingRows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT COALESCE(MAX(Id), 0) + 1000000 AS MissingId FROM Applications;')
            $missingId = [int]$missingRows[0].MissingId
            try {
                [void](& $update -DatabasePath $resolvedPath -ApplicationId $missingId -Data $incoming)
                throw 'The update unexpectedly accepted a nonexistent application ID.'
            }catch {
                if ($_.Exception.Message -like 'The update unexpectedly*') { throw }
                if ($_.Exception.Message -notlike "*Application ID $missingId was not found*") { throw }
            }
        }
    }
}
finally {
    if ($null -ne $invokeQuery) {
        try {
            if ($createdId -gt 0) {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE Id = @id AND JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ id = $createdId; jobTitle = $marker; importMethod = 'Persistence.Applications update test' } | Out-Null
            }else {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ jobTitle = $marker; importMethod = 'Persistence.Applications update test' } | Out-Null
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
if ($passed -ne 5) {
    Write-Host "Expected 5 assertions, observed $passed."
    exit 1
}
exit 0
