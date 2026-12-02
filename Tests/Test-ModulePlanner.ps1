Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ==================================================
# JobApplicationTracker
# Module Planner Tests
# ==================================================

$ProjectRoot = Split-Path -Parent $PSScriptRoot

$ModuleManagerPath = Join-Path $ProjectRoot 'Core/ModuleManager.psm1'
$ModulePlannerPath = Join-Path $ProjectRoot 'Core/ModulePlanner.psm1'

$script:Passed = 0
$script:Failed = 0

# ==================================================
# Test helpers
# ==================================================

function Add-TestResult {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Success,

        [string]$Details
    )

    if ($Success) {
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:Failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red

        if ($Details) {
            Write-Host "       $Details" -ForegroundColor Red
        }
    }
}

function Test-ModuleOrder {
    param(
        [object[]]$Modules,
        [string]$First,
        [string]$Second
    )

    $firstIndex = -1
    $secondIndex = -1

    for ($i = 0; $i -lt $Modules.Count; $i++) {

        if ([string]$Modules[$i].Id -ieq $First) {
            $firstIndex = $i
        }

        if ([string]$Modules[$i].Id -ieq $Second) {
            $secondIndex = $i
        }
    }

    return (
        $firstIndex -ge 0 -and
        $secondIndex -ge 0 -and
        $firstIndex -lt $secondIndex
    )
}

# ==================================================
# Import core modules
# ==================================================

Write-Host ""
Write-Host "============================================"
Write-Host " JobApplicationTracker - Module Planner"
Write-Host " Test suite"
Write-Host "============================================"
Write-Host ""

try {

    if (-not (Test-Path -LiteralPath $ModuleManagerPath)) {
        throw "ModuleManager.psm1 not found."
    }

    if (-not (Test-Path -LiteralPath $ModulePlannerPath)) {
        throw "ModulePlanner.psm1 not found."
    }

    Import-Module $ModuleManagerPath -Force
    Import-Module $ModulePlannerPath -Force

    Add-TestResult `
        -Name 'Core modules imported' `
        -Success $true

}
catch {

    Add-TestResult `
        -Name 'Core modules imported' `
        -Success $false `
        -Details $_.Exception.Message

    throw
}

# ==================================================
# Test registry
# ==================================================

$testRegistry = @{
    SchemaVersion = 1

    Modules = @(
        [PSCustomObject]@{
            Id = 'Extraction.LinkedIn'
            Name = 'LinkedIn'
            Type = 'Extraction'
            Path = 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
            Enabled = $true
            Priority = 10
            Dependencies = @()
        }

        [PSCustomObject]@{
            Id = 'Association.ExternalSource'
            Name = 'ExternalSource'
            Type = 'Association'
            Path = 'Modules/Association/ExternalSource.psm1'
            Enabled = $true
            Priority = 50
            Dependencies = @()
        }

        [PSCustomObject]@{
            Id = 'Association.intervieweb'
            Name = 'Intervieweb'
            Type = 'Association'
            Path = 'Modules/Association/Intervieweb.psm1'
            Enabled = $true
            Priority = 40
            Dependencies = @(
                'Association.ExternalSource'
            )
        }
    )
}

# ==================================================
# Test 1 - Intervieweb detection
# ==================================================

try {

    $metadata = @{
        'jat-partner-source' = 'intervieweb'
    }

    $plan = Get-JatModulePlan `
        -Metadata $metadata `
        -Registry $testRegistry `
        -ProjectRoot $ProjectRoot

    $found = @(
        $plan.ModuleIds | Where-Object {
            $_ -ieq 'Association.intervieweb'
        }
    ).Count -eq 1

    Add-TestResult `
        -Name 'Intervieweb module is selected' `
        -Success $found

}
catch {

    Add-TestResult `
        -Name 'Intervieweb module is selected' `
        -Success $false `
        -Details $_.Exception.Message
}

# ==================================================
# Test 2 - Automatic dependency
# ==================================================

try {

    $found = @(
        $plan.ModuleIds | Where-Object {
            $_ -ieq 'Association.ExternalSource'
        }
    ).Count -eq 1

    Add-TestResult `
        -Name 'ExternalSource dependency is automatically selected' `
        -Success $found

}
catch {

    Add-TestResult `
        -Name 'ExternalSource dependency is automatically selected' `
        -Success $false `
        -Details $_.Exception.Message
}

# ==================================================
# Test 3 - Dependency execution order
# ==================================================

