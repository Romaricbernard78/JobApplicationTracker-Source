#Requires -Version 7.0

<#
.SYNOPSIS
    Tests the modular foundation of JobApplicationTracker.

.DESCRIPTION
    Validates:
    - Core module loading
    - Module registry structure
    - Module identifiers
    - Module paths
    - HTML metadata extraction
    - Module planning
    - Association dependencies

.NOTES
    Project: JobApplicationTracker
    Test file: Tests/Test-ModularFoundation.ps1
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$CorePath = Join-Path $ProjectRoot "Core"

$RegistryPath = Join-Path $CorePath "module-registry.json"

$RequiredCoreModules = @(
    "ModuleManager.psm1",
    "ModulePlanner.psm1",
    "Contracts.psm1"
)

$script:PassedTests = 0
$script:FailedTests = 0
$script:SkippedTests = 0

# ---------------------------------------------------------------------------
# Test helpers
# ---------------------------------------------------------------------------

function Write-TestResult {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet("PASS", "FAIL", "SKIP")]
        [string]$Status,

        [string]$Details = ""
    )

    switch ($Status) {
        "PASS" {
            $script:PassedTests++
            $color = "Green"
        }

        "FAIL" {
            $script:FailedTests++
            $color = "Red"
        }

        "SKIP" {
            $script:SkippedTests++
            $color = "Yellow"
        }
    }

    $message = "[{0}] {1}" -f $Status, $Name

    if (-not [string]::IsNullOrWhiteSpace($Details)) {
        $message += " - $Details"
    }

    Write-Host $message -ForegroundColor $color
}

function Assert-Test {
    param(
        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter(Mandatory)]
        [string]$Name,

        [string]$Details = ""
    )

    if ($Condition) {
        Write-TestResult -Name $Name -Status "PASS" -Details $Details
    }
    else {
        Write-TestResult -Name $Name -Status "FAIL" -Details $Details
    }
}

function Get-ObjectPropertyValue {
    param(
        [object]$InputObject,
        [string]$PropertyName,
        [object]$DefaultValue = $null
    )

    if ($null -eq $InputObject) {
        return $DefaultValue
    }

    # Hashtable / OrderedHashtable
    if ($InputObject -is [System.Collections.IDictionary]) {

        if ($InputObject.Contains($PropertyName)) {
            return $InputObject[$PropertyName]
        }

        return $DefaultValue
    }
    # PSCustomObject
    elseif ($InputObject -is [PSCustomObject]) {

        $property = $InputObject.PSObject.Properties[$PropertyName]

        if ($null -ne $property) {
            return $property.Value
        }

        return $DefaultValue
    }

    return $DefaultValue
}

# ---------------------------------------------------------------------------
# Header
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host " JobApplicationTracker - Modular Foundation" -ForegroundColor Cyan
Write-Host " Test suite" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Project root: $ProjectRoot"
Write-Host ""

# ---------------------------------------------------------------------------
# Test 1 - Project structure
# ---------------------------------------------------------------------------

$requiredDirectories = @(
    "Application",
    "Core",
    "Modules",
    "Tests",
    "Legacy"
)

foreach ($directory in $requiredDirectories) {

    $directoryPath = Join-Path $ProjectRoot $directory

    Assert-Test `
        -Condition (Test-Path -LiteralPath $directoryPath -PathType Container) `
        -Name "Project directory: $directory"
}

# ---------------------------------------------------------------------------
# Test 2 - Core files
# ---------------------------------------------------------------------------

foreach ($moduleFile in $RequiredCoreModules) {

    $modulePath = Join-Path $CorePath $moduleFile

    Assert-Test `
        -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf) `
        -Name "Core module exists: $moduleFile"
}

# ---------------------------------------------------------------------------
# Test 3 - Module registry
# ---------------------------------------------------------------------------

$registry = $null
$moduleDefinitions = @()

