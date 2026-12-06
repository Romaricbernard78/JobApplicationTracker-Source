Set-StrictMode -Version Latest

function Invoke-JatAssociationQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )
    return & $QueryCommand -DataSource $DataSource -Query $Query -Parameters $Parameters
}

function Get-JatPendingLinkedInEvidence {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand,[string]$PartnerUrlKey)
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) { return @() }
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id, SecondaryUrl, EvidenceHtmlPath, PartnerUrl FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' AND Status='Pending' ORDER BY Id DESC;" -Parameters @{ key=$PartnerUrlKey })
}

function Get-JatLinkedInEvidenceIdByPartnerKey {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand,[string]$PartnerUrlKey)
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) { return 0 }
    $rows = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' ORDER BY Id DESC LIMIT 1;" -Parameters @{ key=$PartnerUrlKey })
    if ($rows.Count -eq 0) { return 0 }
    return [int]$rows[0].Id
}

function Confirm-JatLinkedInContentAssociation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$ApplicationId,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$AnnouncementLinkId,
        [Parameter(Mandatory)][scriptblock]$TransactionCommand,
        [Parameter(Mandatory)][object]$LinkedInData,
        [Parameter()][AllowEmptyString()][string]$LinkedInUrlFallback = ''
    )

    $applicationIdValue = $ApplicationId
    $announcementLinkIdValue = $AnnouncementLinkId
    $linkedinDataValue = $LinkedInData
    $linkedinUrlFallbackValue = $LinkedInUrlFallback

    $operations = {
        param($Connection, $Transaction)

        $applicationCommand = $Connection.CreateCommand()
        $applicationCommand.Transaction = $Transaction
        $applicationCommand.CommandText = @'
SELECT Company, Source
FROM Applications
WHERE Id = @applicationId;
'@
        [void]$applicationCommand.Parameters.AddWithValue('@applicationId', $applicationIdValue)
        $applicationReader = $applicationCommand.ExecuteReader()
        if (-not $applicationReader.Read()) {
            $applicationReader.Close()
            $applicationCommand.Dispose()
            throw "Application $applicationIdValue was not found."
        }
        $currentSource = [string]$applicationReader['Source']
        $applicationReader.Close()
        $applicationCommand.Dispose()

        if ([string]::IsNullOrWhiteSpace($currentSource)) {
            throw "Application $applicationIdValue has no source."
        }
        if ($currentSource -ieq 'LinkedIn') {
            throw "Application $applicationIdValue is already a LinkedIn application. Content association is only allowed with external applications."
        }

        $linkedinCompany = [string]$linkedinDataValue.Company
        $linkedinLocation = [string]$linkedinDataValue.Location
        $linkedinUrl = [string]$linkedinDataValue.LinkedInUrl
        if ([string]::IsNullOrWhiteSpace($linkedinUrl)) {
            $linkedinUrl = $linkedinUrlFallbackValue
        }

        $updateApplicationCommand = $Connection.CreateCommand()
        $updateApplicationCommand.Transaction = $Transaction
        $updateApplicationCommand.CommandText = @'
UPDATE Applications
SET Company = CASE
        WHEN Company IS NULL OR TRIM(Company) = ''
        THEN NULLIF(@company, '')
        ELSE Company
    END,
    Location = CASE
        WHEN Location IS NULL OR TRIM(Location) = ''
        THEN NULLIF(@location, '')
        ELSE Location
    END,
    LinkedInUrl = CASE
        WHEN LinkedInUrl IS NULL OR TRIM(LinkedInUrl) = ''
        THEN NULLIF(@linkedinUrl, '')
        ELSE LinkedInUrl
    END,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @applicationId;
'@
        [void]$updateApplicationCommand.Parameters.AddWithValue('@company', $linkedinCompany)
        [void]$updateApplicationCommand.Parameters.AddWithValue('@location', $linkedinLocation)
        [void]$updateApplicationCommand.Parameters.AddWithValue('@linkedinUrl', $linkedinUrl)
        [void]$updateApplicationCommand.Parameters.AddWithValue('@applicationId', $applicationIdValue)
        $applicationRows = $updateApplicationCommand.ExecuteNonQuery()
        $updateApplicationCommand.Dispose()
        if ($applicationRows -ne 1) {
            throw "Application update failed for ID $applicationIdValue."
        }

        $finalCommand = $Connection.CreateCommand()
        $finalCommand.Transaction = $Transaction
        $finalCommand.CommandText = @'
SELECT Company, Source
FROM Applications
WHERE Id = @applicationId;
'@
        [void]$finalCommand.Parameters.AddWithValue('@applicationId', $applicationIdValue)
        $finalReader = $finalCommand.ExecuteReader()
        if (-not $finalReader.Read()) {
            $finalReader.Close()
            $finalCommand.Dispose()
            throw "Application $applicationIdValue could not be retrieved after update."
        }
        $finalCompany = [string]$finalReader['Company']
        $finalSource = [string]$finalReader['Source']
        $finalReader.Close()
        $finalCommand.Dispose()

        $linkCommand = $Connection.CreateCommand()
        $linkCommand.Transaction = $Transaction
        $linkCommand.CommandText = @'
UPDATE AnnouncementLinks
SET ApplicationId = @applicationId,
    PrimarySource = @primarySource,
    PartnerName = @partnerName,
    Status = 'Linked',
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @announcementLinkId
  AND SecondarySource = 'LinkedIn'
  AND Status IN ('Pending', 'Linked')
  AND (ApplicationId IS NULL OR ApplicationId = @applicationId);
'@
        [void]$linkCommand.Parameters.AddWithValue('@applicationId', $applicationIdValue)
        [void]$linkCommand.Parameters.AddWithValue('@primarySource', $finalSource)
        [void]$linkCommand.Parameters.AddWithValue('@partnerName', $finalCompany)
        [void]$linkCommand.Parameters.AddWithValue('@announcementLinkId', $announcementLinkIdValue)
        $linkRows = $linkCommand.ExecuteNonQuery()
        $linkCommand.Dispose()
        if ($linkRows -ne 1) {
            throw "LinkedIn evidence $announcementLinkIdValue could not be linked. It may be missing, invalid, or already assigned to another application."
        }

        return [PSCustomObject]@{
            Success = $true
            ApplicationId = $applicationIdValue
            AnnouncementLinkId = $announcementLinkIdValue
            Company = $finalCompany
            Source = $finalSource
        }
    }.GetNewClosure()

    return & $TransactionCommand -DataSource $DataSource -Operations $operations
}