try {

    $correctOrder = Test-ModuleOrder `
        -Modules @($plan.Modules) `
        -First 'Association.ExternalSource' `
        -Second 'Association.intervieweb'

    Add-TestResult `
        -Name 'ExternalSource precedes Intervieweb' `
        -Success $correctOrder

}
catch {

    Add-TestResult `
        -Name 'ExternalSource precedes Intervieweb' `
        -Success $false `
        -Details $_.Exception.Message
}

# ==================================================
# Test 4 - No duplicate modules
# ==================================================

try {

    $metadata = @{
        'jat-association-hint' = 'external-source'
        'jat-partner-source' = 'intervieweb'
    }

    $plan = Get-JatModulePlan `
        -Metadata $metadata `
        -Registry $testRegistry `
        -ProjectRoot $ProjectRoot

    $moduleCount = @($plan.ModuleIds).Count

    $uniqueCount = @(
        $plan.ModuleIds | Select-Object -Unique
    ).Count

    Add-TestResult `
        -Name 'No duplicate modules are selected' `
        -Success ($moduleCount -eq $uniqueCount -and $moduleCount -eq 2)

}
catch {

    Add-TestResult `
        -Name 'No duplicate modules are selected' `
        -Success $false `
        -Details $_.Exception.Message
}

# ==================================================
# Test 5 - LinkedIn extraction
# ==================================================

try {

    $metadata = @{
        'jat-capture-source' = 'linkedin'
    }

    $plan = Get-JatModulePlan `
        -Metadata $metadata `
        -Registry $testRegistry `
        -ProjectRoot $ProjectRoot

    $linkedinSelected = @(
        $plan.ModuleIds | Where-Object {
            $_ -ieq 'Extraction.LinkedIn'
        }
    ).Count -eq 1

    $externalNotSelected = @(
        $plan.ModuleIds | Where-Object {
            $_ -ieq 'Association.ExternalSource'
        }
    ).Count -eq 0

    Add-TestResult `
        -Name 'LinkedIn extraction remains functional' `
        -Success ($linkedinSelected -and $externalNotSelected)

}
catch {

    Add-TestResult `
        -Name 'LinkedIn extraction remains functional' `
        -Success $false `
        -Details $_.Exception.Message
}

# ==================================================
# Test 6 - Missing dependency
# ==================================================

try {

    $brokenRegistry = @{
        Modules = @(
            [PSCustomObject]@{
                Id = 'Association.intervieweb'
                Enabled = $true
                Priority = 40
                Dependencies = @(
                    'Association.Missing'
                )
            }
        )
    }

    $metadata = @{
        'jat-partner-source' = 'intervieweb'
    }

    $null = Get-JatModulePlan `
        -Metadata $metadata `
        -Registry $brokenRegistry `
        -ProjectRoot $ProjectRoot

    Add-TestResult `
        -Name 'Missing dependency is rejected' `
        -Success $false `
        -Details 'The planner accepted a missing dependency.'

}
catch {

    Add-TestResult `
        -Name 'Missing dependency is rejected' `
        -Success $true
}

# ==================================================
# Test 7 - Circular dependency
# ==================================================

try {

    $circularRegistry = @{
        Modules = @(
            [PSCustomObject]@{
                Id = 'Association.intervieweb'
                Enabled = $true
                Priority = 40
                Dependencies = @(
                    'Association.ExternalSource'
                )
            }

            [PSCustomObject]@{
                Id = 'Association.ExternalSource'
                Enabled = $true
                Priority = 50
                Dependencies = @(
                    'Association.intervieweb'
                )
            }
        )
    }

    $metadata = @{
        'jat-partner-source' = 'intervieweb'
    }

    $null = Get-JatModulePlan `
        -Metadata $metadata `
        -Registry $circularRegistry `
        -ProjectRoot $ProjectRoot

    Add-TestResult `
        -Name 'Circular dependency is rejected' `
        -Success $false `
        -Details 'The planner accepted a circular dependency.'

}
catch {

    Add-TestResult `
        -Name 'Circular dependency is rejected' `
        -Success $true
}

# ==================================================
# Test summary
# ==================================================

Write-Host ""
Write-Host "============================================"
Write-Host " Test summary"
Write-Host "============================================"

Write-Host "Passed : $script:Passed" -ForegroundColor Green
Write-Host "Failed : $script:Failed" -ForegroundColor $(if ($script:Failed -gt 0) { 'Red' } else { 'Green' })

Write-Host ""

if ($script:Failed -eq 0) {

    Write-Host "All Module Planner tests passed." -ForegroundColor Green
}
else {

    Write-Host "Some Module Planner tests failed." -ForegroundColor Red
    exit 1
}