[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationRoot,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DatabasePath,
    [switch]$ExecuteWrites
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Parse SuiviCandidatures.ps1 and import only selected function definitions.
# Never dot-source or execute the application entry point.
$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$appScriptPath = Join-Path $sourceRoot 'SuiviCandidatures.ps1'
$resolvedApplicationRoot = [IO.Path]::GetFullPath($ApplicationRoot)
$expectedDatabasePath = [IO.Path]::GetFullPath((Join-Path (Join-Path $resolvedApplicationRoot 'Database') 'candidatures_test.db'))
$resolvedDatabasePath = [IO.Path]::GetFullPath($DatabasePath)
$productionDatabasePath = [IO.Path]::GetFullPath((Join-Path (Join-Path $resolvedApplicationRoot 'Database') 'candidatures.db'))

if (-not [string]::Equals($resolvedDatabasePath, $expectedDatabasePath, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Safety check failed. DatabasePath must be exactly the TEST database: $expectedDatabasePath"
}
if ([string]::Equals($resolvedDatabasePath, $productionDatabasePath, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Safety check failed. The production database is never an allowed target.'
}
if (-not (Test-Path -LiteralPath $resolvedDatabasePath -PathType Leaf)) {
    throw "The explicitly supplied TEST database does not exist: $resolvedDatabasePath"
}
if (-not (Test-Path -LiteralPath $appScriptPath -PathType Leaf)) {
    throw "Application source script not found: $appScriptPath"
}

$script:DbPath = $resolvedDatabasePath
$script:HasLegacyApplicationDate = $false
$script:passed = 0
$script:failed = 0
$script:failures = [System.Collections.Generic.List[string]]::new()
$script:createdMarker = 'JAT-TEST-PERSISTENCE-' + [guid]::NewGuid().ToString('N')
$script:writePhaseStarted = $false

function Assert-JatBusinessCondition {
    param([Parameter(Mandatory)][bool]$Condition, [Parameter(Mandatory)][string]$Message)
    if (-not $Condition) { throw $Message }
}

function Invoke-JatBusinessTest {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } catch {
        $script:failed++
        $script:failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

function New-JatBusinessApplicationData {
    param(
        [Parameter(Mandatory)][string]$Suffix,
        [AllowEmptyString()][string]$Company = '',
        [AllowEmptyString()][string]$Location = '',
        [AllowEmptyString()][string]$Reference = '',
        [AllowEmptyString()][string]$PublishedDate = '',
        [AllowEmptyString()][string]$LinkedInUrl = '',
        [string]$Source = 'JAT Persistence Test'
    )
    [pscustomobject]@{
        Company = $Company
        JobTitle = "$($script:createdMarker)-$Suffix"
        Location = $Location
        Reference = $Reference
        PublishedDate = $PublishedDate
        CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
        Source = $Source
        Status = 'To review'
        RefusalBy = ''
        ImportMethod = 'Persistence test harness'
        HtmlFilePath = "$($script:createdMarker)-$Suffix-main-archive.html"
        ApplyUrl = "https://example.invalid/$($script:createdMarker)/$Suffix"
        LinkedInUrl = $LinkedInUrl
        Republished = $false
        Clic_postuler = $false
    }
}

try {
    Import-Module PSSQLite -ErrorAction Stop
    $tokens = $null
    $parseErrors = $null
    $parsedAst = [System.Management.Automation.Language.Parser]::ParseFile($appScriptPath, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        $messages = ($parseErrors | ForEach-Object { $_.Message }) -join '; '
        throw "SuiviCandidatures.ps1 contains PowerShell parse errors: $messages"
    }

    $requiredFunctions = @(
        'Invoke-DbQuery',
        'Find-ApplicationDuplicate',
        'Find-PotentialApplicationDuplicate',
        'Add-Application',
        'Update-ExistingApplication',
        'Save-LinkedInExternalEvidence',
        'Confirm-LinkedInContentAssociation'
    )
    $functionAsts = @($parsedAst.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $requiredFunctions -contains $node.Name
    }, $true))

    foreach ($functionName in $requiredFunctions) {
        $matches = @($functionAsts | Where-Object { $_.Name -eq $functionName })
        if ($matches.Count -ne 1) { throw "Expected exactly one definition of '$functionName'; found $($matches.Count)." }
        Invoke-Expression $matches[0].Extent.Text
    }

    # Read-only schema and integrity preflight.
    $applicationColumns = @(Invoke-DbQuery -Query 'PRAGMA table_info(Applications);' | ForEach-Object { [string]$_.name })
    $evidenceColumns = @(Invoke-DbQuery -Query 'PRAGMA table_info(AnnouncementLinks);' | ForEach-Object { [string]$_.name })
    $requiredApplicationColumns = @('Id','Company','JobTitle','Location','Reference','PublishedDate','CandidateDate','Source','Status','HtmlFilePath','ApplyUrl','LinkedInUrl','UpdatedAt')
    $requiredEvidenceColumns = @('Id','ApplicationId','PrimarySource','SecondarySource','SecondaryUrl','PartnerName','PartnerUrl','PartnerUrlKey','RelationshipType','Status','EvidenceHtmlPath','UpdatedAt')

    foreach ($column in $requiredApplicationColumns) {
        if ($applicationColumns -notcontains $column) { throw "TEST database schema is missing Applications.$column. No writes were performed." }
    }
    foreach ($column in $requiredEvidenceColumns) {
        if ($evidenceColumns -notcontains $column) { throw "TEST database schema is missing AnnouncementLinks.$column. No writes were performed." }
    }

    $script:HasLegacyApplicationDate = ($applicationColumns -contains 'ApplicationDate')
    $integrity = @(Invoke-DbQuery -Query 'PRAGMA quick_check;')
    if ($integrity.Count -ne 1 -or [string]$integrity[0].quick_check -ne 'ok') {
        throw 'SQLite quick_check did not return exactly one "ok" result. No writes were performed.'
    }

    Write-Host '[PASS] Explicit TEST database path and schema preflight' -ForegroundColor Green
    Write-Host "[INFO] Database: $resolvedDatabasePath"
    Write-Host "[INFO] Legacy ApplicationDate column: $($script:HasLegacyApplicationDate)"
    Write-Host '[INFO] No WPF startup, Initialize-Database, DDL, archive file creation, or production path access.'

    if (-not $ExecuteWrites) {
        Write-Host '[READY] Read-only preflight complete. No INSERT, UPDATE, or DELETE was executed.'
        Write-Host '[READY] The DML suite requires the explicit -ExecuteWrites switch.'
        return
    }

    $script:writePhaseStarted = $true

    # 1. Create a uniquely marked application and validate exact duplicate detection.
    $script:fullApplicationData = New-JatBusinessApplicationData -Suffix 'FULL' -Company 'JAT Test Employer' -Location 'Lyon' -Reference 'JAT-REF-001' -PublishedDate '2026-12-01'

    Invoke-JatBusinessTest -Name 'Add-Application creates one uniquely marked TEST application and returns its ID' -Test {
        $script:fullApplicationId = Add-Application -Data $script:fullApplicationData
        Assert-JatBusinessCondition -Condition ($script:fullApplicationId -gt 0) -Message 'Add-Application did not return a positive ID.'
        $row = @(Invoke-DbQuery -Query 'SELECT Id, Status, HtmlFilePath FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:fullApplicationId })
        Assert-JatBusinessCondition -Condition ($row.Count -eq 1) -Message 'Created application could not be read back.'
        Assert-JatBusinessCondition -Condition ([string]$row[0].Status -eq 'To review') -Message 'Unexpected initial status.'
        Assert-JatBusinessCondition -Condition ([string]$row[0].HtmlFilePath -eq $script:fullApplicationData.HtmlFilePath) -Message 'Main archive marker was not stored.'
    }

    Invoke-JatBusinessTest -Name 'Find-ApplicationDuplicate detects the exact six-field match and honours ExcludeId' -Test {
        $duplicate = Find-ApplicationDuplicate -Data $script:fullApplicationData
        Assert-JatBusinessCondition -Condition ($null -ne $duplicate -and [int]$duplicate.Id -eq $script:fullApplicationId) -Message 'Exact duplicate was not detected.'
        $excluded = Find-ApplicationDuplicate -Data $script:fullApplicationData -ExcludeId $script:fullApplicationId
        Assert-JatBusinessCondition -Condition ($null -eq $excluded) -Message 'ExcludeId did not exclude the matching application.'
    }

    # 2. Incomplete identity details should produce a potential-duplicate warning.
    $script:incompleteData = New-JatBusinessApplicationData -Suffix 'INCOMPLETE'
    # This fixture must start with an empty ApplyUrl so the first enrichment
    # proves that Update-ExistingApplication fills it before the preservation check.
    $script:incompleteData.ApplyUrl = ''
    Invoke-JatBusinessTest -Name 'Find-PotentialApplicationDuplicate warns on same title/source with incomplete identity fields' -Test {
        $script:incompleteApplicationId = Add-Application -Data $script:incompleteData
        Assert-JatBusinessCondition -Condition ($script:incompleteApplicationId -gt 0) -Message 'Incomplete test application was not created.'
        $candidate = [pscustomobject]@{
            Company = 'New Employer'
            JobTitle = $script:incompleteData.JobTitle
            Location = 'Lyon'
            Reference = 'NEW-REF'
            PublishedDate = '2026-12-02'
            Source = $script:incompleteData.Source
        }
        $potential = Find-PotentialApplicationDuplicate -Data $candidate
        Assert-JatBusinessCondition -Condition ($null -ne $potential -and [int]$potential.Id -eq $script:incompleteApplicationId) -Message 'Potential duplicate was not detected.'
    }

    # 3. Update fills blank fields and preserves populated values.
    Invoke-JatBusinessTest -Name 'Update-ExistingApplication fills empty fields without overwriting populated fields' -Test {
        $enrichment = [pscustomobject]@{
            Company = 'Enriched Employer'
            Location = 'Villeurbanne'
            Reference = 'ENRICH-001'
            PublishedDate = '2026-12-03'
            ApplyUrl = 'https://example.invalid/enriched-apply'
            LinkedInUrl = 'https://www.linkedin.com/jobs/view/1234567890'
        }
        Update-ExistingApplication -ApplicationId $script:incompleteApplicationId -Data $enrichment
        $afterFirstUpdate = @(Invoke-DbQuery -Query 'SELECT Company, Location, Reference, PublishedDate, ApplyUrl, LinkedInUrl FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:incompleteApplicationId })
        Assert-JatBusinessCondition -Condition ([string]$afterFirstUpdate[0].Company -eq 'Enriched Employer') -Message 'Company was not filled.'
        Assert-JatBusinessCondition -Condition ([string]$afterFirstUpdate[0].Location -eq 'Villeurbanne') -Message 'Location was not filled.'
        Assert-JatBusinessCondition -Condition ([string]$afterFirstUpdate[0].Reference -eq 'ENRICH-001') -Message 'Reference was not filled.'
        Assert-JatBusinessCondition -Condition ([string]$afterFirstUpdate[0].PublishedDate -eq '2026-12-03') -Message 'PublishedDate was not filled.'
        $differentValues = [pscustomobject]@{
            Company = 'Must Not Replace'
            Location = 'Must Not Replace'
            Reference = 'MUST-NOT-REPLACE'
            PublishedDate = '2099-01-01'
            ApplyUrl = 'https://example.invalid/must-not-replace'
            LinkedInUrl = 'https://www.linkedin.com/jobs/view/9999999999'
        }
        Update-ExistingApplication -ApplicationId $script:incompleteApplicationId -Data $differentValues
        $afterSecondUpdate = @(Invoke-DbQuery -Query 'SELECT Company, Location, Reference, PublishedDate, ApplyUrl, LinkedInUrl FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:incompleteApplicationId })
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].Company -eq 'Enriched Employer') -Message 'Existing Company was overwritten.'
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].Location -eq 'Villeurbanne') -Message 'Existing Location was overwritten.'
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].Reference -eq 'ENRICH-001') -Message 'Existing Reference was overwritten.'
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].PublishedDate -eq '2026-12-03') -Message 'Existing PublishedDate was overwritten.'
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].ApplyUrl -eq 'https://example.invalid/enriched-apply') -Message 'Existing ApplyUrl was overwritten.'
        Assert-JatBusinessCondition -Condition ([string]$afterSecondUpdate[0].LinkedInUrl -eq 'https://www.linkedin.com/jobs/view/1234567890') -Message 'Existing LinkedInUrl was overwritten.'
    }

    # 4. Save Pending evidence twice; it must remain one row and retain the first archive.
    $script:externalApplicationData = New-JatBusinessApplicationData -Suffix 'EXTERNAL-TARGET' -Company 'Existing Employer' -Location '' -Reference 'EXT-REF' -PublishedDate '2026-12-04' -Source 'Company website'
    Invoke-JatBusinessTest -Name 'Save-LinkedInExternalEvidence creates Pending evidence and refresh is idempotent' -Test {
        $script:externalApplicationId = Add-Application -Data $script:externalApplicationData
        Assert-JatBusinessCondition -Condition ($script:externalApplicationId -gt 0) -Message 'External target application was not created.'

        $script:evidenceKey = "$($script:createdMarker)-EXTERNAL-KEY"
        $script:evidenceData = [pscustomobject]@{
            PartnerUrl = "https://example.invalid/jobs/$($script:createdMarker)"
            PartnerUrlKey = $script:evidenceKey
            LinkedInUrl = "https://www.linkedin.com/jobs/view/$($script:createdMarker)"
        }
        $script:firstEvidenceArchive = "$($script:createdMarker)-linkedin-evidence-first.html"
        $secondEvidenceArchive = "$($script:createdMarker)-linkedin-evidence-second.html"

        Save-LinkedInExternalEvidence -Evidence $script:evidenceData -ArchivedHtmlPath $script:firstEvidenceArchive -Application $null
        Save-LinkedInExternalEvidence -Evidence $script:evidenceData -ArchivedHtmlPath $secondEvidenceArchive -Application $null

        # Supplying an application to refresh an already-Pending row must not
        # bypass the separate human-confirmation transaction.
        $externalApplication = @(Invoke-DbQuery -Query 'SELECT Id, Source, Company FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:externalApplicationId })
        Save-LinkedInExternalEvidence -Evidence $script:evidenceData -ArchivedHtmlPath $secondEvidenceArchive -Application ([pscustomobject]@{ Id = [int]$externalApplication[0].Id; Source = [string]$externalApplication[0].Source; Company = [string]$externalApplication[0].Company })

        $evidenceRows = @(Invoke-DbQuery -Query "SELECT Id, ApplicationId, Status, EvidenceHtmlPath FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn';" -Parameters @{ key = $script:evidenceKey })
        Assert-JatBusinessCondition -Condition ($evidenceRows.Count -eq 1) -Message "Expected one evidence row after repeated save; found $($evidenceRows.Count)."
        Assert-JatBusinessCondition -Condition ([string]$evidenceRows[0].Status -eq 'Pending') -Message 'Evidence did not remain Pending before human confirmation.'
        Assert-JatBusinessCondition -Condition ($null -eq $evidenceRows[0].ApplicationId -or $evidenceRows[0].ApplicationId -is [DBNull]) -Message 'Pending evidence unexpectedly has an ApplicationId.'
        Assert-JatBusinessCondition -Condition ([string]$evidenceRows[0].EvidenceHtmlPath -eq $script:firstEvidenceArchive) -Message 'The original evidence archive path was not preserved.'
        $script:externalEvidenceId = [int]$evidenceRows[0].Id
    }

    Invoke-JatBusinessTest -Name 'A declined association leaves LinkedIn evidence Pending and unassigned' -Test {
        $pending = @(Invoke-DbQuery -Query 'SELECT Status, ApplicationId FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $script:externalEvidenceId })
        Assert-JatBusinessCondition -Condition ([string]$pending[0].Status -eq 'Pending') -Message 'Evidence status changed without confirmation.'
        Assert-JatBusinessCondition -Condition ($null -eq $pending[0].ApplicationId -or $pending[0].ApplicationId -is [DBNull]) -Message 'Evidence was assigned without confirmation.'
    }

    # 5. Confirm association. Existing Company survives; blank Location and LinkedInUrl may be filled.
    Invoke-JatBusinessTest -Name 'Confirm-LinkedInContentAssociation links evidence and preserves both archive references' -Test {
        $linkedinData = [pscustomobject]@{
            Company = 'Different LinkedIn Company'
            Location = 'Lyon'
            LinkedInUrl = [string]$script:evidenceData.LinkedInUrl
        }
        $association = Confirm-LinkedInContentAssociation -ApplicationId $script:externalApplicationId -AnnouncementLinkId $script:externalEvidenceId -LinkedInData $linkedinData
        Assert-JatBusinessCondition -Condition ($association.Success -eq $true) -Message 'Association function did not report success.'

        $application = @(Invoke-DbQuery -Query 'SELECT Company, Location, LinkedInUrl, HtmlFilePath FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:externalApplicationId })
        $evidence = @(Invoke-DbQuery -Query 'SELECT ApplicationId, Status, EvidenceHtmlPath FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = $script:externalEvidenceId })
        Assert-JatBusinessCondition -Condition ([string]$application[0].Company -eq 'Existing Employer') -Message 'Association overwrote the existing Company.'
        Assert-JatBusinessCondition -Condition ([string]$application[0].Location -eq 'Lyon') -Message 'Association did not fill the empty Location.'
        Assert-JatBusinessCondition -Condition ([string]$application[0].LinkedInUrl -eq [string]$script:evidenceData.LinkedInUrl) -Message 'Association did not fill LinkedInUrl.'
        Assert-JatBusinessCondition -Condition ([string]$application[0].HtmlFilePath -eq $script:externalApplicationData.HtmlFilePath) -Message 'Main HTML archive reference changed.'
        Assert-JatBusinessCondition -Condition ([int]$evidence[0].ApplicationId -eq $script:externalApplicationId) -Message 'Evidence was not linked to the target application.'
        Assert-JatBusinessCondition -Condition ([string]$evidence[0].Status -eq 'Linked') -Message 'Evidence status is not Linked.'
        Assert-JatBusinessCondition -Condition ([string]$evidence[0].EvidenceHtmlPath -eq $script:firstEvidenceArchive) -Message 'LinkedIn evidence archive reference changed.'
    }

    # 6. LinkedIn applications are not valid association targets.
    Invoke-JatBusinessTest -Name 'Confirm-LinkedInContentAssociation rejects a LinkedIn application target' -Test {
        $script:linkedinTargetData = New-JatBusinessApplicationData -Suffix 'LINKEDIN-TARGET' -Company 'LinkedIn Employer' -Source 'LinkedIn'
        $script:linkedinTargetId = Add-Application -Data $script:linkedinTargetData
        $pendingKey = "$($script:createdMarker)-LINKEDIN-TARGET-KEY"
        $pendingEvidence = [pscustomobject]@{
            PartnerUrl = "https://example.invalid/linkedin-target/$($script:createdMarker)"
            PartnerUrlKey = $pendingKey
            LinkedInUrl = "https://www.linkedin.com/jobs/view/$($script:createdMarker)-target"
        }
        Save-LinkedInExternalEvidence -Evidence $pendingEvidence -ArchivedHtmlPath "$($script:createdMarker)-linkedin-target-evidence.html" -Application $null
        $pendingRow = @(Invoke-DbQuery -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn';" -Parameters @{ key = $pendingKey })
        $thrown = $false
        try {
            Confirm-LinkedInContentAssociation -ApplicationId $script:linkedinTargetId -AnnouncementLinkId ([int]$pendingRow[0].Id) -LinkedInData ([pscustomobject]@{ Company = 'Should Not Apply'; Location = 'Lyon'; LinkedInUrl = $pendingEvidence.LinkedInUrl }) | Out-Null
        } catch {
            $thrown = $true
        }
        Assert-JatBusinessCondition -Condition $thrown -Message 'LinkedIn target was not rejected.'
        $unchangedEvidence = @(Invoke-DbQuery -Query 'SELECT Status, ApplicationId FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = [int]$pendingRow[0].Id })
        Assert-JatBusinessCondition -Condition ([string]$unchangedEvidence[0].Status -eq 'Pending') -Message 'Rejected association changed evidence status.'
        Assert-JatBusinessCondition -Condition ($null -eq $unchangedEvidence[0].ApplicationId -or $unchangedEvidence[0].ApplicationId -is [DBNull]) -Message 'Rejected association assigned the evidence.'
    }

    # 7. Force the evidence-link step to fail after target UPDATE; transaction must roll back.
    Invoke-JatBusinessTest -Name 'Confirm-LinkedInContentAssociation rolls back enrichment when evidence belongs elsewhere' -Test {
        $script:rollbackTargetData = New-JatBusinessApplicationData -Suffix 'ROLLBACK-TARGET' -Source 'Company website'
        $script:rollbackTargetId = Add-Application -Data $script:rollbackTargetData
        $script:evidenceOwnerData = New-JatBusinessApplicationData -Suffix 'ROLLBACK-OWNER' -Company 'Evidence Owner' -Source 'Company website'
        $script:evidenceOwnerId = Add-Application -Data $script:evidenceOwnerData

        $owner = @(Invoke-DbQuery -Query 'SELECT Id, Source, Company FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:evidenceOwnerId })
        $ownerEvidence = [pscustomobject]@{
            PartnerUrl = "https://example.invalid/rollback/$($script:createdMarker)"
            PartnerUrlKey = "$($script:createdMarker)-ROLLBACK-KEY"
            LinkedInUrl = "https://www.linkedin.com/jobs/view/$($script:createdMarker)-rollback"
        }
        Save-LinkedInExternalEvidence -Evidence $ownerEvidence -ArchivedHtmlPath "$($script:createdMarker)-rollback-evidence.html" -Application ([pscustomobject]@{ Id = [int]$owner[0].Id; Source = [string]$owner[0].Source; Company = [string]$owner[0].Company })

        $ownerEvidenceRow = @(Invoke-DbQuery -Query 'SELECT Id, ApplicationId, Status FROM AnnouncementLinks WHERE PartnerUrlKey = @key;' -Parameters @{ key = $ownerEvidence.PartnerUrlKey })
        Assert-JatBusinessCondition -Condition ([int]$ownerEvidenceRow[0].ApplicationId -eq $script:evidenceOwnerId) -Message 'Precondition failed: evidence is not assigned to the owner application.'

        $thrown = $false
        try {
            Confirm-LinkedInContentAssociation -ApplicationId $script:rollbackTargetId -AnnouncementLinkId ([int]$ownerEvidenceRow[0].Id) -LinkedInData ([pscustomobject]@{ Company = 'Must Roll Back'; Location = 'Must Roll Back'; LinkedInUrl = 'https://www.linkedin.com/jobs/view/rollback' }) | Out-Null
        } catch {
            $thrown = $true
        }
        Assert-JatBusinessCondition -Condition $thrown -Message 'Association unexpectedly succeeded for evidence owned by another application.'

        $targetAfterFailure = @(Invoke-DbQuery -Query 'SELECT Company, Location, LinkedInUrl FROM Applications WHERE Id = @id;' -Parameters @{ id = $script:rollbackTargetId })
        $evidenceAfterFailure = @(Invoke-DbQuery -Query 'SELECT ApplicationId, Status FROM AnnouncementLinks WHERE Id = @id;' -Parameters @{ id = [int]$ownerEvidenceRow[0].Id })
        Assert-JatBusinessCondition -Condition ([string]::IsNullOrWhiteSpace([string]$targetAfterFailure[0].Company)) -Message 'Rollback failed: target Company was modified.'
        Assert-JatBusinessCondition -Condition ([string]::IsNullOrWhiteSpace([string]$targetAfterFailure[0].Location)) -Message 'Rollback failed: target Location was modified.'
        Assert-JatBusinessCondition -Condition ([string]::IsNullOrWhiteSpace([string]$targetAfterFailure[0].LinkedInUrl)) -Message 'Rollback failed: target LinkedInUrl was modified.'
        Assert-JatBusinessCondition -Condition ([int]$evidenceAfterFailure[0].ApplicationId -eq $script:evidenceOwnerId) -Message 'Rollback failed: evidence ownership changed.'
        Assert-JatBusinessCondition -Condition ([string]$evidenceAfterFailure[0].Status -eq 'Linked') -Message 'Rollback failed: evidence status changed.'
    }
}
finally {
    if ($script:writePhaseStarted) {
        Write-Host '[CLEANUP] Removing only rows carrying this run-specific marker.'
        try {
            Invoke-DbQuery -Query @'
DELETE FROM AnnouncementLinks
WHERE PartnerUrlKey LIKE @marker || '%'
   OR EvidenceHtmlPath LIKE @marker || '%';
'@ -Parameters @{ marker = $script:createdMarker } | Out-Null

            Invoke-DbQuery -Query @'
DELETE FROM Applications
WHERE HtmlFilePath LIKE @marker || '%';
'@ -Parameters @{ marker = $script:createdMarker } | Out-Null

            $remainingEvidence = @(Invoke-DbQuery -Query @'
SELECT Id FROM AnnouncementLinks
WHERE PartnerUrlKey LIKE @marker || '%'
   OR EvidenceHtmlPath LIKE @marker || '%';
'@ -Parameters @{ marker = $script:createdMarker })
            $remainingApplications = @(Invoke-DbQuery -Query @'
SELECT Id FROM Applications
WHERE HtmlFilePath LIKE @marker || '%';
'@ -Parameters @{ marker = $script:createdMarker })

            if ($remainingEvidence.Count -gt 0 -or $remainingApplications.Count -gt 0) {
                throw "Cleanup verification failed. Remaining evidence=$($remainingEvidence.Count), applications=$($remainingApplications.Count). Marker: $($script:createdMarker)"
            }
            Write-Host '[PASS] Cleanup removed all rows created by this run; no archive files were created or deleted.' -ForegroundColor Green
        } catch {
            $script:failed++
            $script:failures.Add("Cleanup : $($_.Exception.Message)")
            Write-Host "[FAIL] Cleanup : $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "[ACTION REQUIRED] Preserve this marker for manual, narrowly scoped cleanup: $($script:createdMarker)" -ForegroundColor Yellow
        }
    }

}

if ($ExecuteWrites) {
    Write-Host ''
    Write-Host '========================================'
    Write-Host ' Persistence business test summary'
    Write-Host '========================================'
    Write-Host "Passed: $script:passed"
    Write-Host "Failed: $script:failed"
    if ($script:failures.Count -gt 0) {
        $script:failures | ForEach-Object { Write-Host " - $_" -ForegroundColor Red }
    }
    if ($script:failed -gt 0) { throw "Persistence business tests failed: $script:failed." }
}
