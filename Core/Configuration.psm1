function Save-JatAppConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateSet('PRODUCTION','TEST')][string]$Environment
    )

    $configDirectory = Split-Path -Parent $ConfigPath
    if (-not (Test-Path -LiteralPath $configDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $configDirectory -Force | Out-Null
    }

    $config = [ordered]@{
        ConfigVersion = 1
        Environment = $Environment
        Paths = [ordered]@{
            ProductionDatabase = 'Database/candidatures.db'
            TestDatabase = 'Database/candidatures_test.db'
            ProductionArchives = 'Annonces'
            TestArchives = 'Annonces_test'
        }
        UpdatedAt = (Get-Date).ToString('o')
    }
    $json = $config | ConvertTo-Json -Depth 5
    $temporaryPath = Join-Path $configDirectory (([IO.Path]::GetFileName($ConfigPath)) + '.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $encoding = [Text.UTF8Encoding]::new($false)

    $backupPath = $temporaryPath + '.bak'
    try {
        [IO.File]::WriteAllText($temporaryPath, $json, $encoding)
        if ([IO.File]::Exists($ConfigPath)) {
            [IO.File]::Replace($temporaryPath, $ConfigPath, $backupPath, $true)
        } else {
            [IO.File]::Move($temporaryPath, $ConfigPath)
        }
    } finally {
        if ([IO.File]::Exists($temporaryPath)) {
            [IO.File]::Delete($temporaryPath)
        }
        if ([IO.File]::Exists($backupPath)) {
            [IO.File]::Delete($backupPath)
        }
    }

    return [PSCustomObject]@{
        ConfigPath = $ConfigPath
        Environment = $Environment
        ConfigVersion = 1
    }
}

function Read-JatAppConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ConfigPath)

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Configuration file not found: $ConfigPath"
    }

    try {
        $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        $environment = ([string]$config.Environment).ToUpperInvariant()
        if ($environment -notin @('PRODUCTION','TEST')) {
            throw "Invalid Environment value: '$environment'."
        }
        if ($config.ConfigVersion -ne 1) {
            throw "Unsupported configuration version: '$($config.ConfigVersion)'."
        }

        $expectedPaths = @{
            ProductionDatabase = 'Database/candidatures.db'
            TestDatabase = 'Database/candidatures_test.db'
            ProductionArchives = 'Annonces'
            TestArchives = 'Annonces_test'
        }
        foreach ($key in $expectedPaths.Keys) {
            if ([string]$config.Paths.$key -ne $expectedPaths[$key]) {
                throw "Unexpected configuration path for '$key'."
            }
        }

        return [PSCustomObject]@{
            ConfigVersion = 1
            Environment = $environment
            Paths = $config.Paths
            UpdatedAt = [string]$config.UpdatedAt
        }
    }
    catch {
        throw "Invalid application configuration: $($_.Exception.Message). Correct or restore $ConfigPath"
    }
}

function Get-JatEnvironmentPaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$AppRoot,
        [Parameter(Mandatory)][ValidateSet('PRODUCTION','TEST')][string]$Environment
    )

    $root = [IO.Path]::GetFullPath($AppRoot)
    if ($Environment -eq 'PRODUCTION') {
        $databasePath = Join-Path $root 'Database/candidatures.db'
        if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
            throw "Production database not found. Startup or environment switch blocked: $databasePath"
        }
        $archivePath = Join-Path $root 'Annonces'
        $exportPath = Join-Path $root 'Exports/Production'
    } else {
        $databasePath = Join-Path $root 'Database/candidatures_test.db'
        $archivePath = Join-Path $root 'Annonces_test'
        $exportPath = Join-Path $root 'Exports/Test'
    }

    return [PSCustomObject]@{
        Environment = $Environment
        DatabasePath = $databasePath
        ArchivePath = $archivePath
        ExportPath = $exportPath
    }
}

Export-ModuleMember -Function @('Save-JatAppConfig','Read-JatAppConfig','Get-JatEnvironmentPaths')
