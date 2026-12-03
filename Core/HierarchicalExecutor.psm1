Set-StrictMode -Version Latest

$moduleManagerPath = Join-Path $PSScriptRoot 'ModuleManager.psm1'
if (-not (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)) {
    throw "Module manager not found: $moduleManagerPath"
}
Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop

function Invoke-JatHierarchicalAnalysis {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Plan,
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter()][scriptblock]$Persist
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $runspace = $null
    $powershell = $null
    $runspaceReleased = $false
    $persisted = $false
    $success = $false
    $requiresFallback = $false
    $errorMessage = $null

    if ($Plan.RequiresLegacyFallback) {
        return [PSCustomObject]@{
            Success = $false
            RequiresLegacyFallback = $true
            Persisted = $false
            RunspaceReleased = $true
            Results = @()
            Error = $null
        }
    }

    try {
        $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
        $registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot

        if ($registry.SchemaVersion -ne 2) {
            throw 'Hierarchical execution requires registry schema 2.'
        }
        if ($null -eq $Plan.PSObject.Properties['MasterChildMap']) {
            throw 'The hierarchical plan does not contain MasterChildMap.'
        }
        if (@($Plan.Modules).Count -eq 0) {
            throw 'The hierarchical plan contains no master module.'
        }

        $masterDefinitions = [System.Collections.Generic.List[object]]::new()
        $seenMasterIds = @{}

        foreach ($plannedMaster in @($Plan.Modules)) {
            $masterId = [string]$plannedMaster.Id
            if ([string]::IsNullOrWhiteSpace($masterId)) {
                throw 'A planned master has no identifier.'
            }
            if ($seenMasterIds.ContainsKey($masterId)) {
                throw "Duplicate master in plan: $masterId"
            }
            $seenMasterIds[$masterId] = $true

            $master = Resolve-JatModuleDefinition -ModuleId $masterId -ProjectRoot $ProjectRoot -Registry $registry
            if ([string]$master['Role'] -ne 'Master') {
                throw "Engine plan exposed a non-master module: $masterId"
            }
            if ($master.Enabled -ne $true) {
                throw "Planned master is disabled: $masterId"
            }

            $masterPath = Resolve-JatModulePath -ModuleId $masterId -ProjectRoot $ProjectRoot -Registry $registry -RequireExists
            $childIds = @()
            if ($Plan.MasterChildMap -is [System.Collections.IDictionary]) {
                if ($Plan.MasterChildMap.Contains($masterId)) {
                    $childIds = @($Plan.MasterChildMap[$masterId])
                }
            }
            else {
                $mapProperty = $Plan.MasterChildMap.PSObject.Properties[$masterId]
                if ($null -ne $mapProperty) {
                    $childIds = @($mapProperty.Value)
                }
            }

            $childDefinitions = [System.Collections.Generic.List[object]]::new()
            $seenChildIds = @{}

            foreach ($childIdValue in $childIds) {
                $childId = [string]$childIdValue
                if ([string]::IsNullOrWhiteSpace($childId)) {
                    continue
                }
                if ($seenChildIds.ContainsKey($childId)) {
                    throw "Duplicate child '$childId' in master '$masterId'."
                }
                $seenChildIds[$childId] = $true

                $child = Resolve-JatModuleDefinition -ModuleId $childId -ProjectRoot $ProjectRoot -Registry $registry
                if ([string]$child['Role'] -ne 'Child') {
                    throw "A non-child module was assigned to master '$masterId': $childId"
                }
                if ([string]$child['ParentId'] -ine $masterId) {
                    throw "Child '$childId' does not belong to master '$masterId'."
                }
                if ($child.Enabled -ne $true) {
                    throw "Planned child is disabled: $childId"
                }

                $childPath = Resolve-JatModulePath -ModuleId $childId -ProjectRoot $ProjectRoot -Registry $registry -RequireExists
                $childDefinitions.Add([PSCustomObject]@{
                    Id = $childId
                    ParentId = $masterId
                    Path = $childPath
                    Dependencies = @($child['Dependencies'] | ForEach-Object { [string]$_ })
                })
            }

            $masterDefinitions.Add([PSCustomObject]@{
                Id = $masterId
                Path = $masterPath
                ChildModules = @($childDefinitions.ToArray())
            })
        }

        $allSelectedChildIds = @(
            foreach ($definition in $masterDefinitions) {
                foreach ($child in @($definition.ChildModules)) {
                    [string]$child.Id
                }
            }
        )
        $plannedChildIds = @($Plan.SelectedChildIds)
        if ($allSelectedChildIds.Count -ne $plannedChildIds.Count) {
            throw 'The child module map does not match SelectedChildIds.'
        }
        foreach ($selectedChildId in $plannedChildIds) {
            if ($allSelectedChildIds -notcontains [string]$selectedChildId) {
                throw "Selected child '$selectedChildId' is not assigned to an executed master."
            }
        }

        # Validate that the plan respects master dependencies. This prevents
        # a consumer master from running before its required producer.
        $masterPositions = @{}
        for ($masterIndex = 0; $masterIndex -lt $masterDefinitions.Count; $masterIndex++) {
            $masterPositions[[string]$masterDefinitions[$masterIndex].Id] = $masterIndex
        }
        for ($masterIndex = 0; $masterIndex -lt $masterDefinitions.Count; $masterIndex++) {
            $masterDefinition = $masterDefinitions[$masterIndex]
            $registryMaster = Resolve-JatModuleDefinition -ModuleId ([string]$masterDefinition.Id) -ProjectRoot $ProjectRoot -Registry $registry
            foreach ($dependencyIdValue in @($registryMaster['Dependencies'])) {
                $dependencyId = [string]$dependencyIdValue
                if ([string]::IsNullOrWhiteSpace($dependencyId)) {
                    continue
                }
                if (-not $masterPositions.ContainsKey($dependencyId)) {
                    throw "Master dependency '$dependencyId' is missing from the execution plan."
                }
                if ($masterPositions[$dependencyId] -ge $masterIndex) {
                    throw "Master dependency '$dependencyId' must execute before '$($masterDefinition.Id)'."
                }
            }
        }

        $contractsPath = Join-Path $ProjectRoot 'Core/Contracts.psm1'
        if (-not (Test-Path -LiteralPath $contractsPath -PathType Leaf)) {
            throw "Module contracts not found: $contractsPath"
        }

        $definitionsJson = ConvertTo-Json -InputObject @($masterDefinitions.ToArray()) -Depth 32 -Compress -ErrorAction Stop
        $contextJson = ConvertTo-Json -InputObject $Context -Depth 64 -Compress -ErrorAction Stop

        $initialSessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($initialSessionState)
        $runspace.Open()
        $powershell = [System.Management.Automation.PowerShell]::Create()
        $powershell.Runspace = $runspace

        $executionScript = {
            param(
                [string]$ContractsPath,
                [string]$DefinitionsJson,
                [string]$ContextJson
            )

            $moduleResults = [System.Collections.Generic.List[object]]::new()
            $moduleResultsById = [ordered]@{}
            $script:JatChildDefinitionsById = @{}
            $script:JatChildResultsByMaster = @{}
            $script:JatMasterResultsById = $moduleResultsById

            try {
                $null = Import-Module -Name $ContractsPath -Force -ErrorAction Stop
                $masterList = @(ConvertFrom-Json -InputObject $DefinitionsJson -AsHashtable -ErrorAction Stop)
                $initialContext = ConvertFrom-Json -InputObject $ContextJson -AsHashtable -ErrorAction Stop

                foreach ($masterDefinition in $masterList) {
                    $masterId = [string]$masterDefinition.Id
                    foreach ($childDefinition in @($masterDefinition.ChildModules)) {
                        $script:JatChildDefinitionsById[[string]$childDefinition.Id] = $childDefinition
                    }
                    $script:JatChildResultsByMaster[$masterId] = [ordered]@{}
                }

                function Invoke-JatChildModuleInternal {
                    param(
                        [Parameter(Mandatory)][string]$CallerModuleId,
                        [Parameter(Mandatory)][string]$TargetModuleId,
                        [Parameter(Mandatory)][string]$Operation,
                        [Parameter()][AllowNull()][object]$Payload,
                        [Parameter(Mandatory)][hashtable]$MasterContext
                    )

                    $request = New-JatModuleCallRequest -CallerModuleId $CallerModuleId -TargetModuleId $TargetModuleId -Operation $Operation -Payload $Payload

                    if (-not $script:JatChildDefinitionsById.ContainsKey($TargetModuleId)) {
                        return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Rejected' -Diagnostics @("Child module is not selected by this analysis: $TargetModuleId")
                    }

                    $definition = $script:JatChildDefinitionsById[$TargetModuleId]
                    if ([string]$definition.ParentId -ine $CallerModuleId) {
                        return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Rejected' -Diagnostics @("Master '$CallerModuleId' is not authorized to invoke '$TargetModuleId'.")
                    }

                    $childResults = $script:JatChildResultsByMaster[$CallerModuleId]
                    if ($childResults.Contains($TargetModuleId)) {
                        $cachedResult = $childResults[$TargetModuleId]
                        $cachedStatus = [string]$cachedResult.Status
                        if ($cachedStatus -notin @('Success', 'Partial', 'Failed', 'Skipped')) {
                            $cachedStatus = 'Failed'
                        }
                        return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status $cachedStatus -Data $cachedResult.Data -Diagnostics @($cachedResult.Diagnostics) -NeedsLegacyFallback ([bool]$cachedResult.NeedsLegacyFallback)
                    }

                    foreach ($dependencyIdValue in @($definition.Dependencies)) {
                        $dependencyId = [string]$dependencyIdValue
                        if ([string]::IsNullOrWhiteSpace($dependencyId)) {
                            continue
                        }
                        if ($script:JatChildDefinitionsById.ContainsKey($dependencyId)) {
                            $dependencyDefinition = $script:JatChildDefinitionsById[$dependencyId]
                            if ([string]$dependencyDefinition.ParentId -ieq $CallerModuleId -and -not $childResults.Contains($dependencyId)) {
                                return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Rejected' -Diagnostics @("Dependency '$dependencyId' must be executed before '$TargetModuleId'.")
                            }
                            if ([string]$dependencyDefinition.ParentId -ine $CallerModuleId -and -not $script:JatMasterResultsById.Contains($dependencyId)) {
                                return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Rejected' -Diagnostics @("Cross-master dependency '$dependencyId' is not available yet. Cross-domain data must be passed through Engine context.")
                            }
                        }
                        elseif (-not $script:JatMasterResultsById.Contains($dependencyId)) {
                            return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Rejected' -Diagnostics @("Dependency '$dependencyId' has not been produced by Engine.")
                        }
                    }

                    $childContext = @{}
                    foreach ($key in $MasterContext.Keys) {
                        if ($key -in @('InvokeChildModule', 'AvailableChildModules', 'CurrentMasterId')) {
                            continue
                        }
                        $childContext[$key] = $MasterContext[$key]
                    }

                    if ($Payload -is [System.Collections.IDictionary]) {
                        foreach ($key in $Payload.Keys) {
                            $childContext[[string]$key] = $Payload[$key]
                        }
                    }
                    elseif ($null -ne $Payload) {
                        $childContext['ChildPayload'] = $Payload
                    }

                    $childContext['ModuleId'] = $TargetModuleId
                    $childContext['CallerModuleId'] = $CallerModuleId
                    $childContext['Operation'] = $Operation
                    $childContext['ChildPayload'] = $Payload
                    $childContext['PreviousResults'] = @($childResults.Values)
                    $childContext['ChildModuleResults'] = $childResults
                    $childContext.Remove('InvokeChildModule')

                    $loadedModule = $null
                    try {
                        $null = Import-Module -Name ([string]$definition.Path) -Force -ErrorAction Stop
                        $loadedModule = Get-Module | Where-Object { $_.Path -eq [string]$definition.Path } | Select-Object -First 1
                        if ($null -eq $loadedModule) {
                            throw "Unable to resolve loaded child module '$TargetModuleId'."
                        }

                        $moduleCommand = $loadedModule.ExportedCommands['Invoke-JatModule']
                        if ($null -eq $moduleCommand) {
                            throw "Child module '$TargetModuleId' does not export Invoke-JatModule."
                        }

                        $childResult = & $moduleCommand -Context $childContext
                        if ($null -eq $childResult -or -not (Test-JatModuleResult -Result $childResult)) {
                            throw "Child module '$TargetModuleId' returned an invalid JAT result."
                        }
                        if ([string]$childResult.ModuleId -ine $TargetModuleId) {
                            throw "Child module result identifier mismatch: $TargetModuleId."
                        }

                        $plainChildResult = ConvertTo-JatPlainData -InputObject $childResult
                        $childResults[$TargetModuleId] = $plainChildResult
                        $status = [string]$plainChildResult.Status
                        if ($status -notin @('Success', 'Partial', 'Failed', 'Skipped')) {
                            $status = 'Failed'
                        }

                        return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status $status -Data $plainChildResult.Data -Diagnostics @($plainChildResult.Diagnostics) -NeedsLegacyFallback ([bool]$plainChildResult.NeedsLegacyFallback)
                    }
                    catch {
                        return New-JatModuleCallResponse -RequestId $request.RequestId -TargetModuleId $TargetModuleId -Status 'Failed' -Diagnostics @($_.Exception.Message) -NeedsLegacyFallback $true
                    }
                    finally {
                        if ($null -ne $loadedModule) {
                            Remove-Module -Name $loadedModule.Name -Force -ErrorAction SilentlyContinue
                        }
                    }
                }

                foreach ($masterDefinition in $masterList) {
                    $masterId = [string]$masterDefinition.Id
                    $loadedMaster = $null

                    try {
                        $masterContext = @{}
                        foreach ($key in $initialContext.Keys) {
                            $masterContext[$key] = $initialContext[$key]
                        }

                        $masterContext['ModuleResults'] = $moduleResultsById
                        $masterContext['PreviousResults'] = @($moduleResults.ToArray())
                        $masterContext['CurrentMasterId'] = $masterId
                        $masterContext['AvailableChildModules'] = @(
                            foreach ($child in @($masterDefinition.ChildModules)) {
                                [PSCustomObject]@{
                                    Id = [string]$child.Id
                                    Dependencies = @($child.Dependencies)
                                }
                            }
                        )

                        $callerIdForDispatcher = $masterId
                        $masterContextForDispatcher = $masterContext
                        $dispatcher = {
                            param(
                                [Parameter(Mandatory)][string]$TargetModuleId,
                                [Parameter(Mandatory)][string]$Operation,
                                [Parameter()][AllowNull()][object]$Payload = $null
                            )
                            Invoke-JatChildModuleInternal -CallerModuleId $callerIdForDispatcher -TargetModuleId $TargetModuleId -Operation $Operation -Payload $Payload -MasterContext $masterContextForDispatcher
                        }.GetNewClosure()

                        $masterContext['InvokeChildModule'] = $dispatcher

                        $null = Import-Module -Name ([string]$masterDefinition.Path) -Force -ErrorAction Stop
                        $loadedMaster = Get-Module | Where-Object { $_.Path -eq [string]$masterDefinition.Path } | Select-Object -First 1
                        if ($null -eq $loadedMaster) {
                            throw "Unable to resolve loaded master module '$masterId'."
                        }

                        $masterCommand = $loadedMaster.ExportedCommands['Invoke-JatModule']
                        if ($null -eq $masterCommand) {
                            throw "Master module '$masterId' does not export Invoke-JatModule."
                        }

                        $masterResult = & $masterCommand -Context $masterContext
                        if ($null -eq $masterResult -or -not (Test-JatModuleResult -Result $masterResult)) {
                            throw "Master module '$masterId' returned an invalid JAT result."
                        }
                        if ([string]$masterResult.ModuleId -ine $masterId) {
                            throw "Master module result identifier mismatch: $masterId."
                        }

                        $plainMasterResult = ConvertTo-JatPlainData -InputObject $masterResult
                        $moduleResults.Add($plainMasterResult)
                        $moduleResultsById[$masterId] = $plainMasterResult
                    }
                    catch {
                        $failedResult = [ordered]@{
                            ContractVersion = 1
                            ModuleId = $masterId
                            Status = 'Failed'
                            Data = $null
                            Diagnostics = @($_.Exception.Message)
                            NeedsLegacyFallback = $true
                            CompletedAt = [DateTimeOffset]::Now.ToString('o')
                        }
                        $moduleResults.Add($failedResult)
                        $moduleResultsById[$masterId] = $failedResult
                    }
                    finally {
                        if ($null -ne $loadedMaster) {
                            Remove-Module -Name $loadedMaster.Name -Force -ErrorAction SilentlyContinue
                        }
                    }
                }

                $response = [ordered]@{
                    Success = $true
                    Results = @($moduleResults.ToArray())
                    Error = $null
                }
            }
            catch {
                $response = [ordered]@{
                    Success = $false
                    Results = @($moduleResults.ToArray())
                    Error = $_.Exception.Message
                }
            }

            ConvertTo-Json -InputObject $response -Depth 64 -Compress
        }

        $null = $powershell.AddScript($executionScript.ToString())
        $null = $powershell.AddArgument($contractsPath)
        $null = $powershell.AddArgument($definitionsJson)
        $null = $powershell.AddArgument($contextJson)
        $rawOutput = $powershell.Invoke()

        if ($powershell.HadErrors) {
            $details = @($powershell.Streams.Error | ForEach-Object { $_.ToString() })
            throw ("Hierarchical runspace errors: " + ($details -join ' | '))
        }
        if ($rawOutput.Count -ne 1) {
            throw "Unexpected number of hierarchical runspace responses: $($rawOutput.Count)."
        }

        $response = ConvertFrom-Json -InputObject ([string]$rawOutput[0]) -AsHashtable -ErrorAction Stop
        if (-not $response.Success) {
            throw "Hierarchical analysis failed: $($response.Error)"
        }

        foreach ($result in @($response.Results)) {
            $results.Add($result)
        }

        $requiresFallback = @(
            $results | Where-Object {
                $_.NeedsLegacyFallback -eq $true -or $_.Status -eq 'Failed'
            }
        ).Count -gt 0

        if ($requiresFallback) {
            $persisted = $false
        }
        elseif ($null -ne $Persist) {
            $persistResult = & $Persist -Results @($results.ToArray())
            if ($persistResult -eq $false) {
                throw 'Persistence of hierarchical analysis results failed.'
            }
            $persisted = $true
        }

        $success = $true
    }
    catch {
        $success = $false
        $requiresFallback = $true
        $persisted = $false
        $errorMessage = $_.Exception.Message
    }
    finally {
        if ($null -ne $powershell) {
            try { $powershell.Stop() } catch {}
            try {
                $powershell.Dispose()
                $powershell = $null
            }
            catch { $runspaceReleased = $false }
        }
        if ($null -ne $runspace) {
            try {
                $runspace.Close()
                $runspace.Dispose()
                $runspace = $null
            }
            catch { $runspaceReleased = $false }
        }
        if ($null -eq $runspace -and $null -eq $powershell) {
            $runspaceReleased = $true
        }
    }

    return [PSCustomObject]@{
        Success = $success
        RequiresLegacyFallback = $requiresFallback
        Persisted = $persisted
        RunspaceReleased = $runspaceReleased
        Results = @($results.ToArray())
        Error = $errorMessage
    }
}

Export-ModuleMember -Function @('Invoke-JatHierarchicalAnalysis')
