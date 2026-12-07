[CmdletBinding()]
param(
    [Parameter()]
    [string]$ProjectRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$moduleManagerPath = Join-Path $ProjectRoot 'Core/ModuleManager.psm1'
if (-not (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)) {
    throw "ModuleManager introuvable : $moduleManagerPath"
}

Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatTest {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )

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

function Assert-JatThrows {
    param(
        [Parameter(Mandatory)][scriptblock]$Test,
        [Parameter()][string]$ExpectedMessage
    )

    $caught = $false
    try {
        & $Test
    }
    catch {
        $caught = $true
        if (-not [string]::IsNullOrWhiteSpace($ExpectedMessage) -and $_.Exception.Message -notlike "*$ExpectedMessage*") {
            throw "Exception inattendue : $($_.Exception.Message)"
        }
    }

    if (-not $caught) {
        throw 'Une exception était attendue, mais aucune n''a été levée.'
    }
}

function New-JatTemporaryRegistry {
    param([Parameter(Mandatory)][object]$Registry)
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("jat-registry-" + [guid]::NewGuid().ToString('N') + ".json")
    $Registry | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $path -Encoding UTF8
    return $path
}

$legacyRegistry = @{
    SchemaVersion = 1
    Modules = @(
        @{
            Id = 'Extraction.LinkedIn'
            Name = 'LinkedIn'
            Type = 'Extraction'
            Path = 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
            Enabled = $true
            Priority = 10
            Dependencies = @()
        },
        @{
            Id = 'Association.ExternalSource'
            Name = 'ExternalSource'
            Type = 'Association'
            Path = 'Modules/Association/ExternalSource.psm1'
            Enabled = $true
            Priority = 50
            Dependencies = @()
        }
    )
}
$legacyPath = New-JatTemporaryRegistry -Registry $legacyRegistry
try {
    Assert-JatTest -Name 'Le registre schema 1 historique reste compatible' -Test {
        $loadedLegacyRegistry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $legacyPath
        if ($loadedLegacyRegistry.SchemaVersion -ne 1) { throw 'SchemaVersion 1 was not preserved.' }
        if (@($loadedLegacyRegistry.Modules).Count -ne 2) { throw 'Legacy module definitions were not loaded.' }
    }
}
finally {
    Remove-Item -LiteralPath $legacyPath -Force -ErrorAction SilentlyContinue
}

Assert-JatTest -Name 'Le registre actif de l application utilise le schema hierarchique' -Test {
    $activeRegistry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
    if ($activeRegistry.SchemaVersion -ne 2) { throw 'The active registry is not schema 2.' }
    $masters = @($activeRegistry.Modules | Where-Object { [string]$_.Role -eq 'Master' })
    $services = @($activeRegistry.Modules | Where-Object { [string]$_.Role -eq 'Service' })
    if ($masters.Count -ne 2) { throw 'Expected two master modules in the active registry.' }
    if ($services.Count -ne 4) { throw 'Expected four service modules in the active registry.' }
    $serviceIds = @($services | ForEach-Object { [string]$_.Id })
    foreach ($requiredServiceId in @('Communication.Http', 'Communication.Chrome', 'Persistence.SQLite', 'Interface.GUI')) {
        if ($serviceIds -notcontains $requiredServiceId) {
            throw "Required service '$requiredServiceId' is missing from the active registry."
        }
    }
}

$validRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Master.Extraction'
            Name = 'Extraction'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master/Extraction/Extraction.psm1'
            Enabled = $true
            Priority = 10
            Dependencies = @()
            ChildModules = @('Extraction.LinkedIn', 'Extraction.GenericHtml', 'Extraction.SiteRules')
        },
        @{
            Id = 'Extraction.LinkedIn'
            Name = 'LinkedIn'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Extraction'
            Path = 'Modules/Extraction/LinkedIn/LinkedIn.psm1'
            Enabled = $true
            Priority = 10
            Dependencies = @()
        },
        @{
            Id = 'Extraction.GenericHtml'
            Name = 'Generic HTML'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Extraction'
            Path = 'Modules/Extraction/GenericHtml/GenericHtml.psm1'
            Enabled = $true
            Priority = 90
            Dependencies = @()
        },
        @{
            Id = 'Extraction.SiteRules'
            Name = 'Site rules'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Extraction'
            Path = 'Modules/Extraction/SiteRules/SiteRules.psm1'
            Enabled = $true
            Priority = 100
            Dependencies = @('Extraction.GenericHtml')
        },
        @{
            Id = 'Interface.GUI'
            Name = 'GUI'
            Type = 'Interface'
            Role = 'Service'
            Path = 'Modules/Interface/GUI/GUI.psm1'
            Enabled = $true
            Priority = 10
            Dependencies = @()
        }
    )
}

