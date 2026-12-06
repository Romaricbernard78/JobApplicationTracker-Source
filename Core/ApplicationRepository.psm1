Set-StrictMode -Version Latest

function Invoke-JatApplicationQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Query,
        [Parameter()][hashtable]$Parameters = @{}
    )

    return & $QueryCommand -DataSource $DataSource -Query $Query -Parameters $Parameters
}

function Remove-JatApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][scriptblock]$TransactionExecutor,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$ApplicationId
    )

    $applicationIdValue = $ApplicationId
    $operations = {
        param($Connection, $Transaction)

        $linksCommand = $Connection.CreateCommand()
        $linksCommand.Transaction = $Transaction
        $linksCommand.CommandText = 'DELETE FROM AnnouncementLinks WHERE ApplicationId = @id;'
        [void]$linksCommand.Parameters.AddWithValue('@id', $applicationIdValue)
        $linksDeleted = $linksCommand.ExecuteNonQuery()
        $linksCommand.Dispose()

        $applicationCommand = $Connection.CreateCommand()
        $applicationCommand.Transaction = $Transaction
        $applicationCommand.CommandText = 'DELETE FROM Applications WHERE Id = @id;'
        [void]$applicationCommand.Parameters.AddWithValue('@id', $applicationIdValue)
        $applicationDeleted = $applicationCommand.ExecuteNonQuery()
        $applicationCommand.Dispose()

        if ($applicationDeleted -ne 1) {
            throw "Application $applicationIdValue was not deleted from the database."
        }

        return [PSCustomObject]@{
            Success = $true
            ApplicationId = $applicationIdValue
            AnnouncementLinksDeleted = $linksDeleted
            ApplicationRowsDeleted = $applicationDeleted
            ArchivesPreserved = $true
        }
    }.GetNewClosure()

    return & $TransactionExecutor -DataSource $DataSource -Operations $operations
}

function Get-JatApplicationForEdit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][int]$Id
    )
    $rows = @(Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, HtmlFilePath
FROM Applications
WHERE Id = @id;
'@ -Parameters @{ id = $Id })
    if ($rows.Count -eq 0) { return $null }
    return $rows[0]
}

function Get-JatApplicationArchiveDetails {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][int]$Id
    )
    $rows = @(Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query 'SELECT HtmlFilePath, JobTitle FROM Applications WHERE Id = @id;' -Parameters @{ id = $Id })
    if ($rows.Count -eq 0) { return $null }
    return $rows[0]
}

function Get-JatApplicationRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    $query = @'
SELECT a.Id, a.Company, a.JobTitle, a.Location, a.Reference, a.PublishedDate,
       a.CandidateDate, a.Source, a.Status, a.RefusalBy, a.ImportMethod,
       a.HtmlFilePath,
       COALESCE((
           SELECT al.SecondarySource
           FROM AnnouncementLinks al
           WHERE al.ApplicationId = a.Id
             AND al.Status = 'Linked'
             AND al.EvidenceHtmlPath IS NOT NULL
             AND TRIM(al.EvidenceHtmlPath) <> ''
           ORDER BY al.Id DESC LIMIT 1
       ), '') AS SourceSecondary,
       COALESCE((
           SELECT al.EvidenceHtmlPath
           FROM AnnouncementLinks al
           WHERE al.ApplicationId = a.Id
             AND al.Status = 'Linked'
             AND al.EvidenceHtmlPath IS NOT NULL
             AND TRIM(al.EvidenceHtmlPath) <> ''
           ORDER BY al.Id DESC LIMIT 1
       ), '') AS SecondaryHtmlFilePath
FROM Applications a
ORDER BY date(a.CandidateDate) DESC, a.Id DESC;
'@
    return @(Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query $query)
}

function Get-JatApplicationIdentityRows {
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand
    )

    $query = @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath
FROM Applications;
'@
    return @(Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query $query)
}

function Find-JatApplicationDuplicate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [pscustomobject]$Data,
        [int]$ExcludeId = 0
    )

    $existingRows = Get-JatApplicationIdentityRows -DataSource $DataSource -QueryCommand $QueryCommand
    $fields = @('Company', 'JobTitle', 'Location', 'Reference', 'PublishedDate', 'Source')
    foreach ($row in @($existingRows)) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) { continue }
        $matches = $true
        foreach ($field in $fields) {
            $newValue = ([string]$Data.$field).Trim()
            $oldValue = ([string]$row.$field).Trim()
            if (-not [string]::Equals($newValue, $oldValue, [StringComparison]::OrdinalIgnoreCase)) {
                $matches = $false
                break
            }
        }
        if ($matches) { return $row }
    }
    return $null
}

function Find-JatPotentialApplicationDuplicate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [pscustomobject]$Data,
        [int]$ExcludeId = 0
    )

    $existingRows = Get-JatApplicationIdentityRows -DataSource $DataSource -QueryCommand $QueryCommand
    $identityFields = @('Company', 'Location', 'Reference', 'PublishedDate')
    foreach ($row in @($existingRows)) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) { continue }
        $newTitle = ([string]$Data.JobTitle).Trim()
        $oldTitle = ([string]$row.JobTitle).Trim()
        $newSource = ([string]$Data.Source).Trim()
        $oldSource = ([string]$row.Source).Trim()
        if (-not $newTitle -or -not $newSource) { continue }
        if (-not [string]::Equals($newTitle, $oldTitle, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not [string]::Equals($newSource, $oldSource, [StringComparison]::OrdinalIgnoreCase)) { continue }

        $hasIncompleteDetails = $false
        foreach ($field in $identityFields) {
            if ([string]::IsNullOrWhiteSpace([string]$Data.$field) -or [string]::IsNullOrWhiteSpace([string]$row.$field)) {
                $hasIncompleteDetails = $true
                break
            }
        }
        if ($hasIncompleteDetails) { return $row }
    }
    return $null
}

