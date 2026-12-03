Set-StrictMode -Version Latest

function Get-JatModuleRegistry {
    [CmdletBinding()]
    param(
        [Parameter()][string]$ProjectRoot,
        [Parameter()][string]$RegistryPath
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
    if ([string]::IsNullOrWhiteSpace($RegistryPath)) { $RegistryPath = Join-Path $ProjectRoot 'Core/module-registry.json' }
    if (-not (Test-Path -LiteralPath $RegistryPath -PathType Leaf)) { throw "Registre des modules introuvable : $RegistryPath" }

    try {
        $registry = Get-Content -LiteralPath $RegistryPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
    catch {
        throw "Impossible de lire le registre des modules : $($_.Exception.Message)"
    }

    if ($registry.SchemaVersion -notin @(1, 2)) { throw "Version de registre non prise en charge : $($registry.SchemaVersion)" }
    if ($null -eq $registry.Modules) { throw "Le registre ne contient aucune collection 'Modules'." }

    $ids = @{}
    foreach ($module in $registry.Modules) {
        $moduleId = [string]$module.Id
        if ([string]::IsNullOrWhiteSpace($moduleId)) { throw "Un module du registre ne possède pas d'identifiant." }
        if ($ids.ContainsKey($moduleId)) { throw "Identifiant de module en double : $moduleId" }
        $ids[$moduleId] = $module

        if ([string]::IsNullOrWhiteSpace([string]$module.Path)) { throw "Le module '$moduleId' ne possède pas de chemin." }
        if ([string]::IsNullOrWhiteSpace([string]$module.Type)) { throw "Le module '$moduleId' ne possède pas de type." }

        if ($registry.SchemaVersion -eq 2) {
            $role = [string]$module['Role']
            if ($role -notin @('Master', 'Child', 'Service')) { throw "Rôle invalide pour le module '$moduleId' : '$role'." }
            if ($role -eq 'Child' -and [string]::IsNullOrWhiteSpace([string]$module['ParentId'])) { throw "Le module enfant '$moduleId' doit déclarer ParentId." }
            if ($role -ne 'Child' -and -not [string]::IsNullOrWhiteSpace([string]$module['ParentId'])) { throw "Seul un module Child peut déclarer ParentId : $moduleId." }
        }
    }

    if ($registry.SchemaVersion -eq 2) {
        foreach ($module in $registry.Modules) {
            $moduleId = [string]$module.Id

            if ([string]$module['Role'] -eq 'Child') {
                $parentId = [string]$module['ParentId']
                if (-not $ids.ContainsKey($parentId)) { throw "Module parent introuvable : '$parentId' (enfant : '$moduleId')." }
                if ([string]$ids[$parentId]['Role'] -ne 'Master') { throw "Le parent '$parentId' du module '$moduleId' n'est pas un Master." }

                $declaredChildren = @($ids[$parentId]['ChildModules'] | ForEach-Object { [string]$_ })
                if ($declaredChildren -notcontains $moduleId) {
                    throw "Le module enfant '$moduleId' n'est pas déclaré dans ChildModules de son maître '$parentId'."
                }
            }

            if ([string]$module['Role'] -eq 'Master') {
                foreach ($childId in @($module['ChildModules'])) {
                    if ([string]::IsNullOrWhiteSpace([string]$childId)) { continue }
                    if (-not $ids.ContainsKey([string]$childId)) { throw "Module enfant déclaré mais introuvable : '$childId' (maître : '$moduleId')." }
                    $child = $ids[[string]$childId]
                    if ([string]$child['Role'] -ne 'Child' -or [string]$child['ParentId'] -ine $moduleId) { throw "Relation maître/enfant incohérente entre '$moduleId' et '$childId'." }
                }
            }

            foreach ($dependencyId in @($module['Dependencies'])) {
                if ([string]::IsNullOrWhiteSpace([string]$dependencyId)) { continue }
                if (-not $ids.ContainsKey([string]$dependencyId)) { throw "Dépendance inconnue '$dependencyId' déclarée par '$moduleId'." }

                $dependency = $ids[[string]$dependencyId]
                $moduleRole = [string]$module['Role']
                $dependencyRole = [string]$dependency['Role']

                if ($moduleRole -eq 'Master' -and $dependencyRole -ne 'Master') {
                    throw "Le maître '$moduleId' doit dépendre d'un autre maître, pas de '$dependencyId'."
                }

                if ($moduleRole -eq 'Service' -and $dependencyRole -ne 'Service') {
                    throw "Le service '$moduleId' doit dépendre d'un autre service, pas de '$dependencyId'."
                }

                if ($moduleRole -eq 'Child') {
                    if ($dependencyRole -eq 'Service') {
                        throw "Le module enfant '$moduleId' ne peut pas dépendre du service '$dependencyId'."
                    }
                    if (
                        $dependencyRole -eq 'Child' -and
                        [string]$dependency['ParentId'] -ine [string]$module['ParentId']
                    ) {
                        throw "La dépendance enfant '$dependencyId' appartient à un autre maître. Déclare une dépendance vers le maître correspondant."
                    }
                }
            }
        }
    }

    return $registry
}


function Resolve-JatModuleDefinition {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ModuleId,
        [Parameter()][string]$ProjectRoot,
        [Parameter()][hashtable]$Registry
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
    if ($null -eq $Registry) { $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot }

    $module = @($Registry.Modules | Where-Object { [string]$_.Id -ieq $ModuleId }) | Select-Object -First 1
    if ($null -eq $module) { throw "Module inconnu dans le registre : $ModuleId" }
    return $module
}


function Resolve-JatModulePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ModuleId,
        [Parameter()][string]$ProjectRoot,
        [Parameter()][hashtable]$Registry,
        [Parameter()][switch]$RequireExists
    )

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
    if ($null -eq $Registry) { $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot }

    $module = Resolve-JatModuleDefinition -ModuleId $ModuleId -ProjectRoot $ProjectRoot -Registry $Registry
    $relativePath = ([string]$module.Path).Replace('/', '\')

    if ([System.IO.Path]::IsPathRooted($relativePath)) { throw "Le chemin du module '$ModuleId' doit être relatif au projet." }
    $segments = $relativePath -split '[\\/]'
    if ($segments -contains '..') { throw "Le chemin du module '$ModuleId' contient une remontée de répertoire interdite." }

    $fullPath = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $relativePath))
    $rootWithSeparator = $ProjectRoot.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    if (-not $fullPath.StartsWith($rootWithSeparator, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Le chemin du module '$ModuleId' sort du répertoire du projet." }
    if ($RequireExists -and -not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { throw "Fichier du module '$ModuleId' introuvable : $fullPath" }
    return $fullPath
}


function Get-JatEnabledModuleDefinitions {
    [CmdletBinding()]
    param(
        [Parameter()][string]$Type,
        [Parameter()][string]$Role,
        [Parameter()][string]$ProjectRoot,
        [Parameter()][hashtable]$Registry
    )

    if ($null -eq $Registry) { $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot }
    $modules = @($Registry.Modules | Where-Object { $_.Enabled -eq $true })
    if (-not [string]::IsNullOrWhiteSpace($Type)) { $modules = @($modules | Where-Object { [string]$_.Type -ieq $Type }) }
    if (-not [string]::IsNullOrWhiteSpace($Role)) { $modules = @($modules | Where-Object { [string]$_['Role'] -ieq $Role }) }
    return @($modules | Sort-Object -Property Priority, Id)
}


function Get-JatChildModuleDefinitions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ParentId,
        [Parameter()][string]$ProjectRoot,
        [Parameter()][hashtable]$Registry
    )

    if ($null -eq $Registry) { $Registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot }
    $parent = Resolve-JatModuleDefinition -ModuleId $ParentId -ProjectRoot $ProjectRoot -Registry $Registry
    if ($Registry.SchemaVersion -lt 2 -or [string]$parent['Role'] -ne 'Master') { throw "Le module '$ParentId' n'est pas un module maître d'un registre hiérarchique." }

    return @(
        $Registry.Modules |
            Where-Object { $_.Enabled -eq $true -and [string]$_['Role'] -eq 'Child' -and [string]$_['ParentId'] -ieq $ParentId } |
            Sort-Object -Property Priority, Id
    )
}


Export-ModuleMember -Function @(
    'Get-JatModuleRegistry'
    'Resolve-JatModuleDefinition'
    'Resolve-JatModulePath'
    'Get-JatEnabledModuleDefinitions'
    'Get-JatChildModuleDefinitions'
)
