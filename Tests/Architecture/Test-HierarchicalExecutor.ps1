[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('JAT-Hierarchy-' + [Guid]::NewGuid().ToString('N'))
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:PersistCalled = $false
$script:PersistResultCount = 0
$engine = $null

function Assert-JatHierarchyTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

try {
    $corePath = Join-Path $tempRoot 'Core'
    $modulesPath = Join-Path $tempRoot 'Modules'
    New-Item -ItemType Directory -Path $corePath -Force | Out-Null
    New-Item -ItemType Directory -Path $modulesPath -Force | Out-Null

    foreach ($fileName in @('Engine.psm1', 'HierarchicalExecutor.psm1', 'ModuleManager.psm1', 'Contracts.psm1')) {
        Copy-Item -LiteralPath (Join-Path $sourceRoot ('Core/' + $fileName)) -Destination (Join-Path $corePath $fileName) -Force
    }

    $extractionMasterPath = Join-Path $modulesPath 'Master.Extraction.psm1'
    $associationMasterPath = Join-Path $modulesPath 'Master.Association.psm1'
    $extractionChildPath = Join-Path $modulesPath 'Child.Extraction.psm1'
    $associationExternalPath = Join-Path $modulesPath 'Child.Association.External.psm1'
    $associationInterviewebPath = Join-Path $modulesPath 'Child.Association.Intervieweb.psm1'

    @'
function Invoke-JatModule {
    param([hashtable]$Context)

    $dispatcher = $Context['InvokeChildModule']
    $child = & $dispatcher -TargetModuleId 'Child.Extraction' -Operation 'Extract' -Payload @{ Company = 'Acme' }
    if ($child.Status -ne 'Success') {
        throw ('Extraction child failed: ' + ($child.Diagnostics -join '; '))
    }

    return New-JatModuleResult -ModuleId 'Master.Extraction' -Data @{
        Company = $child.Data.Company
        ChildStatus = $child.Status
    }
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $extractionMasterPath -Encoding UTF8

    @'
function Invoke-JatModule {
    param([hashtable]$Context)

    $dispatcher = $Context['InvokeChildModule']
    $crossMaster = & $dispatcher -TargetModuleId 'Child.Extraction' -Operation 'InvalidCrossMasterCall'
    if ($crossMaster.Status -ne 'Rejected') {
        throw 'Cross-master child invocation was not rejected.'
    }

    $early = & $dispatcher -TargetModuleId 'Child.Association.Intervieweb' -Operation 'Associate'
    if ($early.Status -ne 'Rejected') {
        throw 'Child dependency order was not enforced.'
    }

    $external = & $dispatcher -TargetModuleId 'Child.Association.External' -Operation 'Identify' -Payload @{ Marker = 'base-ready' }
    if ($external.Status -ne 'Success') {
        throw ('External child failed: ' + ($external.Diagnostics -join '; '))
    }

    $intervieweb = & $dispatcher -TargetModuleId 'Child.Association.Intervieweb' -Operation 'Associate' -Payload @{ Marker = 'partner-ready' }
    if ($intervieweb.Status -ne 'Success') {
        throw ('Intervieweb child failed: ' + ($intervieweb.Diagnostics -join '; '))
    }

    $previous = $Context['ModuleResults']['Master.Extraction']
    if ($previous.Data.Company -ne 'Acme') {
        throw 'Previous master result was not made available through Engine.'
    }

    return New-JatModuleResult -ModuleId 'Master.Association' -Data @{
        PreviousCompany = $previous.Data.Company
        ExternalMarker = $external.Data.Marker
        InterviewebMarker = $intervieweb.Data.Marker
        CrossMasterRejected = $crossMaster.Status -eq 'Rejected'
        DependencyOrderEnforced = $early.Status -eq 'Rejected'
    }
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $associationMasterPath -Encoding UTF8

    @'
function Invoke-JatModule {
    param([hashtable]$Context)
    return New-JatModuleResult -ModuleId 'Child.Extraction' -Data @{ Company = $Context['Company'] }
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $extractionChildPath -Encoding UTF8

    @'
function Invoke-JatModule {
    param([hashtable]$Context)
    return New-JatModuleResult -ModuleId 'Child.Association.External' -Data @{ Marker = $Context['Marker'] }
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $associationExternalPath -Encoding UTF8

    @'
function Invoke-JatModule {
    param([hashtable]$Context)
    return New-JatModuleResult -ModuleId 'Child.Association.Intervieweb' -Data @{ Marker = $Context['Marker'] }
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $associationInterviewebPath -Encoding UTF8

    $registry = @{
        SchemaVersion = 2
        Modules = @(
            @{
                Id = 'Master.Extraction'
                Type = 'Master'
                Role = 'Master'
                Path = 'Modules/Master.Extraction.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
                ChildModules = @('Child.Extraction')
            },
            @{
                Id = 'Child.Extraction'
                Type = 'Extraction'
                Role = 'Child'
                ParentId = 'Master.Extraction'
                Path = 'Modules/Child.Extraction.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = 'Master.Association'
                Type = 'Master'
                Role = 'Master'
                Path = 'Modules/Master.Association.psm1'
                Enabled = $true
                Priority = 20
                Dependencies = @('Master.Extraction')
                ChildModules = @('Child.Association.External', 'Child.Association.Intervieweb')
            },
            @{
                Id = 'Child.Association.External'
                Type = 'Association'
                Role = 'Child'
                ParentId = 'Master.Association'
                Path = 'Modules/Child.Association.External.psm1'
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = 'Child.Association.Intervieweb'
                Type = 'Association'
                Role = 'Child'
                ParentId = 'Master.Association'
                Path = 'Modules/Child.Association.Intervieweb.psm1'
                Enabled = $true
                Priority = 20
                Dependencies = @('Child.Association.External')
            }
        )
    }
    $registry | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath (Join-Path $corePath 'module-registry.json') -Encoding UTF8

    $plan = [PSCustomObject]@{
        Modules = @(
            [PSCustomObject]@{ Id = 'Master.Extraction' },
            [PSCustomObject]@{ Id = 'Master.Association' }
        )
        ModuleIds = @('Master.Extraction', 'Master.Association')
        SelectedChildIds = @('Child.Extraction', 'Child.Association.External', 'Child.Association.Intervieweb')
        MasterChildMap = [ordered]@{
            'Master.Extraction' = @('Child.Extraction')
            'Master.Association' = @('Child.Association.External', 'Child.Association.Intervieweb')
        }
        RequiresLegacyFallback = $false
    }

    $engine = Import-Module -Name (Join-Path $corePath 'Engine.psm1') -Force -PassThru
    $invokeCommand = $engine.ExportedCommands['Invoke-JatIsolatedAnalysis']

    Assert-JatHierarchyTest -Name 'Engine routes schema 2 plans through master modules only' -Test {
        if ($plan.ModuleIds -contains 'Child.Extraction') {
            throw 'A child module is exposed directly to Engine.'
        }
        if ($null -eq $invokeCommand) {
            throw 'Engine public entry point is missing.'
        }
    }

    $analysis = & $invokeCommand -Plan $plan -Context @{ CaptureSource = 'Test' } -ProjectRoot $tempRoot -Persist {
        param($Results)
        $script:PersistCalled = $true
        $script:PersistResultCount = @($Results).Count
        return $true
    }

    Assert-JatHierarchyTest -Name 'The isolated hierarchical analysis completes successfully' -Test {
        if (-not $analysis.Success) {
            throw ('Analysis failed: ' + $analysis.Error)
        }
        if ($analysis.RequiresLegacyFallback) {
            throw 'Unexpected legacy fallback request.'
        }
    }

    Assert-JatHierarchyTest -Name 'Only master results are returned to Engine' -Test {
        if (@($analysis.Results).Count -ne 2) {
            throw ('Expected 2 master results, received ' + @($analysis.Results).Count)
        }
        if (@($analysis.Results.ModuleId) -contains 'Child.Extraction') {
            throw 'A child result leaked into the top-level result list.'
        }
    }

    Assert-JatHierarchyTest -Name 'Master extraction aggregates its child result' -Test {
        $master = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Extraction' })[0]
        if ($null -eq $master -or $master.Data.Company -ne 'Acme') {
            throw 'Master extraction did not aggregate child output.'
        }
    }

    Assert-JatHierarchyTest -Name 'A master can read previous master output through Engine context' -Test {
        $master = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $master -or $master.Data.PreviousCompany -ne 'Acme') {
            throw 'Previous master output was not available.'
        }
    }

    Assert-JatHierarchyTest -Name 'The dispatcher rejects cross-master child invocation' -Test {
        $master = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $master -or -not $master.Data.CrossMasterRejected) {
            throw 'Cross-master child invocation was not rejected.'
        }
    }

    Assert-JatHierarchyTest -Name 'Child dependencies must be executed in order' -Test {
        $master = @($analysis.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })[0]
        if ($null -eq $master -or -not $master.Data.DependencyOrderEnforced) {
            throw 'Child dependency order was not enforced.'
        }
    }

    Assert-JatHierarchyTest -Name 'The persistence callback receives the two master results' -Test {
        if (-not $script:PersistCalled -or $script:PersistResultCount -ne 2 -or -not $analysis.Persisted) {
            throw 'Persistence callback did not receive the expected master results.'
        }
    }

    Assert-JatHierarchyTest -Name 'The isolated runspace is released' -Test {
        if (-not $analysis.RunspaceReleased) {
            throw 'Runspace was not released.'
        }
    }

    $persistFalseAnalysis = & $invokeCommand -Plan $plan -Context @{ CaptureSource = 'Test' } -ProjectRoot $tempRoot -Persist {
        param($Results)
        return $false
    }

    Assert-JatHierarchyTest -Name 'An explicit false persistence result is treated as a failure' -Test {
        if ($persistFalseAnalysis.Success) {
            throw 'Analysis unexpectedly succeeded after persistence returned false.'
        }
        if ($persistFalseAnalysis.Persisted) {
            throw 'Persistence was marked successful after the callback returned false.'
        }
        if (-not $persistFalseAnalysis.RequiresLegacyFallback) {
            throw 'Legacy fallback was not requested after persistence failed.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$persistFalseAnalysis.Error)) {
            throw 'No error was reported after persistence returned false.'
        }
        if (-not $persistFalseAnalysis.RunspaceReleased) {
            throw 'Runspace was not released after persistence returned false.'
        }
    }

    $persistNullAnalysis = & $invokeCommand -Plan $plan -Context @{ CaptureSource = 'Test' } -ProjectRoot $tempRoot -Persist {
        param($Results)
        return $null
    }

    Assert-JatHierarchyTest -Name 'A null persistence result is accepted as success' -Test {
        if (-not $persistNullAnalysis.Success) {
            throw 'Analysis unexpectedly failed after persistence returned null.'
        }
        if (-not $persistNullAnalysis.Persisted) {
            throw 'Persistence was not marked successful after the callback returned null.'
        }
        if ($persistNullAnalysis.RequiresLegacyFallback) {
            throw 'Legacy fallback was requested after persistence returned null.'
        }
        if (-not $persistNullAnalysis.RunspaceReleased) {
            throw 'Runspace was not released after persistence returned null.'
        }
    }

    $persistThrowAnalysis = & $invokeCommand -Plan $plan -Context @{ CaptureSource = 'Test' } -ProjectRoot $tempRoot -Persist {
        param($Results)
        throw 'Simulated persistence exception.'
    }

    Assert-JatHierarchyTest -Name 'A persistence callback exception is handled and releases the runspace' -Test {
        if ($persistThrowAnalysis.Success) {
            throw 'Analysis unexpectedly succeeded after the persistence callback threw.'
        }
        if ($persistThrowAnalysis.Persisted) {
            throw 'Persistence was marked successful after the callback threw.'
        }
        if (-not $persistThrowAnalysis.RequiresLegacyFallback) {
            throw 'Legacy fallback was not requested after the callback threw.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$persistThrowAnalysis.Error)) {
            throw 'No error was reported after the callback threw.'
        }
        if (-not $persistThrowAnalysis.RunspaceReleased) {
            throw 'Runspace was not released after the callback threw.'
        }
    }

    @'
function Invoke-JatModule {
    param([hashtable]$Context)
    return New-JatModuleResult -ModuleId 'Master.Association' -Data @{ Marker = 'fallback-required' } -NeedsLegacyFallback $true
}
Export-ModuleMember -Function 'Invoke-JatModule'
'@ | Set-Content -LiteralPath $associationMasterPath -Encoding UTF8

    $script:PersistCalled = $false
    $fallbackAnalysis = & $invokeCommand -Plan $plan -Context @{ CaptureSource = 'Test' } -ProjectRoot $tempRoot -Persist {
        param($Results)
        $script:PersistCalled = $true
        return $true
    }

    Assert-JatHierarchyTest -Name 'A master legacy fallback request prevents persistence' -Test {
        if (-not $fallbackAnalysis.Success) {
            throw ('Analysis failed unexpectedly: ' + $fallbackAnalysis.Error)
        }
        if (-not $fallbackAnalysis.RequiresLegacyFallback) {
            throw 'The master legacy fallback request was not propagated.'
        }
        if ($script:PersistCalled) {
            throw 'Persistence callback was called despite a master fallback request.'
        }
        if ($fallbackAnalysis.Persisted) {
            throw 'Persistence was marked successful despite a master fallback request.'
        }
        if (-not $fallbackAnalysis.RunspaceReleased) {
            throw 'Runspace was not released after a master fallback request.'
        }
    }
}
finally {
    if ($null -ne $engine) {
        Remove-Module -Name $engine.Name -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) {
        Write-Host $failure
    }
    exit 1
}
exit 0