function Add-JatApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][pscustomobject]$Data,
        [Parameter()][bool]$HasLegacyApplicationDate = $false
    )

    $params = @{
        company = [string]$Data.Company
        title = [string]$Data.JobTitle
        location = [string]$Data.Location
        reference = [string]$Data.Reference
        publishedDate = [string]$Data.PublishedDate
        candidateDate = [string]$Data.CandidateDate
        source = [string]$Data.Source
        status = [string]$Data.Status
        refusalBy = [string]$Data.RefusalBy
        method = [string]$Data.ImportMethod
        htmlFilePath = [string]$Data.HtmlFilePath
        applyUrl = [string]$Data.ApplyUrl
        linkedInUrl = [string]$Data.LinkedInUrl
        republished = [int][bool]$Data.Republished
        clicPostuler = [int][bool]$Data.Clic_postuler
    }

    if ($HasLegacyApplicationDate) {
        $params.appDate = [string]$Data.CandidateDate
        $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, ApplicationDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @appDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
    } else {
        $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
    }

    $null = Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query $insert -Parameters $params
    $lookupParams = @{
        company = $params.company
        title = $params.title
        location = $params.location
        reference = $params.reference
        publishedDate = $params.publishedDate
        source = $params.source
        candidateDate = $params.candidateDate
        htmlFilePath = $params.htmlFilePath
    }
    $created = @(
        Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
SELECT Id FROM Applications
WHERE Company = @company AND JobTitle = @title AND Location = @location
  AND Reference = @reference AND PublishedDate = @publishedDate AND Source = @source
  AND CandidateDate = @candidateDate AND HtmlFilePath = @htmlFilePath
ORDER BY Id DESC LIMIT 1;
'@ -Parameters $lookupParams
    )
    if ($created.Count -gt 0) { return [int]$created[0].Id }
    return 0
}

function Update-JatExistingApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][int]$ApplicationId,
        [Parameter(Mandatory)][pscustomobject]$Data
    )

    $parameters = @{
        id = $ApplicationId
        company = ([string]$Data.Company).Trim()
        location = ([string]$Data.Location).Trim()
        reference = ([string]$Data.Reference).Trim()
        publishedDate = ([string]$Data.PublishedDate).Trim()
        applyUrl = ([string]$Data.ApplyUrl).Trim()
        linkedInUrl = ([string]$Data.LinkedInUrl).Trim()
    }

    $null = Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
UPDATE Applications
SET
    Company = CASE WHEN Company IS NULL OR TRIM(Company) = '' THEN NULLIF(@company, '') ELSE Company END,
    Location = CASE WHEN Location IS NULL OR TRIM(Location) = '' THEN NULLIF(@location, '') ELSE Location END,
    Reference = CASE WHEN Reference IS NULL OR TRIM(Reference) = '' THEN NULLIF(@reference, '') ELSE Reference END,
    PublishedDate = CASE WHEN PublishedDate IS NULL OR TRIM(PublishedDate) = '' THEN NULLIF(@publishedDate, '') ELSE PublishedDate END,
    ApplyUrl = CASE WHEN ApplyUrl IS NULL OR TRIM(ApplyUrl) = '' THEN NULLIF(@applyUrl, '') ELSE ApplyUrl END,
    LinkedInUrl = CASE WHEN LinkedInUrl IS NULL OR TRIM(LinkedInUrl) = '' THEN NULLIF(@linkedInUrl, '') ELSE LinkedInUrl END,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $parameters
}

function Update-JatApplicationStatus {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][int]$Id,
        [Parameter(Mandatory)][string]$Status,
        [AllowEmptyString()][string]$RefusalBy = ''
    )

    $null = Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query @'
UPDATE Applications
SET Status = @status, RefusalBy = @refusalBy, UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters @{ status = $Status; refusalBy = $RefusalBy; id = $Id }
}

function Update-JatApplicationFields {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$QueryCommand,
        [Parameter(Mandatory)][int]$Id,
        [Parameter(Mandatory)][pscustomobject]$Data,
        [Parameter()][bool]$HasLegacyApplicationDate = $false
    )

    $parameters = @{
        id = $Id
        company = [string]$Data.Company
        title = [string]$Data.JobTitle
        location = [string]$Data.Location
        reference = [string]$Data.Reference
        publishedDate = [string]$Data.PublishedDate
        candidateDate = [string]$Data.CandidateDate
        source = [string]$Data.Source
    }

    if ($HasLegacyApplicationDate) {
        $query = @'
UPDATE Applications
SET Company = @company,
    JobTitle = @title,
    Location = @location,
    Reference = @reference,
    PublishedDate = @publishedDate,
    CandidateDate = @candidateDate,
    ApplicationDate = @candidateDate,
    Source = @source,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@
    } else {
        $query = @'
UPDATE Applications
SET Company = @company,
    JobTitle = @title,
    Location = @location,
    Reference = @reference,
    PublishedDate = @publishedDate,
    CandidateDate = @candidateDate,
    Source = @source,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@
    }

    $null = Invoke-JatApplicationQuery -DataSource $DataSource -QueryCommand $QueryCommand -Query $query -Parameters $parameters
}

Export-ModuleMember -Function @(
    'Remove-JatApplication',
    'Get-JatApplicationForEdit',
    'Get-JatApplicationArchiveDetails',
    'Get-JatApplicationRows',
    'Find-JatApplicationDuplicate',
    'Find-JatPotentialApplicationDuplicate',
    'Add-JatApplication',
    'Update-JatExistingApplication',
    'Update-JatApplicationStatus',
    'Update-JatApplicationFields'
)
