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
$invokeQuery = $provider.ExportedCommands['Invoke-JatSQLiteQuery']
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
$add = $commands['Add-JatApplication']
$save = $commands['Save-JatLinkedInExternalEvidence']

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
$marker = 'JAT-LINKEDIN-EVIDENCE-' + [guid]::NewGuid().ToString('N')
$keys = @{
    New = "$marker-NEW"
    Refresh = "$marker-REFRESH"
    Linked = "$marker-LINKED"
    NonPending = "$marker-NONPENDING"
    Ambiguous = "$marker-AMBIGUOUS"
}
$createdApplicationId = 0

function Assert-JatLinkedInEvidenceTest {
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

function Add-JatEvidenceFixture {
    param(
        [Parameter(Mandatory)][string]$PartnerKey,
        [Parameter(Mandatory)][string]$Status,
        [AllowNull()][object]$ApplicationId,
        [AllowEmptyString()][string]$PrimarySource = '',
        [AllowEmptyString()][string]$SecondaryUrl = '',
        [AllowEmptyString()][string]$PartnerName = '',
        [AllowEmptyString()][string]$PartnerUrl = '',
        [AllowEmptyString()][string]$EvidencePath = ''
    )
    $appValue = if ($null -eq $ApplicationId) { [DBNull]::Value }else { [int]$ApplicationId }
    & $script:invokeQuery -DatabasePath $script:resolvedPath -Query @'
INSERT INTO AnnouncementLinks (
    ApplicationId, PrimarySource, SecondarySource, SecondaryUrl, PartnerName,
    PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath
)
VALUES (
    @applicationId, @primarySource, 'LinkedIn', @secondaryUrl, @partnerName,
    @partnerUrl, @partnerKey, 'ExternalJobListing', @status, @evidencePath
);
'@ -Parameters @{
        applicationId = $appValue
        primarySource = $PrimarySource
        secondaryUrl = $SecondaryUrl
        partnerName = $PartnerName
        partnerUrl = $PartnerUrl
        partnerKey = $PartnerKey
        status = $Status
        evidencePath = $EvidencePath
    } | Out-Null
}