if (Test-Path -LiteralPath $RegistryPath -PathType Leaf) {

    try {

        $registry = Get-Content -LiteralPath $RegistryPath -Raw |
            ConvertFrom-Json -ErrorAction Stop

        Assert-Test `
            -Condition ($registry.SchemaVersion -eq 1) `
            -Name "Registry schema version"

        $moduleDefinitions = @($registry.Modules)

        Assert-Test `
            -Condition ($moduleDefinitions.Count -gt 0) `
            -Name "Registry contains modules"

    }
    catch {

        Write-TestResult `
            -Name "Registry JSON validation" `
            -Status "FAIL" `
            -Details $_.Exception.Message
    }

}
else {

    Write-TestResult `
        -Name "Module registry exists" `
        -Status "FAIL" `
        -Details "module-registry.json was not found."
}

# ---------------------------------------------------------------------------
# Test 4 - Module identifiers
# ---------------------------------------------------------------------------

if ($moduleDefinitions.Count -gt 0) {

    $moduleIds = @(
        $moduleDefinitions |
            ForEach-Object { $_.Id }
    )

    $uniqueIds = @(
        $moduleIds |
            Select-Object -Unique
    )

    Assert-Test `
        -Condition ($moduleIds.Count -eq $uniqueIds.Count) `
        -Name "Module identifiers are unique"

    foreach ($definition in $moduleDefinitions) {

        $validDefinition = (
            -not [string]::IsNullOrWhiteSpace($definition.Id) -and
            -not [string]::IsNullOrWhiteSpace($definition.Name) -and
            -not [string]::IsNullOrWhiteSpace($definition.Type) -and
            -not [string]::IsNullOrWhiteSpace($definition.Path)
        )

        Assert-Test `
            -Condition $validDefinition `
            -Name "Module definition: $($definition.Id)"
    }
}

# ---------------------------------------------------------------------------
# Test 5 - Module paths
# ---------------------------------------------------------------------------

if ($moduleDefinitions.Count -gt 0) {

    foreach ($definition in $moduleDefinitions) {

        $modulePath = Join-Path $ProjectRoot $definition.Path

        $normalizedRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
        $normalizedPath = [System.IO.Path]::GetFullPath($modulePath)

        $rootPrefix = $normalizedRoot.TrimEnd(
            [System.IO.Path]::DirectorySeparatorChar,
            [System.IO.Path]::AltDirectorySeparatorChar
        ) + [System.IO.Path]::DirectorySeparatorChar

        $insideProject = $normalizedPath.StartsWith(
            $rootPrefix,
            [System.StringComparison]::OrdinalIgnoreCase
        )

        Assert-Test `
            -Condition $insideProject `
            -Name "Module path is inside project: $($definition.Id)"

        if (Test-Path -LiteralPath $normalizedPath -PathType Leaf) {

            Write-TestResult `
                -Name "Module file available: $($definition.Id)" `
                -Status "PASS"
        }
        else {

            Write-TestResult `
                -Name "Module file available: $($definition.Id)" `
                -Status "SKIP" `
                -Details "Module implementation has not been created yet."
        }
    }
}

# ---------------------------------------------------------------------------
# Test 6 - Load Core modules
# ---------------------------------------------------------------------------

$coreModulesLoaded = $true

foreach ($moduleFile in $RequiredCoreModules) {

    $modulePath = Join-Path $CorePath $moduleFile

    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
        $coreModulesLoaded = $false
        continue
    }

    try {

        Import-Module $modulePath -Force -ErrorAction Stop

    }
    catch {

        $coreModulesLoaded = $false

        Write-TestResult `
            -Name "Import Core module: $moduleFile" `
            -Status "FAIL" `
            -Details $_.Exception.Message
    }
}

if ($coreModulesLoaded) {

    Write-TestResult `
        -Name "Core modules imported" `
        -Status "PASS"
}
else {

    Write-TestResult `
        -Name "Core modules imported" `
        -Status "FAIL"
}

# ---------------------------------------------------------------------------
# Test 7 - Required Core functions
# ---------------------------------------------------------------------------

$requiredFunctions = @(
    "Get-JatModuleRegistry",
    "Resolve-JatModuleDefinition",
    "Resolve-JatModulePath",
    "Get-JatEnabledModuleDefinitions",
    "Get-JatHtmlMetadata",
    "Get-JatModulePlan",
    "New-JatModuleResult",
    "ConvertTo-JatPlainData",
    "Test-JatModuleResult"
)

foreach ($functionName in $requiredFunctions) {

    $functionExists = $null -ne (
        Get-Command -Name $functionName -ErrorAction SilentlyContinue
    )

    Assert-Test `
        -Condition $functionExists `
        -Name "Core function available: $functionName"
}

# ---------------------------------------------------------------------------
# Test 8 - HTML metadata extraction
# ---------------------------------------------------------------------------

$metadata = $null

$testHtml = @'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta name="jat-version" content="1">
    <meta name="jat-capture-source" content="linkedin">
    <meta name="jat-job-id" content="4486862640">
    <meta content="external-source" name="jat-association-hint">
</head>
<body>
    <h1>Test job posting</h1>
</body>
</html>
'@

if (Get-Command "Get-JatHtmlMetadata" -ErrorAction SilentlyContinue) {

    try {

        $metadata = Get-JatHtmlMetadata -Html $testHtml

        Assert-Test `
            -Condition ($null -ne $metadata) `
            -Name "HTML metadata extraction"

        if ($null -ne $metadata) {

            Assert-Test `
                -Condition ($metadata["jat-version"] -eq "1") `
                -Name "Metadata: jat-version"

            Assert-Test `
                -Condition ($metadata["jat-capture-source"] -eq "linkedin") `
                -Name "Metadata: capture source"

            Assert-Test `
                -Condition ($metadata["jat-job-id"] -eq "4486862640") `
                -Name "Metadata: job ID"

            Assert-Test `
                -Condition ($metadata["jat-association-hint"] -eq "external-source") `
                -Name "Metadata attributes in reverse order"
        }
    }
    catch {

        Write-TestResult `
            -Name "HTML metadata extraction" `
            -Status "FAIL" `
            -Details $_.Exception.Message
    }
}
else {

    Write-TestResult `
        -Name "HTML metadata extraction" `
        -Status "SKIP" `
        -Details "Get-JatHtmlMetadata is unavailable."
}

# ---------------------------------------------------------------------------
# Test 9 - Module planner
# ---------------------------------------------------------------------------

if (Get-Command "Get-JatModulePlan" -ErrorAction SilentlyContinue) {

    try {

        $planCommand = Get-Command "Get-JatModulePlan"

        $planParameters = @{}

        if ($planCommand.Parameters.ContainsKey("Html")) {
            $planParameters["Html"] = $testHtml
        }

        if ($planCommand.Parameters.ContainsKey("Metadata")) {
            $planParameters["Metadata"] = $metadata
        }

        if ($planCommand.Parameters.ContainsKey("ProjectRoot")) {
            $planParameters["ProjectRoot"] = $ProjectRoot
        }

        if ($planCommand.Parameters.ContainsKey("RegistryPath")) {
            $planParameters["RegistryPath"] = $RegistryPath
        }

        if ($planCommand.Parameters.ContainsKey("ModuleDefinitions")) {
            $planParameters["ModuleDefinitions"] = $moduleDefinitions
        }

        if ($planCommand.Parameters.ContainsKey("Modules")) {
            $planParameters["Modules"] = $moduleDefinitions
        }

        $plan = Get-JatModulePlan @planParameters

        Assert-Test `
            -Condition ($null -ne $plan) `
            -Name "Module planner returns a result"

        $requiresFallback = Get-ObjectPropertyValue `
            -InputObject $plan `
            -PropertyName "RequiresLegacyFallback" `
            -DefaultValue $null

        Assert-Test `
            -Condition ($null -ne $requiresFallback) `
            -Name "Module plan exposes fallback information"

        $plannedModules = Get-ObjectPropertyValue `
            -InputObject $plan `
            -PropertyName "Modules" `
            -DefaultValue @()

        if ($null -eq $plannedModules) {
            $plannedModules = @()
        }

        Write-Host ""
        Write-Host "Planned modules:" -ForegroundColor Cyan

        foreach ($plannedModule in @($plannedModules)) {

            $moduleId = Get-ObjectPropertyValue `
                -InputObject $plannedModule `
                -PropertyName "Id" `
                -DefaultValue "Unknown"

            Write-Host " - $moduleId"
        }

    }
    catch {

        Write-TestResult `
            -Name "Module planner execution" `
            -Status "FAIL" `
            -Details $_.Exception.Message
    }
}
else {

    Write-TestResult `
        -Name "Module planner execution" `
        -Status "SKIP" `
        -Details "Get-JatModulePlan is unavailable."
}

# ---------------------------------------------------------------------------
# Test 10 - Association dependency declaration
# ---------------------------------------------------------------------------

$interviewebDefinition = $moduleDefinitions |
    Where-Object { $_.Id -eq "Association.intervieweb" } |
    Select-Object -First 1

if ($null -ne $interviewebDefinition) {

    $dependencies = @($interviewebDefinition.Dependencies)

    Assert-Test `
        -Condition ($dependencies -contains "Association.ExternalSource") `
        -Name "Intervieweb dependency declaration"
}
else {

    Write-TestResult `
        -Name "Intervieweb dependency declaration" `
        -Status "SKIP" `
        -Details "Intervieweb is not registered."
}

# ---------------------------------------------------------------------------
# Test summary
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host " Test summary" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan

Write-Host "Passed : $script:PassedTests" -ForegroundColor Green
Write-Host "Failed : $script:FailedTests" -ForegroundColor Red
Write-Host "Skipped: $script:SkippedTests" -ForegroundColor Yellow

Write-Host ""

if ($script:FailedTests -gt 0) {

    Write-Host "Some tests failed." -ForegroundColor Red
    exit 1
}

Write-Host "All available tests passed." -ForegroundColor Green
exit 0