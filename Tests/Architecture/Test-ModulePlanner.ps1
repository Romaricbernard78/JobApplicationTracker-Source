[CmdletBinding()]
param(
    [Parameter()]
    [string]$ProjectRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Import-Module -Name (Join-Path $ProjectRoot "Core/ModuleManager.psm1") -Force -ErrorAction Stop
Import-Module -Name (Join-Path $ProjectRoot "Core/ModulePlanner.psm1") -Force -ErrorAction Stop

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatPlannerTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

$registry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = "Master.Extraction"
            Type = "Master"
            Role = "Master"
            Path = "Modules/Master/Extraction/Extraction.psm1"
            Enabled = $true
            Priority = 90
            Dependencies = @()
            ChildModules = @("Extraction.LinkedIn", "Extraction.GenericHtml", "Extraction.SiteRules")
        },
        @{
            Id = "Extraction.LinkedIn"
            Type = "Extraction"
            Role = "Child"
            ParentId = "Master.Extraction"
            Path = "Modules/Extraction/LinkedIn/LinkedIn.psm1"
            Enabled = $true
            Priority = 90
            Dependencies = @()
        },
        @{
            Id = "Extraction.GenericHtml"
            Type = "Extraction"
            Role = "Child"
            ParentId = "Master.Extraction"
            Path = "Modules/Extraction/GenericHtml/GenericHtml.psm1"
            Enabled = $true
            Priority = 95
            Dependencies = @()
        },
        @{
            Id = "Extraction.SiteRules"
            Type = "Extraction"
            Role = "Child"
            ParentId = "Master.Extraction"
            Path = "Modules/Extraction/SiteRules/SiteRules.psm1"
            Enabled = $true
            Priority = 100
            Dependencies = @("Extraction.GenericHtml")
        },
        @{
            Id = "Master.Association"
            Type = "Master"
            Role = "Master"
            Path = "Modules/Master/Association/Association.psm1"
            Enabled = $true
            Priority = 1
            Dependencies = @("Master.Extraction")
            ChildModules = @("Association.ExternalSource", "Association.intervieweb")
        },
        @{
            Id = "Association.ExternalSource"
            Type = "Association"
            Role = "Child"
            ParentId = "Master.Association"
            Path = "Modules/Association/ExternalSource.psm1"
            Enabled = $true
            Priority = 1
            Dependencies = @()
        },
        @{
            Id = "Association.intervieweb"
            Type = "Association"
            Role = "Child"
            ParentId = "Master.Association"
            Path = "Modules/Association/Intervieweb.psm1"
            Enabled = $true
            Priority = 2
            Dependencies = @("Association.ExternalSource")
        }
    )
}

$metadata = @{
    "jat-capture-source" = "linkedin"
    "jat-extraction-hint" = "linkedin"
    "jat-association-hint" = "external-source"
    "jat-partner-source" = "intervieweb"
}

$genericMetadata = @{
    "jat-capture-source" = "company-website"
}

$script:Plan = $null
Assert-JatPlannerTest -Name "Le plan schema 2 expose les maîtres et non les enfants à l’Engine" -Test {
    $script:Plan = Get-JatModulePlan -Metadata $metadata -Registry $registry -HasExternalSource $true
    if ($script:Plan.RequiresLegacyFallback) { throw "Fallback inattendu." }
    if (@($script:Plan.Modules).Count -ne 2) { throw ("Expected 2 masters, received " + @($script:Plan.Modules).Count) }
    if (@($script:Plan.ModuleIds) -notcontains "Master.Extraction") { throw "Master.Extraction absent du plan." }
    if (@($script:Plan.ModuleIds) -notcontains "Master.Association") { throw "Master.Association absent du plan." }
    $plannedIds = @($script:Plan.ModuleIds)
    if ($plannedIds -contains "Extraction.LinkedIn") {
        throw "Child module exposed directly to Engine."
    }
}

Assert-JatPlannerTest -Name "Une capture non spécialisée sélectionne GenericHtml en schema 2" -Test {
    $script:GenericPlan = Get-JatModulePlan -Metadata $genericMetadata -Registry $registry -HasExternalSource $false
    if ($script:GenericPlan.RequiresLegacyFallback) { throw "GenericHtml fallback was not selected." }
    if (@($script:GenericPlan.ModuleIds) -notcontains "Master.Extraction") { throw "Master.Extraction missing from generic plan." }
    if (@($script:GenericPlan.SelectedChildIds) -notcontains "Extraction.GenericHtml") { throw "Extraction.GenericHtml missing from generic plan." }
    if (@($script:GenericPlan.SelectedChildIds) -notcontains "Extraction.SiteRules") { throw "Extraction.SiteRules missing from generic plan." }
    if (@($script:GenericPlan.ModuleIds) -contains "Extraction.GenericHtml" -or @($script:GenericPlan.ModuleIds) -contains "Extraction.SiteRules") { throw "An extraction child was exposed directly to Engine." }
}

