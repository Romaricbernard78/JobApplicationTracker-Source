Set-StrictMode -Version Latest

$providerPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'SQLite/SQLite.psm1'
if (-not (Test-Path -LiteralPath $providerPath -PathType Leaf)) {
    throw "SQLite provider module not found: $providerPath"
}
Import-Module -Name $providerPath -ErrorAction Stop

function Get-JatApplicationDataValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Data,
        [Parameter(Mandatory)][string]$Name
    )

    $property = $Data.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        return ''
    }
    return [string]$property.Value
}

function Get-JatApplicationBooleanValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Data,
        [Parameter(Mandatory)][string]$Name
    )

    $property = $Data.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        return $false
    }
    if ($property.Value -is [bool]) {
        return [bool]$property.Value
    }
    $parsed = $false
    if ([bool]::TryParse([string]$property.Value, [ref]$parsed)) {
        return $parsed
    }
    if ($property.Value -is [ValueType]) {
        return ([double]$property.Value -ne 0)
    }
    throw "Application field '$Name' must be a Boolean value."
}

function Assert-JatApplicationData {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Data)

    if ($null -eq $Data -or $Data -is [string] -or $Data -is [ValueType]) {
        throw 'Application Data must be an object containing application fields.'
    }
}

function Find-JatApplicationDuplicate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][object]$Data,
        [Parameter()][ValidateRange(0, [int]::MaxValue)][int]$ExcludeId = 0
    )

    Assert-JatApplicationData -Data $Data
    $rows = @(
        Invoke-JatSQLiteQuery -DatabasePath $DatabasePath -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath
FROM Applications
ORDER BY Id ASC;
'@
    )

    $identityFields = @('Company', 'JobTitle', 'Location', 'Reference', 'PublishedDate', 'Source')
    foreach ($row in $rows) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) {
            continue
        }

        $matches = $true
        foreach ($field in $identityFields) {
            $newValue = (Get-JatApplicationDataValue -Data $Data -Name $field).Trim()
            $oldValue = ([string]$row.$field).Trim()
            if (-not [string]::Equals($newValue, $oldValue, [StringComparison]::OrdinalIgnoreCase)) {
                $matches = $false
                break
            }
        }

        if ($matches) {
            return $row
        }
    }

    return $null
}

