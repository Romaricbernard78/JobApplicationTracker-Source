Set-StrictMode -Version Latest

function Get-JatHtmlMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html
    )

    $metadata = @{}

    # Extract META tags independently of attribute order.
    $metaTags = [regex]::Matches(
        $Html,
        '(?is)<meta\b[^>]*>'
    )

    foreach ($tag in $metaTags) {

        $tagText = $tag.Value

        $nameMatch = [regex]::Match(
            $tagText,
            '(?is)\bname\s*=\s*(["''])(.*?)\1'
        )

        $contentMatch = [regex]::Match(
            $tagText,
            '(?is)\bcontent\s*=\s*(["''])(.*?)\1'
        )

        if (-not $nameMatch.Success -or -not $contentMatch.Success) {
            continue
        }

        $name = [System.Net.WebUtility]::HtmlDecode(
            $nameMatch.Groups[2].Value.Trim()
        )

        $value = [System.Net.WebUtility]::HtmlDecode(
            $contentMatch.Groups[2].Value.Trim()
        )

        if (
            $name -like 'jat-*' -and
            -not [string]::IsNullOrWhiteSpace($value)
        ) {
            $metadata[$name.ToLowerInvariant()] = $value
        }
    }

    return $metadata
}


function Get-JatModulePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Metadata,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [hashtable]$Registry,
		
		[Parameter()]
		[bool]$HasExternalSource = $false
    )

    # --------------------------------------------------
    # Registry
    # --------------------------------------------------

    if ($null -eq $Registry) {
        $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
    }

    if ($null -eq $Registry.Modules) {
        throw "The module registry does not contain a Modules collection."
    }

    $registryModules = @($Registry.Modules)

    $selectedModules = [System.Collections.Generic.List[object]]::new()
    $reasons = [System.Collections.Generic.List[string]]::new()

    # --------------------------------------------------
    # Metadata
    # --------------------------------------------------

    $captureSource = [string]$Metadata['jat-capture-source']
    $extractionHint = [string]$Metadata['jat-extraction-hint']
    $associationHint = [string]$Metadata['jat-association-hint']
    $partnerSource = [string]$Metadata['jat-partner-source']

    # --------------------------------------------------
    # Helper: select an enabled module
    # --------------------------------------------------

    function Add-JatSelectedModule {
        param(
            [Parameter(Mandatory)]
            [string]$ModuleId,

            [Parameter(Mandatory)]
            [string]$Reason
        )

        $module = @(
            $registryModules | Where-Object {
                [string]$_.Id -ieq $ModuleId -and
                $_.Enabled -eq $true
            }
        ) | Select-Object -First 1

        if ($null -eq $module) {
            $reasons.Add(
                "Module absent or disabled: $ModuleId"
            )
            return
        }

        $alreadySelected = @(
            $selectedModules | Where-Object {
                [string]$_.Id -ieq [string]$module.Id
            }
        ).Count -gt 0

        if (-not $alreadySelected) {
            $selectedModules.Add($module)
        }

        $reasons.Add($Reason)
    }

    # --------------------------------------------------
    # Specialized extraction
    # --------------------------------------------------

    $linkedinCaptureDetected = (
        $extractionHint -ieq 'linkedin' -or
        $captureSource -ieq 'linkedin'
    )

    if ($linkedinCaptureDetected) {
        Add-JatSelectedModule `
            -ModuleId 'Extraction.LinkedIn' `
            -Reason 'LinkedIn capture identified by metadata.'
    }
    elseif ($Registry.SchemaVersion -eq 2) {
        Add-JatSelectedModule `
            -ModuleId 'Extraction.GenericHtml' `
            -Reason 'Generic HTML extraction selected as the schema 2 fallback.'

        Add-JatSelectedModule `
            -ModuleId 'Extraction.SiteRules' `
            -Reason 'Site-specific extraction rules are evaluated after generic extraction.'
    }

    # Schema 1 keeps its historical module selection behavior.

    # --------------------------------------------------
    # External source identification
    # --------------------------------------------------

    $interviewebDetected = (
        $partnerSource -match '(?i)intervieweb' -or
        $associationHint -match '(?i)intervieweb'
    )

    $externalAssociationRequested = (
        $HasExternalSource -or
		$associationHint -ieq 'external-source' -or
		-not [string]::IsNullOrWhiteSpace($partnerSource) -or
		$interviewebDetected
    )

    if ($externalAssociationRequested) {

        Add-JatSelectedModule `
            -ModuleId 'Association.ExternalSource' `
            -Reason 'External source association requested.'
    }

    # --------------------------------------------------
    # Intervieweb association
    # --------------------------------------------------

    if ($interviewebDetected) {

        Add-JatSelectedModule `
            -ModuleId 'Association.intervieweb' `
            -Reason 'Intervieweb partner identified by metadata.'
    }

    # --------------------------------------------------
    # Resolve all dependencies recursively
    # --------------------------------------------------

    $resolvedModules = @{}
    $visitingModules = @{}

    foreach ($module in $selectedModules) {
        $resolvedModules[[string]$module.Id] = $module
    }

    function Resolve-JatModuleDependencies {
        param(
            [Parameter(Mandatory)]
            [object]$Module
        )

        $moduleId = [string]$Module.Id

        if ($visitingModules.ContainsKey($moduleId)) {
            throw "Circular module dependency detected: $moduleId"
        }

        $visitingModules[$moduleId] = $true

        foreach ($dependencyId in @($Module.Dependencies)) {

            $dependencyId = [string]$dependencyId

            if ([string]::IsNullOrWhiteSpace($dependencyId)) {
                continue
            }

            $dependency = @(
                $registryModules | Where-Object {
                    [string]$_.Id -ieq $dependencyId -and
                    $_.Enabled -eq $true
                }
            ) | Select-Object -First 1

            if ($null -eq $dependency) {
                throw (
                    "Dependency missing or disabled: " +
                    "$dependencyId (required by $moduleId)"
                )
            }

            if (-not $resolvedModules.ContainsKey([string]$dependency.Id)) {

                $resolvedModules[[string]$dependency.Id] = $dependency

                $reasons.Add(
                    "Dependency added: $($dependency.Id) required by $moduleId."
                )
            }

            Resolve-JatModuleDependencies -Module $dependency
        }

        $visitingModules.Remove($moduleId)
    }

    foreach ($module in @($selectedModules)) {
        Resolve-JatModuleDependencies -Module $module
    }

    # --------------------------------------------------
    # Topological ordering
    # Dependencies must always precede their consumers.
    # Priority is used only when dependencies allow it.
    # --------------------------------------------------

    $orderedModules = [System.Collections.Generic.List[object]]::new()
    $completedModules = @{}
    $orderingModules = @{}

    function Add-JatModuleInDependencyOrder {
        param(
            [Parameter(Mandatory)]
            [object]$Module
        )

        $moduleId = [string]$Module.Id

        if ($completedModules.ContainsKey($moduleId)) {
            return
        }

        if ($orderingModules.ContainsKey($moduleId)) {
            throw "Circular module dependency detected: $moduleId"
        }

        $orderingModules[$moduleId] = $true

        foreach ($dependencyId in @($Module.Dependencies)) {

            $dependencyId = [string]$dependencyId

            if ([string]::IsNullOrWhiteSpace($dependencyId)) {
                continue
            }

            $dependency = $resolvedModules[$dependencyId]

            if ($null -eq $dependency) {
                throw (
                    "Resolved dependency not found: " +
                    "$dependencyId (required by $moduleId)"
                )
            }

            Add-JatModuleInDependencyOrder -Module $dependency
        }

        $orderingModules.Remove($moduleId)
        $completedModules[$moduleId] = $true

        $orderedModules.Add($Module)
    }

    $modulesToOrder = @(
        $resolvedModules.Values |
            Sort-Object -Property Priority, Id
    )

    foreach ($module in $modulesToOrder) {
        Add-JatModuleInDependencyOrder -Module $module
    }

    # --------------------------------------------------
    # Result
    # --------------------------------------------------

    $planModules = @($orderedModules.ToArray())
    $selectedChildIds = @()
    $masterChildMap = [ordered]@{}

    # Schema 1 keeps the historical flat execution plan.
    # Schema 2 exposes only masters to the Engine; child selection
    # remains explicit metadata for the master's controlled dispatcher.
    if ($Registry.SchemaVersion -eq 2) {

        $masterDefinitions = @{}
        $masterOrder = [System.Collections.Generic.List[string]]::new()

        foreach ($selectedModule in $orderedModules) {

            $selectedRole = [string]$selectedModule.Role

            if ($selectedRole -eq 'Child') {

                $childId = [string]$selectedModule.Id
                $parentId = [string]$selectedModule.ParentId

                $parentDefinition = @(
                    $registryModules | Where-Object {
                        [string]$_.Id -ieq $parentId -and
                        $_.Enabled -eq $true -and
                        [string]$_.Role -eq 'Master'
                    }
                ) | Select-Object -First 1

                if ($null -eq $parentDefinition) {
                    throw "Master parent missing or disabled for selected child '$childId': '$parentId'."
                }

                if (-not $masterDefinitions.ContainsKey($parentId)) {
                    $masterDefinitions[$parentId] = $parentDefinition
                    $masterOrder.Add($parentId)
                }
                $selectedChildIds += $childId

                if (-not $masterChildMap.Contains($parentId)) {
                    $masterChildMap[$parentId] = [System.Collections.Generic.List[string]]::new()
                }

                $masterChildMap[$parentId].Add($childId)
            }
            elseif ($selectedRole -eq 'Master') {
                $selectedMasterId = [string]$selectedModule.Id
                if (-not $masterDefinitions.ContainsKey($selectedMasterId)) {
                    $masterDefinitions[$selectedMasterId] = $selectedModule
                    $masterOrder.Add($selectedMasterId)
                }
            }
        }

        # Resolve master-to-master dependencies independently from child
        # dependencies. The Engine executes masters sequentially and exposes
        # earlier master results through its shared context.
        $orderedMasterIds = [System.Collections.Generic.List[string]]::new()
        $completedMasters = @{}
        $visitingMasters = @{}

        function Add-JatMasterInDependencyOrder {
            param([Parameter(Mandatory)][string]$MasterId)

            if ($completedMasters.ContainsKey($MasterId)) {
                return
            }
            if ($visitingMasters.ContainsKey($MasterId)) {
                throw "Circular master dependency detected: $MasterId"
            }
            if (-not $masterDefinitions.ContainsKey($MasterId)) {
                throw "Master dependency is not registered for execution: $MasterId"
            }

            $visitingMasters[$MasterId] = $true
            $masterDefinition = $masterDefinitions[$MasterId]

            foreach ($dependencyIdValue in @($masterDefinition.Dependencies)) {
                $dependencyId = [string]$dependencyIdValue
                if ([string]::IsNullOrWhiteSpace($dependencyId)) {
                    continue
                }

                $dependencyDefinition = @(
                    $registryModules | Where-Object {
                        [string]$_.Id -ieq $dependencyId -and
                        $_.Enabled -eq $true
                    }
                ) | Select-Object -First 1

                if ($null -eq $dependencyDefinition) {
                    throw "Master dependency missing or disabled: $dependencyId (required by $MasterId)"
                }
                if ([string]$dependencyDefinition.Role -ne 'Master') {
                    throw "Master '$MasterId' must depend on another Master, not '$dependencyId'."
                }

                if (-not $masterDefinitions.ContainsKey($dependencyId)) {
                    $masterDefinitions[$dependencyId] = $dependencyDefinition
                }

                Add-JatMasterInDependencyOrder -MasterId $dependencyId
            }

            $visitingMasters.Remove($MasterId)
            $completedMasters[$MasterId] = $true
            $orderedMasterIds.Add($MasterId)
        }

        foreach ($masterId in @($masterOrder.ToArray())) {
            Add-JatMasterInDependencyOrder -MasterId $masterId
        }

        $masterOrder = $orderedMasterIds

        # Preserve the topological order. Sorting masters by priority here
        # could place a consumer before its dependency.
        $planModules = @(
            foreach ($masterId in $masterOrder) {
                $masterDefinitions[$masterId]
            }
        )

        $normalizedMasterChildMap = [ordered]@{}
        foreach ($masterId in $masterChildMap.Keys) {
            $normalizedMasterChildMap[$masterId] = @($masterChildMap[$masterId].ToArray())
        }

        $masterChildMap = $normalizedMasterChildMap
    }

    $requiresLegacyFallback = ($planModules.Count -eq 0)

    if ($requiresLegacyFallback) {
        $reasons.Add('No specialized master module identified: legacy engine recommended.')
    }

    return [PSCustomObject]@{
        Modules = @($planModules)

        ModuleIds = @(
            $planModules | ForEach-Object {
                [string]$_.Id
            }
        )

        SelectedChildIds = @($selectedChildIds)

        MasterChildMap = $masterChildMap

        Reasons = @($reasons.ToArray())

        RequiresLegacyFallback = $requiresLegacyFallback

        Metadata = $Metadata
    }
}


Export-ModuleMember -Function @(
    'Get-JatHtmlMetadata'
    'Get-JatModulePlan'
)
