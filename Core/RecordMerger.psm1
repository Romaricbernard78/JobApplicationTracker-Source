Set-StrictMode -Version Latest

function Get-JatRecordMergerValue {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $InputObject) {
        return $null
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            return $InputObject[$Name]
        }

        return $null
    }

    $property = $InputObject.PSObject.Properties[$Name]

    if ($null -ne $property) {
        return $property.Value
    }

    return $null
}


function Test-JatRecordMergerProperty {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $InputObject) {
        return $false
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        return $InputObject.Contains($Name)
    }

    return ($null -ne $InputObject.PSObject.Properties[$Name])
}


function Invoke-JatRecordMerge {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Record,

        [Parameter(Mandatory)]
        [object]$AnalysisResult
    )

    $diagnostics = [System.Collections.Generic.List[string]]::new()
    $updatedFields = [System.Collections.Generic.List[string]]::new()
    $ignoredFields = [System.Collections.Generic.List[string]]::new()

    # --------------------------------------------------
    # Create a copy of the original record.
    # --------------------------------------------------

    $recordData = [ordered]@{}

    foreach ($property in $Record.PSObject.Properties) {
        $recordData[$property.Name] = $property.Value
    }

    $mergedRecord = [PSCustomObject]$recordData

    # --------------------------------------------------
    # Validate the global analysis result.
    # --------------------------------------------------

    if (-not (Test-JatRecordMergerProperty -InputObject $AnalysisResult -Name 'Results')) {
        $diagnostics.Add('Analysis result does not contain a Results collection.')

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    $globalFallback = Get-JatRecordMergerValue `
        -InputObject $AnalysisResult `
        -Name 'RequiresLegacyFallback'

    if ($globalFallback -eq $true) {
        $diagnostics.Add('Global legacy fallback is required. No modular data was applied.')

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    # --------------------------------------------------
    # Find the LinkedIn extraction result.
    # --------------------------------------------------

    $linkedinResult = @(
        $AnalysisResult.Results |
            Where-Object {
                (Get-JatRecordMergerValue -InputObject $_ -Name 'ModuleId') -ieq 'Extraction.LinkedIn'
            }
    ) | Select-Object -First 1

    # Schema 2 returns master aggregates instead of exposing child results
    # directly. Resolve LinkedIn extraction data from Master.Extraction
    # while retaining compatibility with legacy flat result collections.
    if ($null -eq $linkedinResult) {
        $extractionMaster = @(
            $AnalysisResult.Results |
                Where-Object {
                    (Get-JatRecordMergerValue -InputObject $_ -Name 'ModuleId') -ieq 'Master.Extraction'
                }
        ) | Select-Object -First 1

        if ($null -ne $extractionMaster) {
            $masterData = Get-JatRecordMergerValue -InputObject $extractionMaster -Name 'Data'
            $linkedinData = Get-JatRecordMergerValue -InputObject $masterData -Name 'LinkedIn'

            if ($null -eq $linkedinData) {
                $captureSource = [string](Get-JatRecordMergerValue -InputObject $masterData -Name 'CaptureSource')
                if ($captureSource -ieq 'linkedin') {
                    $linkedinData = Get-JatRecordMergerValue -InputObject $masterData -Name 'ExtractedData'
                }
            }

            if ($null -ne $linkedinData) {
                $linkedinResult = [PSCustomObject]@{
                    ModuleId = 'Extraction.LinkedIn'
                    Status = Get-JatRecordMergerValue -InputObject $extractionMaster -Name 'Status'
                    NeedsLegacyFallback = Get-JatRecordMergerValue -InputObject $extractionMaster -Name 'NeedsLegacyFallback'
                    Data = $linkedinData
                }
                $diagnostics.Add('LinkedIn extraction data resolved from Master.Extraction aggregate.')
            }
        }
    }

    if ($null -eq $linkedinResult) {
        $diagnostics.Add('No LinkedIn extraction result was found in the flat results or Master.Extraction aggregate.')

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    # --------------------------------------------------
    # Validate the module result.
    # --------------------------------------------------

    $moduleStatus = [string](
        Get-JatRecordMergerValue `
            -InputObject $linkedinResult `
            -Name 'Status'
    )

    if ($moduleStatus -notin @('Success', 'Partial')) {
        $diagnostics.Add("LinkedIn module status '$moduleStatus' is not eligible for merging.")

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    $moduleFallback = Get-JatRecordMergerValue `
        -InputObject $linkedinResult `
        -Name 'NeedsLegacyFallback'

    if ($moduleFallback -eq $true) {
        $diagnostics.Add('LinkedIn extraction requires legacy fallback. No modular data was applied.')

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    $moduleData = Get-JatRecordMergerValue `
        -InputObject $linkedinResult `
        -Name 'Data'

    if ($null -eq $moduleData) {
        $diagnostics.Add('LinkedIn extraction result contains no Data object.')

        return [PSCustomObject]@{
            Record = $mergedRecord
            Applied = $false
            UpdatedFields = @()
            IgnoredFields = @()
            Diagnostics = @($diagnostics)
        }
    }

    $diagnostics.Add("LinkedIn extraction status accepted: $moduleStatus.")

    # --------------------------------------------------
    # Define the fields eligible for merging.
    # --------------------------------------------------

    $fieldMappings = @(
        @{
            Source = 'Company'
            Target = 'Company'
            Type = 'String'
        },
        @{
            Source = 'JobTitle'
            Target = 'JobTitle'
            Type = 'String'
        },
        @{
            Source = 'Location'
            Target = 'Location'
            Type = 'String'
        },
        @{
            Source = 'PublishedDate'
            Target = 'PublishedDate'
            Type = 'String'
        },
        @{
            Source = 'ApplyUrl'
            Target = 'ApplyUrl'
            Type = 'String'
        },
        @{
            Source = 'LinkedInUrl'
            Target = 'LinkedInUrl'
            Type = 'String'
        },
        @{
            Source = 'Republished'
            Target = 'Republished'
            Type = 'Boolean'
        },
        @{
            Source = 'Clic_postuler'
            Target = 'Clic_postuler'
            Type = 'Boolean'
        }
    )

    # --------------------------------------------------
    # Merge validated fields.
    # --------------------------------------------------

    foreach ($mapping in $fieldMappings) {

        $sourceName = $mapping.Source
        $targetName = $mapping.Target
        $fieldType = $mapping.Type

        if (-not (Test-JatRecordMergerProperty -InputObject $moduleData -Name $sourceName)) {
            $ignoredFields.Add($targetName)
            $diagnostics.Add("Ignored '$targetName': source property is missing.")
            continue
        }

        if (-not (Test-JatRecordMergerProperty -InputObject $mergedRecord -Name $targetName)) {
            $ignoredFields.Add($targetName)
            $diagnostics.Add("Ignored '$targetName': target property does not exist.")
            continue
        }

        $newValue = Get-JatRecordMergerValue `
            -InputObject $moduleData `
            -Name $sourceName

        if ($fieldType -eq 'String') {

            if ($null -eq $newValue -or [string]::IsNullOrWhiteSpace([string]$newValue)) {
                $ignoredFields.Add($targetName)
                $diagnostics.Add("Ignored '$targetName': extracted value is empty.")
                continue
            }

            $newValue = ([string]$newValue).Trim()
        }
        elseif ($fieldType -eq 'Boolean') {

            if ($null -eq $newValue -or $newValue -isnot [bool]) {
                $ignoredFields.Add($targetName)
                $diagnostics.Add("Ignored '$targetName': extracted value is not a Boolean.")
                continue
            }
        }

        $mergedRecord.$targetName = $newValue

        $updatedFields.Add($targetName)
        $diagnostics.Add("Updated '$targetName'.")
    }

    # --------------------------------------------------
    # Apply the LinkedIn Reference business rule.
    #
    # A LinkedIn job ID is used as Reference only when
    # an external partner URL exists.
    # --------------------------------------------------

    $hasReferenceTarget = Test-JatRecordMergerProperty `
        -InputObject $mergedRecord `
        -Name 'Reference'

    $hasPartnerUrlProperty = Test-JatRecordMergerProperty `
        -InputObject $moduleData `
        -Name 'PartnerUrl'

    if (-not $hasReferenceTarget) {
        $ignoredFields.Add('Reference')
        $diagnostics.Add('Reference not modified: target property does not exist.')
    }
    elseif (-not $hasPartnerUrlProperty) {
        $ignoredFields.Add('Reference')
        $diagnostics.Add('Reference not modified: PartnerUrl evidence is missing.')
    }
    else {
        $partnerUrl = Get-JatRecordMergerValue `
            -InputObject $moduleData `
            -Name 'PartnerUrl'

        if (
            $null -eq $partnerUrl -or
            [string]::IsNullOrWhiteSpace([string]$partnerUrl)
        ) {
            $mergedRecord.Reference = ''

            $updatedFields.Add('Reference')
            $diagnostics.Add('Reference cleared: LinkedIn announcement has no external partner URL.')
        }
        else {
            $hasJobIdProperty = Test-JatRecordMergerProperty `
                -InputObject $moduleData `
                -Name 'LinkedInJobId'

            if (-not $hasJobIdProperty) {
                $ignoredFields.Add('Reference')
                $diagnostics.Add('Reference not modified: LinkedInJobId property is missing.')
            }
            else {
                $jobId = Get-JatRecordMergerValue `
                    -InputObject $moduleData `
                    -Name 'LinkedInJobId'

                if (
                    $null -eq $jobId -or
                    [string]::IsNullOrWhiteSpace([string]$jobId)
                ) {
                    $ignoredFields.Add('Reference')
                    $diagnostics.Add('Reference not modified: external partner URL exists but LinkedInJobId is empty.')
                }
                else {
                    $mergedRecord.Reference = ([string]$jobId).Trim()

                    $updatedFields.Add('Reference')
                    $diagnostics.Add('Reference set to LinkedInJobId because an external partner URL exists.')
                }
            }
        }
    }

    # --------------------------------------------------
    # Return the merged record and diagnostics.
    # --------------------------------------------------

    $applied = ($updatedFields.Count -gt 0)

    $diagnostics.Add("Merge completed. Updated fields: $($updatedFields.Count). Ignored fields: $($ignoredFields.Count).")

    return [PSCustomObject]@{
        Record = $mergedRecord
        Applied = $applied
        UpdatedFields = @($updatedFields)
        IgnoredFields = @($ignoredFields)
        Diagnostics = @($diagnostics)
    }
}


Export-ModuleMember -Function Invoke-JatRecordMerge