function Find-JatPotentialApplicationDuplicate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][object]$Data,
        [Parameter()][ValidateRange(0, [int]::MaxValue)][int]$ExcludeId = 0
    )

    Assert-JatApplicationData -Data $Data
    $newTitle = (Get-JatApplicationDataValue -Data $Data -Name 'JobTitle').Trim()
    $newSource = (Get-JatApplicationDataValue -Data $Data -Name 'Source').Trim()
    if ([string]::IsNullOrWhiteSpace($newTitle) -or [string]::IsNullOrWhiteSpace($newSource)) {
        return $null
    }

    $rows = @(
        Invoke-JatSQLiteQuery -DatabasePath $DatabasePath -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath
FROM Applications
ORDER BY Id ASC;
'@
    )
    $identityFields = @('Company', 'Location', 'Reference', 'PublishedDate')

    foreach ($row in $rows) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) {
            continue
        }

        $oldTitle = ([string]$row.JobTitle).Trim()
        $oldSource = ([string]$row.Source).Trim()
        if (-not [string]::Equals($newTitle, $oldTitle, [StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        if (-not [string]::Equals($newSource, $oldSource, [StringComparison]::OrdinalIgnoreCase)) {
            continue
        }

        $hasIncompleteDetails = $false
        foreach ($field in $identityFields) {
            $newValue = Get-JatApplicationDataValue -Data $Data -Name $field
            $oldValue = [string]$row.$field
            if ([string]::IsNullOrWhiteSpace($newValue) -or [string]::IsNullOrWhiteSpace($oldValue)) {
                $hasIncompleteDetails = $true
                break
            }
        }

        if ($hasIncompleteDetails) {
            return $row
        }
    }

    return $null
}

function Add-JatApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][object]$Data
    )

    Assert-JatApplicationData -Data $Data

    $parameters = @{
        company = Get-JatApplicationDataValue -Data $Data -Name 'Company'
        title = Get-JatApplicationDataValue -Data $Data -Name 'JobTitle'
        location = Get-JatApplicationDataValue -Data $Data -Name 'Location'
        reference = Get-JatApplicationDataValue -Data $Data -Name 'Reference'
        publishedDate = Get-JatApplicationDataValue -Data $Data -Name 'PublishedDate'
        candidateDate = Get-JatApplicationDataValue -Data $Data -Name 'CandidateDate'
        source = Get-JatApplicationDataValue -Data $Data -Name 'Source'
        status = Get-JatApplicationDataValue -Data $Data -Name 'Status'
        refusalBy = Get-JatApplicationDataValue -Data $Data -Name 'RefusalBy'
        method = Get-JatApplicationDataValue -Data $Data -Name 'ImportMethod'
        htmlFilePath = Get-JatApplicationDataValue -Data $Data -Name 'HtmlFilePath'
        applyUrl = Get-JatApplicationDataValue -Data $Data -Name 'ApplyUrl'
        linkedInUrl = Get-JatApplicationDataValue -Data $Data -Name 'LinkedInUrl'
        republished = 0
        clicPostuler = 0
    }

    $parameters.republished = [int](Get-JatApplicationBooleanValue -Data $Data -Name 'Republished')
    $parameters.clicPostuler = [int](Get-JatApplicationBooleanValue -Data $Data -Name 'Clic_postuler')

    if ([string]::IsNullOrWhiteSpace($parameters.candidateDate)) {
        throw 'CandidateDate is required to create an application.'
    }

    $context = $null
    try {
        $context = Start-JatSQLiteTransaction -DatabasePath $DatabasePath
        $columns = @(Invoke-JatSQLiteTransactionQuery -Context $context -Query 'PRAGMA table_info(Applications);')
        $hasLegacyApplicationDate = @($columns | Where-Object { [string]$_.name -ieq 'ApplicationDate' }).Count -gt 0

        if ($hasLegacyApplicationDate) {
            $parameters.appDate = $parameters.candidateDate
            $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, ApplicationDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @appDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
        }else {
            $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
        }

        [void](Invoke-JatSQLiteTransactionNonQuery -Context $context -Query $insert -Parameters $parameters)
        $idRows = @(Invoke-JatSQLiteTransactionQuery -Context $context -Query 'SELECT last_insert_rowid() AS ApplicationId;')
        if ($idRows.Count -ne 1 -or [long]$idRows[0].ApplicationId -le 0) {
            throw 'SQLite did not return a valid ID for the newly inserted application.'
        }
        $applicationId = [int]$idRows[0].ApplicationId

        Complete-JatSQLiteTransaction -Context $context
        return [PSCustomObject]@{
            Success = $true
            ApplicationId = $applicationId
            Created = $true
        }
    }
    catch {
        if ($null -ne $context -and $context.State -eq 'Active') {
            try { Undo-JatSQLiteTransaction -Context $context } catch {}
        }
        throw
    }
}


