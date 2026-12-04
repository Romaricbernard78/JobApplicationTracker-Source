Set-StrictMode -Version Latest

function Get-JatExtractionMasterMetadataValue {
    param([Parameter()][AllowNull()][object]$Metadata,[Parameter(Mandatory)][string[]]$Names)
    if ($null -eq $Metadata) { return '' }
    foreach ($name in $Names) {
        if ($Metadata -is [System.Collections.IDictionary]) {
            if ($Metadata.Contains($name)) {
                $value = [string]$Metadata[$name]
                if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
            }
        }
        else {
            $property = $Metadata.PSObject.Properties[$name]
            if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
                return [string]$property.Value
            }
        }
    }
    return ''
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $metadata = $Context['Metadata']
    $captureSource = Get-JatExtractionMasterMetadataValue -Metadata $metadata -Names @('jat-capture-source', 'jat-extraction-hint')
    $availableChildIds = @(
        foreach ($child in @($Context['AvailableChildModules'])) {
            [string]$child.Id
        }
    )

    $primaryChildId = ''
    if ($captureSource -ieq 'linkedin') {
        $primaryChildId = 'Extraction.LinkedIn'
    }elseif ($availableChildIds -contains 'Extraction.GenericHtml') {
        $primaryChildId = 'Extraction.GenericHtml'
    }

    if ([string]::IsNullOrWhiteSpace($primaryChildId) -or $availableChildIds -notcontains $primaryChildId) {
        return New-JatModuleResult -ModuleId 'Master.Extraction' -Status 'Skipped' -Data $null -Diagnostics @('No compatible extraction child is selected for this capture.') -NeedsLegacyFallback $true
    }

    $dispatcher = $Context['InvokeChildModule']
    $primaryResponse = & $dispatcher -TargetModuleId $primaryChildId -Operation 'Extract' -Payload @{}

    if ($null -eq $primaryResponse) {
        return New-JatModuleResult -ModuleId 'Master.Extraction' -Status 'Failed' -Data $null -Diagnostics @('The primary extraction child returned no call response.') -NeedsLegacyFallback $true
    }

    $diagnostics = [System.Collections.Generic.List[string]]::new()
    foreach ($diagnostic in @($primaryResponse.Diagnostics)) {
        $diagnostics.Add([string]$diagnostic)
    }

    $extractedData = $primaryResponse.Data
    $siteRulesData = $null
    $needsFallback = [bool]$primaryResponse.NeedsLegacyFallback

    # Generic HTML extraction runs first. Site-specific rules are a separate
    # child and may override or intentionally clear only the fields they own.
    if (
        $primaryChildId -eq 'Extraction.GenericHtml' -and
        $availableChildIds -contains 'Extraction.SiteRules'
    ) {
        $siteRulesResponse = & $dispatcher -TargetModuleId 'Extraction.SiteRules' -Operation 'ApplyRules' -Payload @{ GenericData = $primaryResponse.Data }

        if ($null -eq $siteRulesResponse) {
            $diagnostics.Add('The site-specific extraction child returned no call response.')
            $needsFallback = $true
        }
        else {
            foreach ($diagnostic in @($siteRulesResponse.Diagnostics)) {
                $diagnostics.Add([string]$diagnostic)
            }

            $siteRulesStatus = [string]$siteRulesResponse.Status
            if ($siteRulesStatus -in @('Success', 'Partial')) {
                $siteRulesData = $siteRulesResponse.Data
                $needsFallback = $needsFallback -or [bool]$siteRulesResponse.NeedsLegacyFallback

                if (
                    $null -ne $siteRulesData -and
                    $siteRulesData.Fields -is [System.Collections.IDictionary]
                ) {
                    $mergedData = [ordered]@{}
                    if ($extractedData -is [System.Collections.IDictionary]) {
                        foreach ($key in $extractedData.Keys) {
                            $mergedData[[string]$key] = $extractedData[$key]
                        }
                    }elseif ($null -ne $extractedData) {
                        foreach ($property in $extractedData.PSObject.Properties) {
                            $mergedData[[string]$property.Name] = $property.Value
                        }
                    }

                    foreach ($fieldName in @($siteRulesData.ClearFields)) {
                        $fieldKey = [string]$fieldName
                        if (-not [string]::IsNullOrWhiteSpace($fieldKey)) {
                            $mergedData[$fieldKey] = ''
                        }
                    }

                    foreach ($fieldName in $siteRulesData.Fields.Keys) {
                        $fieldKey = [string]$fieldName
                        $fieldValue = $siteRulesData.Fields[$fieldKey]
                        if ($null -ne $fieldValue -and -not [string]::IsNullOrWhiteSpace([string]$fieldValue)) {
                            $mergedData[$fieldKey] = $fieldValue
                        }
                    }

                    foreach ($fieldName in @($siteRulesData.ClearFieldsAfterRules)) {
                        $fieldKey = [string]$fieldName
                        if (-not [string]::IsNullOrWhiteSpace($fieldKey)) {
                            $mergedData[$fieldKey] = ''
                        }
                    }

                    $extractedData = $mergedData
                }
            }elseif ($siteRulesStatus -in @('Failed', 'Rejected')) {
                $needsFallback = $true
                $diagnostics.Add('Site-specific extraction did not complete successfully; legacy fallback is required.')
            }elseif ($siteRulesStatus -eq 'Skipped') {
                $needsFallback = $needsFallback -or [bool]$siteRulesResponse.NeedsLegacyFallback
            }else {
                $needsFallback = $true
                $diagnostics.Add("Site-specific extraction returned unsupported status '$siteRulesStatus'.")
            }
        }
    }

    $data = [ordered]@{
        CaptureSource = $captureSource
        ExtractionModuleId = $primaryChildId
        ExtractedData = $extractedData
        LinkedIn = if ($captureSource -ieq 'linkedin') { $extractedData } else { $null }
        SiteRules = $siteRulesData
    }

    if ($extractedData -is [System.Collections.IDictionary]) {
        foreach ($key in $extractedData.Keys) {
            if (-not $data.Contains([string]$key)) {
                $data[[string]$key] = $extractedData[$key]
            }
        }
    }
    elseif ($null -ne $extractedData) {
        foreach ($property in $extractedData.PSObject.Properties) {
            if (-not $data.Contains([string]$property.Name)) {
                $data[[string]$property.Name] = $property.Value
            }
        }
    }

    $status = [string]$primaryResponse.Status
    if ($status -notin @('Success', 'Partial', 'Failed', 'Skipped')) {
        $status = 'Failed'
        $diagnostics.Add('The primary extraction child returned an unsupported status.')
    }
    if ($status -in @('Failed', 'Skipped')) { $needsFallback = $true }

    return New-JatModuleResult -ModuleId 'Master.Extraction' -Status $status -Data $data -Diagnostics $diagnostics.ToArray() -NeedsLegacyFallback $needsFallback
}

Export-ModuleMember -Function @('Invoke-JatModule')
