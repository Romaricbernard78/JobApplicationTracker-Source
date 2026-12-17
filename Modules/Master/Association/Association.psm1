Set-StrictMode -Version Latest

function Get-JatAssociationMasterValue {
    param([Parameter()][AllowNull()][object]$Object,[Parameter(Mandatory)][string[]]$Names)
    if ($null -eq $Object) { return $null }
    foreach ($name in $Names) {
        if ($Object -is [System.Collections.IDictionary]) {
            if (-not $Object.Contains($name)) { continue }
            $value = $Object[$name]
        }
        else {
            $property = $Object.PSObject.Properties[$name]
            if ($null -eq $property) { continue }
            $value = $property.Value
        }
        if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { return $value }
    }
    return $null
}

function Get-JatAssociationMasterStableUrlKey {
    param([Parameter()][AllowNull()][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    try {
        $uri = [Uri]$Url
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @('http', 'https')) { return '' }
        $hostName = $uri.IdnHost.ToLowerInvariant()
        $path = [Uri]::UnescapeDataString($uri.AbsolutePath).TrimEnd('/')
        if ([string]::IsNullOrWhiteSpace($path)) { $path = '/' }
        return $hostName + $path
    }
    catch {
        return ''
    }
}

function Invoke-JatModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Context)

    $availableChildIds = @(
        foreach ($child in @($Context['AvailableChildModules'])) {
            [string]$child.Id
        }
    )

    $extractionResult = $null
    $moduleResults = $Context['ModuleResults']
    if ($moduleResults -is [System.Collections.IDictionary] -and $moduleResults.Contains('Master.Extraction')) {
        $extractionResult = $moduleResults['Master.Extraction']
    }

    $linkedinData = $null
    if ($null -ne $extractionResult -and $null -ne $extractionResult.Data) {
        $linkedinData = Get-JatAssociationMasterValue -Object $extractionResult.Data -Names @('LinkedIn')
        if ($null -eq $linkedinData) {
            $captureSource = [string](Get-JatAssociationMasterValue -Object $extractionResult.Data -Names @('CaptureSource'))
            if ($captureSource -ieq 'linkedin') {
                $linkedinData = Get-JatAssociationMasterValue -Object $extractionResult.Data -Names @('ExtractedData')
            }
        }
    }

    $externalSource = $Context['ExternalSource']
    $diagnostics = [System.Collections.Generic.List[string]]::new()
    $externalAssociation = $null
    $interviewebResult = $null
    $needsFallback = $false
    $status = 'Partial'

    if ($availableChildIds -contains 'Association.ExternalSource' -and $null -ne $linkedinData -and $null -ne $externalSource) {
        $sourceUrl = [string]$Context['SourceUrl']
        $sourcePath = [string]$Context['SourcePath']
        $linkedinSource = @{
            Source = 'LinkedIn'
            SourceUrl = $sourceUrl
            StableUrlKey = Get-JatAssociationMasterStableUrlKey -Url $sourceUrl
            ArchivePath = $sourcePath
            Metadata = $Context['Metadata']
        }

        $dispatcher = $Context['InvokeChildModule']
        $externalResponse = & $dispatcher -TargetModuleId 'Association.ExternalSource' -Operation 'EvaluateAssociation' -Payload @{
            LinkedIn = $linkedinData
            LinkedInSource = $linkedinSource
            ExternalSource = $externalSource
        }

        if ($null -eq $externalResponse) {
            $diagnostics.Add('ExternalSource child returned no response.')
            $needsFallback = $true
        }
        else {
            $externalAssociation = $externalResponse.Data
            foreach ($diagnostic in @($externalResponse.Diagnostics)) { $diagnostics.Add([string]$diagnostic) }
            if ($externalResponse.Status -in @('Failed', 'Rejected', 'Skipped') -or $externalResponse.NeedsLegacyFallback) { $needsFallback = $true }
        }
    }
    elseif ($availableChildIds -contains 'Association.ExternalSource' -and $null -ne $linkedinData) {
        $diagnostics.Add('External association was selected but the external capture is missing.')
        $needsFallback = $true
    }

    $interviewebSource = $externalSource
    if ($null -eq $interviewebSource) {
        $interviewebSource = @{
            SourceUrl = [string]$Context['SourceUrl']
            CanonicalUrl = [string]$Context['SourceUrl']
            Html = $Context['Html']
            SourcePath = $Context['SourcePath']
            Metadata = $Context['Metadata']
        }
    }

    if ($availableChildIds -contains 'Association.intervieweb' -and $null -ne $interviewebSource) {
        $dispatcher = $Context['InvokeChildModule']
        $interviewebResponse = & $dispatcher -TargetModuleId 'Association.intervieweb' -Operation 'IdentifyPartnerPlatform' -Payload @{ ExternalSource = $interviewebSource }

        if ($null -eq $interviewebResponse) {
            $diagnostics.Add('Intervieweb child returned no response.')
            $needsFallback = $true
        }
        else {
            $interviewebResult = $interviewebResponse.Data
            foreach ($diagnostic in @($interviewebResponse.Diagnostics)) { $diagnostics.Add([string]$diagnostic) }
            $interviewebDecision = [string](Get-JatAssociationMasterValue -Object $interviewebResponse.Data -Names @('Decision'))
            $expectedNonInterviewebSkip = (
                $interviewebResponse.Status -eq 'Skipped' -and
                $interviewebDecision -eq 'NotIntervieweb'
            )
            if (
                $interviewebResponse.Status -in @('Failed', 'Rejected') -or
                (-not $expectedNonInterviewebSkip -and $interviewebResponse.Status -eq 'Skipped') -or
                (-not $expectedNonInterviewebSkip -and $interviewebResponse.NeedsLegacyFallback)
            ) {
                $needsFallback = $true
            }
        }
    }

    if ($null -eq $externalAssociation -and $null -eq $interviewebResult) {
        return New-JatModuleResult -ModuleId 'Master.Association' -Status 'Skipped' -Data $null -Diagnostics $diagnostics.ToArray() -NeedsLegacyFallback $needsFallback
    }

    $requiresCoreValidation = [bool](Get-JatAssociationMasterValue -Object $externalAssociation -Names @('RequiresCoreValidation'))
    $preserveBothArchives = [bool](Get-JatAssociationMasterValue -Object $externalAssociation -Names @('PreserveBothArchives'))
    $decision = [string](Get-JatAssociationMasterValue -Object $externalAssociation -Names @('Decision'))

    $data = [ordered]@{
        ExternalAssociation = $externalAssociation
        Intervieweb = $interviewebResult
        Decision = $decision
        RequiresCoreValidation = $requiresCoreValidation
        PreserveBothArchives = $preserveBothArchives
        RequiresManualConfirmation = $requiresCoreValidation
        AutoAssociationAllowed = $false
    }

    return New-JatModuleResult -ModuleId 'Master.Association' -Status $status -Data $data -Diagnostics $diagnostics.ToArray() -NeedsLegacyFallback $needsFallback
}

Export-ModuleMember -Function @('Invoke-JatModule')