function Update-JatExistingApplication {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$ApplicationId,
        [Parameter(Mandatory)][object]$Data
    )

    Assert-JatApplicationData -Data $Data

    $fieldDefinitions = @(
        [PSCustomObject]@{ Name = 'Company'; Column = 'Company'; Parameter = 'company' }
        [PSCustomObject]@{ Name = 'Location'; Column = 'Location'; Parameter = 'location' }
        [PSCustomObject]@{ Name = 'Reference'; Column = 'Reference'; Parameter = 'reference' }
        [PSCustomObject]@{ Name = 'PublishedDate'; Column = 'PublishedDate'; Parameter = 'publishedDate' }
        [PSCustomObject]@{ Name = 'ApplyUrl'; Column = 'ApplyUrl'; Parameter = 'applyUrl' }
        [PSCustomObject]@{ Name = 'LinkedInUrl'; Column = 'LinkedInUrl'; Parameter = 'linkedInUrl' }
    )

    $context = $null
    try {
        $context = Start-JatSQLiteTransaction -DatabasePath $DatabasePath
        $rows = @(
            Invoke-JatSQLiteTransactionQuery -Context $context -Query @'
SELECT Id, Company, Location, Reference, PublishedDate, ApplyUrl, LinkedInUrl
FROM Applications
WHERE Id = @id;
'@ -Parameters @{ id = $ApplicationId }
        )
        if ($rows.Count -ne 1) {
            throw "Application ID $ApplicationId was not found."
        }

        $existing = $rows[0]
        $updatedFields = [System.Collections.Generic.List[string]]::new()
        $setClauses = [System.Collections.Generic.List[string]]::new()
        $parameters = @{ id = $ApplicationId }

        foreach ($field in $fieldDefinitions) {
            $existingProperty = $existing.PSObject.Properties[$field.Column]
            $existingValue = if ($null -eq $existingProperty -or $null -eq $existingProperty.Value) {
                ''
            }else {
                ([string]$existingProperty.Value).Trim()
            }
            $incomingValue = (Get-JatApplicationDataValue -Data $Data -Name $field.Name).Trim()

            if ([string]::IsNullOrWhiteSpace($existingValue) -and -not [string]::IsNullOrWhiteSpace($incomingValue)) {
                $updatedFields.Add($field.Name)
                $setClauses.Add("$($field.Column) = @$($field.Parameter)")
                $parameters[$field.Parameter] = $incomingValue
            }
        }

        if ($updatedFields.Count -gt 0) {
            $setClauses.Add('UpdatedAt = CURRENT_TIMESTAMP')
            $updateQuery = "UPDATE Applications SET $($setClauses -join ', ') WHERE Id = @id;"
            [void](Invoke-JatSQLiteTransactionNonQuery -Context $context -Query $updateQuery -Parameters $parameters)
        }

        Complete-JatSQLiteTransaction -Context $context
        return [PSCustomObject]@{
            Success = $true
            ApplicationId = $ApplicationId
            Updated = ($updatedFields.Count -gt 0)
            UpdatedFields = @($updatedFields.ToArray())
        }
    }
    catch {
        if ($null -ne $context -and $context.State -eq 'Active') {
            try { Undo-JatSQLiteTransaction -Context $context } catch {}
        }
        throw
    }
}


