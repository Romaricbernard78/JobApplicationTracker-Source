Set-StrictMode -Version Latest

function Get-JatModuleRegistry {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [string]$RegistryPath
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = Split-Path -Parent $PSScriptRoot
    }

    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)

    if ([string]::IsNullOrWhiteSpace($RegistryPath)) {
        $RegistryPath = Join-Path $ProjectRoot 'Core/module-registry.json'
    }

    if (-not (Test-Path -LiteralPath $RegistryPath -PathType Leaf)) {
        throw "Registre des modules introuvable : $RegistryPath"
    }

    try {
        $registry = Get-Content -LiteralPath $RegistryPath -Raw -Encoding UTF8 |
            ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
    catch {
        throw "Impossible de lire le registre des modules : $($_.Exception.Message)"
    }

    if ($registry.SchemaVersion -ne 1) {
        throw "Version de registre non prise en charge : $($registry.SchemaVersion)"
    }

    if ($null -eq $registry.Modules) {
        throw "Le registre ne contient aucune collection 'Modules'."
    }

    $ids = @{}

    foreach ($module in $registry.Modules) {
        if ([string]::IsNullOrWhiteSpace([string]$module.Id)) {
            throw "Un module du registre ne possède pas d'identifiant."
        }

        if ($ids.ContainsKey([string]$module.Id)) {
            throw "Identifiant de module en double : $($module.Id)"
        }

        $ids[[string]$module.Id] = $true

        if ([string]::IsNullOrWhiteSpace([string]$module.Path)) {
            throw "Le module '$($module.Id)' ne possède pas de chemin."
        }

        if ([string]::IsNullOrWhiteSpace([string]$module.Type)) {
            throw "Le module '$($module.Id)' ne possède pas de type."
        }
    }

    return $registry
}


function Resolve-JatModuleDefinition {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ModuleId,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [hashtable]$Registry
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = Split-Path -Parent $PSScriptRoot
    }

    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)

    if ($null -eq $Registry) {
        $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
    }

    $module = @(
        $Registry.Modules | Where-Object {
            [string]$_.Id -ieq $ModuleId
        }
    ) | Select-Object -First 1

    if ($null -eq $module) {
        throw "Module inconnu dans le registre : $ModuleId"
    }

    return $module
}


function Resolve-JatModulePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ModuleId,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [hashtable]$Registry,

        [Parameter()]
        [switch]$RequireExists
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = Split-Path -Parent $PSScriptRoot
    }

    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)

    if ($null -eq $Registry) {
        $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
    }

    $module = Resolve-JatModuleDefinition `
        -ModuleId $ModuleId `
        -ProjectRoot $ProjectRoot `
        -Registry $Registry

    $relativePath = ([string]$module.Path).Replace('/', '\')

    if ([System.IO.Path]::IsPathRooted($relativePath)) {
        throw "Le chemin du module '$ModuleId' doit être relatif au projet."
    }

    $segments = $relativePath -split '[\\/]'

    if ($segments -contains '..') {
        throw "Le chemin du module '$ModuleId' contient une remontée de répertoire interdite."
    }

    $fullPath = [System.IO.Path]::GetFullPath(
        (Join-Path $ProjectRoot $relativePath)
    )

    $rootWithSeparator = $ProjectRoot.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar

    if (-not $fullPath.StartsWith(
        $rootWithSeparator,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw "Le chemin du module '$ModuleId' sort du répertoire du projet."
    }

    if ($RequireExists -and -not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "Fichier du module '$ModuleId' introuvable : $fullPath"
    }

    return $fullPath
}


function Get-JatEnabledModuleDefinitions {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$Type,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [hashtable]$Registry
    )

    if ($null -eq $Registry) {
        $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
    }

    $modules = @(
        $Registry.Modules | Where-Object {
            $_.Enabled -eq $true
        }
    )

    if (-not [string]::IsNullOrWhiteSpace($Type)) {
        $modules = @(
            $modules | Where-Object {
                [string]$_.Type -ieq $Type
            }
        )
    }

    return @(
        $modules | Sort-Object -Property Priority, Id
    )
}


Export-ModuleMember -Function @(
    'Get-JatModuleRegistry'
    'Resolve-JatModuleDefinition'
    'Resolve-JatModulePath'
    'Get-JatEnabledModuleDefinitions'
)