$validPath = New-JatTemporaryRegistry -Registry $validRegistry
try {
    $script:HierarchicalRegistry = $null
    Assert-JatTest -Name 'Un registre schema 2 avec maître, enfants et service est accepté' -Test {
        $script:HierarchicalRegistry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $validPath
        if ($script:HierarchicalRegistry.SchemaVersion -ne 2) { throw 'SchemaVersion 2 non conservé.' }
    }

    Assert-JatTest -Name 'Les enfants sont récupérés uniquement par leur maître' -Test {
        $children = @(Get-JatChildModuleDefinitions -ParentId 'Master.Extraction' -ProjectRoot $ProjectRoot -Registry $script:HierarchicalRegistry)
        if ($children.Count -ne 3) { throw "3 enfants attendus, $($children.Count) reçus." }
        if ([string]$children[0].Id -ne 'Extraction.LinkedIn') { throw 'Le tri par priorité est incorrect.' }
    }

    Assert-JatTest -Name 'Le filtrage par rôle retourne uniquement les maîtres' -Test {
        $masters = @(Get-JatEnabledModuleDefinitions -Role 'Master' -ProjectRoot $ProjectRoot -Registry $script:HierarchicalRegistry)
        if ($masters.Count -ne 1 -or [string]$masters[0].Id -ne 'Master.Extraction') { throw 'Le filtrage Role=Master est incorrect.' }
    }

    Assert-JatTest -Name 'Le chemin relatif sortant est refusé' -Test {
        $unsafeRegistry = @{
            SchemaVersion = 2
            Modules = @(
                @{
                    Id = 'Master.Unsafe'
                    Type = 'Master'
                    Role = 'Master'
                    Path = '../outside.psm1'
                    Enabled = $true
                    Priority = 1
                    Dependencies = @()
                    ChildModules = @()
                }
            )
        }
        $unsafePath = New-JatTemporaryRegistry -Registry $unsafeRegistry
        try {
            $loaded = Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $unsafePath
            Assert-JatThrows -ExpectedMessage 'remontée de répertoire interdite' -Test {
                Resolve-JatModulePath -ModuleId 'Master.Unsafe' -ProjectRoot $ProjectRoot -Registry $loaded | Out-Null
            }
        }
        finally {
            Remove-Item -LiteralPath $unsafePath -Force -ErrorAction SilentlyContinue
        }
    }
}
finally {
    Remove-Item -LiteralPath $validPath -Force -ErrorAction SilentlyContinue
}

$invalidParentRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Extraction.Orphan'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Missing'
            Path = 'Modules/Extraction/Orphan.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
        }
    )
}
$invalidParentPath = New-JatTemporaryRegistry -Registry $invalidParentRegistry
try {
    Assert-JatTest -Name 'Un enfant dont le maître est absent est refusé' -Test {
        Assert-JatThrows -ExpectedMessage 'Module parent introuvable' -Test {
            Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $invalidParentPath | Out-Null
        }
    }
}
finally {
    Remove-Item -LiteralPath $invalidParentPath -Force -ErrorAction SilentlyContinue
}

$invalidChildListRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Master.Extraction'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master/Extraction.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
            ChildModules = @('Extraction.WrongParent')
        },
        @{
            Id = 'Master.Association'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master/Association.psm1'
            Enabled = $true
            Priority = 2
            Dependencies = @()
            ChildModules = @()
        },
        @{
            Id = 'Extraction.WrongParent'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Association'
            Path = 'Modules/Extraction/WrongParent.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
        }
    )
}
$invalidChildListPath = New-JatTemporaryRegistry -Registry $invalidChildListRegistry
try {
    Assert-JatTest -Name 'Une liste ChildModules incohérente est refusée' -Test {
        Assert-JatThrows -ExpectedMessage 'Relation maître/enfant incohérente' -Test {
            Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $invalidChildListPath | Out-Null
        }
    }
}
finally {
    Remove-Item -LiteralPath $invalidChildListPath -Force -ErrorAction SilentlyContinue
}

$undeclaredChildRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Master.Extraction'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master/Extraction.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
            ChildModules = @()
        },
        @{
            Id = 'Extraction.Unlisted'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Extraction'
            Path = 'Modules/Extraction/Unlisted.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
        }
    )
}
$undeclaredChildPath = New-JatTemporaryRegistry -Registry $undeclaredChildRegistry
try {
    Assert-JatTest -Name 'Un enfant doit aussi être déclaré dans ChildModules de son maître' -Test {
        Assert-JatThrows -ExpectedMessage 'n''est pas déclaré dans ChildModules' -Test {
            Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $undeclaredChildPath | Out-Null
        }
    }
}
finally {
    Remove-Item -LiteralPath $undeclaredChildPath -Force -ErrorAction SilentlyContinue
}

$crossParentDependencyRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Master.One'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master.One.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
            ChildModules = @('Child.One')
        },
        @{
            Id = 'Master.Two'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master.Two.psm1'
            Enabled = $true
            Priority = 2
            Dependencies = @()
            ChildModules = @('Child.Two')
        },
        @{
            Id = 'Child.One'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.One'
            Path = 'Modules/Child.One.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @('Child.Two')
        },
        @{
            Id = 'Child.Two'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Two'
            Path = 'Modules/Child.Two.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
        }
    )
}
$crossParentDependencyPath = New-JatTemporaryRegistry -Registry $crossParentDependencyRegistry
try {
    Assert-JatTest -Name 'Une dépendance enfant vers un autre maître est refusée' -Test {
        Assert-JatThrows -ExpectedMessage 'appartient à un autre maître' -Test {
            Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $crossParentDependencyPath | Out-Null
        }
    }
}
finally {
    Remove-Item -LiteralPath $crossParentDependencyPath -Force -ErrorAction SilentlyContinue
}

$masterChildDependencyRegistry = @{
    SchemaVersion = 2
    Modules = @(
        @{
            Id = 'Master.Invalid'
            Type = 'Master'
            Role = 'Master'
            Path = 'Modules/Master.Invalid.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @('Child.Invalid')
            ChildModules = @('Child.Invalid')
        },
        @{
            Id = 'Child.Invalid'
            Type = 'Extraction'
            Role = 'Child'
            ParentId = 'Master.Invalid'
            Path = 'Modules/Child.Invalid.psm1'
            Enabled = $true
            Priority = 1
            Dependencies = @()
        }
    )
}
$masterChildDependencyPath = New-JatTemporaryRegistry -Registry $masterChildDependencyRegistry
try {
    Assert-JatTest -Name 'Un maître ne peut pas dépendre directement de son enfant' -Test {
        Assert-JatThrows -ExpectedMessage 'doit dépendre d''un autre maître' -Test {
            Get-JatModuleRegistry -ProjectRoot $ProjectRoot -RegistryPath $masterChildDependencyPath | Out-Null
        }
    }
}
finally {
    Remove-Item -LiteralPath $masterChildDependencyPath -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "Résultat : $script:Passed réussi(s), $script:Failed échec(s)." -ForegroundColor Cyan

if ($script:Failures.Count -gt 0) {
    $script:Failures | ForEach-Object { Write-Host " - $_" -ForegroundColor Red }
    exit 1
}

exit 0