function Get-JatExternalLinkedInTargetRows {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand)
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id, Source, Company, JobTitle, Location, ApplyUrl, HtmlFilePath FROM Applications WHERE Source <> 'LinkedIn' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
}

function Get-JatExternalLinkedInContentCandidateRows {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand)
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT Id, Source, Company, JobTitle, Location, ApplyUrl, HtmlFilePath
FROM Applications
WHERE COALESCE(Source, '') <> 'LinkedIn'
  AND HtmlFilePath IS NOT NULL
  AND TRIM(HtmlFilePath) <> ''
ORDER BY Id DESC
LIMIT 100;
'@)
}

function Get-JatLinkedInEvidenceRows {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand)
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT Id, ApplicationId, Status, SecondaryUrl, PartnerUrl, EvidenceHtmlPath
FROM AnnouncementLinks
WHERE SecondarySource = 'LinkedIn'
  AND EvidenceHtmlPath IS NOT NULL
  AND TRIM(EvidenceHtmlPath) <> ''
ORDER BY Id DESC;
'@)
}

function Save-JatLinkedInExternalEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][object]$Evidence,
        [Parameter(Mandatory)][string]$ArchivedHtmlPath,
        [AllowNull()][object]$Application
    )

    $key = [string]$Evidence.PartnerUrlKey
    if ([string]::IsNullOrWhiteSpace($key)) {
        throw 'The LinkedIn outbound offer URL could not be normalized safely.'
    }
    $existing = @(
        Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT Id, ApplicationId, Status
FROM AnnouncementLinks
WHERE PartnerUrlKey = @key
  AND SecondarySource = 'LinkedIn';
'@ -Parameters @{ key = $key }
    )

    $appId = [DBNull]::Value
    $status = 'Pending'
    $primarySource = 'Company website'
    $partnerName = ''
    if ($Application) {
        $appId = [int]$Application.Id
        $status = 'Linked'
        $primarySource = [string]$Application.Source
        $partnerName = [string]$Application.Company
    }

    $parameters = @{
        applicationId = $appId
        primarySource = $primarySource
        secondaryUrl = [string]$Evidence.LinkedInUrl
        partnerName = $partnerName
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $key
        status = $status
        evidencePath = $ArchivedHtmlPath
    }

    if ($existing.Count -gt 0) {
        $existingApplicationId = $existing[0].ApplicationId
        $existingStatus = [string]$existing[0].Status
        if ($null -ne $existingApplicationId -and $existingApplicationId -isnot [DBNull]) { return }
        if ($existingStatus -ne 'Pending') { return }

        $parameters.id = [int]$existing[0].Id
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
UPDATE AnnouncementLinks
SET PrimarySource = COALESCE(NULLIF(PrimarySource, ''), NULLIF(@primarySource, '')),
    SecondaryUrl = COALESCE(NULLIF(SecondaryUrl, ''), NULLIF(@secondaryUrl, '')),
    PartnerName = COALESCE(NULLIF(PartnerName, ''), NULLIF(@partnerName, '')),
    PartnerUrl = COALESCE(NULLIF(PartnerUrl, ''), NULLIF(@partnerUrl, '')),
    EvidenceHtmlPath = COALESCE(NULLIF(EvidenceHtmlPath, ''), NULLIF(@evidencePath, '')),
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id
  AND ApplicationId IS NULL
  AND Status = 'Pending';
'@ -Parameters $parameters
    } else {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
INSERT INTO AnnouncementLinks (
    ApplicationId, PrimarySource, SecondarySource, SecondaryReference,
    SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType,
    Status, EvidenceHtmlPath
)
VALUES (
    @applicationId, @primarySource, 'LinkedIn', NULL, @secondaryUrl,
    @partnerName, @partnerUrl, @partnerKey, 'ExternalJobListing',
    @status, @evidencePath
);
'@ -Parameters $parameters
    }
}

