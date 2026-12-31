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
$confirm = $commands['Confirm-JatLinkedInEvidenceAssociation']

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()
$marker = 'JAT-CONFIRM-LINKEDIN-' + [guid]::NewGuid().ToString('N')
$applicationIds = [System.Collections.Generic.List[int]]::new()
$evidenceIds = [System.Collections.Generic.List[int]]::new()

function Assert-JatLinkedInAssociationTest {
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

function New-JatAssociationApplication {
    param(
        [Parameter(Mandatory)][string]$JobTitle,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Company,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Location,
        [Parameter(Mandatory)][string]$Source,
        [AllowEmptyString()][string]$LinkedInUrl = ''
    )
    $data = [PSCustomObject]@{
        Company = $Company
        JobTitle = $JobTitle
        Location = $Location
        Reference = ''
        PublishedDate = ''
        CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
        Source = $Source
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = 'Persistence.Applications association test'
        HtmlFilePath = "$marker-$JobTitle.html"
        ApplyUrl = ''
        LinkedInUrl = $LinkedInUrl
        Republished = $false
        Clic_postuler = $false
    }
    $created = & $script:add -DatabasePath $script:resolvedPath -Data $data
    if ($null -eq $created -or -not $created.Success -or -not $created.Created -or [int]$created.ApplicationId -le 0) {
        throw "Could not create association test application '$JobTitle'."
    }
    $script:applicationIds.Add([int]$created.ApplicationId)
    return [int]$created.ApplicationId
}

function New-JatAssociationEvidence {
    param(
        [Parameter(Mandatory)][string]$Status,
        [AllowNull()][object]$ApplicationId = $null,
        [string]$SecondarySource = 'LinkedIn',
        [string]$RelationshipType = 'ExternalJobListing'
    )
    $appValue = if ($null -eq $ApplicationId) { [DBNull]::Value }else { [int]$ApplicationId }
    $key = "$marker-EVIDENCE-$([guid]::NewGuid().ToString('N'))"
    & $script:invokeQuery -DatabasePath $script:resolvedPath -Query @'
INSERT INTO AnnouncementLinks (
    ApplicationId, PrimarySource, SecondarySource, PartnerUrl, PartnerUrlKey,
    RelationshipType, Status, EvidenceHtmlPath
)
VALUES (
    @applicationId, 'Test original source', @secondarySource, @partnerUrl, @partnerKey,
    @relationshipType, @status, @evidencePath
);
'@ -Parameters @{
        applicationId = $appValue
        secondarySource = $SecondarySource
        partnerUrl = "https://jobs.example/$key"
        partnerKey = $key
        relationshipType = $RelationshipType
        status = $Status
        evidencePath = "$key.html"
    } | Out-Null
    $rows = @(& $script:invokeQuery -DatabasePath $script:resolvedPath -Query @'
SELECT Id
FROM AnnouncementLinks
WHERE PartnerUrlKey = @partnerKey
  AND SecondarySource = @secondarySource
  AND RelationshipType = @relationshipType
ORDER BY Id DESC
LIMIT 1;
'@ -Parameters @{ partnerKey = $key; secondarySource = $SecondarySource; relationshipType = $RelationshipType })
    if ($rows.Count -ne 1) { throw "Could not retrieve the evidence fixture ID for key '$key'." }
    $id = [int]$rows[0].Id
    $script:evidenceIds.Add($id)
    return $id
}

function Assert-JatExpectedAssociationFailure {
    param(
        [Parameter(Mandatory)][int]$ApplicationId,
        [Parameter(Mandatory)][int]$EvidenceId,
        [Parameter(Mandatory)][object]$LinkedInData,
        [Parameter(Mandatory)][string]$ExpectedMessage,
        [bool]$HumanConfirmed = $true
    )
    try {
        [void](& $script:confirm -DatabasePath $script:resolvedPath -ApplicationId $ApplicationId -AnnouncementLinkId $EvidenceId -LinkedInData $LinkedInData -HumanConfirmed $HumanConfirmed)
        throw 'The association unexpectedly succeeded.'
    }catch {
        if ($_.Exception.Message -eq 'The association unexpectedly succeeded.') { throw }
        if ($_.Exception.Message -notlike "*$ExpectedMessage*") { throw }
    }
}

try {
    if (-not $ExecuteWrites) {
        throw 'This test performs real writes in the TEST database. Supply -ExecuteWrites to continue.'
    }

    $script:resolvedPath = $resolvedPath
    $script:add = $add
    $script:invokeQuery = $invokeQuery
    $script:confirm = $confirm

    $targetId = New-JatAssociationApplication -JobTitle "$marker-target" -Company 'Existing Company' -Location '' -Source 'Company ATS' -LinkedInUrl ''
    $otherId = New-JatAssociationApplication -JobTitle "$marker-other" -Company 'Other Company' -Location 'Dijon' -Source 'Company ATS'
    $linkedinTargetId = New-JatAssociationApplication -JobTitle "$marker-linkedin" -Company '' -Location '' -Source 'LinkedIn'
    $successEvidenceId = New-JatAssociationEvidence -Status 'Pending'
    $otherAssignedEvidenceId = New-JatAssociationEvidence -Status 'Pending' -ApplicationId $otherId
    $wrongSourceEvidenceId = New-JatAssociationEvidence -Status 'Pending' -SecondarySource 'France Travail'
    $wrongRelationshipEvidenceId = New-JatAssociationEvidence -Status 'Pending' -RelationshipType 'PartnerRedirect'
    $rejectedEvidenceId = New-JatAssociationEvidence -Status 'Rejected'
    $rollbackEvidenceId = New-JatAssociationEvidence -Status 'Pending'

    $incoming = [PSCustomObject]@{
        Company = 'New Company must not overwrite'
        Location = ' Lyon '
        LinkedInUrl = ' https://www.linkedin.com/jobs/view/association-test/ '
    }

    Assert-JatLinkedInAssociationTest -Name 'Human confirmation guard rejects a call without confirmation' -Test {
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId $successEvidenceId -LinkedInData $incoming -ExpectedMessage 'explicit human confirmation' -HumanConfirmed $false
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT ApplicationId, Status FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $successEvidenceId })
        if ($rows[0].Status -ne 'Pending' -or $null -ne $rows[0].ApplicationId -and $rows[0].ApplicationId -isnot [DBNull]) { throw 'Evidence changed despite missing human confirmation.' }
    }

    Assert-JatLinkedInAssociationTest -Name 'Confirmed association enriches only empty fields and links evidence atomically' -Test {
        $result = & $confirm -DatabasePath $resolvedPath -ApplicationId $targetId -AnnouncementLinkId $successEvidenceId -LinkedInData $incoming -LinkedInUrlFallback 'https://linkedin.example/fallback' -HumanConfirmed $true
        if (-not $result.Success -or $result.ApplicationId -ne $targetId -or $result.AnnouncementLinkId -ne $successEvidenceId -or $result.Company -ne 'Existing Company' -or $result.Source -ne 'Company ATS') {
            throw 'The confirmation result did not return the final application identity.'
        }
        if (@($result.UpdatedFields) -join ',' -ne 'Location,LinkedInUrl') { throw "Unexpected updated fields: $(@($result.UpdatedFields) -join ',')." }
        $apps = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT Company, Location, LinkedInUrl, Source FROM Applications WHERE Id = @id;' -Parameters @{ id = $targetId })
        $links = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT ApplicationId, PrimarySource, PartnerName, Status FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $successEvidenceId })
        if ($apps[0].Company -ne 'Existing Company' -or $apps[0].Location -ne 'Lyon' -or $apps[0].LinkedInUrl -ne 'https://www.linkedin.com/jobs/view/association-test/' -or $apps[0].Source -ne 'Company ATS') {
            throw 'Application fields were not enriched according to the empty-only policy.'
        }
        if ([int]$links[0].ApplicationId -ne $targetId -or $links[0].PrimarySource -ne 'Company ATS' -or $links[0].PartnerName -ne 'Existing Company' -or $links[0].Status -ne 'Linked') {
            throw 'Evidence was not linked with the final application identity.'
        }
    }

    Assert-JatLinkedInAssociationTest -Name 'Retrying the same confirmed association is idempotent' -Test {
        $result = & $confirm -DatabasePath $resolvedPath -ApplicationId $targetId -AnnouncementLinkId $successEvidenceId -LinkedInData $incoming -HumanConfirmed $true
        if (-not $result.Success -or @($result.UpdatedFields).Count -ne 0) { throw 'Retry did not remain idempotent.' }
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT ApplicationId, Status FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $successEvidenceId })
        if ([int]$rows[0].ApplicationId -ne $targetId -or $rows[0].Status -ne 'Linked') { throw 'Retry changed the linked evidence unexpectedly.' }
    }

    Assert-JatLinkedInAssociationTest -Name 'LinkedIn applications are rejected as association targets' -Test {
        Assert-JatExpectedAssociationFailure -ApplicationId $linkedinTargetId -EvidenceId $successEvidenceId -LinkedInData $incoming -ExpectedMessage 'already a LinkedIn application'
    }

    Assert-JatLinkedInAssociationTest -Name 'Evidence assigned to another application is rejected without changing either record' -Test {
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId $otherAssignedEvidenceId -LinkedInData $incoming -ExpectedMessage 'already assigned to another application'
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT ApplicationId, Status FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $otherAssignedEvidenceId })
        if ([int]$rows[0].ApplicationId -ne $otherId -or $rows[0].Status -ne 'Pending') { throw 'Evidence assigned to another application was modified.' }
    }

    Assert-JatLinkedInAssociationTest -Name 'Wrong evidence source, relationship type and status are rejected' -Test {
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId $wrongSourceEvidenceId -LinkedInData $incoming -ExpectedMessage 'not LinkedIn external-job evidence'
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId $wrongRelationshipEvidenceId -LinkedInData $incoming -ExpectedMessage 'not LinkedIn external-job evidence'
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId $rejectedEvidenceId -LinkedInData $incoming -ExpectedMessage 'unsupported status'
    }

    Assert-JatLinkedInAssociationTest -Name 'Failed evidence validation rolls back all preceding application enrichment' -Test {
        $emptyTargetId = New-JatAssociationApplication -JobTitle "$marker-rollback" -Company '' -Location '' -Source 'Company ATS'
        Assert-JatExpectedAssociationFailure -ApplicationId $emptyTargetId -EvidenceId $otherAssignedEvidenceId -LinkedInData $incoming -ExpectedMessage 'already assigned to another application'
        $rows = @(& $invokeQuery -DatabasePath $resolvedPath -Query 'SELECT Company, Location, LinkedInUrl FROM Applications WHERE Id = @id;' -Parameters @{ id = $emptyTargetId })
        if ($rows[0].Company -ne '' -or $rows[0].Location -ne '' -or $rows[0].LinkedInUrl -ne '') { throw 'Application enrichment was not rolled back after invalid evidence.' }
    }

    Assert-JatLinkedInAssociationTest -Name 'Missing application and missing evidence are rejected' -Test {
        Assert-JatExpectedAssociationFailure -ApplicationId 2147483000 -EvidenceId $successEvidenceId -LinkedInData $incoming -ExpectedMessage 'was not found'
        Assert-JatExpectedAssociationFailure -ApplicationId $targetId -EvidenceId 2147483000 -LinkedInData $incoming -ExpectedMessage 'was not found'
    }
}
finally {
    if ($null -ne $invokeQuery) {
        try {
            foreach ($id in $evidenceIds) {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $id } | Out-Null
            }
            foreach ($id in $applicationIds) {
                & $invokeQuery -DatabasePath $resolvedPath -Query 'DELETE FROM Applications WHERE Id = @id AND ImportMethod = @importMethod AND JobTitle LIKE @marker;' -Parameters @{ id = $id; importMethod = 'Persistence.Applications association test'; marker = "$marker%" } | Out-Null
            }
            Write-Host '[CLEANUP] Removed only uniquely tracked association fixture rows created by this test run, if any.'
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
if ($passed -ne 8) {
    Write-Host "Expected 8 assertions, observed $passed."
    exit 1
}
exit 0
