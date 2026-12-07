[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatConfigurationTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/Configuration.psm1') -Force -PassThru -ErrorAction Stop
$save=$module.ExportedCommands['Save-JatAppConfig']
$read=$module.ExportedCommands['Read-JatAppConfig']
$root=Join-Path ([System.IO.Path]::GetTempPath()) ('jat-config-'+[Guid]::NewGuid().ToString('N'))
$configPath=Join-Path $root 'Config/EnvProdHomol.json'
try {
    $saved=& $save -ConfigPath $configPath -Environment 'TEST'
    $loaded=& $read -ConfigPath $configPath
    Assert-JatConfigurationTest -Name 'TEST configuration is written atomically and can be loaded' -Test {
        if ($saved.Environment -ne 'TEST' -or $loaded.Environment -ne 'TEST' -or $loaded.ConfigVersion -ne 1) {
            throw 'TEST configuration round-trip failed.'
        }
        if (Test-Path -LiteralPath ($configPath+'.tmp')) { throw 'Temporary configuration file was not cleaned up.' }
        if ($loaded.Paths.ProductionDatabase -ne 'Database/candidatures.db' -or $loaded.Paths.TestArchives -ne 'Annonces_test') {
            throw 'Fixed database/archive paths were not preserved.'
        }
    }

    $null=& $save -ConfigPath $configPath -Environment 'PRODUCTION'
    $loaded=& $read -ConfigPath $configPath
    Assert-JatConfigurationTest -Name 'PRODUCTION environment can be persisted without changing fixed paths' -Test {
        if ($loaded.Environment -ne 'PRODUCTION') { throw 'PRODUCTION environment round-trip failed.' }
    }

    $invalidEnvironment = @{
        ConfigVersion=1; Environment='DEVELOPMENT'
        Paths=@{ProductionDatabase='Database/candidatures.db';TestDatabase='Database/candidatures_test.db';ProductionArchives='Annonces';TestArchives='Annonces_test'}
    }
    $invalidEnvironment | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $configPath -Encoding UTF8
    $environmentRejected=$false
    try { $null=& $read -ConfigPath $configPath } catch { $environmentRejected=$_.Exception.Message -match 'Invalid Environment' }
    Assert-JatConfigurationTest -Name 'Unknown environments are rejected before database selection' -Test {
        if (-not $environmentRejected) { throw 'An unknown environment was accepted.' }
    }

    $invalidPath = @{
        ConfigVersion=1; Environment='TEST'
        Paths=@{ProductionDatabase='..\production.db';TestDatabase='Database/candidatures_test.db';ProductionArchives='Annonces';TestArchives='Annonces_test'}
    }
    $invalidPath | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $configPath -Encoding UTF8
    $pathRejected=$false
    try { $null=& $read -ConfigPath $configPath } catch { $pathRejected=$_.Exception.Message -match 'Unexpected configuration path' }
    Assert-JatConfigurationTest -Name 'Unexpected database paths are rejected to protect production data' -Test {
        if (-not $pathRejected) { throw 'An unexpected database path was accepted.' }
    }

    $invalidVersion = @{
        ConfigVersion=2; Environment='TEST'
        Paths=@{ProductionDatabase='Database/candidatures.db';TestDatabase='Database/candidatures_test.db';ProductionArchives='Annonces';TestArchives='Annonces_test'}
    }
    $invalidVersion | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $configPath -Encoding UTF8
    $versionRejected=$false
    try { $null=& $read -ConfigPath $configPath } catch { $versionRejected=$_.Exception.Message -match 'Unsupported configuration version' }
    Assert-JatConfigurationTest -Name 'Unsupported configuration versions are rejected' -Test {
        if (-not $versionRejected) { throw 'An unsupported configuration version was accepted.' }
    }

    $productionRoot=Join-Path $root 'Application'
    $productionDatabase=Join-Path $productionRoot 'Database/candidatures.db'
    New-Item -ItemType Directory -Path (Split-Path -Parent $productionDatabase) -Force | Out-Null
    Set-Content -LiteralPath $productionDatabase -Value 'test-only marker' -Encoding UTF8
    $productionPaths=& $module.ExportedCommands['Get-JatEnvironmentPaths'] -AppRoot $productionRoot -Environment 'PRODUCTION'
    $testPaths=& $module.ExportedCommands['Get-JatEnvironmentPaths'] -AppRoot $productionRoot -Environment 'TEST'
    Assert-JatConfigurationTest -Name 'Environment path resolver returns only fixed production and TEST locations' -Test {
        if ($productionPaths.DatabasePath -ne $productionDatabase -or $productionPaths.ArchivePath -ne (Join-Path $productionRoot 'Annonces') -or $productionPaths.ExportPath -ne (Join-Path $productionRoot 'Exports/Production')) {
            throw 'PRODUCTION path resolution changed.'
        }
        if ($testPaths.DatabasePath -ne (Join-Path $productionRoot 'Database/candidatures_test.db') -or $testPaths.ArchivePath -ne (Join-Path $productionRoot 'Annonces_test') -or $testPaths.ExportPath -ne (Join-Path $productionRoot 'Exports/Test')) {
            throw 'TEST path resolution changed.'
        }
    }

    $missingProductionRejected=$false
    try { $null=& $module.ExportedCommands['Get-JatEnvironmentPaths'] -AppRoot (Join-Path $root 'NoProduction') -Environment 'PRODUCTION' } catch { $missingProductionRejected=$true }
    Assert-JatConfigurationTest -Name 'Production environment selection is blocked when the production database is missing' -Test {
        if (-not $missingProductionRejected) { throw 'Missing production database was accepted.' }
    }

    $missingRejected=$false
    try { $null=& $read -ConfigPath (Join-Path $root 'missing.json') } catch { $missingRejected=$_.Exception.Message -match 'Configuration file not found' }
    Assert-JatConfigurationTest -Name 'Missing configuration files are rejected explicitly' -Test {
        if (-not $missingRejected) { throw 'A missing configuration file was accepted.' }
    }
}
finally {
    Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