function Link-JatPendingLinkedInExternalEvidence {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand,[int]$ApplicationId,[string]$PartnerUrlKey)
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) { return 0 }
    $pending = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' AND Status='Pending';" -Parameters @{ key=$PartnerUrlKey })
    $application = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query 'SELECT Source, Company FROM Applications WHERE Id=@id;' -Parameters @{ id=$ApplicationId })
    $primarySource = 'Company website'
    $partnerName = ''
    if ($application.Count -gt 0) {
        if ($application[0].Source) { $primarySource = [string]$application[0].Source }
        if ($application[0].Company) { $partnerName = [string]$application[0].Company }
    }
    foreach ($item in $pending) {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "UPDATE AnnouncementLinks SET ApplicationId=@appId, PrimarySource=@primarySource, PartnerName=@partnerName, Status='Linked', UpdatedAt=CURRENT_TIMESTAMP WHERE Id=@id;" -Parameters @{
            appId = $ApplicationId
            primarySource = $primarySource
            partnerName = $partnerName
            id = $item.Id
        }
    }
    return $pending.Count
}

function Get-JatDavidsonApplicationRows {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand)
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id, HtmlFilePath FROM Applications WHERE Company = 'Davidson' AND Source = 'Company website' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
}

function Save-JatLinkedInDavidsonEvidence {
    [CmdletBinding()]
    param(
        [string]$DataSource,
        [System.Management.Automation.CommandInfo]$QueryCommand,
        [object]$Evidence,
        [string]$ArchivedHtmlPath,
        [AllowNull()][object]$Application
    )
    $partnerKey = [string]$Evidence.PartnerUrlKey
    if ([string]::IsNullOrWhiteSpace($partnerKey)) {
        throw 'The LinkedIn capture contains a Davidson link, but its official URL could not be normalized safely.'
    }
    $existing = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query 'SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = @source;' -Parameters @{ key=$partnerKey; source='LinkedIn' })
    $applicationId = [DBNull]::Value
    $status = 'Pending'
    if ($Application) { $applicationId = [int]$Application.Id; $status = 'Linked' }
    $parameters = @{
        applicationId = $applicationId
        secondaryUrl = [string]$Evidence.LinkedInUrl
        partnerName = 'Davidson'
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $partnerKey
        status = $status
        evidencePath = $ArchivedHtmlPath
    }
    if ($existing.Count -gt 0) {
        $parameters.id = [int]$existing[0].Id
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
UPDATE AnnouncementLinks
SET ApplicationId = COALESCE(@applicationId, ApplicationId),
    SecondaryUrl = @secondaryUrl,
    PartnerName = @partnerName,
    PartnerUrl = @partnerUrl,
    Status = CASE WHEN @status = 'Linked' THEN 'Linked' ELSE Status END,
    EvidenceHtmlPath = @evidencePath,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $parameters
    } else {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
INSERT INTO AnnouncementLinks
(ApplicationId, PrimarySource, SecondarySource, SecondaryReference, SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath)
VALUES
(@applicationId, 'Company website', 'LinkedIn', NULL, @secondaryUrl, @partnerName, @partnerUrl, @partnerKey, 'EmployerListing', @status, @evidencePath);
'@ -Parameters $parameters
    }
}