try {
    if (-not $ExecuteWrites) {
        throw 'This test performs real writes in the TEST database. Supply -ExecuteWrites to continue.'
    }

    $script:resolvedPath = $resolvedPath
    $applicationData = [PSCustomObject]@{
        Company = 'JAT LinkedIn Evidence Test'
        JobTitle = $marker
        Location = 'Lyon'
        Reference = $marker
        PublishedDate = '2026-12-30'
        CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
        Source = 'JAT Persistence Evidence Test'
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = 'Persistence.Applications evidence test'
        HtmlFilePath = "$marker-main.html"
        ApplyUrl = ''
        LinkedInUrl = ''
        Republished = $false
        Clic_postuler = $false
    }
    $created = & $add -DatabasePath $resolvedPath -Data $applicationData
    if ($null -ne $created -and $created.Success -and $created.Created -and [int]$created.ApplicationId -gt 0) {
        $createdApplicationId = [int]$created.ApplicationId
    }else {
        throw 'The linked-evidence test fixture application could not be created.'
    }

    Assert-JatLinkedInEvidenceTest -Name 'A new LinkedIn external evidence row is created as Pending and unassigned' -Test {
        $evidence = [PSCustomObject]@{
            PartnerUrlKey = $keys.New
            PartnerUrl = "https://jobs.example/$($keys.New)"
            LinkedInUrl = 'https://www.linkedin.com/jobs/view/1234567890/'
        }
        $result = & $save -DatabasePath $resolvedPath -Evidence $evidence -ArchivedHtmlPath "$marker-new.html"
        if (-not $result.Success -or $result.Action -ne 'Created' -or $result.Status -ne 'Pending' -or $result.AnnouncementLinkId -le 0) {
            throw 'The new evidence result did not report a created Pending row.'
        }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query @'
SELECT ApplicationId, SecondarySource, RelationshipType, Status, PartnerUrl, PartnerUrlKey, SecondaryUrl, EvidenceHtmlPath
FROM AnnouncementLinks WHERE Id = @id;
'@ -Parameters @{ id = $result.AnnouncementLinkId })
        if ($rows.Count -ne 1 -or $null -ne $rows[0].ApplicationId -and $rows[0].ApplicationId -isnot [DBNull]) { throw 'New evidence must remain unassigned.' }
        if ($rows[0].SecondarySource -ne 'LinkedIn' -or $rows[0].RelationshipType -ne 'ExternalJobListing' -or $rows[0].Status -ne 'Pending' -or $rows[0].PartnerUrlKey -ne $keys.New -or $rows[0].EvidenceHtmlPath -ne "$marker-new.html") {
            throw 'New evidence fields do not match the Pending ExternalJobListing contract.'
        }
    }

    Add-JatEvidenceFixture -PartnerKey $keys.Refresh -Status 'Pending' -ApplicationId $null -PartnerUrl "https://jobs.example/$($keys.Refresh)" -EvidencePath "$marker-original.html"
    Assert-JatLinkedInEvidenceTest -Name 'An existing Pending row is refreshed only in missing metadata and preserves its first archive path' -Test {
        $evidence = [PSCustomObject]@{
            PartnerUrlKey = $keys.Refresh
            PartnerUrl = "https://jobs.example/$($keys.Refresh)-new"
            LinkedInUrl = 'https://www.linkedin.com/jobs/view/refresh/'
        }
        $result = & $save -DatabasePath $resolvedPath -Evidence $evidence -ArchivedHtmlPath "$marker-replacement.html"
        if ($result.Action -ne 'Refreshed' -or 'SecondaryUrl' -notin @($result.UpdatedFields)) { throw 'Pending evidence metadata was not refreshed.' }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query @'
SELECT PrimarySource, SecondaryUrl, PartnerUrl, EvidenceHtmlPath, Status, ApplicationId
FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn' AND RelationshipType = 'ExternalJobListing';
'@ -Parameters @{ key = $keys.Refresh })
        if ($rows.Count -ne 1 -or $rows[0].PrimarySource -ne 'Company website' -or $rows[0].SecondaryUrl -ne $evidence.LinkedInUrl) { throw 'Missing metadata was not populated.' }
        if ($rows[0].PartnerUrl -ne "https://jobs.example/$($keys.Refresh)" -or $rows[0].EvidenceHtmlPath -ne "$marker-original.html" -or $rows[0].Status -ne 'Pending' -or $null -ne $rows[0].ApplicationId -and $rows[0].ApplicationId -isnot [DBNull]) {
            throw 'Refresh overwrote existing values, changed status or assigned an application.'
        }
    }

    Add-JatEvidenceFixture -PartnerKey $keys.Linked -Status 'Linked' -ApplicationId $createdApplicationId -PrimarySource 'Existing source' -SecondaryUrl 'https://linkedin.example/original' -PartnerName 'Existing partner' -PartnerUrl "https://jobs.example/$($keys.Linked)" -EvidencePath "$marker-linked-original.html"
    Assert-JatLinkedInEvidenceTest -Name 'Evidence already linked to an application is left unchanged' -Test {
        $evidence = [PSCustomObject]@{ PartnerUrlKey = $keys.Linked; PartnerUrl = "https://jobs.example/$($keys.Linked)-new"; LinkedInUrl = 'https://linkedin.example/new' }
        $result = & $save -DatabasePath $resolvedPath -Evidence $evidence -ArchivedHtmlPath "$marker-linked-new.html"
        if ($result.Action -ne 'Unchanged' -or $result.Reason -ne 'AlreadyLinked') { throw 'Already-linked evidence was not protected.' }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT ApplicationId, PrimarySource, SecondaryUrl, PartnerUrl, EvidenceHtmlPath FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = ''LinkedIn'' AND RelationshipType = ''ExternalJobListing'';' -Parameters @{ key = $keys.Linked })
        if ($rows.Count -ne 1 -or [int]$rows[0].ApplicationId -ne $createdApplicationId -or $rows[0].PrimarySource -ne 'Existing source' -or $rows[0].SecondaryUrl -ne 'https://linkedin.example/original' -or $rows[0].PartnerUrl -ne "https://jobs.example/$($keys.Linked)" -or $rows[0].EvidenceHtmlPath -ne "$marker-linked-original.html") {
            throw 'An already-linked evidence row was modified.'
        }
    }

    Add-JatEvidenceFixture -PartnerKey $keys.NonPending -Status 'Rejected' -ApplicationId $null -PartnerUrl "https://jobs.example/$($keys.NonPending)" -EvidencePath "$marker-rejected.html"
    Assert-JatLinkedInEvidenceTest -Name 'A non-Pending unassigned evidence row is left unchanged' -Test {
        $evidence = [PSCustomObject]@{ PartnerUrlKey = $keys.NonPending; PartnerUrl = "https://jobs.example/$($keys.NonPending)-new"; LinkedInUrl = 'https://linkedin.example/new' }
        $result = & $save -DatabasePath $resolvedPath -Evidence $evidence -ArchivedHtmlPath "$marker-rejected-new.html"
        if ($result.Action -ne 'Unchanged' -or $result.Reason -ne 'NotPending') { throw 'Non-Pending evidence was not protected.' }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT Status, PartnerUrl, EvidenceHtmlPath FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = ''LinkedIn'' AND RelationshipType = ''ExternalJobListing'';' -Parameters @{ key = $keys.NonPending })
        if ($rows.Count -ne 1 -or $rows[0].Status -ne 'Rejected' -or $rows[0].PartnerUrl -ne "https://jobs.example/$($keys.NonPending)" -or $rows[0].EvidenceHtmlPath -ne "$marker-rejected.html") { throw 'Non-Pending evidence was modified.' }
    }

    Add-JatEvidenceFixture -PartnerKey $keys.Ambiguous -Status 'Pending' -ApplicationId $null -PartnerUrl "https://jobs.example/$($keys.Ambiguous)-one" -EvidencePath "$marker-ambiguous-one.html"
    Add-JatEvidenceFixture -PartnerKey $keys.Ambiguous -Status 'Pending' -ApplicationId $null -PartnerUrl "https://jobs.example/$($keys.Ambiguous)-two" -EvidencePath "$marker-ambiguous-two.html"
    Assert-JatLinkedInEvidenceTest -Name 'An ambiguous key raises a conflict and leaves every matching row unchanged' -Test {
        $evidence = [PSCustomObject]@{ PartnerUrlKey = $keys.Ambiguous; PartnerUrl = "https://jobs.example/$($keys.Ambiguous)-new"; LinkedInUrl = 'https://linkedin.example/new' }
        try {
            [void](& $save -DatabasePath $resolvedPath -Evidence $evidence -ArchivedHtmlPath "$marker-ambiguous-new.html")
            throw 'The ambiguous key was unexpectedly accepted.'
        }catch {
            if ($_.Exception.Message -like 'The ambiguous key was unexpectedly*') { throw }
            if ($_.Exception.Message -notlike '*Ambiguous LinkedIn evidence key*') { throw }
        }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT PartnerUrl, EvidenceHtmlPath, Status, ApplicationId FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = ''LinkedIn'' AND RelationshipType = ''ExternalJobListing'' ORDER BY Id;' -Parameters @{ key = $keys.Ambiguous })
        if ($rows.Count -ne 2 -or $rows[0].PartnerUrl -ne "https://jobs.example/$($keys.Ambiguous)-one" -or $rows[1].PartnerUrl -ne "https://jobs.example/$($keys.Ambiguous)-two" -or $rows[0].EvidenceHtmlPath -ne "$marker-ambiguous-one.html" -or $rows[1].EvidenceHtmlPath -ne "$marker-ambiguous-two.html") {
            throw 'The ambiguous evidence rows were mutated.'
        }
    }
}
finally {
    if ($null -ne $invokeQuery) {
        try {
            foreach ($key in $keys.Values) {
                & $invokeQuery -DatabasePath $resolvedPath -Query "DELETE FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn' AND RelationshipType = 'ExternalJobListing';" -Parameters @{ key = $key } | Out-Null
            }
            if ($createdApplicationId -gt 0) {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE Id = @id AND JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ id = $createdApplicationId; jobTitle = $marker; importMethod = 'Persistence.Applications evidence test' } | Out-Null
            }else {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE JobTitle = @jobTitle AND ImportMethod = @importMethod;' -Parameters @{ jobTitle = $marker; importMethod = 'Persistence.Applications evidence test' } | Out-Null
            }
            Write-Host '[CLEANUP] Removed only uniquely marked evidence/application fixture rows created by this test run, if any.'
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