Assert-JatPlannerTest -Name "Les dépendances entre maîtres priment sur les priorités" -Test {
    $extractionIndex = [array]::IndexOf(@($script:Plan.ModuleIds), "Master.Extraction")
    $associationIndex = [array]::IndexOf(@($script:Plan.ModuleIds), "Master.Association")
    if ($extractionIndex -lt 0 -or $associationIndex -lt 0 -or $extractionIndex -ge $associationIndex) {
        throw "Master.Extraction must execute before its dependent Master.Association."
    }
}

Assert-JatPlannerTest -Name "Le plan conserve la liste des enfants sélectionnés par maître" -Test {
    if (@($script:Plan.SelectedChildIds).Count -ne 3) { throw "Les trois enfants attendus ne sont pas présents." }
    $associationChildren = @($script:Plan.MasterChildMap["Master.Association"])
    $extractionChildren = @($script:Plan.MasterChildMap["Master.Extraction"])
    if ($associationChildren.Count -ne 2) { throw "Les enfants Association ne sont pas regroupés." }
    if ($extractionChildren.Count -ne 1) { throw "Extraction child is not grouped under its master." }
}

Assert-JatPlannerTest -Name "SiteRules executes after GenericHtml" -Test {
    $genericIndex = [array]::IndexOf(@($script:GenericPlan.MasterChildMap["Master.Extraction"]), "Extraction.GenericHtml")
    $siteRulesIndex = [array]::IndexOf(@($genericPlan.MasterChildMap["Master.Extraction"]), "Extraction.SiteRules")
    if ($genericIndex -lt 0 -or $siteRulesIndex -lt 0 -or $genericIndex -ge $siteRulesIndex) {
        throw "Extraction.GenericHtml must execute before Extraction.SiteRules."
    }
}

Assert-JatPlannerTest -Name "Les dépendances des enfants sont résolues avant leur maître" -Test {
    $associationChildren = @($script:Plan.MasterChildMap["Master.Association"])
    $externalIndex = [array]::IndexOf($associationChildren, "Association.ExternalSource")
    $interviewebIndex = [array]::IndexOf($associationChildren, "Association.intervieweb")
    if ($externalIndex -lt 0 -or $interviewebIndex -lt 0 -or $externalIndex -ge $interviewebIndex) {
        throw "Association.ExternalSource doit précéder Association.intervieweb."
    }
}

$legacyRegistry = @{
    SchemaVersion = 1
    Modules = @(
        @{
            Id = "Extraction.LinkedIn"
            Type = "Extraction"
            Path = "Modules/Extraction/LinkedIn/LinkedIn.psm1"
            Enabled = $true
            Priority = 10
            Dependencies = @()
        },
        @{
            Id = "Association.ExternalSource"
            Type = "Association"
            Path = "Modules/Association/ExternalSource.psm1"
            Enabled = $true
            Priority = 50
            Dependencies = @()
        },
        @{
            Id = "Association.intervieweb"
            Type = "Association"
            Path = "Modules/Association/Intervieweb.psm1"
            Enabled = $true
            Priority = 40
            Dependencies = @("Association.ExternalSource")
        }
    )
}
Assert-JatPlannerTest -Name "Le plan schema 1 conserve le fonctionnement historique à plat" -Test {
    $legacyPlan = Get-JatModulePlan -Metadata $metadata -Registry $legacyRegistry -HasExternalSource $true
    if (@($legacyPlan.Modules).Count -eq 0) { throw "Aucun module historique sélectionné." }
    if (@($legacyPlan.ModuleIds) -contains "Master.Association") { throw "Un maître ne doit pas être ajouté à un registre schema 1." }
    $hasExternalSource = @($legacyPlan.ModuleIds) -contains "Association.ExternalSource"
    if (-not $hasExternalSource) {
        throw "Legacy ExternalSource module missing."
    }
}

Write-Host ""
Write-Host "Result:" $script:Passed "passed," $script:Failed "failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) {
        Write-Host $failure
    }
    exit 1
}
exit 0