function Link-JatPendingLinkedInEvidence {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand,[int]$ApplicationId,[string]$PartnerUrlKey)
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) { return 0 }
    $pending = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn' AND Status = 'Pending';" -Parameters @{ key=$PartnerUrlKey })
    foreach ($item in $pending) {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "UPDATE AnnouncementLinks SET ApplicationId = @appId, Status = 'Linked', UpdatedAt = CURRENT_TIMESTAMP WHERE Id = @id;" -Parameters @{ appId=$ApplicationId; id=$item.Id }
    }
    return $pending.Count
}

function Get-JatHelloworkApplicationRows {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand)
    return @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id, HtmlFilePath FROM Applications WHERE Source = 'Hellowork' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
}

function Save-JatFranceTravailPartnerEvidence {
    [CmdletBinding()]
    param(
        [string]$DataSource,
        [System.Management.Automation.CommandInfo]$QueryCommand,
        [object]$Evidence,
        [string]$FranceTravailUrl,
        [string]$ArchivedHtmlPath,
        [AllowNull()][object]$Application,
        [string]$PartnerUrlKey
    )
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) {
        throw 'The France Travail page contains a partner link, but its URL could not be normalized safely.'
    }
    $existing = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query 'SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = @source;' -Parameters @{ key=$PartnerUrlKey; source='France Travail' })
    $applicationId = [DBNull]::Value
    $status = 'Pending'
    if ($Application) { $applicationId = [int]$Application.Id; $status = 'Linked' }
    $parameters = @{
        applicationId = $applicationId
        reference = [string]$Evidence.FranceTravailReference
        secondaryUrl = $FranceTravailUrl
        partnerName = [string]$Evidence.PartnerName
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $PartnerUrlKey
        status = $status
        evidencePath = $ArchivedHtmlPath
    }
    if ($existing.Count -gt 0) {
        $parameters.id = [int]$existing[0].Id
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
UPDATE AnnouncementLinks
SET ApplicationId = COALESCE(@applicationId, ApplicationId),
    SecondaryReference = @reference,
    SecondaryUrl = @secondaryUrl,
    PartnerName = @partnerName,
    PartnerUrl = @partnerUrl,
    Status = CASE WHEN @status = 'Linked' THEN 'Linked' ELSE Status END,
    EvidenceHtmlPath = @evidencePath,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $parameters
    } else {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
INSERT INTO AnnouncementLinks
(ApplicationId, PrimarySource, SecondarySource, SecondaryReference, SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath)
VALUES
(@applicationId, 'Hellowork', 'France Travail', @reference, @secondaryUrl, @partnerName, @partnerUrl, @partnerKey, 'PartnerRedirect', @status, @evidencePath);
'@ -Parameters $parameters
    }
}

function Link-JatPendingFranceTravailEvidence {
    param([string]$DataSource,[System.Management.Automation.CommandInfo]$QueryCommand,[int]$ApplicationId,[string]$PartnerUrlKey)
    if ([string]::IsNullOrWhiteSpace($PartnerUrlKey)) { return 0 }
    $pending = @(Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND Status = 'Pending';" -Parameters @{ key=$PartnerUrlKey })
    foreach ($item in $pending) {
        $null = Invoke-JatAssociationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query "UPDATE AnnouncementLinks SET ApplicationId = @appId, Status = 'Linked', UpdatedAt = CURRENT_TIMESTAMP WHERE Id = @id;" -Parameters @{ appId=$ApplicationId; id=$item.Id }
    }
    return $pending.Count
}

Export-ModuleMember -Function @(
    'Get-JatPendingLinkedInEvidence',
    'Get-JatLinkedInEvidenceIdByPartnerKey',
    'Confirm-JatLinkedInContentAssociation',
    'Get-JatExternalLinkedInTargetRows',
    'Get-JatExternalLinkedInContentCandidateRows',
    'Get-JatLinkedInEvidenceRows',
    'Save-JatLinkedInExternalEvidence',
    'Link-JatPendingLinkedInExternalEvidence',
    'Get-JatDavidsonApplicationRows',
    'Save-JatLinkedInDavidsonEvidence',
    'Link-JatPendingLinkedInEvidence',
    'Get-JatHelloworkApplicationRows',
    'Save-JatFranceTravailPartnerEvidence',
    'Link-JatPendingFranceTravailEvidence'
)