function Save-JatLinkedInExternalEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DatabasePath,
        [Parameter(Mandatory)][object]$Evidence,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ArchivedHtmlPath
    )

    Assert-JatApplicationData -Data $Evidence
    $partnerKey = (Get-JatApplicationDataValue -Data $Evidence -Name 'PartnerUrlKey').Trim()
    $partnerUrl = (Get-JatApplicationDataValue -Data $Evidence -Name 'PartnerUrl').Trim()
    if ([string]::IsNullOrWhiteSpace($partnerKey)) {
        throw 'The LinkedIn outbound offer URL could not be normalized safely.'
    }
    if ([string]::IsNullOrWhiteSpace($partnerUrl)) {
        throw 'The LinkedIn outbound offer URL is required.'
    }

    $secondaryUrl = (Get-JatApplicationDataValue -Data $Evidence -Name 'LinkedInUrl').Trim()
    $context = $null
    try {
        # The provider transaction obtains the SQLite write lock before the key lookup.
        $context = Start-JatSQLiteTransaction -DatabasePath $DatabasePath
        $existing = @(
            Invoke-JatSQLiteTransactionQuery -Context $context -Query @'
SELECT Id, ApplicationId, PrimarySource, SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey,
       RelationshipType, Status, EvidenceHtmlPath
FROM AnnouncementLinks
WHERE PartnerUrlKey = @partnerKey
  AND SecondarySource = 'LinkedIn'
  AND RelationshipType = 'ExternalJobListing'
ORDER BY Id ASC;
'@ -Parameters @{ partnerKey = $partnerKey }
        )

        if ($existing.Count -gt 1) {
            throw "Ambiguous LinkedIn evidence key '$partnerKey': $($existing.Count) matching rows."
        }

        if ($existing.Count -eq 1) {
            $row = $existing[0]
            $applicationId = $row.ApplicationId
            $isLinked = ($null -ne $applicationId -and $applicationId -isnot [DBNull])
            if ($isLinked -or [string]$row.Status -ne 'Pending') {
                Complete-JatSQLiteTransaction -Context $context
                return [PSCustomObject]@{
                    Success = $true
                    Action = 'Unchanged'
                    AnnouncementLinkId = [int]$row.Id
                    Status = [string]$row.Status
                    Reason = if ($isLinked) { 'AlreadyLinked' }else { 'NotPending' }
                }
            }

            $updates = @(
                [PSCustomObject]@{ Column = 'PrimarySource'; Value = 'Company website' }
                [PSCustomObject]@{ Column = 'SecondaryUrl'; Value = $secondaryUrl }
                [PSCustomObject]@{ Column = 'PartnerName'; Value = '' }
                [PSCustomObject]@{ Column = 'PartnerUrl'; Value = $partnerUrl }
                [PSCustomObject]@{ Column = 'EvidenceHtmlPath'; Value = $ArchivedHtmlPath }
            )
            $setClauses = [System.Collections.Generic.List[string]]::new()
            $parameters = @{ id = [int]$row.Id }
            $updatedFields = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $updates) {
                $currentProperty = $row.PSObject.Properties[$item.Column]
                $currentValue = if ($null -eq $currentProperty -or $null -eq $currentProperty.Value) {
                    ''
                }else {
                    ([string]$currentProperty.Value).Trim()
                }
                if ([string]::IsNullOrWhiteSpace($currentValue) -and -not [string]::IsNullOrWhiteSpace([string]$item.Value)) {
                    $parameterName = $item.Column.ToLowerInvariant()
                    $setClauses.Add("$($item.Column) = @$parameterName")
                    $parameters[$parameterName] = [string]$item.Value
                    $updatedFields.Add($item.Column)
                }
            }
            if ($updatedFields.Count -gt 0) {
                $setClauses.Add('UpdatedAt = CURRENT_TIMESTAMP')
                $query = "UPDATE AnnouncementLinks SET $($setClauses -join ', ') WHERE Id = @id AND ApplicationId IS NULL AND Status = 'Pending';"
                $affected = Invoke-JatSQLiteTransactionNonQuery -Context $context -Query $query -Parameters $parameters
                if ([int]$affected -ne 1) {
                    throw "Pending LinkedIn evidence row $($row.Id) changed during refresh."
                }
            }
            Complete-JatSQLiteTransaction -Context $context
            return [PSCustomObject]@{
                Success = $true
                Action = if ($updatedFields.Count -gt 0) { 'Refreshed' }else { 'Unchanged' }
                AnnouncementLinkId = [int]$row.Id
                Status = 'Pending'
                UpdatedFields = @($updatedFields.ToArray())
            }
        }

        $insertParameters = @{
            primarySource = 'Company website'
            secondaryUrl = if ([string]::IsNullOrWhiteSpace($secondaryUrl)) { [DBNull]::Value }else { $secondaryUrl }
            partnerUrl = $partnerUrl
            partnerKey = $partnerKey
            evidencePath = $ArchivedHtmlPath
        }
        [void](Invoke-JatSQLiteTransactionNonQuery -Context $context -Query @'
INSERT INTO AnnouncementLinks (
    ApplicationId, PrimarySource, SecondarySource, SecondaryReference, SecondaryUrl,
    PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath
)
VALUES (
    NULL, @primarySource, 'LinkedIn', NULL, @secondaryUrl,
    NULL, @partnerUrl, @partnerKey, 'ExternalJobListing', 'Pending', @evidencePath
);
'@ -Parameters $insertParameters)
        $idRows = @(
            Invoke-JatSQLiteTransactionQuery -Context $context -Query 'SELECT last_insert_rowid() AS Id;'
        )
        $newId = [int]$idRows[0].Id
        Complete-JatSQLiteTransaction -Context $context
        return [PSCustomObject]@{
            Success = $true
            Action = 'Created'
            AnnouncementLinkId = $newId
            Status = 'Pending'
            UpdatedFields = @()
        }
    }
    catch {
        if ($null -ne $context -and $context.State -eq 'Active') {
            try { Undo-JatSQLiteTransaction -Context $context } catch {}
        }
        throw
    }
}

Export-ModuleMember -Function @(
    'Find-JatApplicationDuplicate',
    'Find-JatPotentialApplicationDuplicate',
    'Add-JatApplication',
    'Update-JatExistingApplication',
    'Save-JatLinkedInExternalEvidence'
)
