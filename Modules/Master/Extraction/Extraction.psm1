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

    $childModuleId = ''
    if ($captureSource -ieq 'linkedin') {
        $childModuleId = 'Extraction.LinkedIn'
    }
    elseif ($availableChildIds -contains 'Extraction.GenericHtml') {
        $childModuleId = 'Extraction.GenericHtml'
    }

    if ([string]::IsNullOrWhiteSpace($childModuleId) -or $availableChildIds -notcontains $childModuleId) {
        return New-JatModuleResult -ModuleId 'Master.Extraction' -Status 'Skipped' -Data $null -Diagnostics @('No compatible extraction child is selected for this capture.') -NeedsLegacyFallback $true
    }

    $dispatcher = $Context['InvokeChildModule']
    $childResponse = & $dispatcher -TargetModuleId $childModuleId -Operation 'Extract' -Payload @{}

    if ($null -eq $childResponse) {
        return New-JatModuleResult -ModuleId 'Master.Extraction' -Status 'Failed' -Data $null -Diagnostics @('The extraction child returned no call response.') -NeedsLegacyFallback $true
    }

    $diagnostics = [System.Collections.Generic.List[string]]::new()
    foreach ($diagnostic in @($childResponse.Diagnostics)) {
        $diagnostics.Add([string]$diagnostic)
    }

    $extractedData = $childResponse.Data
    $data = [ordered]@{
        CaptureSource = $captureSource
        ExtractionModuleId = $childModuleId
        ExtractedData = $extractedData
        LinkedIn = if ($captureSource -ieq 'linkedin') { $extractedData } else { $null }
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

    $status = [string]$childResponse.Status
    if ($status -notin @('Success', 'Partial', 'Failed', 'Skipped')) {
        $status = 'Failed'
        $diagnostics.Add('The extraction child returned an unsupported status.')
    }

    $needsFallback = [bool]$childResponse.NeedsLegacyFallback
    if ($status -in @('Failed', 'Skipped')) { $needsFallback = $true }

    return New-JatModuleResult -ModuleId 'Master.Extraction' -Status $status -Data $data -Diagnostics $diagnostics.ToArray() -NeedsLegacyFallback $needsFallback
}

Export-ModuleMember -Function @('Invoke-JatModule')
