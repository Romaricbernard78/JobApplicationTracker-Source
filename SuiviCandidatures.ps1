#requires -Version 7.0
<#
.SYNOPSIS
    Local job application tracker - PowerShell 7 / WPF / SQLite (v0.4.62-LinkedInSafetyUrlExtractionFix).
.NOTES
    Requires PowerShell 7.0+ on Windows 10/11 (WPF).
    Dependencies: PSSQLite and ImportExcel (ImportExcel is optional for export).
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Use French regional settings throughout WPF (notably DatePicker short dates: dd/MM/yyyy).
$script:FrenchCulture = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
[Threading.Thread]::CurrentThread.CurrentCulture = $script:FrenchCulture
[Threading.Thread]::CurrentThread.CurrentUICulture = $script:FrenchCulture
[Globalization.CultureInfo]::DefaultThreadCurrentCulture = $script:FrenchCulture
[Globalization.CultureInfo]::DefaultThreadCurrentUICulture = $script:FrenchCulture

function ConvertTo-StorageDate {
    param(
        [AllowNull()][string]$DateText,
        [switch]$AllowEmpty,
        [string]$FieldLabel = 'Date'
    )

    if ([string]::IsNullOrWhiteSpace($DateText)) {
        if ($AllowEmpty) { return '' }
        throw "$FieldLabel is required."
    }

    # Normalize whitespace that can be introduced by copy/paste or UI input.
    $normalizedDate = $DateText.Normalize([Text.NormalizationForm]::FormKC).Trim()
    $normalizedDate = $normalizedDate -replace '[\u00A0\u202F]', ' '
    $formats = [string[]]@('dd/MM/yyyy', 'd/M/yyyy', 'dd-MM-yyyy', 'd-M-yyyy', 'yyyy-MM-dd')
    $parsed = [datetime]::MinValue
    $valid = $false

    foreach ($format in $formats) {
        try {
            $parsed = [datetime]::ParseExact(
                $normalizedDate,
                $format,
                [Globalization.CultureInfo]::GetCultureInfo('fr-FR'),
                [Globalization.DateTimeStyles]::None
            )
            $valid = $true
            break
        } catch [System.FormatException] {
            # Try the next explicitly supported format.
        }
    }

    if (-not $valid) {
        throw "$FieldLabel must use the French format dd/MM/yyyy (for example 04/11/2026)."
    }

    return $parsed.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-FrenchDisplayDate {
    param([AllowNull()][string]$DateText)
    if ([string]::IsNullOrWhiteSpace($DateText)) { return '' }

    $normalizedDate = $DateText.Normalize([Text.NormalizationForm]::FormKC).Trim()
    $formats = [string[]]@('yyyy-MM-dd', 'dd/MM/yyyy', 'd/M/yyyy', 'dd-MM-yyyy', 'd-M-yyyy')
    foreach ($format in $formats) {
        try {
            $parsed = [datetime]::ParseExact(
                $normalizedDate,
                $format,
                [Globalization.CultureInfo]::GetCultureInfo('fr-FR'),
                [Globalization.DateTimeStyles]::None
            )
            return $parsed.ToString('dd/MM/yyyy', [Globalization.CultureInfo]::GetCultureInfo('fr-FR'))
        } catch [System.FormatException] {
            # Try the next supported storage/display format.
        }
    }
    return $DateText
}

# Single-instance coordination and local IPC used by the future Chrome Native Messaging host.
if (-not ('JobTrackerIpc' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;

public static class JobTrackerIpc
{
    private static readonly ConcurrentQueue<string> Messages = new ConcurrentQueue<string>();
    private static readonly object Sync = new object();
    private static Thread Worker;
    private static volatile bool Running;
    private static NamedPipeServerStream CurrentPipe;

    public static void Start(string pipeName)
    {
        lock (Sync)
        {
            if (Running) return;
            Running = true;
            Worker = new Thread(() => Listen(pipeName));
            Worker.IsBackground = true;
            Worker.Name = "JobApplicationTracker IPC";
            Worker.Start();
        }
    }

    private static void Listen(string pipeName)
    {
        while (Running)
        {
            NamedPipeServerStream pipe = null;
            try
            {
                pipe = new NamedPipeServerStream(pipeName, PipeDirection.InOut, 1,
                    PipeTransmissionMode.Byte, PipeOptions.None);
                lock (Sync) CurrentPipe = pipe;
                pipe.WaitForConnection();
                using (pipe)
                using (var reader = new StreamReader(pipe, new UTF8Encoding(false), false, 1024, true))
                using (var writer = new StreamWriter(pipe, new UTF8Encoding(false), 1024, true) { AutoFlush = true })
                {
                    string message = reader.ReadLine();
                    if (!String.IsNullOrWhiteSpace(message))
                    {
                        Messages.Enqueue(message);
                        writer.WriteLine("{\"status\":\"queued\"}");
                    }
                    else
                    {
                        writer.WriteLine("{\"status\":\"error\",\"message\":\"empty request\"}");
                    }
                }
            }
            catch (ObjectDisposedException) { }
            catch (IOException) { }
            catch (Exception) { }
            finally
            {
                lock (Sync)
                {
                    if (Object.ReferenceEquals(CurrentPipe, pipe)) CurrentPipe = null;
                }
                if (pipe != null) pipe.Dispose();
            }
        }
    }

    public static string Dequeue()
    {
        string message;
        return Messages.TryDequeue(out message) ? message : null;
    }

    public static string Send(string pipeName, string message, int timeoutMilliseconds)
    {
        using (var client = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.None))
        {
            client.Connect(timeoutMilliseconds);
            using (var writer = new StreamWriter(client, new UTF8Encoding(false), 1024, true) { AutoFlush = true })
            using (var reader = new StreamReader(client, new UTF8Encoding(false), false, 1024, true))
            {
                writer.WriteLine(message);
                return reader.ReadLine();
            }
        }
    }

    public static void Stop()
    {
        Thread worker;
        lock (Sync)
        {
            Running = false;
            if (CurrentPipe != null) CurrentPipe.Dispose();
            worker = Worker;
            Worker = null;
        }
        if (worker != null && worker.IsAlive) worker.Join(1500);
        string ignored;
        while (Messages.TryDequeue(out ignored)) { }
    }
}
'@
}

$script:CurrentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$script:PipeName = 'JobApplicationTracker_' + ($script:CurrentSid -replace '[^A-Za-z0-9]', '_')
$script:MutexName = 'Local\JobApplicationTracker_' + ($script:CurrentSid -replace '[^A-Za-z0-9]', '_')
$script:InstanceMutex = [Threading.Mutex]::new($false, $script:MutexName)
$script:OwnsInstanceMutex = $false
try {
    $script:OwnsInstanceMutex = $script:InstanceMutex.WaitOne(0)
} catch [Threading.AbandonedMutexException] {
    # The previous process terminated unexpectedly; this process now owns the mutex.
    $script:OwnsInstanceMutex = $true
}

if (-not $script:OwnsInstanceMutex) {
    # A second launch only asks the existing window to come to the foreground.
    # The retry covers the short interval between mutex acquisition and pipe startup.
    for ($attempt = 0; $attempt -lt 10; $attempt++) {
        try {
            [JobTrackerIpc]::Send($script:PipeName, '{"action":"activate"}', 500) | Out-Null
            break
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    $script:InstanceMutex.Dispose()
    exit 0
}

$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
# Configuration files.
$script:ConfigPath = Join-Path $script:AppRoot 'Config\EnvProdHomol.json'
$script:SchemaPath = Join-Path $script:AppRoot 'Config\schema.json'
$script:SourcesPath = Join-Path $script:AppRoot 'Config\Sources.json'
# Database paths.
$script:ProductionDbPath = Join-Path $script:AppRoot 'Database\candidatures.db'
$script:TestDbPath = Join-Path $script:AppRoot 'Database\candidatures_test.db'

$script:DbPath = $script:ProductionDbPath
$script:DatabaseEnvironment = 'PRODUCTION'
$script:ExportPath = Join-Path $script:AppRoot 'Exports'
$script:ProductionSavedPostingsPath = Join-Path $script:AppRoot 'Annonces'
$script:TestSavedPostingsPath = Join-Path $script:AppRoot 'Annonces_test'
$script:SavedPostingsPath = $script:ProductionSavedPostingsPath
$DirDownload = 'D:\Users\romna\Downloads'
$script:SavedPagesPath = $null
$script:ImportedHtml = ''


function Save-AppConfig {
    param([Parameter(Mandatory)][ValidateSet('PRODUCTION','TEST')][string]$Environment)
	$configDirectory = Split-Path -Parent $script:ConfigPath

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
    $temporaryPath = "$($script:ConfigPath).tmp"
    Set-Content -LiteralPath $temporaryPath -Value $json -Encoding UTF8
    Move-Item -LiteralPath $temporaryPath -Destination $script:ConfigPath -Force
}

function Load-AppConfig {
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) {
        $choice = [System.Windows.MessageBox]::Show(
            "Le fichier de configuration est absent :`n$($script:ConfigPath)`n`nOui : démarrer en PRODUCTION`nNon : démarrer en TEST`nAnnuler : quitter sans ouvrir de base.",
            'Initialisation de la configuration', 'YesNoCancel', 'Warning'
        )
        if ($choice -eq [System.Windows.MessageBoxResult]::Cancel) { throw 'Démarrage annulé : configuration absente.' }
        $environment = if ($choice -eq [System.Windows.MessageBoxResult]::Yes) { 'PRODUCTION' } else { 'TEST' }
        Save-AppConfig -Environment $environment
    }

    try {
        $config = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        $environment = ([string]$config.Environment).ToUpperInvariant()
        if ($environment -notin @('PRODUCTION','TEST')) { throw "Valeur Environment invalide : '$environment'." }
        if ($config.ConfigVersion -ne 1) { throw 'Version de EnvProdHomol.json non prise en charge.' }
        $expectedPaths = @{
            ProductionDatabase = 'Database/candidatures.db'
            TestDatabase = 'Database/candidatures_test.db'
            ProductionArchives = 'Annonces'
            TestArchives = 'Annonces_test'
        }
        foreach ($key in $expectedPaths.Keys) {
            if ([string]$config.Paths.$key -ne $expectedPaths[$key]) {
                throw "Chemin de configuration inattendu pour '$key'."
            }
        }
    } catch {
        throw "Le fichier EnvProdHomol.json est invalide. Démarrage bloqué pour protéger les données.`n$($_.Exception.Message)`n`nCorrige ou restaure : $($script:ConfigPath)"
    }

    if ($environment -eq 'PRODUCTION') {
        if (-not (Test-Path -LiteralPath $script:ProductionDbPath -PathType Leaf)) {
            throw "Base de production introuvable. Démarrage bloqué :`n$($script:ProductionDbPath)"
        }
        $script:DbPath = $script:ProductionDbPath
        $script:SavedPostingsPath = $script:ProductionSavedPostingsPath
    } else {
        $script:DbPath = $script:TestDbPath
        $script:SavedPostingsPath = $script:TestSavedPostingsPath
    }
    $script:DatabaseEnvironment = $environment
}

function Get-SingleFileMetadata {
    param([Parameter(Mandatory)][string]$Html)

    $result = [pscustomobject]@{ Url = '' }

    # Chrome JobApplicationTracker captures store the real browser URL in a
    # dedicated meta tag. This must take precedence over canonical/og:url,
    # which may point to the employer or a redirect destination.
    $jatUrl = Get-MetaContent -Html $Html -Pattern '<meta\b(?=[^>]*\bname=["'']jat-source-url["''])[^>]*\bcontent=["''](.*?)["''][^>]*>'
    if (-not $jatUrl) {
        $jatUrl = Get-MetaContent -Html $Html -Pattern '<meta\b(?=[^>]*\bcontent=["''](.*?)["''])[^>]*\bname=["'']jat-source-url["''][^>]*>'
    }
    if ($jatUrl) {
        try {
            $parsedJatUrl = [uri]$jatUrl
            if ($parsedJatUrl.IsAbsoluteUri -and $parsedJatUrl.Scheme -in @('http','https')) {
                $result.Url = $parsedJatUrl.AbsoluteUri
                return $result
            }
        } catch { }
    }

    # SingleFile fallback: only the original URL is used to identify the
    # publisher/source. Its saved date is intentionally not tracked.
    $urlMatch = [regex]::Match($Html, '(?im)^\s*url:\s*(?<value>https?://[^\s<]+)')
    if ($urlMatch.Success) {
        $result.Url = [System.Net.WebUtility]::HtmlDecode($urlMatch.Groups['value'].Value.Trim())
    }
    return $result
}

function Get-SingleFilePages {
    # Scan the dedicated SingleFile download folder; do not modify files here.
    if (-not $script:SavedPagesPath -or -not (Test-Path -LiteralPath $script:SavedPagesPath -PathType Container)) {
        return @()
    }
    return @(Get-ChildItem -LiteralPath $script:SavedPagesPath -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.html', '.htm') } |
        Sort-Object LastWriteTime -Descending)
}

function Clear-TemporaryCaptureFiles {
    # Remove only temporary .htm captures from the dedicated Downloads folder.
    # Archived postings are stored elsewhere and are never touched.
    if ([string]::IsNullOrWhiteSpace([string]$script:SavedPagesPath)) { return }
    if (-not (Test-Path -LiteralPath $script:SavedPagesPath -PathType Container)) { return }

    try {
        $temporaryFiles = @(Get-ChildItem -LiteralPath $script:SavedPagesPath -File -Filter '*.htm' -Recurse -ErrorAction Stop)
        foreach ($file in $temporaryFiles) {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
        }
    } catch {
        try {
            [System.Diagnostics.Debug]::WriteLine("JobApplicationTracker cleanup warning: $($_.Exception.Message)")
        } catch { }
    }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

try {
    Import-Module PSSQLite -ErrorAction Stop
} catch {
    Write-Error "Le module PSSQLite est introuvable. Install it with: Install-Module PSSQLite -Scope CurrentUser"
    exit 1
}

function Invoke-DbQuery {
    param(
        [Parameter(Mandatory)][string]$Query,
        [hashtable]$Parameters = @{}
    )

    # Enable SQLite foreign key enforcement on the connection
    # used to execute this query.
    $queryWithForeignKeys = "PRAGMA foreign_keys = ON;`n$Query"

    if ($Parameters.Count -gt 0) {
        Invoke-SqliteQuery -DataSource $script:DbPath -Query $queryWithForeignKeys -SqlParameters $Parameters -ErrorAction Stop
    }else {
        Invoke-SqliteQuery -DataSource $script:DbPath -Query $queryWithForeignKeys -ErrorAction Stop
    }
}

function Update-EnvironmentVisuals {
    if (-not $script:Window) { return }
    $badge = $script:Window.FindName('EnvironmentBadge')
    $badgeText = $script:Window.FindName('EnvironmentBadgeText')
    $switchButton = $script:Window.FindName('SwitchDatabaseButton')
    $deleteTestButton = $script:Window.FindName('DeleteSelectedTestButton')
    $header = $script:Window.FindName('HeaderBorder')
    $root = $script:Window.FindName('RootDockPanel')
    $contentGrid = $script:Window.FindName('MainContentGrid')
	
	$badgeText.FontSize = 18
    if ($script:DatabaseEnvironment -eq 'TEST') {
        if ($deleteTestButton) { $deleteTestButton.Visibility = [System.Windows.Visibility]::Visible }
        $script:Window.Title = '[HOMOL] Job Application Tracker'
        $script:Window.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFF1E4')
        if ($root) { $root.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFF1E4') }
        if ($contentGrid) { $contentGrid.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFF1E4') }
        if ($header) { $header.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#A84300') }
        if ($badge) {
            if ($badgeText) { $badgeText.Text = 'HOMOL' }
            $badge.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFD08A')
            if ($badgeText) { $badgeText.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#542000') }
        }
        if ($switchButton) {
            $switchButton.Content = 'Goback PROD'
            $switchButton.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFE0B8')
            $switchButton.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#542000')
        }
    } else {
        if ($deleteTestButton) { $deleteTestButton.Visibility = [System.Windows.Visibility]::Collapsed }
        $script:Window.Title = 'Job Application Tracker'
        $script:Window.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#F3F5F8')
        if ($root) { $root.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#F3F5F8') }
        if ($contentGrid) { $contentGrid.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#F3F5F8') }
        if ($header) { $header.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#202B3C') }
        if ($badge) {
            if ($badgeText) { $badgeText.Text = 'PROD' }
            $badge.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#D7F5E5')
            if ($badgeText) { $badgeText.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#14532D') }
        }
        if ($switchButton) {
            $switchButton.Content = 'Switch HOMOL'
            $switchButton.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFFFFF')
            $switchButton.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#202B3C')
        }
    }
}

function Switch-DatabaseEnvironment {
    $previousEnvironment = $script:DatabaseEnvironment
    if ($previousEnvironment -eq 'PRODUCTION') {
        $targetEnvironment = 'TEST'
        $targetPath = $script:TestDbPath
        $confirmation = [System.Windows.MessageBox]::Show(
            "Basculer vers la base de TEST ?`n`nLes ajouts, modifications et suppressions concerneront uniquement la base de test.",
            'Confirmation - mode TEST', 'YesNo', 'Warning'
        )
    } else {
        $targetEnvironment = 'PRODUCTION'
        $targetPath = $script:ProductionDbPath
        if (-not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
            [System.Windows.MessageBox]::Show("La base de production est introuvable :`n$targetPath`n`nBasculement annulé.", 'Production indisponible', 'OK', 'Error') | Out-Null
            return
        }
        $confirmation = [System.Windows.MessageBox]::Show(
            "Revenir à la base de PRODUCTION ?`n`nToutes les prochaines opérations modifieront les candidatures réelles.",
            'Confirmation - mode PRODUCTION', 'YesNo', 'Warning'
        )
    }
    if ($confirmation -ne [System.Windows.MessageBoxResult]::Yes) { return }

    $previousDbPath = $script:DbPath
    $previousArchivePath = $script:SavedPostingsPath
    try {
        if ($targetEnvironment -eq 'PRODUCTION' -and -not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
            throw "Base cible introuvable : $targetPath"
        }
        $script:DbPath = $targetPath
        $script:DatabaseEnvironment = $targetEnvironment
        $script:SavedPostingsPath = if ($targetEnvironment -eq 'TEST') { $script:TestSavedPostingsPath } else { $script:ProductionSavedPostingsPath }
        Initialize-Database
        Save-AppConfig -Environment $targetEnvironment
        Update-EnvironmentVisuals
        Refresh-Grid
    } catch {
        $script:DbPath = $previousDbPath
        $script:DatabaseEnvironment = $previousEnvironment
        $script:SavedPostingsPath = $previousArchivePath
        Update-EnvironmentVisuals
        [System.Windows.MessageBox]::Show("Impossible de basculer de base. L'environnement précédent est conservé et config.json n'a pas été modifié :`n$($_.Exception.Message)", 'Database switch failed', 'OK', 'Error') | Out-Null
    }
}

function Initialize-Database {
    New-Item -ItemType Directory -Path (Split-Path $script:DbPath) -Force | Out-Null
    New-Item -ItemType Directory -Path $script:ExportPath -Force | Out-Null
    New-Item -ItemType Directory -Path $script:SavedPostingsPath -Force | Out-Null
    $script:SavedPagesPath = Join-Path $DirDownload 'JobApplicationTracker'
    New-Item -ItemType Directory -Path $script:SavedPagesPath -Force | Out-Null

        # Load and initialize the database schema from Config\schema.json.
    if (-not (Test-Path -LiteralPath $script:SchemaPath -PathType Leaf)) {
        throw "Database schema file not found: $script:SchemaPath"
    }

    try {
        $schemaConfig = Get-Content -LiteralPath $script:SchemaPath -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Unable to load database schema file: $($_.Exception.Message)"
    }

    if ($schemaConfig.Version -ne 1) {
        throw "Unsupported database schema version: $($schemaConfig.Version)"
    }

    if (-not $schemaConfig.Database -or
        @($schemaConfig.Database.Tables).Count -eq 0 -or
        @($schemaConfig.Database.Indexes).Count -eq 0) {
        throw "Database schema is incomplete: tables or indexes are missing."
    }

    # Apply database pragmas before creating tables.
    foreach ($pragma in @($schemaConfig.Database.Pragmas)) {
        if ([string]::IsNullOrWhiteSpace([string]$pragma)) {
            continue
        }

        Invoke-DbQuery -Query ([string]$pragma) | Out-Null
    }

    # Create tables.
    foreach ($table in @($schemaConfig.Database.Tables)) {
        if ([string]::IsNullOrWhiteSpace([string]$table.Name) -or
            [string]::IsNullOrWhiteSpace([string]$table.CreateSql)) {
            throw "Invalid table definition in schema.json."
        }

        Invoke-DbQuery -Query ([string]$table.CreateSql) | Out-Null
    }
    # Load and initialize the central source registry from Config\Sources.json.
    if (-not (Test-Path -LiteralPath $script:SourcesPath -PathType Leaf)) {
        throw "Source registry file not found: $script:SourcesPath"
    }

    try {
        $sourceConfig = Get-Content -LiteralPath $script:SourcesPath -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Unable to load source registry file: $($_.Exception.Message)"
    }

    if ($sourceConfig.Version -ne 1) {
        throw "Unsupported source registry version: $($sourceConfig.Version)"
    }

    if (@($sourceConfig.Sources).Count -eq 0 -or
        @($sourceConfig.Domains).Count -eq 0) {
        throw "Source registry is incomplete: sources or domains are missing."
    }

    # Initialize sources.
    # INSERT OR IGNORE preserves existing records and user customizations.
    foreach ($source in @($sourceConfig.Sources)) {
        Invoke-DbQuery -Query @'
INSERT OR IGNORE INTO Sources
(Name, FolderName, Category, IsActive)
VALUES
(@Name, @FolderName, @Category, 1);
'@ -Parameters @{
            Name = $source.Name
            FolderName = $source.FolderName
            Category = $source.Category
        } | Out-Null
    }

    # Initialize source/domain associations.
    foreach ($sourceDomain in @($sourceConfig.Domains)) {
        Invoke-DbQuery -Query @'
INSERT OR IGNORE INTO SourceDomains
(SourceId, Domain, IsActive)
SELECT Id, @Domain, 1
FROM Sources
WHERE Name = @Source COLLATE NOCASE
LIMIT 1;
'@ -Parameters @{
            Source = $sourceDomain.Source
            Domain = $sourceDomain.Domain
        } | Out-Null
    }
	
    # Add missing common fields and migrate the application date without deleting data.
    $existingColumns = @(Invoke-DbQuery -Query 'PRAGMA table_info(Applications);' | ForEach-Object { [string]$_.name })
    if ($existingColumns -notcontains 'Reference') {
        Invoke-DbQuery -Query 'ALTER TABLE Applications ADD COLUMN Reference TEXT;' | Out-Null
    }
    if ($existingColumns -notcontains 'PublishedDate') {
        Invoke-DbQuery -Query 'ALTER TABLE Applications ADD COLUMN PublishedDate TEXT;' | Out-Null
    }
    if ($existingColumns -notcontains 'CandidateDate') {
        Invoke-DbQuery -Query 'ALTER TABLE Applications ADD COLUMN CandidateDate TEXT;' | Out-Null
    }
    $script:HasLegacyApplicationDate = ($existingColumns -contains 'ApplicationDate')
    if ($script:HasLegacyApplicationDate) {
        Invoke-DbQuery -Query "UPDATE Applications SET CandidateDate = ApplicationDate WHERE CandidateDate IS NULL OR TRIM(CandidateDate) = '';" | Out-Null
    }
    if ($existingColumns -notcontains 'HtmlFilePath') {
        Invoke-DbQuery -Query 'ALTER TABLE Applications ADD COLUMN HtmlFilePath TEXT;' | Out-Null
    }
    foreach ($column in @(@{Name='ApplyUrl';Type='TEXT'}, @{Name='LinkedInUrl';Type='TEXT'}, @{Name='Republished';Type='INTEGER NOT NULL DEFAULT 0'}, @{Name='Clic_postuler';Type='INTEGER NOT NULL DEFAULT 0'})) {
        if ($existingColumns -notcontains $column.Name) {
            Invoke-DbQuery -Query ("ALTER TABLE Applications ADD COLUMN $($column.Name) $($column.Type);") | Out-Null
        }
    }
    # Legacy columns (ApplicationDate, SingleFileCaptureDate, Description, Salary, Url)
    # are deliberately left untouched in existing databases to avoid data loss.
        # Create all database indexes after column migrations.
    foreach ($index in @($schemaConfig.Database.Indexes)) {
        if ([string]::IsNullOrWhiteSpace([string]$index.Name) -or
            [string]::IsNullOrWhiteSpace([string]$index.CreateSql)) {
            throw "Invalid index definition in schema.json."
        }

        Invoke-DbQuery -Query ([string]$index.CreateSql) | Out-Null
    }

    # Preserve source values from legacy URL records before URL is no longer used by the app.
    if ($existingColumns -contains 'Url') {
        Invoke-DbQuery -Query "CREATE UNIQUE INDEX IF NOT EXISTS UX_Applications_Url ON Applications(Url) WHERE Url IS NOT NULL AND TRIM(Url) <> '';" | Out-Null
        $legacyRows = @(Invoke-DbQuery -Query "SELECT Id, Url, Source FROM Applications WHERE Url IS NOT NULL AND TRIM(Url) <> '' AND (Source IS NULL OR TRIM(Source) = '' OR Source LIKE '%.%');")
        foreach ($legacyRow in $legacyRows) {
            $legacySource = Get-SourceFromUrl ([string]$legacyRow.Url)
            if ($legacySource) {
                Invoke-DbQuery -Query 'UPDATE Applications SET Source = @source WHERE Id = @id;' -Parameters @{ source = $legacySource; id = $legacyRow.Id } | Out-Null
            }
        }
    }

    # Initial site-specific rule. The value is the inner HTML of the first link
    # inside Indeed's company-info-metadata block.
    $indeedRule = @{
        domain = 'indeed.com'
        field = 'Company'
        selectorType = 'Regex'
        selector = '(?is)data-testid=["'']company-info-metadata["''][^>]*>.*?<a\b[^>]*>(?<value>.*?)</a>'
        priority = 10
        notes = 'Indeed job page: first link inside data-testid=company-info-metadata.'
    }
    Invoke-DbQuery -Query @'
INSERT OR IGNORE INTO SiteExtractionRules
(Domain, FieldName, SelectorType, Selector, Priority, IsActive, Notes)
VALUES (@domain, @field, @selectorType, @selector, @priority, 1, @notes);
'@ -Parameters $indeedRule | Out-Null
}

function Get-NormalizedAnnouncementUrlKey {
    param([AllowNull()][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    try {
        # Decode HTML entities and URL-encoded host/path characters before comparison.
        $decoded = [System.Net.WebUtility]::HtmlDecode($Url.Trim())
        $uri = [uri]$decoded
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @('http','https')) { return '' }

        $hostName = $uri.Host.ToLowerInvariant() -replace '^www\.', ''
        $path = [uri]::UnescapeDataString($uri.AbsolutePath).TrimEnd('/')
        if (-not $path) { $path = '/' }

        # Intervieweb exposes the same job under language-specific URLs (/fr/ and /en/).
        # The language suffix is presentation-only; the company/job path remains the stable key.
        # Do not remove other path segments or query-based job identifiers on other ATS platforms.
        if ($hostName -match '(?i)(^|\.)intervieweb\.it$') {
            $path = $path -replace '(?i)/(fr|en|it|de|es|nl|pt)$', ''
            if (-not $path) { $path = '/' }
        }

        return ($hostName + $path).ToLowerInvariant()
    } catch { return '' }
}

function Get-FranceTravailPartnerEvidence {
    param([Parameter(Mandatory)][string]$Html)
    $result = [pscustomobject]@{ PartnerName=''; PartnerUrl=''; FranceTravailReference='' }
    # The partner link is embedded in the captured HTML even when its menu is closed.
    $anchorPattern = '(?is)<a\b(?=[^>]*\bid=["'']idLienPartenaire["''])(?=[^>]*\bdata-value=["'']HELLOWORK["''])[^>]*\bhref=["''](?<url>[^"'']+)["''][^>]*>'
    $match = [regex]::Match($Html, $anchorPattern)
    if ($match.Success) {
        $result.PartnerName = 'HELLOWORK'
        $result.PartnerUrl = [System.Net.WebUtility]::HtmlDecode($match.Groups['url'].Value)
    }
    $referenceMatch = [regex]::Match($Html, '(?is)id=["'']detail-apply["''][^>]*href=["''][^"'']*?[?&]t:ac=(?<ref>[A-Za-z0-9]+)')
    if (-not $referenceMatch.Success) {
        $referenceMatch = [regex]::Match($Html, '(?is)href=["''][^"'']*?[?&]t:ac=(?<ref>[A-Za-z0-9]+)[^"'']*["''][^>]*id=["'']detail-apply["'']')
    }
    if ($referenceMatch.Success) { $result.FranceTravailReference = $referenceMatch.Groups['ref'].Value }
    return $result
}

function Get-LinkedInExternalPartnerEvidence {
    param(
        [Parameter(Mandatory)][string]$Html,
        [AllowEmptyString()][string]$LinkedInUrl = ''
    )

    $result = [pscustomobject]@{
        PartnerUrl    = ''
        PartnerUrlKey = ''
        LinkedInUrl   = $LinkedInUrl
        PartnerHost   = ''
    }

    # 1. Identify only the actual LinkedIn "Apply" button.
    $hrefMatches = [regex]::Matches(
        $Html,
        '(?is)<a\b[^>]*>.*?</a>'
    )

    $applyDestinations = @{}

    foreach ($hm in $hrefMatches) {
        $tag = $hm.Value

        # Extract visible link text.
        $linkText = [regex]::Replace($tag, '<[^>]+>', ' ')
        $linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

        # Extract aria-label.
        $ariaMatch = [regex]::Match(
            $tag,
            '(?is)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']'
        )

        $ariaLabel = ''
        if ($ariaMatch.Success) {
            $ariaLabel = [System.Net.WebUtility]::HtmlDecode(
                $ariaMatch.Groups['value'].Value
            ).Trim()
        }

        # Accept only the actual application button.
        $isApplyButton = (
            $linkText -eq 'Postuler' -or
            $ariaLabel -match '(?i)^Postuler sur\b'
        )

        if (-not $isApplyButton) {
            continue
        }

        # Extract href.
        $hrefMatch = [regex]::Match(
            $tag,
            '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']'
        )

        if (-not $hrefMatch.Success) {
            continue
        }

        $href = [System.Net.WebUtility]::HtmlDecode(
            $hrefMatch.Groups['href'].Value
        ).Trim()

        if (-not $href) {
            continue
        }

        try {
            $outerUri = [uri]$href

            # LinkedIn application links must use the safety/go wrapper.
            if ($outerUri.Host -notmatch '(?i)(^|\.)linkedin\.com$') {
                continue
            }

            if ($outerUri.AbsolutePath -notmatch '(?i)^/safety/go/?$') {
                continue
            }

            # Extract the still-encoded destination before decoding it.
            $destinationMatch = [regex]::Match(
                $href,
                '(?i)(?:\?|&)url=(?<dest>[^&]*)'
            )

            if (
                -not $destinationMatch.Success -or
                -not $destinationMatch.Groups['dest'].Value
            ) {
                continue
            }

            $encodedDestination = $destinationMatch.Groups['dest'].Value
            $candidateUrl = [uri]::UnescapeDataString($encodedDestination)

            $u = [uri]$candidateUrl

            if ($u.Scheme -notin @('http', 'https')) {
                continue
            }

            if ($u.Host -match '(?i)(^|\.)linkedin\.com$') {
                continue
            }

            # Reject LinkedIn/CDN assets and non-announcement resources.
            if ($u.Host -match '(?i)(^|\.)(licdn\.com|licdn\.net|linkedinusercontent\.com|akamaihd\.net)$') {
                continue
            }

            if ($u.Host -match '(?i)^(static|media|image|images|px)\.') {
                continue
            }

            if ($u.AbsolutePath -match '(?i)\.(css|js|png|jpe?g|gif|svg|webp|woff2?|ttf|ico)(?:$|\?)') {
                continue
            }

            if ($u.Query -match '(?i)(CSRFToken|CSRFHash|session|token)=') {
                continue
            }

            if ($u.AbsolutePath -match '(?i)(candidateuser|applyform|application-form|/apply(?:/|$)|/login|/register)') {
                continue
            }

            # Keep the stable announcement URL.
            $path = $u.AbsolutePath.TrimEnd('/')

            if (-not $path) {
                $path = '/'
            }

            $stable = $u.GetLeftPart([UriPartial]::Authority) + $path

            # Preserve Intervieweb language variants in PartnerUrl.
            if ($u.Host -match '(?i)intervieweb\.it') {
                $lParam = [regex]::Match(
                    $u.Query,
                    '(?i)(?:\?|&)l=(?<v>[A-Za-z-]+)'
                )

                if ($lParam.Success) {
                    $stable += '?l=' + $lParam.Groups['v'].Value
                }
            }

            $key = Get-NormalizedAnnouncementUrlKey $stable

            if ($key) {
                # Deduplicate identical destinations.
                if (-not $applyDestinations.ContainsKey($key)) {
                    $applyDestinations[$key] = [pscustomobject]@{
                        PartnerUrl    = $stable
                        PartnerUrlKey = $key
                        PartnerHost   = $u.Host.ToLowerInvariant()
                    }
                }
            }
        }
        catch {
            # Invalid URLs are not evidence.
            continue
        }
    }

    # 2. Accept only one unambiguous destination.
    if ($applyDestinations.Count -ne 1) {
        return $result
    }

    $destination = @($applyDestinations.Values)[0]

    $result.PartnerUrl    = $destination.PartnerUrl
    $result.PartnerUrlKey = $destination.PartnerUrlKey
    $result.PartnerHost   = $destination.PartnerHost

    return $result
}

function Find-ExternalLinkedInTargetApplication {
    param([Parameter(Mandatory)][string]$PartnerUrl)
    $key = Get-NormalizedAnnouncementUrlKey $PartnerUrl
    if (-not $key) { return $null }
    $rows = @(Invoke-DbQuery -Query "SELECT Id, Source, Company, JobTitle, Location, ApplyUrl, HtmlFilePath FROM Applications WHERE Source <> 'LinkedIn' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
    foreach ($row in $rows) {
        if ((Get-NormalizedAnnouncementUrlKey ([string]$row.ApplyUrl)) -eq $key) { return $row }
        $path = [string]$row.HtmlFilePath
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $html = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $meta = Get-SingleFileMetadata -Html $html
            $pageUrl = [string]$meta.Url
            if (-not $pageUrl) { $pageUrl = Get-MetaContent -Html $html -Pattern '<meta\b(?=[^>]*\bname=["'']jat-source-url["''])[^>]*\bcontent=["''](.*?)["''][^>]*>' }
            if (-not $pageUrl) { $pageUrl = Get-CanonicalUrlFromHtml $html }
            if ((Get-NormalizedAnnouncementUrlKey $pageUrl) -eq $key) { return $row }
        } catch { }
    }
    return $null
}

function Find-ExternalLinkedInContentCandidates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$LinkedInHtml
    )

    if ([string]::IsNullOrWhiteSpace($LinkedInHtml)) {
        return @()
    }

    $rows = @(
        Invoke-DbQuery -Query @'
SELECT Id, Source, Company, JobTitle, Location, ApplyUrl, HtmlFilePath
FROM Applications
WHERE COALESCE(Source, '') <> 'LinkedIn'
  AND HtmlFilePath IS NOT NULL
  AND TRIM(HtmlFilePath) <> ''
ORDER BY Id DESC;
'@
    )

    $candidates = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $path = [string]$row.HtmlFilePath

        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }

        try {
            $externalHtml = [System.IO.File]::ReadAllText(
                $path,
                [System.Text.Encoding]::UTF8
            )

            $comparison = Compare-JatExternalHtmlCaptures `
                -LinkedInHtml $LinkedInHtml `
                -ExternalHtml $externalHtml

            if (-not $comparison.HasCommonPassages) {
                continue
            }

            $candidates.Add(
                [PSCustomObject]@{
                    ApplicationId = [int]$row.Id
                    Company = [string]$row.Company
                    JobTitle = [string]$row.JobTitle
                    Location = [string]$row.Location
                    ApplyUrl = [string]$row.ApplyUrl
                    HtmlFilePath = $path
                    LinkedInWordCount = $comparison.LinkedInWordCount
                    ExternalWordCount = $comparison.ExternalWordCount
                    CommonPassages = @($comparison.CommonPassages)
                    MatchMethod = 'DescriptionContent'
                    Decision = 'ContentMatchCandidate'
                }
            )
        }
        catch {
            Write-Warning (
                "Could not compare external application ID $($row.Id): $($_.Exception.Message)"
            )
        }
    }

    return @($candidates)
}

function Find-LinkedInExternalContentCandidates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$ExternalHtml,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int]$MinimumWords = 8
    )

    if ([string]::IsNullOrWhiteSpace($ExternalHtml)) {
        return @()
    }

    $rows = @(
        Invoke-DbQuery -Query @'
SELECT Id, ApplicationId, Status, SecondaryUrl, PartnerUrl, EvidenceHtmlPath
FROM AnnouncementLinks
WHERE SecondarySource = 'LinkedIn'
  AND EvidenceHtmlPath IS NOT NULL
  AND TRIM(EvidenceHtmlPath) <> ''
ORDER BY Id DESC;
'@
    )

    $candidates = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $path = [string]$row.EvidenceHtmlPath

        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }

        try {
            $linkedinHtml = [System.IO.File]::ReadAllText(
                $path,
                [System.Text.Encoding]::UTF8
            )

            $comparison = Compare-JatExternalHtmlCaptures `
                -LinkedInHtml $linkedinHtml `
                -ExternalHtml $ExternalHtml `
                -MinimumWords $MinimumWords

            if (-not $comparison.HasCommonPassages) {
                continue
            }

            $applicationId = $null

            if ($null -ne $row.ApplicationId -and $row.ApplicationId -isnot [DBNull]) {
                $applicationId = [int]$row.ApplicationId
            }

            $candidates.Add(
                [PSCustomObject]@{
                    AnnouncementLinkId = [int]$row.Id
                    ApplicationId = $applicationId
                    Status = [string]$row.Status
                    SecondaryUrl = [string]$row.SecondaryUrl
                    PartnerUrl = [string]$row.PartnerUrl
                    EvidenceHtmlPath = $path
                    LinkedInWordCount = $comparison.LinkedInWordCount
                    ExternalWordCount = $comparison.ExternalWordCount
                    CommonPassages = @($comparison.CommonPassages)
                    MatchMethod = 'DescriptionContent'
                    Decision = 'ContentMatchCandidate'
                }
            )
        }
        catch {
            Write-Warning (
                "Could not compare LinkedIn evidence ID $($row.Id): $($_.Exception.Message)"
            )
        }
    }

    return @($candidates)
}

function Save-LinkedInExternalEvidence {
    param(
        [Parameter(Mandatory)]
        [object]$Evidence,

        [Parameter(Mandatory)]
        [string]$ArchivedHtmlPath,

        [AllowNull()]
        [object]$Application
    )

    $key = [string]$Evidence.PartnerUrlKey

    if ([string]::IsNullOrWhiteSpace($key)) {
        throw 'The LinkedIn outbound offer URL could not be normalized safely.'
    }

    $existing = @(
        Invoke-DbQuery `
            -Query @'
SELECT Id, ApplicationId, Status
FROM AnnouncementLinks
WHERE PartnerUrlKey = @key
  AND SecondarySource = 'LinkedIn';
'@ `
            -Parameters @{ key = $key }
    )

    $appId = [DBNull]::Value
    $status = 'Pending'
    $primarySource = 'Company website'
    $partnerName = ''

    if ($Application) {
        $appId = [int]$Application.Id
        $status = 'Linked'
        $primarySource = [string]$Application.Source
        $partnerName = [string]$Application.Company
    }

    $params = @{
        applicationId = $appId
        primarySource = $primarySource
        secondaryUrl = [string]$Evidence.LinkedInUrl
        partnerName = $partnerName
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $key
        status = $status
        evidencePath = $ArchivedHtmlPath
    }

    if ($existing.Count -gt 0) {

        $existingApplicationId = $existing[0].ApplicationId
        $existingStatus = [string]$existing[0].Status

        # Never modify evidence already associated with an application.
        if (
            $null -ne $existingApplicationId -and
            $existingApplicationId -isnot [DBNull]
        ) {
            return
        }

        # Only pending evidence without an application can be refreshed.
        if ($existingStatus -ne 'Pending') {
            return
        }

        $params.id = [int]$existing[0].Id

        Invoke-DbQuery -Query @'
UPDATE AnnouncementLinks
SET PrimarySource = COALESCE(NULLIF(PrimarySource, ''), NULLIF(@primarySource, '')),
    SecondaryUrl = COALESCE(NULLIF(SecondaryUrl, ''), NULLIF(@secondaryUrl, '')),
    PartnerName = COALESCE(NULLIF(PartnerName, ''), NULLIF(@partnerName, '')),
    PartnerUrl = COALESCE(NULLIF(PartnerUrl, ''), NULLIF(@partnerUrl, '')),
    EvidenceHtmlPath = COALESCE(NULLIF(EvidenceHtmlPath, ''), NULLIF(@evidencePath, '')),
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id
  AND ApplicationId IS NULL
  AND Status = 'Pending';
'@ -Parameters $params | Out-Null

    }else {

        Invoke-DbQuery -Query @'
INSERT INTO AnnouncementLinks (
    ApplicationId,
    PrimarySource,
    SecondarySource,
    SecondaryReference,
    SecondaryUrl,
    PartnerName,
    PartnerUrl,
    PartnerUrlKey,
    RelationshipType,
    Status,
    EvidenceHtmlPath
)
VALUES (
    @applicationId,
    @primarySource,
    'LinkedIn',
    NULL,
    @secondaryUrl,
    @partnerName,
    @partnerUrl,
    @partnerKey,
    'ExternalJobListing',
    @status,
    @evidencePath
);
'@ -Parameters $params | Out-Null
    }
}

function Confirm-LinkedInContentAssociation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$ApplicationId,

        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$AnnouncementLinkId,

        [Parameter(Mandatory)]
        [object]$LinkedInData,

        [Parameter()]
        [AllowEmptyString()]
        [string]$LinkedInUrlFallback = ''
    )

    $connection = $null
    $transaction = $null

    try {
        if ([string]::IsNullOrWhiteSpace($script:DbPath)) {
            throw 'Database path is not configured.'
        }

        $connection = New-SQLiteConnection -DataSource $script:DbPath
        $transaction = $connection.BeginTransaction()

        # Read and validate the target application.
        $applicationCommand = $connection.CreateCommand()
        $applicationCommand.Transaction = $transaction
        $applicationCommand.CommandText = @'
SELECT Company, Source
FROM Applications
WHERE Id = @applicationId;
'@

        [void]$applicationCommand.Parameters.AddWithValue(
            '@applicationId',
            $ApplicationId
        )

        $applicationReader = $applicationCommand.ExecuteReader()

        if (-not $applicationReader.Read()) {
            $applicationReader.Close()
            throw "Application $ApplicationId was not found."
        }

        $currentSource = [string]$applicationReader['Source']

        $applicationReader.Close()
        $applicationCommand.Dispose()

        if ([string]::IsNullOrWhiteSpace($currentSource)) {
            throw "Application $ApplicationId has no source."
        }

        if ($currentSource -ieq 'LinkedIn') {
            throw "Application $ApplicationId is already a LinkedIn application. Content association is only allowed with external applications."
        }

        # Prepare LinkedIn values.
        $linkedinCompany = [string]$LinkedInData.Company
        $linkedinLocation = [string]$LinkedInData.Location
        $linkedinUrl = [string]$LinkedInData.LinkedInUrl

        if ([string]::IsNullOrWhiteSpace($linkedinUrl)) {
            $linkedinUrl = $LinkedInUrlFallback
        }

        # Fill only empty application fields.
        $updateApplicationCommand = $connection.CreateCommand()
        $updateApplicationCommand.Transaction = $transaction
        $updateApplicationCommand.CommandText = @'
UPDATE Applications
SET Company = CASE
        WHEN Company IS NULL OR TRIM(Company) = ''
        THEN NULLIF(@company, '')
        ELSE Company
    END,
    Location = CASE
        WHEN Location IS NULL OR TRIM(Location) = ''
        THEN NULLIF(@location, '')
        ELSE Location
    END,
    LinkedInUrl = CASE
        WHEN LinkedInUrl IS NULL OR TRIM(LinkedInUrl) = ''
        THEN NULLIF(@linkedinUrl, '')
        ELSE LinkedInUrl
    END,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @applicationId;
'@

        [void]$updateApplicationCommand.Parameters.AddWithValue(
            '@company', $linkedinCompany
        )
        [void]$updateApplicationCommand.Parameters.AddWithValue(
            '@location', $linkedinLocation
        )
        [void]$updateApplicationCommand.Parameters.AddWithValue(
            '@linkedinUrl', $linkedinUrl
        )
        [void]$updateApplicationCommand.Parameters.AddWithValue(
            '@applicationId', $ApplicationId
        )

        $applicationRows = $updateApplicationCommand.ExecuteNonQuery()
        $updateApplicationCommand.Dispose()

        if ($applicationRows -ne 1) {
            throw "Application update failed for ID $ApplicationId."
        }

        # Retrieve the final application values for the evidence record.
        $finalCommand = $connection.CreateCommand()
        $finalCommand.Transaction = $transaction
        $finalCommand.CommandText = @'
SELECT Company, Source
FROM Applications
WHERE Id = @applicationId;
'@

        [void]$finalCommand.Parameters.AddWithValue(
            '@applicationId', $ApplicationId
        )

        $finalReader = $finalCommand.ExecuteReader()

        if (-not $finalReader.Read()) {
            $finalReader.Close()
            throw "Application $ApplicationId could not be retrieved after update."
        }

        $finalCompany = [string]$finalReader['Company']
        $finalSource = [string]$finalReader['Source']

        $finalReader.Close()
        $finalCommand.Dispose()

        # Link the LinkedIn evidence to the application.
        # Refuse the operation if it belongs to another application.
        $linkCommand = $connection.CreateCommand()
        $linkCommand.Transaction = $transaction
        $linkCommand.CommandText = @'
UPDATE AnnouncementLinks
SET ApplicationId = @applicationId,
    PrimarySource = @primarySource,
    PartnerName = @partnerName,
    Status = 'Linked',
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @announcementLinkId
  AND SecondarySource = 'LinkedIn'
  AND Status IN ('Pending', 'Linked')
  AND (ApplicationId IS NULL OR ApplicationId = @applicationId);
'@

        [void]$linkCommand.Parameters.AddWithValue(
            '@applicationId', $ApplicationId
        )
        [void]$linkCommand.Parameters.AddWithValue(
            '@primarySource', $finalSource
        )
        [void]$linkCommand.Parameters.AddWithValue(
            '@partnerName', $finalCompany
        )
        [void]$linkCommand.Parameters.AddWithValue(
            '@announcementLinkId', $AnnouncementLinkId
        )

        $linkRows = $linkCommand.ExecuteNonQuery()
        $linkCommand.Dispose()

        if ($linkRows -ne 1) {
            throw "LinkedIn evidence $AnnouncementLinkId could not be linked. It may be missing, invalid, or already assigned to another application."
        }

        $transaction.Commit()

        return [PSCustomObject]@{
            Success = $true
            ApplicationId = $ApplicationId
            AnnouncementLinkId = $AnnouncementLinkId
            Company = $finalCompany
            Source = $finalSource
        }
    }
    catch {
        if ($transaction) {
            try {
                $transaction.Rollback()
            }
            catch {
                Write-Warning "SQLite rollback failed: $($_.Exception.Message)"
            }
        }

        throw
    }
    finally {
        if ($transaction) {
            $transaction.Dispose()
        }

        if ($connection) {
            $connection.Close()
            $connection.Dispose()
        }
    }
}

function Link-PendingLinkedInExternalEvidence {
    param([Parameter(Mandatory)][int]$ApplicationId, [Parameter(Mandatory)][string]$PartnerUrl)
    $key=Get-NormalizedAnnouncementUrlKey $PartnerUrl
    if (-not $key) { return 0 }
    $pending=@(Invoke-DbQuery -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' AND Status='Pending';" -Parameters @{key=$key})
    $app=@(Invoke-DbQuery -Query 'SELECT Source, Company FROM Applications WHERE Id=@id;' -Parameters @{id=$ApplicationId})
    $primarySource='Company website'; $partnerName=''
    if ($app.Count -gt 0) { if ($app[0].Source) { $primarySource=[string]$app[0].Source }; if ($app[0].Company) { $partnerName=[string]$app[0].Company } }
    foreach ($item in $pending) { Invoke-DbQuery -Query "UPDATE AnnouncementLinks SET ApplicationId=@appId, PrimarySource=@primarySource, PartnerName=@partnerName, Status='Linked', UpdatedAt=CURRENT_TIMESTAMP WHERE Id=@id;" -Parameters @{appId=$ApplicationId;primarySource=$primarySource;partnerName=$partnerName;id=$item.Id} | Out-Null }
    return $pending.Count
}

function Get-LinkedInDavidsonPartnerEvidence {
    param([Parameter(Mandatory)][string]$Html, [AllowEmptyString()][string]$LinkedInUrl = '')

    $result = [pscustomobject]@{ PartnerUrl=''; PartnerUrlKey=''; LinkedInUrl=$LinkedInUrl }
    # The LinkedIn apply button may wrap the employer URL in one or more redirect/encoding layers.
    # Only accept Davidson's official job-detail path; never infer an association from title/company.
    $hrefMatches = [regex]::Matches($Html, '(?is)\bhref\s*=\s*["''](?<href>[^"'']+)["'']')
    foreach ($hrefMatch in $hrefMatches) {
        $candidate = [System.Net.WebUtility]::HtmlDecode($hrefMatch.Groups['href'].Value)
        for ($decodePass = 0; $decodePass -lt 3; $decodePass++) {
            $targetMatch = [regex]::Match($candidate, '(?i)https?://(?:www\.)?davidson\.fr/nos-offres/[A-Za-z0-9._~%/-]+')
            if ($targetMatch.Success) {
                try {
                    $target = [uri]$targetMatch.Value
                    $cleanUrl = 'https://www.davidson.fr' + $target.AbsolutePath.TrimEnd('/')
                    if ($target.AbsolutePath -match '(?i)^/nos-offres/.+') {
                        $result.PartnerUrl = $cleanUrl
                        $result.PartnerUrlKey = Get-NormalizedAnnouncementUrlKey $cleanUrl
                        return $result
                    }
                } catch { }
            }
            try {
                $decodedCandidate = [uri]::UnescapeDataString($candidate)
                if ($decodedCandidate -eq $candidate) { break }
                $candidate = $decodedCandidate
            } catch { break }
        }
    }
    # Some capture variants preserve the encoded destination in data attributes rather than href.
    $decodedHtml = $Html
    for ($decodePass = 0; $decodePass -lt 2; $decodePass++) {
        $targetMatch = [regex]::Match($decodedHtml, '(?i)https?://(?:www\.)?davidson\.fr/nos-offres/[A-Za-z0-9._~%/-]+')
        if ($targetMatch.Success) {
            try {
                $target = [uri]$targetMatch.Value
                $cleanUrl = 'https://www.davidson.fr' + $target.AbsolutePath.TrimEnd('/')
                $result.PartnerUrl = $cleanUrl
                $result.PartnerUrlKey = Get-NormalizedAnnouncementUrlKey $cleanUrl
                return $result
            } catch { }
        }
        try {
            $decodedHtml = [uri]::UnescapeDataString($decodedHtml)
        } catch { break }
    }
    return $result
}

function Find-DavidsonApplicationByPartnerUrl {
    param([Parameter(Mandatory)][string]$PartnerUrl)
    $targetKey = Get-NormalizedAnnouncementUrlKey $PartnerUrl
    if (-not $targetKey) { return $null }
    $rows = @(Invoke-DbQuery -Query "SELECT Id, HtmlFilePath FROM Applications WHERE Company = 'Davidson' AND Source = 'Company website' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
    foreach ($row in $rows) {
        $path = [string]$row.HtmlFilePath
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $html = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $pageUrl = Get-MetaContent -Html $html -Pattern '<meta\b(?=[^>]*\bname=["'']jat-source-url["''])[^>]*\bcontent=["''](.*?)["''][^>]*>'
            if (-not $pageUrl) { $pageUrl = Get-CanonicalUrlFromHtml $html }
            if ((Get-NormalizedAnnouncementUrlKey $pageUrl) -eq $targetKey) { return $row }
        } catch { }
    }
    return $null
}

function Save-LinkedInDavidsonEvidence {
    param(
        [Parameter(Mandatory)][object]$Evidence,
        [Parameter(Mandatory)][string]$ArchivedHtmlPath,
        [AllowNull()][object]$Application
    )
    $partnerKey = [string]$Evidence.PartnerUrlKey
    if (-not $partnerKey) { throw 'The LinkedIn capture contains a Davidson link, but its official URL could not be normalized safely.' }
    $existing = @(Invoke-DbQuery -Query 'SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = @source;' -Parameters @{ key=$partnerKey; source='LinkedIn' })
    $applicationId = [DBNull]::Value
    $status = 'Pending'
    if ($Application) { $applicationId = [int]$Application.Id; $status = 'Linked' }
    $params = @{
        applicationId = $applicationId
        secondaryUrl = [string]$Evidence.LinkedInUrl
        partnerName = 'Davidson'
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $partnerKey
        status = $status
        evidencePath = $ArchivedHtmlPath
    }
    if ($existing.Count -gt 0) {
        $params.id = [int]$existing[0].Id
        Invoke-DbQuery -Query @'
UPDATE AnnouncementLinks
SET ApplicationId = COALESCE(@applicationId, ApplicationId),
    SecondaryUrl = @secondaryUrl,
    PartnerName = @partnerName,
    PartnerUrl = @partnerUrl,
    Status = CASE WHEN @status = 'Linked' THEN 'Linked' ELSE Status END,
    EvidenceHtmlPath = @evidencePath,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $params | Out-Null
    } else {
        Invoke-DbQuery -Query @'
INSERT INTO AnnouncementLinks
(ApplicationId, PrimarySource, SecondarySource, SecondaryReference, SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath)
VALUES
(@applicationId, 'Company website', 'LinkedIn', NULL, @secondaryUrl, @partnerName, @partnerUrl, @partnerKey, 'EmployerListing', @status, @evidencePath);
'@ -Parameters $params | Out-Null
    }
}

function Link-PendingLinkedInEvidence {
    param([Parameter(Mandatory)][int]$ApplicationId, [Parameter(Mandatory)][string]$DavidsonUrl)
    $key = Get-NormalizedAnnouncementUrlKey $DavidsonUrl
    if (-not $key) { return 0 }
    $pending = @(Invoke-DbQuery -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = 'LinkedIn' AND Status = 'Pending';" -Parameters @{ key=$key })
    foreach ($item in $pending) {
        Invoke-DbQuery -Query "UPDATE AnnouncementLinks SET ApplicationId = @appId, Status = 'Linked', UpdatedAt = CURRENT_TIMESTAMP WHERE Id = @id;" -Parameters @{ appId=$ApplicationId; id=$item.Id } | Out-Null
    }
    return $pending.Count
}

function Find-HelloworkApplicationByPartnerUrl {
    param([Parameter(Mandatory)][string]$PartnerUrl)
    $targetKey = Get-NormalizedAnnouncementUrlKey $PartnerUrl
    if (-not $targetKey) { return $null }
    $rows = @(Invoke-DbQuery -Query "SELECT Id, HtmlFilePath FROM Applications WHERE Source = 'Hellowork' AND HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '' ORDER BY Id DESC;")
    foreach ($row in $rows) {
        $path = [string]$row.HtmlFilePath
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $html = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $meta = Get-SingleFileMetadata -Html $html
            $pageUrl = [string]$meta.Url
            if (-not $pageUrl) { $pageUrl = Get-CanonicalUrlFromHtml $html }
            if ((Get-NormalizedAnnouncementUrlKey $pageUrl) -eq $targetKey) { return $row }
        } catch { }
    }
    return $null
}

function Save-FranceTravailPartnerEvidence {
    param(
        [Parameter(Mandatory)][object]$Evidence,
        [Parameter(Mandatory)][AllowEmptyString()][string]$FranceTravailUrl,
        [Parameter(Mandatory)][string]$ArchivedHtmlPath,
        [AllowNull()][object]$Application
    )
    $partnerKey = Get-NormalizedAnnouncementUrlKey ([string]$Evidence.PartnerUrl)
    if (-not $partnerKey) { throw 'The France Travail page contains a partner link, but its URL could not be normalized safely.' }
    $existing = @(Invoke-DbQuery -Query 'SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND SecondarySource = @source;' -Parameters @{ key=$partnerKey; source='France Travail' })
    $applicationId = [DBNull]::Value
    $status = 'Pending'
    if ($Application) { $applicationId = [int]$Application.Id; $status = 'Linked' }
    $params = @{
        applicationId = $applicationId
        reference = [string]$Evidence.FranceTravailReference
        secondaryUrl = $FranceTravailUrl
        partnerName = [string]$Evidence.PartnerName
        partnerUrl = [string]$Evidence.PartnerUrl
        partnerKey = $partnerKey
        status = $status
        evidencePath = $ArchivedHtmlPath
    }
    if ($existing.Count -gt 0) {
        $params.id = [int]$existing[0].Id
        Invoke-DbQuery -Query @'
UPDATE AnnouncementLinks
SET ApplicationId = COALESCE(@applicationId, ApplicationId),
    SecondaryReference = @reference,
    SecondaryUrl = @secondaryUrl,
    PartnerName = @partnerName,
    PartnerUrl = @partnerUrl,
    Status = CASE WHEN @status = 'Linked' THEN 'Linked' ELSE Status END,
    EvidenceHtmlPath = @evidencePath,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $params | Out-Null
    } else {
        Invoke-DbQuery -Query @'
INSERT INTO AnnouncementLinks
(ApplicationId, PrimarySource, SecondarySource, SecondaryReference, SecondaryUrl, PartnerName, PartnerUrl, PartnerUrlKey, RelationshipType, Status, EvidenceHtmlPath)
VALUES
(@applicationId, 'Hellowork', 'France Travail', @reference, @secondaryUrl, @partnerName, @partnerUrl, @partnerKey, 'PartnerRedirect', @status, @evidencePath);
'@ -Parameters $params | Out-Null
    }
}

function Link-PendingFranceTravailEvidence {
    param([Parameter(Mandatory)][int]$ApplicationId, [Parameter(Mandatory)][string]$HelloworkUrl)
    $key = Get-NormalizedAnnouncementUrlKey $HelloworkUrl
    if (-not $key) { return 0 }
    $pending = @(Invoke-DbQuery -Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey = @key AND Status = 'Pending';" -Parameters @{ key=$key })
    foreach ($item in $pending) {
        Invoke-DbQuery -Query "UPDATE AnnouncementLinks SET ApplicationId = @appId, Status = 'Linked', UpdatedAt = CURRENT_TIMESTAMP WHERE Id = @id;" -Parameters @{ appId=$ApplicationId; id=$item.Id } | Out-Null
    }
    return $pending.Count
}

function Get-SourceFromUrl {
    param([string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }

    try {
        # REEL uses the shared Intervieweb ATS host.
        # Preserve its existing special handling.
        if ($Url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
            return 'Company website'
        }

        # Extract and normalize the hostname.
        $hostName = ([uri]$Url).Host.TrimEnd('.').ToLowerInvariant()

        if ([string]::IsNullOrWhiteSpace($hostName)) {
            return ''
        }

        # Retrieve active source/domain associations from the central registry.
        $domainRows = @(
            Invoke-DbQuery -Query @"
SELECT
    sd.Domain,
    s.Name
FROM SourceDomains sd
INNER JOIN Sources s
    ON s.Id = sd.SourceId
WHERE
    sd.IsActive = 1
    AND s.IsActive = 1
ORDER BY LENGTH(sd.Domain) DESC;
"@
        )

        # Match the exact domain or one of its subdomains.
        # Longest domains are checked first to avoid ambiguous matches.
        foreach ($domainRow in $domainRows) {
            $domain = ([string]$domainRow.Domain).Trim().TrimEnd('.').ToLowerInvariant()

            if ([string]::IsNullOrWhiteSpace($domain)) { continue }

            if (
                $hostName -eq $domain -or
                $hostName.EndsWith(
                    '.' + $domain,
                    [System.StringComparison]::OrdinalIgnoreCase
                )
            ) {
                return [string]$domainRow.Name
            }
        }

        # An unlisted domain is treated as a direct employer/company website.
        return 'Company website'

    } catch {
        return ''
    }
}

function Get-ArchiveSourceFolderName {
    param([AllowNull()][string]$Source)

    if ([string]::IsNullOrWhiteSpace($Source)) {
        return 'source_inconnue'
    }

    $value = $Source.Trim().ToLowerInvariant()
    $lookupName = $Source.Trim()

    # Preserve compatibility with historical source names and aliases.
    $sourceAliases = @{
        'france travail' = 'France Travail'
        'francetravail' = 'France Travail'
        'pôle emploi' = 'France Travail'
        'pole emploi' = 'France Travail'
        'pole-emploi' = 'France Travail'
        'wttj' = 'Welcome to the Jungle'
        'michaelpage' = 'Michael Page'
    }

    if ($sourceAliases.ContainsKey($value)) {
        $lookupName = $sourceAliases[$value]
    }

    # Retrieve the archive folder from the central SQLite registry.
    try {
        $sourceRecord = Invoke-DbQuery -Query @"
SELECT FolderName
FROM Sources
WHERE Name = @Name COLLATE NOCASE
LIMIT 1;
"@ -Parameters @{
            Name = $lookupName
        }

        if (
            $sourceRecord -and
            -not [string]::IsNullOrWhiteSpace([string]$sourceRecord.FolderName)
        ) {
            return [string]$sourceRecord.FolderName
        }
    } catch {
        # Continue with the legacy normalization fallback.
    }

    # For an unknown or manually entered source,
    # create a safe and readable folder name.
    $normalized = $Source.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()

    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)

        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) {
            continue
        }

        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif (
            $builder.Length -gt 0 -and
            $builder[$builder.Length - 1] -ne '_'
        ) {
            [void]$builder.Append('_')
        }
    }

    $folder = $builder.ToString().Trim('_')

    if ([string]::IsNullOrWhiteSpace($folder)) {
        return 'source_inconnue'
    }

    return $folder
}

function Get-ArchivedPostingPath {
    param(
        [Parameter(Mandatory)][string]$Source,
        [AllowNull()][string]$Company,
        [Parameter(Mandatory)][string]$FileName
    )

    $sourceFolder = Get-ArchiveSourceFolderName -Source $Source
    $companyFolder = Get-ArchiveCompanyFolderName -Company $Company

    $directory = Join-Path $script:SavedPostingsPath $sourceFolder
    $directory = Join-Path $directory $companyFolder

    New-Item -ItemType Directory -Path $directory -Force | Out-Null

    return (Join-Path $directory $FileName)
}

function Get-ArchiveCompanyFolderName {
    param([AllowNull()][string]$Company)

    if ([string]::IsNullOrWhiteSpace($Company)) {
        return 'entreprise_inconnue'
    }

    $normalized = $Company.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()

    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)

        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) {
            continue
        }

        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne '_') {
            [void]$builder.Append('_')
        }
    }

    $folder = $builder.ToString().Trim('_')

    if ([string]::IsNullOrWhiteSpace($folder)) {
        return 'entreprise_inconnue'
    }

    if ($folder.Length -gt 80) {
        $folder = $folder.Substring(0, 80).TrimEnd('_')
    }

    if ($folder -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])$') {
        $folder += '_'
    }

    return $folder
}

function Get-SourceFromHtml {
    param([string]$Html, [string]$FallbackUrl = '')

    # REEL publishes its own career pages through a company-specific Intervieweb path.
    if ($FallbackUrl -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        return 'Company website'
    }

    # CSOD is the ATS platform; the actual career-site publisher is Agrial.
    if ($FallbackUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?agrial\.csod\.com(?:/|$)') {
        return 'Agrial'
    }

    # First trust the page's declared publisher name.
    # The canonical URL can point to the employer's own site and must not override the job-board source.
    $siteName = Get-MetaContent $Html '<meta\b[^>]*(?:property|name)=["'']og:site_name["''][^>]*content=["''](.*?)["'']'

    if (-not $siteName) {
        $siteName = Get-MetaContent $Html '<meta\b[^>]*content=["''](.*?)["''][^>]*(?:property|name)=["'']og:site_name["'']'
    }

    if ($siteName) {
        $siteName = $siteName.Trim()

        if ($siteName -match '(?i)^Michael\s*Page(?:\s+France)?$') {
            return 'Michael Page'
        }

        return $siteName
    }

    # Retrieve active source/domain associations from the central SQLite registry.
    try {
        $domainRows = @(
            Invoke-DbQuery -Query @"
SELECT
    sd.Domain,
    s.Name
FROM SourceDomains sd
INNER JOIN Sources s
    ON s.Id = sd.SourceId
WHERE
    sd.IsActive = 1
    AND s.IsActive = 1
ORDER BY LENGTH(sd.Domain) DESC;
"@
        )

        # Search registered domains in the saved HTML.
        # Longest domains are checked first to avoid ambiguous matches.
        foreach ($domainRow in $domainRows) {
            $domain = ([string]$domainRow.Domain).Trim().TrimEnd('.').ToLowerInvariant()

            if ([string]::IsNullOrWhiteSpace($domain)) {
                continue
            }

            # Preserve the former, more restrictive Département de Saône-et-Loire rule.
            if ($domain -eq 'saoneetloire.fr') {
                $pattern = '(?i)(?<![a-z0-9.-])emploi\.saoneetloire\.fr(?![a-z0-9.-])'
            } else {
                $escapedDomain = [regex]::Escape($domain)
                $pattern = '(?i)(?<![a-z0-9.-])(?:[a-z0-9-]+\.)*' + $escapedDomain + '(?![a-z0-9.-])'
            }

            if ([regex]::IsMatch($Html, $pattern)) {
                return [string]$domainRow.Name
            }
        }

    } catch {
        # If the registry cannot be queried, continue with the existing fallbacks.
    }

    # Preserve the Indeed-specific marker.
    if ($Html -match '(?i)data-testid=["'']company-info-metadata["'']') {
        return 'Indeed'
    }

    # Use the fallback URL when no source was identified in the HTML.
    if (-not [string]::IsNullOrWhiteSpace($FallbackUrl)) {
        return Get-SourceFromUrl $FallbackUrl
    }

    return ''
}

function Get-SiteSpecificFieldsFromHtml {
    param([string]$Html, [string]$Source)
    $fields = [ordered]@{ Company=''; Location='' }

    # Indeed: company and location are grouped in the company-info-metadata block.
    $marker = [regex]::Match($Html, '(?is)<div\b(?=[^>]*data-testid=["'']company-info-metadata["''])[^>]*>')
    if ($marker.Success) {
        $tail = $Html.Substring($marker.Index, [Math]::Min($Html.Length - $marker.Index, 12000))
        $companyMatch = [regex]::Match($tail, '(?is)<a\b[^>]*>(?<value>.*?)</a>')
        if ($companyMatch.Success) {
            $value = [regex]::Replace($companyMatch.Groups['value'].Value, '(?is)<(script|style)\b.*?</\1>', ' ')
            $value = [regex]::Replace($value, '(?is)<[^>]+>', ' ')
            $fields.Company = [regex]::Replace([System.Net.WebUtility]::HtmlDecode($value), '\s+', ' ').Trim()
            # Indeed places the actual location in a separate LTR text element.
            # Do not take the first div after the company link: that contains the
            # rating separator and rating value, not the job location.
            $locationMatch = [regex]::Match(
                $tail,
                '(?is)<div\b(?=[^>]*\bdir=["'']ltr["''])[^>]*>\s*(?<value>[^<]*?\(\d{2,3}\))\s*</div>'
            )
            if ($locationMatch.Success) {
                $fields.Location = [regex]::Replace(
                    [System.Net.WebUtility]::HtmlDecode($locationMatch.Groups['value'].Value),
                    '\s+', ' '
                ).Trim()
            }
        }
    }
    return [pscustomobject]$fields
}

function Get-FieldFromSiteRules {
    param(
        [string]$Html,
        [string]$Url,
        [string]$FieldName
    )
    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Url)) { return '' }

    try {
        $hostName = ([uri]$Url).Host.ToLowerInvariant()
        if ($hostName.StartsWith('www.')) { $hostName = $hostName.Substring(4) }
    } catch { return '' }

    $rules = @(Invoke-DbQuery -Query @'
SELECT SelectorType, Selector
FROM SiteExtractionRules
WHERE IsActive = 1
  AND FieldName = @field
  AND (@host = Domain OR @host LIKE '%.' || Domain)
ORDER BY length(Domain) DESC, Priority ASC;
'@ -Parameters @{ field = $FieldName; host = $hostName })

    foreach ($rule in $rules) {
        if ($rule.SelectorType -ne 'Regex') { continue }
        try {
            $match = [regex]::Match($Html, [string]$rule.Selector)
            if (-not $match.Success) { continue }
            $value = if ($match.Groups['value'].Success) { $match.Groups['value'].Value } else { $match.Groups[1].Value }
            $value = [regex]::Replace($value, '(?is)<(script|style)\b.*?</\1>', ' ')
            $value = [regex]::Replace($value, '(?is)<[^>]+>', ' ')
            $value = [System.Net.WebUtility]::HtmlDecode($value)
            $value = [regex]::Replace($value, '\s+', ' ').Trim()
            if ($value) { return $value }
        } catch {
            # A malformed site rule is ignored so that the generic fallback can run.
        }
    }
    return ''
}

function Get-MetaByName {
    param([string]$Html, [Parameter(Mandatory)][string]$Name)

    $escapedName = [regex]::Escape($Name)
    $metaTags = [regex]::Matches($Html, '<meta\b[^>]*>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($metaTag in $metaTags) {
        $tag = $metaTag.Value
        $nameMatch = [regex]::Match($tag, '(?i)\bname\s*=\s*["''](?<value>[^"'']+)["'']')
        if (-not $nameMatch.Success -or $nameMatch.Groups['value'].Value -ine $Name) { continue }
        $contentMatch = [regex]::Match($tag, '(?i)\bcontent\s*=\s*["''](?<value>[^"'']*)["'']')
        if ($contentMatch.Success) {
            return [System.Net.WebUtility]::HtmlDecode($contentMatch.Groups['value'].Value.Trim())
        }
    }
    return ''
}

function Get-DataCyText {
    param([string]$Html, [Parameter(Mandatory)][string]$Name)

    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-cy\s*=\s*["'']?' + $escapedName + '(?:["'']|(?=\s|>)))[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }

    $value = [regex]::Replace($match.Groups['value'].Value, '<[^>]+>', ' ')
    $value = [System.Net.WebUtility]::HtmlDecode($value)
    return [regex]::Replace($value, '\s+', ' ').Trim()
}

function Get-DataTagText {
    param([string]$Html, [Parameter(Mandatory)][string]$Name)

    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-tag\s*=\s*["'']' + $escapedName + '["''])[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }

    $value = [regex]::Replace($match.Groups['value'].Value, '<[^>]+>', ' ')
    $value = [System.Net.WebUtility]::HtmlDecode($value)
    return [regex]::Replace($value, '\s+', ' ').Trim()
}

function Get-FranceTravailRelativePublicationDate {
    param([string]$Html)

    $description = Get-MetaByName -Html $Html -Name 'description'
    if (-not $description) { return '' }

    # Only use the page-level description metadata, not visible similar-job cards.
    $match = [regex]::Match($description, '(?i)offre\s+publiée\s+(?<relative>aujourd.hui|hier|il\s+y\s+a\s+\d+\s+(?:minute|heure|jour|semaine|mois|an)s?)')
    if (-not $match.Success) { return '' }

    $relative = $match.Groups['relative'].Value
    $captureText = Get-MetaByName -Html $Html -Name 'jat-captured-at'
    $captureDate = [datetime]::Now
    if ($captureText) {
        try { $captureDate = ([datetimeoffset]::Parse($captureText)).LocalDateTime }
        catch { $captureDate = [datetime]::Now }
    }

    if ($relative -match '(?i)^aujourd.hui$') { return $captureDate.ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)^hier$') { return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd') }
    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute$'  { $date = $captureDate.AddMinutes(-$count); break }
            '^heure$'   { $date = $captureDate.AddHours(-$count); break }
            '^jour$'    { $date = $captureDate.AddDays(-$count); break }
            '^semaine$' { $date = $captureDate.AddDays(-7 * $count); break }
            '^mois$'    { $date = $captureDate.AddMonths(-$count); break }
            '^an$'      { $date = $captureDate.AddYears(-$count); break }
        }
        return $date.ToString('yyyy-MM-dd')
    }
    return ''
}

function Get-MetaContent {
    param([string]$Html, [string]$Pattern)
    $m = [regex]::Match($Html, $Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($m.Success) { return [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value.Trim()) }
    return ''
}

function Get-CanonicalUrlFromHtml {
    param([string]$Html)

    $url = Get-MetaContent $Html '<meta\b[^>]*(?:property|name)=["'']og:url["''][^>]*content=["''](.*?)["'']'
    if (-not $url) {
        $url = Get-MetaContent $Html '<meta\b[^>]*content=["''](.*?)["''][^>]*(?:property|name)=["'']og:url["'']'
    }
    if (-not $url) {
        $url = Get-MetaContent $Html '<link\b[^>]*rel=["'']canonical["''][^>]*href=["''](.*?)["'']'
    }
    if (-not $url) {
        $url = Get-MetaContent $Html '<link\b[^>]*href=["''](.*?)["''][^>]*rel=["'']canonical["'']'
    }
    if ($url) {
        try {
            $parsed = [uri]$url
            if ($parsed.IsAbsoluteUri -and $parsed.Scheme -in @('http','https')) { return $parsed.AbsoluteUri }
        } catch { }
    }
    return ''
}

function Repair-Mojibake {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    # Use Unicode code points so the script source itself stays ASCII-safe.
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A9), [string][char]0x00E9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A8), [string][char]0x00E8)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AA), [string][char]0x00EA)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AB), [string][char]0x00EB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A0), [string][char]0x00E0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A2), [string][char]0x00E2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AE), [string][char]0x00EE)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AF), [string][char]0x00EF)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B4), [string][char]0x00F4)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B6), [string][char]0x00F6)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B9), [string][char]0x00F9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BB), [string][char]0x00FB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BC), [string][char]0x00FC)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A7), [string][char]0x00E7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2030), [string][char]0x00C9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x20AC), [string][char]0x00C0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2021), [string][char]0x00C7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201A), [string][char]0x00C2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201D), [string][char]0x00D4)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x2122), [string][char]0x2019)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x0153), [string][char]0x201C)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x009D), [string][char]0x201D)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201C), [string][char]0x2013)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201D), [string][char]0x2014)
    return $Text
}

function Get-CommonAdFieldsFromHtml {
    param(
        [string]$Html,
        [string]$Url = '',
        [string]$Source = ''
    )

    $htmlText = Repair-Mojibake $Html
    $fields = [ordered]@{ Company=''; JobTitle=''; Location=''; Reference=''; PublishedDate=''; Source=$Source }

    $title = Get-MetaContent $htmlText '<title\b[^>]*>(.*?)</title>'
    if (-not $title) { $title = Get-MetaContent $htmlText '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']' }
    if (-not $title) { $title = Get-MetaContent $htmlText '<meta\b[^>]*name=["'']twitter:title["''][^>]*content=["''](.*?)["'']' }
    $title = [System.Net.WebUtility]::HtmlDecode((Repair-Mojibake $title)).Trim()

    # PublishedDate: use only an explicit publication metadata field; never the SingleFile capture date.
    $published = Get-MetaContent $htmlText '<meta\b[^>]*property=["'']article:published_time["''][^>]*content=["''](.*?)["'']'
    if (-not $published) { $published = Get-MetaContent $htmlText '<meta\b[^>]*name=["'']datePublished["''][^>]*content=["''](.*?)["'']' }
    if ($published) {
        try { $fields.PublishedDate = ([datetimeoffset]::Parse($published)).ToString('yyyy-MM-dd') }
        catch { if ($published -match '^\d{4}-\d{2}-\d{2}') { $fields.PublishedDate = $matches[0] } }
    }

    switch -Regex ($Source) {
        '^Company website$' {
            # REEL's official careers pages are hosted on Intervieweb's shared ATS.
            # The /reel/jobs/ path is the company-specific signal; Intervieweb itself
            # must never be stored as the recruiting company or source.
            if ($Url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
                $fields.Company = 'REEL'
                $reelTitle = Get-MetaContent $htmlText '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']'
                if (-not $reelTitle) { $reelTitle = $title }
                $reelTitle = [System.Net.WebUtility]::HtmlDecode([string]$reelTitle).Trim()
                $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
                $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
                if ($reelTitle) { $fields.JobTitle = $reelTitle.Trim() }
                # Do not derive a reference from the ATS URL suffix (146547 is an
                # internal Intervieweb identifier, not a confirmed employer reference).
                $fields.Reference = ''
            }
			# Bouygues Telecom careers pages use SuccessFactors.
            if ($Url -match '(?i)^https?://careers\.bouyguestelecom\.fr/') {
                $fields.Company = 'Bouygues Telecom'

                # Extract the location from the job location element.
                $locationMatch = [regex]::Match(
                    $htmlText,
                    '(?is)<p\b(?=[^>]*\bid=["'']job-location["''])[^>]*>(?<value>.*?)</p>'
                )

                if ($locationMatch.Success) {
                    $locationText = [regex]::Replace(
                        $locationMatch.Groups['value'].Value,
                        '<[^>]+>',
                        ' '
                    )

                    $locationText = [System.Net.WebUtility]::HtmlDecode($locationText)
                    $locationText = [regex]::Replace($locationText, '\s+', ' ').Trim()
                    $locationParts = @($locationText -split '\s*,\s*')

                    if ($locationParts.Count -ge 4 -and $locationParts[3] -match '^\d{5}$') {
                        $culture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')
                        $city = $culture.TextInfo.ToTitleCase($locationParts[1].ToLower($culture))
                        $fields.Location = "$city, $($locationParts[3]), France"
                    }
                }

                # Extract the publication date from Schema.org datePosted.
                $dateMatch = [regex]::Match(
                    $htmlText,
                    '(?is)<meta\b(?=[^>]*\bitemprop=["'']datePosted["''])(?=[^>]*\bcontent=["''](?<value>[^"'']+)["''])[^>]*>'
                )

                if ($dateMatch.Success) {
                    $parsedDate = [datetime]::MinValue

                    $dateText = $dateMatch.Groups['value'].Value -replace '\s+', ' '

					$inv = [System.Globalization.CultureInfo]::InvariantCulture

					try {
						$utc = [datetime]::ParseExact(
							$dateText,
							'ddd MMM dd HH:mm:ss ''UTC'' yyyy',
							$inv,
							[System.Globalization.DateTimeStyles]::AssumeUniversal -bor
							[System.Globalization.DateTimeStyles]::AdjustToUniversal
						)

						$fields.PublishedDate = $utc.ToString('yyyy-MM-dd')
					}
					catch {
						# Keep PublishedDate empty if the source date cannot be parsed.
					}
                }
            }
        }
        '^LinkedIn$' {
            $canonical = Get-CanonicalUrlFromHtml -Html $htmlText
            if ($Url -match '(?i)/jobs/view/(?<id>\d+)') { $fields.Reference = $matches.id }
            elseif ($canonical -match '(?i)/jobs/view/(?<id>\d+)') { $fields.Reference = $matches.id }
            if ($title -match '(?is)^(?<job>.+?)\s*\|\s*(?<company>[^|]+?)\s*\|\s*LinkedIn(?:\.com)?$') {
                $fields.JobTitle = $matches.job.Trim()
                $fields.Company = $matches.company.Trim()
            }
            if (-not $fields.Company) {
                $ariaCompany = [regex]::Match($htmlText, '(?is)aria-label=["''](?<value>[^"'']+)["'']')
                if ($ariaCompany.Success) {
                    $candidate = [System.Net.WebUtility]::HtmlDecode($ariaCompany.Groups['value'].Value).Trim()
                    if ($candidate -and $candidate -notmatch '(?i)LinkedIn|Postuler|Apply|^(Menu|Accueil|Home|Search|Recherche|Close|Fermer)$') { $fields.Company = $candidate }
                }
            }
        }
        '^Indeed$' {
            # Prefer the postal-code boundary: role suffixes such as F/H/X are part of the job title.
            if ($title -match '^(?<job>.+?)\s*-\s*(?<loc>\d{5}\s+.+?)\s+-\s+Indeed(?:\.com|\.fr)?$') {
                $fields.JobTitle=$matches.job.Trim().TrimEnd('-').Trim()
                $fields.Location=$matches.loc.Trim()
            }
            # Fallback for Indeed titles that do not contain a French five-digit postal code.
            elseif ($title -match '^(?<job>.+?)\s+-\s+(?<loc>.+?)\s+-\s+Indeed(?:\.com|\.fr)?$') {
                $fields.JobTitle=$matches.job.Trim(); $fields.Location=$matches.loc.Trim()
            }

            # Prefer the structured Indeed company/location block over any
            # location text inferred from the page title.
            $indeedFields = Get-SiteSpecificFieldsFromHtml -Html $htmlText -Source 'Indeed'
            if ($indeedFields.Company) { $fields.Company = $indeedFields.Company }
            if ($indeedFields.Location) { $fields.Location = $indeedFields.Location }
        }
        '^France Travail$' {
            # France Travail's data-cy fields are present in the captured declarative
            # Shadow DOM templates and are more reliable than parsing the page title.
            $ftCompany = Get-DataCyText -Html $htmlText -Name 'nom-etablissement'
            $ftJobTitle = Get-DataCyText -Html $htmlText -Name 'intituleOffre'
            $ftLocation = Get-DataCyText -Html $htmlText -Name 'lieuTravail_entete'
            $ftReference = Get-DataCyText -Html $htmlText -Name 'numeroOffre'
            if ($ftCompany) { $fields.Company = $ftCompany }
            if ($ftJobTitle) { $fields.JobTitle = $ftJobTitle }
            if ($ftLocation) { $fields.Location = $ftLocation }
            if ($ftReference) {
                $fields.Reference = $ftReference -replace '^Offre\s+n[°º]\s*', ''
            }

            # Page-level meta description contains the current offer's relative publication date.
            $relativePublishedDate = Get-FranceTravailRelativePublicationDate -Html $htmlText
            if ($relativePublishedDate) { $fields.PublishedDate = $relativePublishedDate }

            # France Travail page titles can contain mixed alphanumeric references (e.g. 215XJMC).
            # Parse from the right so hyphens inside a job title or city do not break extraction.
            $ftTitle = $title -replace '\s*\|\s*France Travail(?:\.fr)?\s*$', ''
            $ftTitle = $ftTitle -replace '^Offre d''emploi\s+', ''
            if ($ftTitle -match '^(?<job>.+?)\s+-\s*(?<dept>\d{2,3})\s*-\s*(?<city>.+?)\s*-\s*(?<ref>(?=[A-Z0-9]*[A-Z])[A-Z0-9]{5,}|\d{5,})$') {
                if (-not $fields.JobTitle) { $fields.JobTitle = $matches.job.Trim() }
                if (-not $fields.Location) { $fields.Location = "$($matches.city.Trim()) ($($matches.dept))" }
                if (-not $fields.Reference) { $fields.Reference = $matches.ref.Trim() }
            }

            # Employer markup has changed over time; accept any element boundary rather than h5 only.
            $companyPatterns = @(
                '(?is)data-cy\s*=\s*["'']nom-etablissement["''][^>]*>(?<value>.*?)</[^>]+>',
                '(?is)data-testid\s*=\s*["'']company-name["''][^>]*>(?<value>.*?)</[^>]+>',
                '(?is)itemprop\s*=\s*["'']hiringOrganization["''][^>]*>(?<value>.*?)</[^>]+>'
            )
            foreach ($companyPattern in $companyPatterns) {
                $cm = [regex]::Match($htmlText, $companyPattern)
                if ($cm.Success) {
                    $v = [regex]::Replace($cm.Groups['value'].Value, '<[^>]+>', ' ')
                    $v = [regex]::Replace([System.Net.WebUtility]::HtmlDecode($v), '\s+', ' ').Trim()
                    if ($v) { if (-not $fields.Company) { $fields.Company = $v }; break }
                }
            }

            # France Travail sometimes exposes the publication date only in visible text.
            if (-not $fields.PublishedDate) {
                $dateMatch = [regex]::Match($htmlText, '(?is)(?:Publiée|Publié|Date de publication)\s*(?:le)?\s*[:\-]?\s*(?<date>\d{1,2}/\d{1,2}/\d{4})')
                if ($dateMatch.Success) {
                    $parsedPublicationDate = [datetime]::MinValue
                    if ([datetime]::TryParseExact($dateMatch.Groups['date'].Value, @('dd/MM/yyyy','d/M/yyyy'), [Globalization.CultureInfo]::GetCultureInfo('fr-FR'), [Globalization.DateTimeStyles]::None, [ref]$parsedPublicationDate)) {
                        $fields.PublishedDate = $parsedPublicationDate.ToString('yyyy-MM-dd')
                    }
                }
            }
        }
        '^Hellowork$' {
            # Hellowork page title contains the job, location and employer, but
            # city names such as "Lyon 1er" make a simple regex split ambiguous.
            # Prefer the final job name in the JSON-LD BreadcrumbList when present.
            $breadcrumbJob = ''
            $jsonLdPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'
            foreach ($scriptTag in [regex]::Matches($htmlText, $jsonLdPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)) {
                try {
                    $node = ConvertFrom-Json -InputObject ([System.Net.WebUtility]::HtmlDecode($scriptTag.Groups['json'].Value)) -AsHashtable -ErrorAction Stop
                    foreach ($candidate in @($node)) {
                        if ($candidate -is [System.Collections.IDictionary] -and [string]$candidate['@type'] -eq 'BreadcrumbList') {
                            $items = @($candidate['itemListElement'])
                            if ($items.Count -gt 0) {
                                $lastItem = $items[-1]
                                if ($lastItem -is [System.Collections.IDictionary] -and $lastItem['name']) {
                                    $breadcrumbJob = [string]$lastItem['name']
                                }
                            }
                        }
                    }
                } catch { }
            }

            $titleParts = [regex]::Match($title, '^Offre\s+Emploi\s+(?:(?:CDI|CDD|CDI/\s*CDD|Intérim|Stage|Alternance)\s+)?(?<middle>.+?)\s+\((?<dept>\d{2,3})\)\s+-\s+Recrutement par\s+(?<company>.+?)\s*\|\s*Hellowork$')
            if ($titleParts.Success) {
                $middle = $titleParts.Groups['middle'].Value.Trim()
                $fields.Company = $titleParts.Groups['company'].Value.Trim()
                $fields.Location = "($($titleParts.Groups['dept'].Value))"

                if ($breadcrumbJob) {
                    $jobName = $breadcrumbJob -replace '\s+(?:H/F|F/H|H/F/X|F/H/X)$', ''
                    if ($middle.StartsWith($jobName, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $fields.JobTitle = $jobName
                        $city = $middle.Substring($jobName.Length).Trim()
                        if ($city) { $fields.Location = "$city ($($titleParts.Groups['dept'].Value))" }
                    }
                }

                # Fallback for pages without a useful BreadcrumbList.
                if (-not $fields.JobTitle -and $middle -match '^(?<job>.+?)\s+(?<loc>.+)$') {
                    $fields.JobTitle = $matches.job.Trim()
                    $fields.Location = "$($matches.loc.Trim()) ($($titleParts.Groups['dept'].Value))"
                }
            }

            $pub=[regex]::Match($htmlText,'(?is)Publiée\s+le\s+(?<date>\d{2}/\d{2}/\d{4})\s*-\s*Réf\s*:\s*(?<ref>[A-Z0-9]+)')
            if ($pub.Success) { $fields.PublishedDate=$pub.Groups['date'].Value; $fields.Reference=$pub.Groups['ref'].Value }
        }
        '^Agrial$' {
            # Agrial's CSOD career site exposes stable data-tag attributes for the
            # title, location, requisition ID and publication date.
            $agrialTitle = Get-DataTagText -Html $htmlText -Name 'ReqTitle'
            if ($agrialTitle) { $fields.JobTitle = $agrialTitle }

            $agrialLocation = Get-DataTagText -Html $htmlText -Name 'displayLocationMessage'
            if ($agrialLocation -match '^(?<city>.+?),\s*(?<dept>\d{2,3})(?:,|$)') {
                $city = $matches.city.Trim().ToLowerInvariant()
                $city = (Get-Culture).TextInfo.ToTitleCase($city)
                $fields.Location = "$city ($($matches.dept))"
            } elseif ($agrialLocation) {
                $fields.Location = $agrialLocation
            }

            $agrialReference = Get-DataTagText -Html $htmlText -Name 'ReqId'
            if ($agrialReference) { $fields.Reference = $agrialReference }

            # The postingDates element contains a nested span. Get-DataTagText can
            # stop at that inner closing tag, so read the complete aria-label from
            # the opening element first, then fall back to its visible text.
            $agrialDate = ''
            $postingDateTag = [regex]::Match(
                $htmlText,
                '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-tag\s*=\s*["'']postingDates["''])[^>]*>'
            )
            if ($postingDateTag.Success) {
                $ariaLabel = [regex]::Match($postingDateTag.Value, '(?i)\baria-label\s*=\s*["''](?<value>[^"'']*)["'']')
                if ($ariaLabel.Success) { $agrialDate = [System.Net.WebUtility]::HtmlDecode($ariaLabel.Groups['value'].Value) }
            }
            if (-not $agrialDate) { $agrialDate = Get-DataTagText -Html $htmlText -Name 'postingDates' }

            $dateMatch = [regex]::Match(
                $agrialDate,
                '(?i)(?<date>\d{1,2}/\d{1,2}/\d{4}|\d{1,2}\s+[\p{L}.]+\s+\d{4})'
            )
            if ($dateMatch.Success) {
                $dateText = $dateMatch.Groups['date'].Value.Trim()
                $parsedDate = [datetime]::MinValue
                $cultures = @(
                    [Globalization.CultureInfo]::GetCultureInfo('fr-FR'),
                    [Globalization.CultureInfo]::GetCultureInfo('en-US'),
                    [Globalization.CultureInfo]::InvariantCulture
                )
                foreach ($culture in $cultures) {
                    if ([datetime]::TryParse($dateText, $culture, [Globalization.DateTimeStyles]::None, [ref]$parsedDate)) { break }
                }
                if ($parsedDate -ne [datetime]::MinValue) {
                    $fields.PublishedDate = $parsedDate.ToString('yyyy-MM-dd')
                }
            }

            # Agrial is the group, but the recruiting entity is stated separately
            # in the advert. Never substitute the ATS/platform name as Company.
            $plainAd = [regex]::Replace($htmlText, '(?is)<(script|style)\b.*?</\1>', ' ')
            $plainAd = [regex]::Replace($plainAd, '(?is)<[^>]+>', ' ')
            $plainAd = [System.Net.WebUtility]::HtmlDecode($plainAd)
            $plainAd = [regex]::Replace($plainAd, '\s+', ' ').Trim()
            if ($plainAd -match '(?i)La Maison des Charcutiers' -and $plainAd -match '(?i)Entité\s*:\s*LMDC') {
                $fields.Company = 'La Maison des Charcutiers (LMDC)'
            }
        }
        '^Cadremploi$' {
            if ($title -match '^Offre\s+emploi\s+(?<job>.+?)(?:\s+en\s+(?:CDI|CDD|Intérim|Stage|Alternance))?\s*;\s*(?<loc>.+?)\s*-\s*Cadremploi$') { $fields.JobTitle=$matches.job.Trim(); $fields.Location=$matches.loc.Trim() }
        }
        '^Apec$' {
            if ($title -match "^(?<job>.+?)\s+(?<city>[\p{L}][\p{L}’'.-]*(?:-[\p{L}’'.-]+)*)\s*-\s*(?<dept>\d{2,3})\s*\|\s*Apec$") { $fields.JobTitle=$matches.job.Trim(); $fields.Location="$($matches.city.Trim()) ($($matches.dept))" }
        }
        '^Meteojob$' {
            if ($title -match '^Annonce\s+Emploi\s+(?:CDI|CDD|Intérim|Stage|Alternance)\s+(?<job>.+?)\s+(?<loc>[\p{L}][\p{L} .-]*?)\s+\((?<postal>\d{5})\)\s+-\s+(?<company>.+?)(?:\s+Recrute\s+en\s+(?:CDI|CDD))?\s*\|\s*Meteojob\.com$') {
                $fields.JobTitle=$matches.job.Trim(); $fields.Location="$($matches.loc.Trim()) ($($matches.postal))"; $fields.Company=$matches.company.Trim()
            }
        }
        '^LesJeudis$' {
            if ($title -match '^(?<job>.+?)\s+—\s+(?<company>.+?)\s*\|\s*LesJeudis$') { $fields.JobTitle=$matches.job.Trim(); $fields.Company=$matches.company.Trim() }
            $ogDesc=Get-MetaContent $htmlText '<meta\b[^>]*property=["'']og:description["''][^>]*content=["''](.*?)["'']'
            if ($ogDesc -match '^(?<job>.+?)\s+chez\s+(?<company>.+?)\s*[·•]\s*(?<loc>.+?)\s*[·•]') {
                if (-not $fields.JobTitle) { $fields.JobTitle=$matches.job.Trim() }
                if (-not $fields.Company) { $fields.Company=$matches.company.Trim() }
                $fields.Location=$matches.loc.Trim()
            }
        }
        '^Michael Page$' {
            # Michael Page is the publisher/recruitment firm, not automatically the hiring company.
            # Extract the role from page metadata/title; Company is populated only from a distinct employer.
            $candidateTitle = Get-MetaContent $htmlText '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']'
            if (-not $candidateTitle) { $candidateTitle = $title }
            $candidateTitle = [System.Net.WebUtility]::HtmlDecode([string]$candidateTitle).Trim()
            if ($candidateTitle) {
                $candidateTitle = $candidateTitle -replace '\s*[|–—-]\s*Michael Page(?: France)?\s*$', ''
                if ($candidateTitle) { $fields.JobTitle = $candidateTitle }
            }
            # Official reference is exposed in Michael Page URLs as /ref/JN-... .
            if ($Url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') { $fields.Reference = $matches.ref.ToUpperInvariant() }
        }
        '^Sanofi$|^Company website$' {
            if ($Url -match '(?i)^https?://(?:www\.)?davidson\.fr(?:/|$)') {
                # Davidson's official job pages identify the employer in the domain;
                # the page title appends the company name after an en dash.
                $fields.Company = 'Davidson'
                $candidateTitle = [System.Net.WebUtility]::HtmlDecode([string]$title).Trim()
                $candidateTitle = $candidateTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
                if ($candidateTitle) { $fields.JobTitle = $candidateTitle.Trim() }
            } elseif ($title -match '^Offre d''emploi pour le poste\s+(.+?)\s+chez\s+(.+?)$') {
                $fields.JobTitle=$matches[1].Trim(); $fields.Company=$matches[2].Trim()
            }
        }
        '^Welljob$' {
            if ($title) { $fields.JobTitle=$title }
            $loc=[regex]::Match($htmlText,'(?is)fa-map-marker-alt[^>]*></i>\s*(?<value>[^<]+)')
            if ($loc.Success -and $loc.Groups['value'].Value -match '(?<postal>\d{5})\s*,\s*(?<city>[^,]+)') {
                $city=$matches.city.Trim().ToLowerInvariant(); $city=(Get-Culture).TextInfo.ToTitleCase($city)
                $city=$city -replace '^St\s+', 'Saint-'
                $fields.Location="$city ($($matches.postal))"
            }
            $ref=[regex]::Match($htmlText,'(?is)Référence\s+de\s+l''annonce\s*:\s*<b[^>]*>(?<value>[^<]+)</b>')
            if ($ref.Success) { $fields.Reference=$ref.Groups['value'].Value.Trim() }
        }
    }

    # Common structured/metadata fallbacks for fields not identified by a site rule.
    if (-not $fields.JobTitle) { $fields.JobTitle=Get-MetaContent $htmlText '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']' }
    if (-not $fields.JobTitle) { $fields.JobTitle=$title }
    if (-not $fields.Location) {
        $locMeta=Get-MetaContent $htmlText '<meta\b[^>]*name=["'']geo\.placename["''][^>]*content=["''](.*?)["'']'
        if ($locMeta) { $fields.Location=$locMeta }
    }
    if (-not $fields.Reference) {
        $refMeta=Get-MetaContent $htmlText '<meta\b[^>]*(?:name|property)=["''](?:job:identifier|identifier)["''][^>]*content=["''](.*?)["'']'
        if ($refMeta) { $fields.Reference=$refMeta }
    }

    # Indeed's company block is more reliable than its title for employer name.
    if (-not $fields.Company -and $Source -eq 'Indeed') {
        $m=[regex]::Match($htmlText,'(?is)data-testid=["'']company-info-metadata["''][^>]*>.*?<a\b[^>]*>(?<value>.*?)</a>')
        if ($m.Success) { $v=[regex]::Replace($m.Groups['value'].Value,'<[^>]+>',' '); $fields.Company=[regex]::Replace([System.Net.WebUtility]::HtmlDecode($v),'\s+',' ').Trim() }
    }
    foreach ($name in @('Company','JobTitle','Location','Reference','PublishedDate')) {
        $fields[$name]=[System.Net.WebUtility]::HtmlDecode((Repair-Mojibake ([string]$fields[$name]))).Trim()
    }
    return [pscustomobject]$fields
}

function Get-JenesuispasuncvApiFields {
    param([string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }
    try {
        $uri = [uri]$Url
        if ($uri.Host -notmatch '(?i)(^|\.)jenesuispasuncv\.fr$') { return $null }
        $uuidMatch = [regex]::Match($uri.AbsolutePath, '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
        if (-not $uuidMatch.Success) { return $null }

        $apiUrl = 'https://api.jenesuispasuncv.fr/api/odas/public/recruitment/' + $uuidMatch.Value
        $apiResponse = Invoke-RestMethod -Uri $apiUrl -Method Get -TimeoutSec 15 -Headers @{
            'Accept' = 'application/json'
            'User-Agent' = 'JobApplicationTracker/0.4.32'
        }

        # Support both a direct JSON object and common API response envelopes.
        $data = $apiResponse
        if ($data -is [System.Collections.IDictionary]) {
            foreach ($wrapper in @('data','result','recruitment','offer')) {
                if ($data.Contains($wrapper) -and $data[$wrapper] -is [System.Collections.IDictionary]) {
                    $data = $data[$wrapper]
                    break
                }
            }
        }

        $getValue = {
            param($Object, [string[]]$Names)
            foreach ($name in $Names) {
                if ($Object -is [System.Collections.IDictionary] -and $Object.Contains($name) -and $null -ne $Object[$name] -and [string]$Object[$name] -ne '') {
                    return [string]$Object[$name]
                }
                $property = $Object.PSObject.Properties[$name]
                if ($property -and $null -ne $property.Value -and [string]$property.Value -ne '') {
                    return [string]$property.Value
                }
            }
            return ''
        }

        $company = & $getValue $data @('organizationName')
        $jobTitle = & $getValue $data @('jobTitle')
        $city = & $getValue $data @('city')
        $zipCode = & $getValue $data @('zipCode')
        $reference = & $getValue $data @('id','code')
        $publishedDate = & $getValue $data @('publicationDate')
        $location = ''
        if ($city -and $zipCode) { $location = "$city ($zipCode)" }
        elseif ($city) { $location = $city }
        elseif ($zipCode) { $location = $zipCode }

        if ($publishedDate) {
            try { $publishedDate = ([datetimeoffset]::Parse($publishedDate)).ToString('yyyy-MM-dd') }
            catch { if ($publishedDate -match '^\d{4}-\d{2}-\d{2}') { $publishedDate = $matches[0] } }
        }

        return [pscustomobject]@{
            Company = $company
            JobTitle = $jobTitle
            Location = $location
            Reference = $reference
            PublishedDate = $publishedDate
            Source = 'jenesuispasuncv'
        }
    } catch {
        # API enrichment is optional: retain HTML/JSON-LD extraction if the API is unavailable.
        return $null
    }
}

function Get-LinkedInSupplementalFields {
    param([string]$Html, [string]$Url = '')

    $result = [ordered]@{ ApplyUrl=''; LinkedInUrl=''; Republished=$false; Clic_postuler=$false; ExtractionWarning=''; PublishedDate=''; Location='' }
    if ($Url -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/') {
        try {
            $u = [uri]$Url
            if ($u.AbsolutePath -match '/jobs/view/\d+') {
                $result.LinkedInUrl = 'https://www.linkedin.com' + $u.AbsolutePath.TrimEnd('/') + '/'
            } else { $result.LinkedInUrl = $u.GetLeftPart([UriPartial]::Path) }
        } catch { }
    }

    # LinkedIn's post-Apply banner/dialog indicates a click, not a completed application.
    $result.Clic_postuler = [regex]::IsMatch($Html, '(?is)Clic\s+de\s+candidature|Avez-vous\s+termin[eé]\s+de\s+postuler')

    # Restrict publication-date parsing to the current job header's adjacent location/date spans.
    $headerDate = [regex]::Match($Html, '(?is)<span[^>]*>(?<location>[^<]+)</span><span[^>]*>\s*</span>\s*·\s*<span[^>]*>\s*</span><span[^>]*>(?<date>(?:(?:Re)?[Pp]ublication\s+)?il\s+y\s+a[^<]+)</span>')
    if ($headerDate.Success) {
        $result.Location = [System.Net.WebUtility]::HtmlDecode($headerDate.Groups['location'].Value).Trim()
        $relativeText = [System.Net.WebUtility]::HtmlDecode($headerDate.Groups['date'].Value).Trim()
        $result.Republished = ($relativeText -match '(?i)^Republication\s+')
        if ($relativeText -match '(?i)il\s+y\s+a\s+(?<n>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)s?') {
            $n = [int]$matches.n
            $unit = [string]$matches.unit
            $captureText = Get-MetaByName -Html $Html -Name 'jat-captured-at'
            $captureDate = Get-Date
            if ($captureText) { try { $captureDate = ([datetimeoffset]::Parse($captureText)).LocalDateTime } catch { } }
            switch -Regex ($unit.ToLowerInvariant()) {
                '^minute$'  { $d = $captureDate.AddMinutes(-$n); break }
                '^heure$'   { $d = $captureDate.AddHours(-$n); break }
                '^jour$'    { $d = $captureDate.AddDays(-$n); break }
                '^semaine$' { $d = $captureDate.AddDays(-7 * $n); break }
                '^mois$'    { $d = $captureDate.AddMonths(-$n); break }
                '^an$'      { $d = $captureDate.AddYears(-$n); break }
            }
            # A republication timestamp must never be stored as the original publication date.
            if (-not $result.Republished) { $result.PublishedDate = $d.ToString('yyyy-MM-dd') }
        }
    }

    # Reuse the same validated external-link extraction as the association engine.
    # This prevents LinkedIn static CDN resources from being mistaken for ApplyUrl.
    $externalEvidence = Get-LinkedInExternalPartnerEvidence -Html $Html -LinkedInUrl ([string]$result.LinkedInUrl)
    $result.ApplyUrl = [string]$externalEvidence.PartnerUrl

    if ($Html -match '(?i)Cette offre (?:d''emploi )?n''est plus disponible|job is no longer available|This job is no longer available') {
        $result.ExtractionWarning = 'Page LinkedIn expirée ou annonce indisponible.'
    }
    return [pscustomobject]$result
}

function Get-GestmaxFieldsFromHtml {
    param([string]$Html, [string]$Url = '')

    $out = [ordered]@{ Company=''; JobTitle=''; Location=''; Reference=''; PublishedDate='' }
    if ($Url -notmatch '(?i)emploi\.saoneetloire\.fr') { return [pscustomobject]$out }

    $titleMatch = [regex]::Match($Html, '(?is)<h1\b[^>]*>(?<v>.*?)</h1>')
    if ($titleMatch.Success) {
        $out.JobTitle = [regex]::Replace($titleMatch.Groups['v'].Value, '<[^>]+>', ' ')
        $out.JobTitle = [regex]::Replace([System.Net.WebUtility]::HtmlDecode($out.JobTitle), '\s+', ' ').Trim()
    }
    $refMatch = [regex]::Match($Html, '(?is)<p\b[^>]*class=["''][^"'']*entete-ref[^"'']*["''][^>]*>\s*REF\s*:\s*(?<v>[^<]+)')
    if ($refMatch.Success) { $out.Reference = $refMatch.Groups['v'].Value.Trim() }

    # Read the value belonging to the explicit administrative-residence label only.
    $locMatch = [regex]::Match($Html, '(?is)<[^>]*class=["''][^"'']*item-label-vac_ville[^"'']*["''][^>]*>.*?</[^>]+>\s*<[^>]*>(?<v>.*?)</[^>]+>')
    if ($locMatch.Success) {
        $value = [regex]::Replace($locMatch.Groups['v'].Value, '<[^>]+>', ' ')
        $value = [regex]::Replace([System.Net.WebUtility]::HtmlDecode($value), '\s+', ' ').Trim()
        $value = $value -replace '(?i)MACONNAIS', 'Mâconnais' -replace '(?i)TOURNUGEOIS', 'Tournugeois' -replace '(?i)CHALON', 'Chalon'
        $value = $value -replace '(?i)^SECTEUR', 'Secteur'
        $out.Location = $value
    }
    if ($Html -match '(?i)Département de Saône-et-Loire|Conseil Départemental de Saône-et-Loire') { $out.Company = 'Département de Saône-et-Loire' }
    if (-not $out.Company) { $out.Company = 'Département de Saône-et-Loire' }
    # This page does not expose a publication date; never substitute closing/interview dates.
    return [pscustomobject]$out
}

function Get-JobPostingFromHtml {
    param(
        [Parameter(Mandatory)][string]$Html,
        [string]$Url = '',
        [string]$Source = ''
    )

    # JSON-LD JobPosting is the primary and authoritative extraction source.
    # HTML metadata and site-specific patterns are only used to fill missing values.
    $result = [ordered]@{
        Company = ''
        JobTitle = ''
        Location = ''
        Reference = ''
        PublishedDate = ''
        Source = ''
    }

    if ($Source) { $result.Source = $Source }
    elseif ($Url) { $result.Source = Get-SourceFromUrl $Url }

    $postingNodes = [System.Collections.Generic.List[object]]::new()

    function Add-JsonLdNodes {
        param([AllowNull()][object]$Node)
        if ($null -eq $Node) { return }

        if ($Node -is [System.Collections.IDictionary]) {
            $nodeType = @($Node['@type'] | ForEach-Object { [string]$_ })
            if (@($nodeType | Where-Object { $_ -match '(?i)(^|/)JobPosting$' }).Count -gt 0) { $postingNodes.Add($Node) }
            foreach ($key in @($Node.Keys)) {
                if ($key -eq '@context') { continue }
                Add-JsonLdNodes -Node $Node[$key]
            }
            return
        }

        if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
            foreach ($child in $Node) { Add-JsonLdNodes -Node $child }
        }
    }

    # Accept script attributes in any order and either quote style.
    $scriptPattern = '<script\b(?=[^>]*\btype\s*=\s*["'']application/ld\+json["''])[^>]*>(?<json>.*?)</script\s*>'
    $jsonScripts = [regex]::Matches(
        $Html,
        $scriptPattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    foreach ($scriptTag in $jsonScripts) {
        $jsonText = $scriptTag.Groups['json'].Value.Trim()
        if ([string]::IsNullOrWhiteSpace($jsonText)) { continue }
        try {
            $jsonText = [System.Net.WebUtility]::HtmlDecode($jsonText)
            $parsedJson = ConvertFrom-Json -InputObject $jsonText -AsHashtable -ErrorAction Stop
            Add-JsonLdNodes -Node $parsedJson
        } catch {
            # One malformed JSON-LD block must not prevent other blocks being read.
            continue
        }
    }

    foreach ($posting in $postingNodes) {
        if (-not $result.JobTitle -and $posting['title']) {
            $result.JobTitle = [string]$posting['title']
        }

        if (-not $result.Company -and $posting['hiringOrganization']) {
            $organization = @($posting['hiringOrganization'])[0]
            if ($organization -is [System.Collections.IDictionary]) {
                $result.Company = [string]$organization['name']
            } elseif ($organization -is [string]) {
                $result.Company = [string]$organization
            }
        }

        if (-not $result.Reference -and $posting['identifier']) {
            $identifier = @($posting['identifier'])[0]
            if ($identifier -is [System.Collections.IDictionary]) {
                $result.Reference = [string]$identifier['value']
                if (-not $result.Reference) { $result.Reference = [string]$identifier['name'] }
            } else {
                $result.Reference = [string]$identifier
            }
        }

        if (-not $result.PublishedDate -and $posting['datePosted']) {
            try {
                $result.PublishedDate = ([datetimeoffset]::Parse([string]$posting['datePosted'])).ToString('yyyy-MM-dd')
            } catch {
                if ([string]$posting['datePosted'] -match '^\d{4}-\d{2}-\d{2}') {
                    $result.PublishedDate = $matches[0]
                }
            }
        }

        if (-not $result.Location -and $posting['jobLocation']) {
            $locationValues = [System.Collections.Generic.List[string]]::new()
            foreach ($place in @($posting['jobLocation'])) {
                if (-not ($place -is [System.Collections.IDictionary])) { continue }
                $address = $place['address']
                if ($address -is [System.Collections.IDictionary]) {
                    $city = [string]$address['addressLocality']
                    $postal = [string]$address['postalCode']
                    $region = [string]$address['addressRegion']
                    $country = $address['addressCountry']
                    if ($country -is [System.Collections.IDictionary]) {
                        $country = [string]$country['name']
                        if (-not $country) { $country = [string]$country['value'] }
                    }
                    $location = ''
                    if ($city -and $postal) { $location = "$city ($postal)" }
                    elseif ($city) { $location = $city }
                    elseif ($postal) { $location = $postal }
                    $locationParts = @()
                    if ($location) { $locationParts += $location }
                    if ($region -and $region -ne $city) { $locationParts += $region }
                    $location = $locationParts -join ', '
                    if (-not $location -and $country) { $location = [string]$country }
                    if ($location -and $country -and $country -notin @('FR','France') -and $location -notmatch [regex]::Escape([string]$country)) {
                        $location = "$location, $country"
                    }
                    if ($location) { $locationValues.Add($location) }
                } elseif ($address -is [string] -and $address.Trim()) {
                    $locationValues.Add($address.Trim())
                }
            }
            if ($locationValues.Count -gt 0) {
                $result.Location = (@($locationValues | Select-Object -Unique) -join ' / ')
            }
        }
    }

    # Fallback layer: fill only blanks; never replace a JSON-LD value with a
    # title-derived or site-specific guess.
    $fallback = Get-CommonAdFieldsFromHtml -Html $Html -Url $Url -Source $result.Source
    foreach ($fieldName in @('Company','JobTitle','Location','Reference','PublishedDate')) {
        if (-not $result[$fieldName] -and $fallback.$fieldName) {
            $result[$fieldName] = [string]$fallback.$fieldName
        }
    }

    # jenesuispasuncv exposes a public offer API. Its structured fields are
    # authoritative for this source and therefore take precedence over HTML guesses.
    if ($result.Source -eq 'jenesuispasuncv' -and $Url) {
        $apiFields = Get-JenesuispasuncvApiFields -Url $Url
        if ($apiFields) {
            foreach ($fieldName in @('Company','JobTitle','Location','Reference','PublishedDate')) {
                if ($apiFields.$fieldName) { $result[$fieldName] = [string]$apiFields.$fieldName }
            }
            $result.Source = 'jenesuispasuncv'
        }
    }

    # Michael Page may expose the recruiting firm itself as hiringOrganization.
    # Never store the publisher/recruitment agency as the hiring company.
    if ($result.Source -eq 'Michael Page' -and $result.Company -match '(?i)^Michael\s*Page(?:\s+France)?$') {
        $result.Company = ''
    }
    # Michael Page's JN reference is part of its canonical /ref/ URL.
    if ($result.Source -eq 'Michael Page' -and -not $result.Reference -and $Url -match '(?i)/ref/(?<ref>JN-[A-Z0-9-]+)') {
        $result.Reference = $matches.ref.ToUpperInvariant()
    }

    # Hellowork JSON-LD identifiers may be internal ATS identifiers (e.g. Teamtailor),
    # not official job-board references. Keep the common Reference field empty.
    if ($result.Source -eq 'Hellowork') { $result.Reference = '' }

    # Database-configured site rules are the final fallback, also blank-only.
    if ($Url) {
        foreach ($fieldName in @('Company','JobTitle','Location','Reference','PublishedDate')) {
            if (-not $result[$fieldName]) {
                $ruleValue = Get-FieldFromSiteRules -Html $Html -Url $Url -FieldName $fieldName
                if ($ruleValue) { $result[$fieldName] = $ruleValue }
            }
        }
    }

    if ($result.Source -eq 'Michael Page' -and $result.Company -match '(?i)^Michael\s*Page(?:\s+France)?$') {
        $result.Company = ''
    }

    # LinkedIn job IDs identify the platform listing, not an official employer/job reference.
    # Keep the canonical listing URL and its ID in LinkedInUrl; leave the common Reference empty.
    # Apply this after site-rule fallbacks so a numeric LinkedIn ID cannot be reintroduced.
    if ($result.Source -eq 'LinkedIn' -or $Url -match '(?i)(^|\.)linkedin\.com/') {
        $result.Reference = ''
    }

    # Final normalization for Davidson's official employer pages.
    # Do not rely exclusively on the optional Url argument: captures can reach
    # this function with an empty URL even though the original URL is embedded
    # in the JobApplicationTracker metadata.
    $davidsonPageUrl = [string]$Url
    if (-not $davidsonPageUrl) {
        $davidsonPageUrl = Get-MetaContent -Html $Html -Pattern '<meta\b(?=[^>]*\bname=["'']jat-source-url["''])[^>]*\bcontent=["''](.*?)["''][^>]*>'
    }
    if (-not $davidsonPageUrl) { $davidsonPageUrl = Get-CanonicalUrlFromHtml -Html $Html }
    $davidsonSiteName = Get-MetaContent -Html $Html -Pattern '<meta\b[^>]*(?:property|name)=["'']og:site_name["''][^>]*content=["''](.*?)["'']'
    $isDavidsonJobPage = ($davidsonPageUrl -match '(?i)^https?://(?:www\.)?davidson\.fr/nos-offres/') -or
        (($davidsonSiteName -match '(?i)^Davidson$') -and ($davidsonPageUrl -match '(?i)davidson\.fr') -and ($davidsonPageUrl -match '(?i)/nos-offres/'))
    if ($isDavidsonJobPage) {
        $result.Company = 'Davidson'
        # Prefer the explicit Open Graph job title over a JSON-LD/title fallback.
        $davidsonTitle = Get-MetaContent -Html $Html -Pattern '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']'
        if (-not $davidsonTitle) { $davidsonTitle = [string]$result.JobTitle }
        $davidsonTitle = [System.Net.WebUtility]::HtmlDecode([string]$davidsonTitle).Trim()
        $davidsonTitle = $davidsonTitle -replace '\s*[–—-]\s*Davidson(?:\s+consulting)?\s*$', ''
        if ($davidsonTitle) { $result.JobTitle = $davidsonTitle.Trim() }
        # The official page does not identify a single confirmed work location.
        $result.Location = ''
    }

    # Final REEL normalization: Intervieweb's numeric job key is technical, not
    # an official reference. Keep employer/source identity tied to the /reel/ path.
    if ($Url -match '(?i)^https?://inrecruitingfr\.intervieweb\.it/reel/jobs/') {
        $result.Company = 'REEL'
        $result.Reference = ''
        $reelTitle = Get-MetaContent -Html $Html -Pattern '<meta\b[^>]*property=["'']og:title["''][^>]*content=["''](.*?)["'']'
        if (-not $reelTitle) { $reelTitle = [string]$result.JobTitle }
        $reelTitle = [System.Net.WebUtility]::HtmlDecode([string]$reelTitle).Trim()
        $reelTitle = $reelTitle -replace '\s*(?:\||–|—|-)\s*(?:REEL|Reel)\s*$', ''
        $reelTitle = $reelTitle -replace "^Offre d[’']emploi\s+", ''
        if ($reelTitle) { $result.JobTitle = $reelTitle.Trim() }
    }

    if ($Url -match '(?i)emploi\.saoneetloire\.fr') {
        $gestmax = Get-GestmaxFieldsFromHtml -Html $Html -Url $Url
        foreach ($fieldName in @('Company','JobTitle','Location','Reference','PublishedDate')) {
            if ($gestmax.$fieldName) { $result[$fieldName] = [string]$gestmax.$fieldName }
        }
    }

    $supplemental = [pscustomobject]@{ ApplyUrl=''; LinkedInUrl=''; Republished=$false; Clic_postuler=$false; ExtractionWarning='' }
    if ($result.Source -eq 'LinkedIn' -or $Url -match '(?i)linkedin\.com') {
        $supplemental = Get-LinkedInSupplementalFields -Html $Html -Url $Url
        if ($supplemental.Republished) { $result.PublishedDate = '' }
        elseif ($supplemental.PublishedDate) { $result.PublishedDate = [string]$supplemental.PublishedDate }
        if ($supplemental.Location) { $result.Location = [string]$supplemental.Location }
    }
	
	# Generic application URL extraction for non-LinkedIn job pages.
	if (-not $supplemental.ApplyUrl -and $Url) {
		$anchorPattern = '(?is)<a\b(?<attrs>[^>]*)>(?<text>.*?)</a>'

		foreach ($anchor in [regex]::Matches($Html, $anchorPattern)) {
			$attributes = $anchor.Groups['attrs'].Value
			$linkText = [regex]::Replace($anchor.Groups['text'].Value, '<[^>]+>', ' ')
			$linkText = [System.Net.WebUtility]::HtmlDecode($linkText).Trim()

			$hrefMatch = [regex]::Match(
				$attributes,
				'(?i)\bhref\s*=\s*["''](?<url>[^"'']+)["'']'
			)

			if (-not $hrefMatch.Success) { continue }

			$classMatch = [regex]::Match(
				$attributes,
				'(?i)\bclass\s*=\s*["''](?<value>[^"'']*)["'']'
			)

			$className = $classMatch.Groups['value'].Value

			$isApplyLink = (
				$linkText -match '(?i)\b(postuler|candidater|apply|apply now|submit application)\b' -or
				$className -match '(?i)\b(apply|application|postuler)\b'
			)

			if (-not $isApplyLink) { continue }

			$candidateUrl = [System.Net.WebUtility]::HtmlDecode(
				$hrefMatch.Groups['url'].Value
			).Trim()

			if ($candidateUrl -match '^(?i)(javascript:|mailto:|tel:)') { continue }

			try {
				$baseUri = [uri]$Url
				$resolvedUri = [uri]::new($baseUri, $candidateUrl)

				if ($resolvedUri.Scheme -in @('http', 'https')) {
					$supplemental.ApplyUrl = $resolvedUri.AbsoluteUri
					break
				}
			} catch {
				continue
			}
		}
	}
	
    foreach ($fieldName in @('Company','JobTitle','Location','Reference','PublishedDate','Source')) {
        $result[$fieldName] = [System.Net.WebUtility]::HtmlDecode((Repair-Mojibake ([string]$result[$fieldName]))).Trim()
    }

    $result['ApplyUrl'] = [string]$supplemental.ApplyUrl
    $result['LinkedInUrl'] = [string]$supplemental.LinkedInUrl
    $partnerEvidence = [pscustomobject]@{ PartnerUrl=''; PartnerUrlKey=''; PartnerHost='' }
    if ($result.Source -eq 'LinkedIn' -or $Url -match '(?i)linkedin\.com') {
        $partnerEvidence = Get-LinkedInExternalPartnerEvidence -Html $Html -LinkedInUrl ([string]$supplemental.LinkedInUrl)
    }
    $result['PartnerUrl'] = [string]$partnerEvidence.PartnerUrl
    $result['PartnerUrlKey'] = [string]$partnerEvidence.PartnerUrlKey
    $result['PartnerHost'] = [string]$partnerEvidence.PartnerHost
    $result['Republished'] = [bool]$supplemental.Republished
    $result['Clic_postuler'] = [bool]$supplemental.Clic_postuler
    $result['ExtractionWarning'] = [string]$supplemental.ExtractionWarning
    return [pscustomobject]$result
}

function Convert-HtmlToText {
    param([string]$Html)
    $text = [regex]::Replace($Html, '(?is)<(script|style|noscript)\b.*?</\1>', ' ')
    $text = [regex]::Replace($text, '(?i)<br\s*/?>|</p>|</div>|</li>|</h[1-6]>', "`n")
    $text = [regex]::Replace($text, '<[^>]+>', ' ')
    $text = [System.Net.WebUtility]::HtmlDecode($text)
    $text = [regex]::Replace($text, '[ \t]+', ' ')
    $text = [regex]::Replace($text, '\n\s*\n+', "`n")
    return $text.Trim()
}

function Get-CompanyFromText {
    param([string]$Text)
    $patterns = @(
        '(?im)^\s*(?:entreprise|société|recruteur)\s*[:\-]\s*(.+)$',
        "(?im)^\s*(?:chez|au sein de)\s+([A-ZÀ-ÖØ-Þ][\wÀ-ÿ& .-]{1,60})"
    )
    foreach ($pattern in $patterns) {
        $m = [regex]::Match($Text, $pattern)
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
    }
    return ''
}

function Get-JobTitleFromText {
    param([string]$Text)
    $lines = @($Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -gt 0) { return $lines[0].Trim() }
    return ''
}

function Get-ApplicationRows {
    $query = @'
SELECT a.Id, a.Company, a.JobTitle, a.Location, a.Reference, a.PublishedDate,
       a.CandidateDate, a.Source, a.Status, a.RefusalBy, a.ImportMethod,
       a.HtmlFilePath,
       COALESCE((
           SELECT al.SecondarySource
           FROM AnnouncementLinks al
           WHERE al.ApplicationId = a.Id
             AND al.Status = 'Linked'
             AND al.EvidenceHtmlPath IS NOT NULL
             AND TRIM(al.EvidenceHtmlPath) <> ''
           ORDER BY al.Id DESC LIMIT 1
       ), '') AS SourceSecondary,
       COALESCE((
           SELECT al.EvidenceHtmlPath
           FROM AnnouncementLinks al
           WHERE al.ApplicationId = a.Id
             AND al.Status = 'Linked'
             AND al.EvidenceHtmlPath IS NOT NULL
             AND TRIM(al.EvidenceHtmlPath) <> ''
           ORDER BY al.Id DESC LIMIT 1
       ), '') AS SecondaryHtmlFilePath
FROM Applications a
ORDER BY date(a.CandidateDate) DESC, a.Id DESC;
'@
    $rows = @(Invoke-DbQuery -Query $query)
    foreach ($row in $rows) {
        $row | Add-Member -NotePropertyName PublishedDateDisplay -NotePropertyValue (ConvertTo-FrenchDisplayDate ([string]$row.PublishedDate)) -Force
        $row | Add-Member -NotePropertyName CandidateDateDisplay -NotePropertyValue (ConvertTo-FrenchDisplayDate ([string]$row.CandidateDate)) -Force
        $locationText = [string]$row.Location
        $locationReview = if ($locationText -match '\s(?:/|;)\s' -or $locationText -match '(?i)^Secteur\s+[^,]+,') { 'À vérifier' } else { '' }
        $row | Add-Member -NotePropertyName LocationReview -NotePropertyValue $locationReview -Force
    }
    return $rows
}

function Open-ArchivedHtml {
    param(
        [AllowNull()][string]$Path,
        [string]$SourceLabel = 'source'
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        [System.Windows.MessageBox]::Show(
            "No archived HTML capture is available for $SourceLabel.",
            'Saved posting unavailable', 'OK', 'Information'
        ) | Out-Null
        return
    }
    try {
        Start-Process -FilePath $Path -ErrorAction Stop
    } catch {
        [System.Windows.MessageBox]::Show(
            "Unable to open the archived HTML file:`n$Path`n`n$($_.Exception.Message)",
            'Unable to open posting', 'OK', 'Warning'
        ) | Out-Null
    }
}

function Remove-SelectedTestApplication {
    # Hard safety boundary: this action is available only against the dedicated TEST database.
    if ($script:DatabaseEnvironment -ne 'TEST' -or
        [System.IO.Path]::GetFullPath($script:DbPath) -ne [System.IO.Path]::GetFullPath($script:TestDbPath)) {
        [System.Windows.MessageBox]::Show(
            'Deletion is available only in TEST mode. No data has been changed.',
            'TEST mode required', 'OK', 'Warning'
        ) | Out-Null
        return
    }

    $selected = $script:Grid.SelectedItem
    if (-not $selected) {
        [System.Windows.MessageBox]::Show('Select a test row to delete.', 'No row selected', 'OK', 'Information') | Out-Null
        return
    }

    $id = [int]$selected.Id
    $title = [string]$selected.JobTitle
    $company = [string]$selected.Company
    $confirmation = [System.Windows.MessageBox]::Show(
        "Delete this row from the TEST database?`n`n$title`n$company`n`nOnly the TEST database row and its linked-source records will be deleted. Archived HTML files will be kept.",
        'Confirm TEST deletion', 'YesNo', 'Warning'
    )
    if ($confirmation -ne [System.Windows.MessageBoxResult]::Yes) { return }

    try {
        # Delete only the selected record and its attached secondary-source links.
        # Do not delete archived HTML files or touch the production database.
        Invoke-DbQuery -Query @'
BEGIN IMMEDIATE;
DELETE FROM AnnouncementLinks WHERE ApplicationId = @id;
DELETE FROM Applications WHERE Id = @id;
COMMIT;
'@ -Parameters @{ id = $id } | Out-Null
        Refresh-Grid
        [System.Windows.MessageBox]::Show(
            'The selected row has been deleted from the TEST database. Archived HTML files were preserved.',
            'TEST row deleted', 'OK', 'Information'
        ) | Out-Null
    } catch {
        try { Invoke-DbQuery -Query 'ROLLBACK;' | Out-Null } catch { }
        [System.Windows.MessageBox]::Show(
            "The TEST row could not be deleted:`n$($_.Exception.Message)",
            'Deletion failed', 'OK', 'Error'
        ) | Out-Null
    }
}

function Refresh-Grid {
    $rows = @(Get-ApplicationRows)
    $script:Grid.ItemsSource = $null
    $script:Grid.ItemsSource = $rows
    $script:TotalText.Text = [string]$rows.Count
    $script:ActiveText.Text = [string](@($rows | Where-Object { $_.Status -in @('Applied','Awaiting response','Interview') }).Count)
    $script:InterviewText.Text = [string](@($rows | Where-Object { $_.Status -eq 'Interview' }).Count)
    $script:RejectedText.Text = [string](@($rows | Where-Object { $_.Status -eq 'Rejected' }).Count)
}

function Find-ApplicationDuplicate {
    param(
        [pscustomobject]$Data,
        [int]$ExcludeId = 0
    )

    # A duplicate is defined by an exact match on the six shared job fields.
    # Trim surrounding whitespace and ignore letter casing, but do not use the HTML filename.
    $existingRows = Invoke-DbQuery -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath
FROM Applications;
'@

    $fields = @('Company', 'JobTitle', 'Location', 'Reference', 'PublishedDate', 'Source')
    foreach ($row in @($existingRows)) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) { continue }

        $matches = $true
        foreach ($field in $fields) {
            $newValue = ([string]$Data.$field).Trim()
            $oldValue = ([string]$row.$field).Trim()
            if (-not [string]::Equals($newValue, $oldValue, [StringComparison]::OrdinalIgnoreCase)) {
                $matches = $false
                break
            }
        }

        if ($matches) { return $row }
    }

    return $null
}

function Find-PotentialApplicationDuplicate {
    param(
        [pscustomobject]$Data,
        [int]$ExcludeId = 0
    )

    # Same title + source is only a warning when either record has incomplete
    # identifying details. Fully populated, differing records are not blocked.
    $existingRows = Invoke-DbQuery -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, Source, HtmlFilePath
FROM Applications;
'@
    $identityFields = @('Company', 'Location', 'Reference', 'PublishedDate')
    foreach ($row in @($existingRows)) {
        if ($ExcludeId -gt 0 -and [int]$row.Id -eq $ExcludeId) { continue }
        $newTitle = ([string]$Data.JobTitle).Trim()
        $oldTitle = ([string]$row.JobTitle).Trim()
        $newSource = ([string]$Data.Source).Trim()
        $oldSource = ([string]$row.Source).Trim()
        if (-not $newTitle -or -not $newSource) { continue }
        if (-not [string]::Equals($newTitle, $oldTitle, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not [string]::Equals($newSource, $oldSource, [StringComparison]::OrdinalIgnoreCase)) { continue }

        $hasIncompleteDetails = $false
        foreach ($field in $identityFields) {
            if ([string]::IsNullOrWhiteSpace([string]$Data.$field) -or [string]::IsNullOrWhiteSpace([string]$row.$field)) {
                $hasIncompleteDetails = $true
                break
            }
        }
        if ($hasIncompleteDetails) { return $row }
    }
    return $null
}

function Add-Application {
    param([pscustomobject]$Data)
    $params = @{
        company = [string]$Data.Company
        title = [string]$Data.JobTitle
        location = [string]$Data.Location
        reference = [string]$Data.Reference
        publishedDate = [string]$Data.PublishedDate
        candidateDate = [string]$Data.CandidateDate
        source = [string]$Data.Source
        status = [string]$Data.Status
        refusalBy = [string]$Data.RefusalBy
        method = [string]$Data.ImportMethod
        htmlFilePath = [string]$Data.HtmlFilePath
        applyUrl = [string]$Data.ApplyUrl
        linkedInUrl = [string]$Data.LinkedInUrl
        republished = [int][bool]$Data.Republished
        clicPostuler = [int][bool]$Data.Clic_postuler
    }

    if ($script:HasLegacyApplicationDate) {
        $params.appDate = [string]$Data.CandidateDate
        $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, ApplicationDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @appDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
    } else {
        $insert = @'
INSERT INTO Applications
(Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, Status, RefusalBy, ImportMethod, HtmlFilePath, ApplyUrl, LinkedInUrl, Republished, Clic_postuler)
VALUES
(@company, @title, @location, @reference, @publishedDate, @candidateDate, @source, @status, @refusalBy, @method, @htmlFilePath, @applyUrl, @linkedInUrl, @republished, @clicPostuler);
'@
    }
    Invoke-DbQuery -Query $insert -Parameters $params | Out-Null
    $lookupParams = @{ company=$params.company; title=$params.title; location=$params.location; reference=$params.reference; publishedDate=$params.publishedDate; source=$params.source; candidateDate=$params.candidateDate; htmlFilePath=$params.htmlFilePath }
    $created = Invoke-DbQuery -Query @'
SELECT Id FROM Applications
WHERE Company = @company AND JobTitle = @title AND Location = @location
  AND Reference = @reference AND PublishedDate = @publishedDate AND Source = @source
  AND CandidateDate = @candidateDate AND HtmlFilePath = @htmlFilePath
ORDER BY Id DESC LIMIT 1;
'@ -Parameters $lookupParams
    if ($created) { return [int](@($created)[0].Id) }
    return 0
}

function Update-ExistingApplication {
    param(
        [Parameter(Mandatory)]
        [int]$ApplicationId,

        [Parameter(Mandatory)]
        [pscustomobject]$Data
    )

    $parameters = @{
        id            = $ApplicationId
        company       = ([string]$Data.Company).Trim()
        location      = ([string]$Data.Location).Trim()
        reference     = ([string]$Data.Reference).Trim()
        publishedDate = ([string]$Data.PublishedDate).Trim()
        applyUrl      = ([string]$Data.ApplyUrl).Trim()
        linkedInUrl   = ([string]$Data.LinkedInUrl).Trim()
    }

    Invoke-DbQuery -Query @'
UPDATE Applications
SET
    Company = CASE
        WHEN Company IS NULL OR TRIM(Company) = ''
        THEN NULLIF(@company, '')
        ELSE Company
    END,
    Location = CASE
        WHEN Location IS NULL OR TRIM(Location) = ''
        THEN NULLIF(@location, '')
        ELSE Location
    END,
    Reference = CASE
        WHEN Reference IS NULL OR TRIM(Reference) = ''
        THEN NULLIF(@reference, '')
        ELSE Reference
    END,
    PublishedDate = CASE
        WHEN PublishedDate IS NULL OR TRIM(PublishedDate) = ''
        THEN NULLIF(@publishedDate, '')
        ELSE PublishedDate
    END,
    ApplyUrl = CASE
        WHEN ApplyUrl IS NULL OR TRIM(ApplyUrl) = ''
        THEN NULLIF(@applyUrl, '')
        ELSE ApplyUrl
    END,
    LinkedInUrl = CASE
        WHEN LinkedInUrl IS NULL OR TRIM(LinkedInUrl) = ''
        THEN NULLIF(@linkedInUrl, '')
        ELSE LinkedInUrl
    END,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters $parameters | Out-Null
}

function Update-ApplicationStatus {
    param([int]$Id, [string]$Status, [string]$RefusalBy)
    Invoke-DbQuery -Query @'
UPDATE Applications
SET Status = @status, RefusalBy = @refusalBy, UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@ -Parameters @{ status = $Status; refusalBy = $RefusalBy; id = $Id } | Out-Null
}

function Update-ApplicationFields {
    param([int]$Id, [pscustomobject]$Data)

    $parameters = @{
        id = $Id
        company = [string]$Data.Company
        title = [string]$Data.JobTitle
        location = [string]$Data.Location
        reference = [string]$Data.Reference
        publishedDate = [string]$Data.PublishedDate
        candidateDate = [string]$Data.CandidateDate
        source = [string]$Data.Source
    }

    if ($script:HasLegacyApplicationDate) {
        $query = @'
UPDATE Applications
SET Company = @company,
    JobTitle = @title,
    Location = @location,
    Reference = @reference,
    PublishedDate = @publishedDate,
    CandidateDate = @candidateDate,
    ApplicationDate = @candidateDate,
    Source = @source,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@
    } else {
        $query = @'
UPDATE Applications
SET Company = @company,
    JobTitle = @title,
    Location = @location,
    Reference = @reference,
    PublishedDate = @publishedDate,
    CandidateDate = @candidateDate,
    Source = @source,
    UpdatedAt = CURRENT_TIMESTAMP
WHERE Id = @id;
'@
    }

    Invoke-DbQuery -Query $query -Parameters $parameters | Out-Null
}

function Show-ImportDialog {
    param(
        [switch]$SavedPageMode,
        [string]$FilePath = ''
    )
    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add application" Height="700" Width="760"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="14">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <TabControl x:Name="ImportTabs" Grid.Row="0">
      <TabItem Header="From URL">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Job posting address (used only during import)" FontWeight="SemiBold"/>
          <DockPanel Grid.Row="1" Margin="0,6,0,10">
            <Button x:Name="FetchButton" Content="Analyze" Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
            <TextBox x:Name="UrlBox" Height="28" VerticalContentAlignment="Center"/>
          </DockPanel>
          <TextBlock Grid.Row="2" Text="Automatic import depends on website access. If the site blocks access, capture the announcement with the JobApplicationTracker Chrome extension, then import the saved HTML page." TextWrapping="Wrap" Foreground="DimGray"/>
        </Grid>
      </TabItem>
      <TabItem Header="Paste text">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Website address (optional; used only to identify the source):" FontWeight="SemiBold"/>
          <TextBox x:Name="PasteUrlBox" Grid.Row="1" Height="28" Margin="0,6,0,8" VerticalContentAlignment="Center"/>
          <TextBox x:Name="PasteBox" Grid.Row="2" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/>
        </Grid>
      </TabItem>
      <TabItem Header="HTML / TXT file">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Select an HTML page captured with the JobApplicationTracker Chrome extension." FontWeight="SemiBold"/>
          <DockPanel Grid.Row="1" Margin="0,8,0,6">
            <Button x:Name="BrowseButton" Content="Browse..." Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
            <TextBox x:Name="FileBox" IsReadOnly="True" Height="28" VerticalContentAlignment="Center"/>
          </DockPanel>
          <TextBlock x:Name="SavedFolderText" Grid.Row="2" Text="Saved pages folder:" TextWrapping="Wrap" Foreground="DimGray" Margin="0,0,0,8"/>
          <StackPanel Grid.Row="3" Margin="0,0,0,8">
            <TextBlock Text="Website address (optional; used only if it cannot be detected in the page):" Margin="0,0,0,4"/>
            <TextBox x:Name="FileUrlBox" Height="27" VerticalContentAlignment="Center"/>
          </StackPanel>
          <TextBlock Grid.Row="4" Text="Capture the complete announcement as HTML with the JobApplicationTracker Chrome extension, then select it here. PDF files are not supported yet." TextWrapping="Wrap" Foreground="DimGray"/>
        </Grid>
      </TabItem>
    </TabControl>
    <Border Grid.Row="1" BorderBrush="#D0D5DD" BorderThickness="1" CornerRadius="5" Padding="10" Margin="0,10,0,0">
      <StackPanel>
        <TextBlock Text="Extraction preview (read-only)" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <TextBox x:Name="PreviewBox" Height="112" IsReadOnly="True" AcceptsReturn="True"
                 TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                 Background="#F8FAFC" BorderThickness="0"/>
      </StackPanel>
    </Border>
    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
      <Button x:Name="CancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="SaveButton" Content="Import and save" Width="170" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $dialog = [Windows.Markup.XamlReader]::Load($reader)
    $dialog.Owner = $script:Window

    $tabs = $dialog.FindName('ImportTabs')
    $urlBox = $dialog.FindName('UrlBox')
    $pasteBox = $dialog.FindName('PasteBox')
    $pasteUrlBox = $dialog.FindName('PasteUrlBox')
    $fileBox = $dialog.FindName('FileBox')
    $fileUrlBox = $dialog.FindName('FileUrlBox')
    $fetchButton = $dialog.FindName('FetchButton')
    $browseButton = $dialog.FindName('BrowseButton')
    $savedFolderText = $dialog.FindName('SavedFolderText')
    $previewBox = $dialog.FindName('PreviewBox')
    $scannedPages = @(Get-SingleFilePages)
    $savedFolderText.Text = "Capture folder: $script:SavedPagesPath ($($scannedPages.Count) HTML page(s) found)"
    if ($SavedPageMode) { $tabs.SelectedIndex = 2 }
    $saveButton = $dialog.FindName('SaveButton')
    $cancelButton = $dialog.FindName('CancelButton')

    $script:ImportedData = $null
    $script:ImportedUrl = ''

    $updatePreview = {
        param($Data)
        if (-not $Data) { $previewBox.Text = 'No extraction available yet.'; return }
        $previewBox.Text = @(
            "Company: $($Data.Company)",
            "Job title: $($Data.JobTitle)",
            "Location: $($Data.Location)",
            "Reference: $($Data.Reference)",
            "Published date: $($Data.PublishedDate)",
            "Source: $($Data.Source)",
            "LinkedInUrl: $($Data.LinkedInUrl)",
            "ApplyUrl: $($Data.ApplyUrl)",
            "PartnerUrl: $($Data.PartnerUrl)",
            "PartnerUrlKey: $($Data.PartnerUrlKey)",
            "Partner host: $($Data.PartnerHost)",
            "Extraction warning: $($Data.ExtractionWarning)"
        ) -join [Environment]::NewLine
    }
    $previewBox.Text = 'Analyze a URL or select a saved HTML page to display the extracted information here.'

    if (-not [string]::IsNullOrWhiteSpace($FilePath)) {
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
            throw "The captured HTML file does not exist: $FilePath"
        }
        if ([IO.Path]::GetExtension($FilePath).ToLowerInvariant() -notin @('.html', '.htm')) {
            throw 'The Chrome capture request must point to an .htm or .html file.'
        }
        $tabs.SelectedIndex = 2
        $fileBox.Text = $FilePath
        try {
            $previewHtml = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
            $previewHtml = Repair-Mojibake $previewHtml
            $previewMeta = Get-SingleFileMetadata -Html $previewHtml
            $previewUrl = [string]$previewMeta.Url
            if (-not $previewUrl) { $previewUrl = Get-CanonicalUrlFromHtml $previewHtml }
            $previewSource = if ($previewMeta.Url) { Get-SourceFromUrl $previewMeta.Url } elseif ($previewUrl) { Get-SourceFromUrl $previewUrl } else { '' }
            $previewJob = Get-JobPostingFromHtml -Html $previewHtml -Url $previewUrl -Source $previewSource
            & $updatePreview $previewJob
        } catch {
            $previewBox.Text = "Preview unavailable: $($_.Exception.Message)"
        }
    }

    $refreshTextPreview = {
        $text = $pasteBox.Text.Trim()
        if (-not $text) { $previewBox.Text = 'Paste the job posting text to display a basic extraction preview.'; return }
        $textSource = ''
        if ($pasteUrlBox.Text.Trim()) { $textSource = Get-SourceFromUrl $pasteUrlBox.Text.Trim() }
        $textPreview = [pscustomobject]@{
            Company = Get-CompanyFromText $text
            JobTitle = Get-JobTitleFromText $text
            Location = ''
            Reference = ''
            PublishedDate = ''
            Source = $textSource
        }
        & $updatePreview $textPreview
    }
    $pasteBox.Add_TextChanged({ & $refreshTextPreview })
    $pasteUrlBox.Add_TextChanged({ & $refreshTextPreview })

    $fetchButton.Add_Click({
        try {
            $candidateUrl = $urlBox.Text.Trim()
            $uri = $null
            if (-not [uri]::TryCreate($candidateUrl, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin @('http','https')) {
                throw 'Enter a valid HTTP or HTTPS URL.'
            }
            $response = Invoke-WebRequest -Uri $candidateUrl -UseBasicParsing -TimeoutSec 25 -Headers @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36' }
            $html = [string]$response.Content
            $source = Get-SourceFromUrl $candidateUrl
            $job = Get-JobPostingFromHtml -Html $html -Url $candidateUrl -Source $source
            $script:ImportedData = $job
            $script:ImportedUrl = $candidateUrl
            $script:ImportedHtml = $html
            & $updatePreview $job
            [System.Windows.MessageBox]::Show("The page was analyzed. Check the extraction preview, then click Import and save.", 'Analysis complete', 'OK', 'Information') | Out-Null
        } catch {
            [System.Windows.MessageBox]::Show("Could not retrieve the page automatically.`n$($_.Exception.Message)`n`nTry Paste text or Import saved page.", 'URL import', 'OK', 'Warning') | Out-Null
        }
    })

    $browseButton.Add_Click({
        $picker = New-Object Microsoft.Win32.OpenFileDialog
        $picker.Title = 'Select a captured HTML page (scanned from the capture folder)'
        $picker.Filter = 'Saved web pages (*.html;*.htm;*.txt)|*.html;*.htm;*.txt|HTML pages (*.html;*.htm)|*.html;*.htm|All files (*.*)|*.*'
        if ($script:SavedPagesPath -and (Test-Path -LiteralPath $script:SavedPagesPath -PathType Container)) {
            $picker.InitialDirectory = $script:SavedPagesPath
        }
        if ($picker.ShowDialog($dialog)) {
            $fileBox.Text = $picker.FileName
            try {
                $previewHtml = [System.IO.File]::ReadAllText($picker.FileName, [System.Text.Encoding]::UTF8)
                $previewHtml = Repair-Mojibake $previewHtml
                if ([IO.Path]::GetExtension($picker.FileName).ToLowerInvariant() -in @('.html','.htm')) {
                    $previewMeta = Get-SingleFileMetadata -Html $previewHtml
                    $previewUrl = [string]$previewMeta.Url
                    if (-not $previewUrl) { $previewUrl = Get-CanonicalUrlFromHtml $previewHtml }
                    $previewSource = if ($previewMeta.Url) { Get-SourceFromUrl $previewMeta.Url } elseif ($previewUrl) { Get-SourceFromUrl $previewUrl } else { '' }
                    $previewJob = Get-JobPostingFromHtml -Html $previewHtml -Url $previewUrl -Source $previewSource
                    & $updatePreview $previewJob
                } else {
                    $textSource = ''
                    if ($fileUrlBox.Text.Trim()) { $textSource = Get-SourceFromUrl $fileUrlBox.Text.Trim() }
                    $textPreview = [pscustomobject]@{
                        Company = Get-CompanyFromText $previewHtml
                        JobTitle = Get-JobTitleFromText $previewHtml
                        Location = ''
                        Reference = ''
                        PublishedDate = ''
                        Source = $textSource
                    }
                    & $updatePreview $textPreview
                }
            } catch {
                $previewBox.Text = "Preview unavailable: $($_.Exception.Message)"
            }
        }
    })

    $cancelButton.Add_Click({ $dialog.DialogResult = $false; $dialog.Close() })

    $saveButton.Add_Click({
        try {
            $selected = $tabs.SelectedIndex
            $url = ''
            $source = ''
            $method = ''
            $company = ''
            $title = ''
            $location = ''
            $reference = ''
            $publishedDate = ''
            $applyUrl = ''
            $linkedInUrl = ''
            $republished = $false
            $clicPostuler = $false
            $extractionWarning = ''
            $description = ''
            $htmlFilePath = ''
            $jatHtml = ''
			$jatAnalysisResult = $null
			$linkedInContentCandidates = @()
			$pendingLinkedInEvidence = $null

            if ($selected -eq 0) {
                if (-not $script:ImportedData) { throw 'Click Analyze before continuing.' }
                $company = $script:ImportedData.Company
                $title = $script:ImportedData.JobTitle
                $location = $script:ImportedData.Location
                $reference = $script:ImportedData.Reference
                $publishedDate = $script:ImportedData.PublishedDate
                $applyUrl = [string]$script:ImportedData.ApplyUrl
                $linkedInUrl = [string]$script:ImportedData.LinkedInUrl
                $republished = [bool]$script:ImportedData.Republished
                $clicPostuler = [bool]$script:ImportedData.Clic_postuler
                $extractionWarning = [string]$script:ImportedData.ExtractionWarning
                $url = $script:ImportedUrl
                $source = $script:ImportedData.Source
                $description = [string]$script:ImportedHtml
                $jatHtml = [string]$script:ImportedHtml
                $method = 'URL'
            } elseif ($selected -eq 1) {
                $description = $pasteBox.Text.Trim()
                if (-not $description) { throw 'Paste the job posting text before continuing.' }
                $title = Get-JobTitleFromText $description
                $company = Get-CompanyFromText $description
                $manualUrl = $pasteUrlBox.Text.Trim()
                if ($manualUrl) {
                    $manualUri = $null
                    if (-not [uri]::TryCreate($manualUrl, [UriKind]::Absolute, [ref]$manualUri) -or $manualUri.Scheme -notin @('http','https')) {
                        throw 'The original URL must be a valid HTTP or HTTPS address.'
                    }
                    $url = $manualUri.AbsoluteUri
                    $source = Get-SourceFromUrl $url
                }
                $method = 'Copy/paste'
            } else {
                if (-not (Test-Path -LiteralPath $fileBox.Text -PathType Leaf)) { throw 'Select an HTML or TXT file.' }
                $raw = [System.IO.File]::ReadAllText($fileBox.Text, [System.Text.Encoding]::UTF8)
                $raw = Repair-Mojibake $raw
                $extension = [IO.Path]::GetExtension($fileBox.Text).ToLowerInvariant()
                if ($extension -in @('.html','.htm')) {
                    $htmlFilePath = $fileBox.Text
                    $jatHtml = $raw
                    $job = Get-JobPostingFromHtml $raw
                    $singleFileMetadata = Get-SingleFileMetadata -Html $raw
                    # The SingleFile metadata URL is authoritative for the publisher/source.
                    # It is used only during import and is never stored in Applications.Url.
                    $url = $singleFileMetadata.Url
                    if (-not $url) { $url = Get-CanonicalUrlFromHtml $raw }
                    if (-not $url -and -not [string]::IsNullOrWhiteSpace($fileUrlBox.Text)) {
                        $manualUri = $null
                        $manualUrl = $fileUrlBox.Text.Trim()
                        if (-not [uri]::TryCreate($manualUrl, [UriKind]::Absolute, [ref]$manualUri) -or $manualUri.Scheme -notin @('http','https')) {
                            throw 'The original URL must be a valid HTTP or HTTPS address.'
                        }
                        $url = $manualUri.AbsoluteUri
                    }
                    # Re-run the same JSON-LD-first extractor used by the preview.
                    # SingleFile's original URL determines Source; canonical URL is fallback only.
                    if ($singleFileMetadata.Url) { $source = Get-SourceFromUrl $singleFileMetadata.Url }
                    elseif ($url) { $source = Get-SourceFromUrl $url }
                    $job = Get-JobPostingFromHtml -Html $raw -Url $url -Source $source
                    $description = $raw
                    $company = [string]$job.Company
                    $title = [string]$job.JobTitle
                    $location = [string]$job.Location
                    $reference = [string]$job.Reference
                    $publishedDate = [string]$job.PublishedDate
                    $applyUrl = [string]$job.ApplyUrl
                    $linkedInUrl = [string]$job.LinkedInUrl
                    $republished = [bool]$job.Republished
                    $clicPostuler = [bool]$job.Clic_postuler
                    $extractionWarning = [string]$job.ExtractionWarning
                    $source = [string]$job.Source
                } else {
                    $description = $raw
                    $title = Get-JobTitleFromText $raw
                    $company = Get-CompanyFromText $raw
                    if (-not [string]::IsNullOrWhiteSpace($fileUrlBox.Text)) {
                        $manualUri = $null
                        $manualUrl = $fileUrlBox.Text.Trim()
                        if (-not [uri]::TryCreate($manualUrl, [UriKind]::Absolute, [ref]$manualUri) -or $manualUri.Scheme -notin @('http','https')) {
                            throw 'The original URL must be a valid HTTP or HTTPS address.'
                        }
                        $url = $manualUri.AbsoluteUri
                        $source = Get-SourceFromUrl $url
                    }
                }
                $method = 'HTML capture / file'
            }
            # --------------------------------------------------
            # Prepare metadata for modular analysis only
            # --------------------------------------------------

            if (-not [string]::IsNullOrWhiteSpace($jatHtml)) {

                $isLinkedIn = (
                    $source -eq 'LinkedIn' -or
                    $url -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
                )

                $isIntervieweb = (
                    $url -match '(?i)^https?://[a-z0-9-]+\.intervieweb\.it/'
                )

                $metadataToAdd = ''

                if ($isLinkedIn) {

                    if ($jatHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-capture-source["'']') {
                        $metadataToAdd += '<meta name="jat-capture-source" content="linkedin">' + [Environment]::NewLine
                    }

                    if ($jatHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-extraction-hint["'']') {
                        $metadataToAdd += '<meta name="jat-extraction-hint" content="linkedin">' + [Environment]::NewLine
                    }
                }

                if ($isIntervieweb) {

                    if ($jatHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-association-hint["'']') {
                        $metadataToAdd += '<meta name="jat-association-hint" content="external-source">' + [Environment]::NewLine
                    }

                    if ($jatHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-partner-source["'']') {
                        $metadataToAdd += '<meta name="jat-partner-source" content="intervieweb">' + [Environment]::NewLine
                    }
                }

                if ($metadataToAdd) {

                    if ($jatHtml -match '(?i)</head\s*>') {
                        $jatHtml = [regex]::Replace(
                            $jatHtml,
                            '(?i)</head\s*>',
                            [System.Text.RegularExpressions.MatchEvaluator]{
                                param($match)
                                $metadataToAdd + $match.Value
                            },
                            1
                        )
                    }
                    else {
                        $jatHtml = $metadataToAdd + $jatHtml
                    }
                }
            }
			
            $record = [pscustomobject]@{
                Company = $company
                JobTitle = $title
                Location = $location
                Reference = $reference
                PublishedDate = $publishedDate
                CandidateDate = (Get-Date -Format 'yyyy-MM-dd')
                Source = $source
                Status = 'To review'
                RefusalBy = ''
                ImportMethod = $method
                HtmlFilePath = ''
                ApplyUrl = $applyUrl
                LinkedInUrl = $linkedInUrl
                Republished = $republished
                Clic_postuler = $clicPostuler
            }

            if ($extractionWarning -or [string]::IsNullOrWhiteSpace($title) -or [string]::IsNullOrWhiteSpace($source) -or $source -eq 'Company website') {
                $warningText = if ($extractionWarning) { $extractionWarning } else { 'Some key announcement information could not be identified (job title or source). Please check the preview and captured page.' }
                $answer = [System.Windows.MessageBox]::Show(
                    "Extraction warning:`n$warningText`n`nDo you want to continue importing this capture?",
                    'Extraction warning', 'YesNo', 'Warning'
                )
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
            }

            # France Travail may explicitly redirect to a Hellowork publication.
            # In that case it is evidence for the Hellowork application, not a second application.
            $ftPartnerEvidence = $null
            if ($source -eq 'France Travail' -and $selected -eq 2 -and $extension -in @('.html','.htm')) {
                $ftPartnerEvidence = Get-FranceTravailPartnerEvidence -Html $raw
            } elseif ($source -eq 'France Travail' -and $selected -eq 0 -and $script:ImportedHtml) {
                $ftPartnerEvidence = Get-FranceTravailPartnerEvidence -Html ([string]$script:ImportedHtml)
            }
            $isFranceTravailPartner = ($ftPartnerEvidence -and $ftPartnerEvidence.PartnerUrl -and (Get-NormalizedAnnouncementUrlKey $ftPartnerEvidence.PartnerUrl))
            $existingHellowork = $null
            if ($isFranceTravailPartner) {
                $existingHellowork = Find-HelloworkApplicationByPartnerUrl -PartnerUrl $ftPartnerEvidence.PartnerUrl
            }

            # Any LinkedIn listing with an explicit stable outbound job URL is secondary evidence
            # for the external publisher's page. Matching is exact URL-key only, never fuzzy.
            $linkedInExternalEvidence = $null
            $linkedInExternalHtml = ''
            if ($source -eq 'LinkedIn') {
                if ($selected -eq 2 -and $extension -in @('.html','.htm')) { $linkedInExternalHtml = $raw }
                elseif ($selected -eq 0 -and $script:ImportedHtml) { $linkedInExternalHtml = [string]$script:ImportedHtml }
                if ($linkedInExternalHtml) {
                    $linkedInExternalEvidence = Get-LinkedInExternalPartnerEvidence -Html $linkedInExternalHtml -LinkedInUrl ([string]$linkedInUrl)
                }
            }
            $isLinkedInExternalPartner = ($linkedInExternalEvidence -and $linkedInExternalEvidence.PartnerUrlKey)
            $existingExternalApplication = $null
			
            if ($isLinkedInExternalPartner) { $existingExternalApplication = Find-ExternalLinkedInTargetApplication -PartnerUrl $linkedInExternalEvidence.PartnerUrl 
				if ($null -ne $existingExternalApplication) {Write-Host "`n[JAT DEBUG] Existing external application:" $existingExternalApplication | Format-List * 
				}
			}
            $duplicate = if ($isFranceTravailPartner -or $isLinkedInExternalPartner) { $null } else { Find-ApplicationDuplicate -Data $record }
            if ($duplicate) {
                # For a saved-page import, discard only the newly selected capture.
                # Never delete a page already stored in the application's archive.
                if ($selected -eq 2 -and $htmlFilePath -and (Test-Path -LiteralPath $htmlFilePath -PathType Leaf)) {
                    $candidatePath = [System.IO.Path]::GetFullPath($htmlFilePath)
                    $archiveRoot = [System.IO.Path]::GetFullPath($script:SavedPostingsPath).TrimEnd('\') + '\'
                    if (-not $candidatePath.StartsWith($archiveRoot, [StringComparison]::OrdinalIgnoreCase)) {
                        Remove-Item -LiteralPath $candidatePath -Force
                    }
                }
                [System.Windows.MessageBox]::Show(
                    'This application already exists. Import cancelled. The new capture file has been deleted when applicable.',
                    'Duplicate application', 'OK', 'Information'
                ) | Out-Null
                $dialog.DialogResult = $false
                $dialog.Close()
                return
            }

            # Store the existing application ID when the user confirms enrichment.
			$enrichmentApplicationId = 0

			$potentialDuplicate = if ($isFranceTravailPartner -or $isLinkedInExternalPartner) {
				$null
			} else {
				Find-PotentialApplicationDuplicate -Data $record
			}

			if ($potentialDuplicate) {
				$answer = [System.Windows.MessageBox]::Show(
					"A record with the same job title and source already exists (ID $($potentialDuplicate.Id)), but some identifying fields are incomplete. Do you want to enrich this existing application instead of creating a new one?",
					'Possible duplicate', 'YesNo', 'Warning'
				)

				if ($answer -ne [System.Windows.MessageBoxResult]::Yes) {
					$dialog.DialogResult = $false
					$dialog.Close()
					return
				}

				$enrichmentApplicationId = [int]$potentialDuplicate.Id
			}

            if ($selected -eq 0 -and -not [string]::IsNullOrWhiteSpace($script:ImportedHtml)) {
                $storedName = '{0}.html' -f ([guid]::NewGuid().ToString('N'))
                $htmlFilePath = Get-ArchivedPostingPath -Source $source -Company $record.Company -FileName $storedName #$htmlFilePath = Get-ArchivedPostingPath -Source $source -FileName $storedName
                [System.IO.File]::WriteAllText($htmlFilePath, [string]$script:ImportedHtml, [System.Text.UTF8Encoding]::new($false))
            } elseif ($selected -eq 2 -and $htmlFilePath -and (Test-Path -LiteralPath $htmlFilePath -PathType Leaf)) {

				$sourcePath = [System.IO.Path]::GetFullPath($htmlFilePath)

				if ($enrichmentApplicationId -gt 0) {
					# Preserve the existing application archive during enrichment.
					$existingArchivePath = [string]$potentialDuplicate.HtmlFilePath

					if (
						$existingArchivePath -and
						[string]::Equals(
							$sourcePath,
							[System.IO.Path]::GetFullPath($existingArchivePath),
							[StringComparison]::OrdinalIgnoreCase
						)
					) {
						# The selected file is already the existing archive.
						$htmlFilePath = $sourcePath
					} else {
						# Keep the new capture separately without modifying its source file.
						$extension = [System.IO.Path]::GetExtension($sourcePath)
						$storedName = '{0}{1}' -f ([guid]::NewGuid().ToString('N')), $extension
						$archivePath = Get-ArchivedPostingPath -Source $source -Company $record.Company -FileName $storedName #$archivePath = Get-ArchivedPostingPath -Source $source -FileName $storedName

						Copy-Item -LiteralPath $sourcePath -Destination $archivePath -ErrorAction Stop
						$htmlFilePath = $archivePath
					}
				} else {
					# Normal import: preserve the original capture and existing archive behavior.
					$archivePath = Get-ArchivedPostingPath -Source $source -Company $record.Company -FileName ([System.IO.Path]::GetFileName($sourcePath)) #$archivePath = Get-ArchivedPostingPath -Source $source -FileName ([System.IO.Path]::GetFileName($sourcePath))

					if ([string]::Equals($sourcePath, [System.IO.Path]::GetFullPath($archivePath), [StringComparison]::OrdinalIgnoreCase)) {
						$htmlFilePath = $archivePath
					} elseif (Test-Path -LiteralPath $archivePath -PathType Leaf) {
						$sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash
						$archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash

						if ($sourceHash -ne $archiveHash) {
							throw "An archive file with the same name already exists but has different content: $archivePath. The source file was not moved. Rename or archive the existing file manually, then retry."
						}

						Remove-Item -LiteralPath $sourcePath -Force
						$htmlFilePath = $archivePath
					} else {
						[System.IO.File]::Move($sourcePath, $archivePath)
						$htmlFilePath = $archivePath
					}
				}
			} else {
                $htmlFilePath = ''
            }
            $record.HtmlFilePath = $htmlFilePath

			# --------------------------------------------------
            # Optional modular analysis (parallel migration mode)
            # --------------------------------------------------

            if (-not [string]::IsNullOrWhiteSpace($jatHtml)) {

                try {
                    $analysisJobPath = Join-Path $PSScriptRoot 'Core\AnalysisJob.psm1'

                    if (Test-Path -LiteralPath $analysisJobPath -PathType Leaf) {

                        Import-Module `
                            -Name $analysisJobPath `
                            -Force `
                            -ErrorAction Stop
							
						$recordMergerPath = Join-Path $PSScriptRoot 'Core\RecordMerger.psm1'
						
						if (-not (Test-Path -LiteralPath $recordMergerPath -PathType Leaf)) {
							throw "RecordMerger module not found: $recordMergerPath"
						}

						Import-Module `
							-Name $recordMergerPath `
							-Force `
							-ErrorAction Stop
						
						$externalSourceModulePath = Join-Path $PSScriptRoot 'Modules\Association\ExternalSource.psm1'

						if (-not (Test-Path -LiteralPath $externalSourceModulePath -PathType Leaf)) {
							throw "ExternalSource module not found: $externalSourceModulePath"
						}

						Import-Module `
							-Name $externalSourceModulePath `
							-Force `
							-ErrorAction Stop
							
                        $analysisExternalHtml = ''
                        $analysisExternalPath = ''
                        $analysisExternalUrl = ''

                        $isCurrentLinkedIn = (
                            $source -eq 'LinkedIn' -or
                            $url -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
                        )

                        # --------------------------------------------------
                        # Case 1: LinkedIn imported after the external source.
                        # --------------------------------------------------

                        if (
                            $isCurrentLinkedIn -and
                            $isLinkedInExternalPartner -and
                            $null -ne $existingExternalApplication
                        ) {

                            $analysisExternalPath = [string]$existingExternalApplication.HtmlFilePath
                            $analysisExternalUrl = [string]$linkedInExternalEvidence.PartnerUrl

                            if (
                                -not [string]::IsNullOrWhiteSpace($analysisExternalPath) -and
                                (Test-Path -LiteralPath $analysisExternalPath -PathType Leaf)
                            ) {
                                $analysisExternalHtml = [System.IO.File]::ReadAllText(
                                    $analysisExternalPath,
                                    [System.Text.Encoding]::UTF8
                                )

                                Write-Host "[JAT DEBUG] Existing external archive found."
                                Write-Host "[JAT DEBUG] External source URL: $analysisExternalUrl"
                            }
                        }

                        # --------------------------------------------------
                        # Case 2: External source imported after LinkedIn.
                        # --------------------------------------------------

                        elseif (
                            -not $isCurrentLinkedIn -and
                            -not $isFranceTravailPartner -and
                            -not [string]::IsNullOrWhiteSpace($url)
                        ) {

                            $currentUrlKey = Get-NormalizedAnnouncementUrlKey $url

                            if (-not [string]::IsNullOrWhiteSpace($currentUrlKey)) {

                                $pendingLinkedIn = @(
                                    Invoke-DbQuery `
                                        -Query "SELECT Id, SecondaryUrl, EvidenceHtmlPath, PartnerUrl FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' AND Status='Pending' ORDER BY Id DESC;" `
                                        -Parameters @{ key = $currentUrlKey }
                                )

                                if ($pendingLinkedIn.Count -eq 1) {
									$pendingLinkedInEvidence = $pendingLinkedIn[0]
                                    $pendingEvidencePath = [string]$pendingLinkedIn[0].EvidenceHtmlPath

                                    if (
                                        -not [string]::IsNullOrWhiteSpace($pendingEvidencePath) -and
                                        (Test-Path -LiteralPath $pendingEvidencePath -PathType Leaf)
                                    ) {

                                        $analysisExternalHtml = [System.IO.File]::ReadAllText(
                                            $pendingEvidencePath,
                                            [System.Text.Encoding]::UTF8
                                        )

                                        $analysisExternalPath = $pendingEvidencePath
                                        $analysisExternalUrl = [string]$pendingLinkedIn[0].SecondaryUrl

                                        Write-Host "[JAT DEBUG] Pending LinkedIn archive found."
                                        Write-Host "[JAT DEBUG] LinkedIn source URL: $analysisExternalUrl"
                                    }
                                    else {
                                        Write-Warning "[JAT Analysis] Pending LinkedIn archive was not found: $pendingEvidencePath"
                                    }
                                }
                            }
                        }
						
						# --------------------------------------------------
                        # Search external applications by LinkedIn description content
                        # when no exact URL archive was loaded.
                        # --------------------------------------------------

                        $linkedInContentCandidates = @()

                        if (
                            $isCurrentLinkedIn -and
                            [string]::IsNullOrWhiteSpace($analysisExternalHtml) -and
                            -not [string]::IsNullOrWhiteSpace($jatHtml)
                        ) {
                            try {
                                $linkedInContentCandidates = @(
                                    Find-ExternalLinkedInContentCandidates `
                                        -LinkedInHtml $jatHtml
                                )

                                if ($linkedInContentCandidates.Count -gt 0) {

                                    Write-Host (
                                        "[JAT DEBUG] External application content candidates found: {0}" -f
                                        $linkedInContentCandidates.Count
                                    )

                                    foreach ($candidate in $linkedInContentCandidates) {
                                        Write-Host (
                                            "  Application ID: {0} | Company: {1} | Job title: {2} | Common passages: {3}" -f
                                            $candidate.ApplicationId,
                                            $candidate.Company,
                                            $candidate.JobTitle,
                                            @($candidate.CommonPassages).Count
                                        )
                                    }

                                    if ($linkedInContentCandidates.Count -eq 1) {

                                        $candidate = $linkedInContentCandidates[0]
                                        $candidatePath = [string]$candidate.HtmlFilePath

                                        if (
                                            -not [string]::IsNullOrWhiteSpace($candidatePath) -and
                                            (Test-Path -LiteralPath $candidatePath -PathType Leaf)
                                        ) {
                                            $analysisExternalHtml = [System.IO.File]::ReadAllText(
                                                $candidatePath,
                                                [System.Text.Encoding]::UTF8
                                            )

                                            $analysisExternalPath = $candidatePath

                                            $externalMetadata = Get-SingleFileMetadata `
                                                -Html $analysisExternalHtml

                                            $analysisExternalUrl = [string]$externalMetadata.Url

                                            if ([string]::IsNullOrWhiteSpace($analysisExternalUrl)) {
                                                $analysisExternalUrl = Get-CanonicalUrlFromHtml `
                                                    $analysisExternalHtml
                                            }

                                            if ([string]::IsNullOrWhiteSpace($analysisExternalUrl)) {
                                                $analysisExternalUrl = [string]$candidate.ApplyUrl
                                            }

                                            Write-Host (
                                                "[JAT DEBUG] Unique external content candidate loaded. Application ID: {0}" -f
                                                $candidate.ApplicationId
                                            )
                                        }
                                        else {
                                            Write-Warning (
                                                "[JAT Analysis] External application archive not found: {0}" -f
                                                $candidatePath
                                            )
                                        }
                                    }
                                    else {
                                        Write-Warning (
                                            "[JAT Analysis] Multiple external content candidates found. No secondary capture loaded."
                                        )
                                    }
                                }
                            }
                            catch {
                                Write-Warning (
                                    "[JAT Analysis] External content comparison failed: $($_.Exception.Message)"
                                )
                            }
                        }
						
                        # --------------------------------------------------
                        # Prepare metadata for the secondary capture.
                        # The archived file itself is never modified.
                        # --------------------------------------------------

                        if (-not [string]::IsNullOrWhiteSpace($analysisExternalHtml)) {

                            $externalMetadataToAdd = ''

                            $externalIsLinkedIn = (
                                $analysisExternalUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
                            )

                            $externalIsIntervieweb = (
                                $analysisExternalUrl -match '(?i)^https?://[a-z0-9-]+\.intervieweb\.it/'
                            )

                            if ($externalIsLinkedIn) {

                                if ($analysisExternalHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-capture-source["'']') {
                                    $externalMetadataToAdd += '<meta name="jat-capture-source" content="linkedin">' + [Environment]::NewLine
                                }

                                if ($analysisExternalHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-extraction-hint["'']') {
                                    $externalMetadataToAdd += '<meta name="jat-extraction-hint" content="linkedin">' + [Environment]::NewLine
                                }
                            }

                            if ($externalIsIntervieweb) {

                                if ($analysisExternalHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-association-hint["'']') {
                                    $externalMetadataToAdd += '<meta name="jat-association-hint" content="external-source">' + [Environment]::NewLine
                                }

                                if ($analysisExternalHtml -notmatch '(?i)<meta\b[^>]*\bname=["'']jat-partner-source["'']') {
                                    $externalMetadataToAdd += '<meta name="jat-partner-source" content="intervieweb">' + [Environment]::NewLine
                                }
                            }

                            if ($externalMetadataToAdd) {

                                if ($analysisExternalHtml -match '(?i)</head\s*>') {
                                    $analysisExternalHtml = [regex]::Replace(
                                        $analysisExternalHtml,
                                        '(?i)</head\s*>',
                                        [System.Text.RegularExpressions.MatchEvaluator]{
                                            param($match)
                                            $externalMetadataToAdd + $match.Value
                                        },
                                        1
                                    )
                                }
                                else {
                                    $analysisExternalHtml = $externalMetadataToAdd + $analysisExternalHtml
                                }
                            }
                        }

                        # --------------------------------------------------
                        # Execute modular analysis.
                        # --------------------------------------------------

                        Write-Host "[JAT DEBUG] Invoke-JatAnalysisJob called at $(Get-Date -Format 'HH:mm:ss')"
                        Write-Host "[JAT DEBUG] Current source: $source"
                        Write-Host "[JAT DEBUG] Current URL: $url"
                        Write-Host "[JAT DEBUG] Secondary capture available: $(-not [string]::IsNullOrWhiteSpace($analysisExternalHtml))"

                        $analysisParameters = @{
                            Html = $jatHtml
                            SourcePath = $htmlFilePath
                            SourceUrl = $url
                            ProjectRoot = $PSScriptRoot
                        }

                        if (-not [string]::IsNullOrWhiteSpace($analysisExternalHtml)) {

                            $analysisParameters.ExternalHtml = $analysisExternalHtml
                            $analysisParameters.ExternalSourcePath = $analysisExternalPath
                            $analysisParameters.ExternalSourceUrl = $analysisExternalUrl
                        }

                        $jatAnalysisResult = Invoke-JatAnalysisJob @analysisParameters
						
Write-Host "`n[JAT DEBUG] External association decision:" -ForegroundColor Cyan

$debugExternalResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Association.ExternalSource'

if ($null -ne $debugExternalResult) {
    $debugExternalResult.Data | ConvertTo-Json -Depth 20 | Write-Host
}else {    Write-Host "No external association result." }
$linkedinResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Extraction.LinkedIn'
                        $externalAssociationResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Association.ExternalSource'

						Write-Host "`n[JAT DEBUG] Complete LinkedIn data:" -ForegroundColor Cyan

						if ($null -ne $linkedinResult) {
							$linkedinResult.Data | ConvertTo-Json -Depth 20 | Write-Host
						}
						else {
							Write-Host "No LinkedIn extraction result."
						}

						Write-Host "`n[JAT DEBUG] External association data:" -ForegroundColor Cyan

						if ($null -ne $externalAssociationResult) {
							$externalAssociationResult.Data | ConvertTo-Json -Depth 20 | Write-Host
						}
						else {
							Write-Host "No external association result."
						}
						
                        Write-Host "[JAT DEBUG] Analysis result:"
                        $jatAnalysisResult | Format-List * | Out-String | Write-Host
						
						Write-Host "`n[JAT DEBUG] Full error details:" -ForegroundColor Yellow

						if ($null -ne $jatAnalysisResult.Error) {

							$jatAnalysisResult.Error |
								Format-List * -Force |
								Out-String |
								Write-Host

							Write-Host "[JAT DEBUG] Error type:"
							Write-Host $jatAnalysisResult.Error.GetType().FullName

							if ($jatAnalysisResult.Error.Exception) {
								Write-Host "[JAT DEBUG] Exception details:"
								$jatAnalysisResult.Error.Exception |
									Format-List * -Force |
									Out-String |
									Write-Host
							}
						}
						else {
							Write-Host "No error object returned."
						}

						Write-Host "`n[JAT DEBUG] Full diagnostics:" -ForegroundColor Yellow

						foreach ($diagnostic in $jatAnalysisResult.Diagnostics) {
							Write-Host $diagnostic
						}
                        Write-Host "[JAT DEBUG] Module results:"
                        $jatAnalysisResult.Results | Format-List * | Out-String | Write-Host

                        foreach ($diagnostic in $jatAnalysisResult.Diagnostics) {
                            Write-Verbose "[JAT Analysis] $diagnostic"
                        }

                        if (-not $jatAnalysisResult.Success) {
                            Write-Warning "[JAT Analysis] Modular analysis was unsuccessful: $($jatAnalysisResult.Error)"
                        }

                        if ($jatAnalysisResult.RequiresLegacyFallback) {
                            Write-Verbose "[JAT Analysis] Legacy extraction remains authoritative."
                        }
						# --------------------------------------------------
                        # Merge validated modular extraction into the record.
                        # --------------------------------------------------

                        if (-not $jatAnalysisResult.RequiresLegacyFallback) {
                            try {
                                $mergeResult = Invoke-JatRecordMerge `
                                    -Record $record `
                                    -AnalysisResult $jatAnalysisResult

                                if ($null -ne $mergeResult -and $null -ne $mergeResult.Record) {
                                    $record = $mergeResult.Record

                                    if ($mergeResult.Applied) {
                                        Write-Host "[JAT MERGE] Modular data applied." -ForegroundColor Green
                                        Write-Host "[JAT MERGE] Updated fields: $($mergeResult.UpdatedFields -join ', ')"
                                    }
                                    else {
                                        Write-Host "[JAT MERGE] No modular data applied."
                                    }

                                    if ($mergeResult.IgnoredFields.Count -gt 0) {
                                        Write-Host "[JAT MERGE] Ignored fields: $($mergeResult.IgnoredFields -join ', ')"
                                    }

                                    foreach ($diagnostic in $mergeResult.Diagnostics) {
                                        Write-Verbose "[JAT MERGE] $diagnostic"
                                    }
                                }
                            }
                            catch {
                                Write-Warning "[JAT MERGE] Merge failed. Legacy record remains authoritative. $($_.Exception.Message)"
                            }
                        }
                    }
                    else {
                        Write-Warning "[JAT Analysis] AnalysisJob.psm1 not found: $analysisJobPath"
                    }
                }
                catch {
                    Write-Warning "[JAT Analysis] Parallel analysis failed. Legacy import will continue. $($_.Exception.Message)"
                }
            }
			
            if ($isFranceTravailPartner) {
                Save-FranceTravailPartnerEvidence -Evidence $ftPartnerEvidence -FranceTravailUrl $url -ArchivedHtmlPath $htmlFilePath -Application $existingHellowork
                if ($existingHellowork) {
                    [System.Windows.MessageBox]::Show(
                        "France Travail publication linked to the existing Hellowork application (ID $($existingHellowork.Id)). No second application was created.",
                        'Publication linked', 'OK', 'Information'
                    ) | Out-Null
                } else {
                    [System.Windows.MessageBox]::Show(
                        'France Travail capture archived as a pending Hellowork association. No application was created. When the matching Hellowork capture is imported, the association will be completed automatically.',
                        'Association pending', 'OK', 'Information'
                    ) | Out-Null
                }
            } elseif ($isLinkedInExternalPartner) {

				# --------------------------------------------------
				# LinkedIn content-based association with an existing
				# external application.
				# --------------------------------------------------

				$contentCandidate = $null
				$linkedinData = $null
				$contentAssociationConfirmed = $false
				
				$jatAnalysisResult | Format-List * -Force
				$jatAnalysisResult.Results.GetType().FullName
				$jatAnalysisResult.Results | Select-Object ModuleId, Status
				
				if ($null -ne $jatAnalysisResult) {
$linkedinResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Extraction.LinkedIn'
                    $externalAssociationResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Association.ExternalSource'

					$associationDecision = ''

					if ($null -ne $externalAssociationResult) {
						$associationDecision = [string]$externalAssociationResult.Data.Decision
					}

					# Case 1: exact external URL match.
					if (
						$associationDecision -eq 'ExplicitExternalMatch' -and
						$null -ne $existingExternalApplication -and
						[int]$existingExternalApplication.Id -gt 0
					) {
						$contentCandidate = [PSCustomObject]@{
							ApplicationId = [int]$existingExternalApplication.Id
							Company       = [string]$existingExternalApplication.Company
							JobTitle      = [string]$existingExternalApplication.JobTitle
							Location      = [string]$existingExternalApplication.Location
							CommonPassages = @()
						}
					}
					# Case 2: content-based match.
					elseif (
						$associationDecision -eq 'ContentMatchCandidate' -and
						$linkedInContentCandidates.Count -eq 1
					) {
						$contentCandidate = $linkedInContentCandidates[0]
					}

					$isValidContentCandidate = (
						$null -ne $contentCandidate -and
						[int]$contentCandidate.ApplicationId -gt 0 -and
						$null -ne $linkedinResult -and
						$null -ne $externalAssociationResult
					)

					if ($isValidContentCandidate) {

						$linkedinData = $linkedinResult.Data

						$companyName = [string]$linkedinData.Company
						$jobTitle = [string]$linkedinData.JobTitle
						$externalCompany = [string]$contentCandidate.Company
						$externalJobTitle = [string]$contentCandidate.JobTitle
						if ($associationDecision -eq 'ExplicitExternalMatch') {
							$associationEvidenceDescription = 'Exact external URL match confirmed.'
						}else {
							$passageCount = @($contentCandidate.CommonPassages).Count
							$associationEvidenceDescription = "Common passages found: $passageCount"
						}
						$existingApplicationId = [int]$contentCandidate.ApplicationId

						$linkedInLocation = [string]$linkedinData.Location
						$externalLocation = [string]$contentCandidate.Location

						# Compare city names only, ignoring accents and casing.
						$linkedInCity = ($linkedInLocation -split ',')[0].Trim()
						$externalCity = ($externalLocation -split ',')[0].Trim()

						$normalizeCity = {
							param([string]$City)

							if ([string]::IsNullOrWhiteSpace($City)) {
								return ''
							}

							$normalized = $City.Trim().ToLowerInvariant().Normalize(
								[System.Text.NormalizationForm]::FormD
							)

							$normalized = [regex]::Replace(
								$normalized,
								'\p{Mn}',
								''
							)

							return $normalized
						}

						$normalizedLinkedInCity = & $normalizeCity $linkedInCity
						$normalizedExternalCity = & $normalizeCity $externalCity

						if (-not $normalizedLinkedInCity -or -not $normalizedExternalCity) {
							$locationCoherence = 'Unknown - location unavailable'
						}
						elseif ($normalizedLinkedInCity -eq $normalizedExternalCity) {
							$locationCoherence = 'Consistent'
						}
						else {
							$locationCoherence = 'Different locations'
						}
						
						
						
# --------------------------------------------------
# Custom LinkedIn association confirmation window.
# --------------------------------------------------

$associationXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Confirm LinkedIn association"
        Width="570"
        SizeToContent="Height"
        MinHeight="400"
        WindowStartupLocation="CenterOwner"
        ResizeMode="NoResize"
        Background="#F8FAFC">

    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0">
            <TextBlock Text="LinkedIn association"
                       FontSize="19"
                       FontWeight="Bold"
                       Margin="0,0,0,12"/>

            <TextBlock Text="A LinkedIn publication appears to describe the same job announcement as an existing external application."
                       TextWrapping="Wrap"
                       Margin="0,0,0,14"/>
        </StackPanel>

        <Border Grid.Row="1"
                BorderBrush="#D0D5DD"
                BorderThickness="1"
                CornerRadius="5"
                Padding="12"
                Margin="0,0,0,12"
                Background="White">

            <StackPanel>
                <TextBlock Text="EXISTING APPLICATION"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="ExistingCompany" TextWrapping="Wrap"/>
                <TextBlock x:Name="ExistingTitle" TextWrapping="Wrap"/>
                <TextBlock x:Name="ExistingId"/>
                <TextBlock x:Name="ExistingLocation"
                           TextWrapping="Wrap"
                           Margin="0,0,0,8"/>

                <Separator Margin="0,4,0,8"/>

                <TextBlock Text="LINKEDIN PUBLICATION"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="LinkedInCompany" TextWrapping="Wrap"/>
                <TextBlock x:Name="LinkedInTitle" TextWrapping="Wrap"/>
                <TextBlock x:Name="LinkedInLocation"
                           TextWrapping="Wrap"/>

                <Separator Margin="0,8,0,8"/>

                <TextBlock Text="EXTERNAL SOURCE"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="ExternalSourceName"
                           TextWrapping="Wrap"/>

                <TextBlock x:Name="ExternalSourceUrl"
                           TextWrapping="Wrap"
                           Foreground="#1570EF"/>
            </StackPanel>
        </Border>

        <Border Grid.Row="2"
                x:Name="LocationWarningBorder"
                BorderThickness="1"
                CornerRadius="5"
                Padding="12"
                Margin="0,0,0,12"
                Background="#FFF7ED"
                BorderBrush="#F59E0B">

            <StackPanel>
                <TextBlock x:Name="LocationWarningTitle"
                           FontSize="15"
                           FontWeight="Bold"
                           Foreground="#B45309"
                           TextWrapping="Wrap"/>

                <TextBlock x:Name="LocationWarningDetails"
                           Foreground="#92400E"
                           TextWrapping="Wrap"
                           Margin="0,6,0,0"/>
            </StackPanel>
        </Border>

        <StackPanel Grid.Row="3">
            <TextBlock x:Name="AssociationDetails"
                       TextWrapping="Wrap"
                       Margin="0,0,0,14"/>

            <StackPanel Orientation="Horizontal"
                        HorizontalAlignment="Right">
                <Button x:Name="NoButton"
                        Content="No"
                        Width="100"
                        Height="32"
                        Margin="0,0,8,0"
                        IsCancel="True"/>

                <Button x:Name="YesButton"
                        Content="Yes"
                        Width="120"
                        Height="32"
                        IsDefault="True"
                        Background="#1570EF"
                        Foreground="White"
                        BorderThickness="0"/>
            </StackPanel>
        </StackPanel>
    </Grid>
</Window>
'@

$associationReader = New-Object System.Xml.XmlNodeReader ([xml]$associationXaml)
$associationDialog = [Windows.Markup.XamlReader]::Load($associationReader)
$associationDialog.Owner = $dialog
$associationDialog.FontSize = 14

# Existing application information.
$associationDialog.FindName('ExistingCompany').Text = "Company: $externalCompany"
$associationDialog.FindName('ExistingTitle').Text = "Job title: $externalJobTitle"
$associationDialog.FindName('ExistingId').Text = "Application ID: $existingApplicationId"
$associationDialog.FindName('ExistingLocation').Text = "Location: $externalLocation"

# LinkedIn publication information.
$associationDialog.FindName('LinkedInCompany').Text = "Company: $companyName"
$associationDialog.FindName('LinkedInTitle').Text = "Job title: $jobTitle"
$associationDialog.FindName('LinkedInLocation').Text = "Location: $linkedInLocation"

# External source information.
$externalSource = $externalAssociationResult.Data.ExternalSource

if ($null -ne $externalSource) {
    $associationDialog.FindName('ExternalSourceName').Text = "Source: $($externalSource.Source)"
    $associationDialog.FindName('ExternalSourceUrl').Text = [string]$externalSource.SourceUrl
}else {
    $associationDialog.FindName('ExternalSourceName').Text = 'Source: Not available'
    $associationDialog.FindName('ExternalSourceUrl').Text = ''
}

# Location comparison.
$warningTitle = $associationDialog.FindName('LocationWarningTitle')
$warningDetails = $associationDialog.FindName('LocationWarningDetails')
$warningBorder = $associationDialog.FindName('LocationWarningBorder')

if ($locationCoherence -eq 'Different locations') {
	
	$associationDialog.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFF7ED')
    $warningTitle.Text = "⚠ WARNING: DIFFERENT LOCATIONS"
    $warningDetails.Text = "The existing application and the LinkedIn publication indicate different cities. Check carefully before associating them."
	$warningDetails.FontSize = 14
	$warningDetails.FontWeight = [System.Windows.FontWeights]::SemiBold

}
elseif ($locationCoherence -eq 'Consistent') {

    $warningTitle.Text = "✓ LOCATIONS MATCH"
    $warningTitle.Foreground = [System.Windows.Media.Brushes]::DarkGreen

    $warningDetails.Text = "Both publications indicate the same city."

    $warningBorder.Background = [System.Windows.Media.Brushes]::Honeydew
    $warningBorder.BorderBrush = [System.Windows.Media.Brushes]::ForestGreen

}
else {

    $warningTitle.Text = "⚠ LOCATION COULD NOT BE VERIFIED"
    $warningDetails.Text = "At least one publication does not provide a usable location. Please check manually."

}

$associationDialog.FindName('AssociationDetails').Text = @"
$associationEvidenceDescription

If you accept:
- The existing application will be retained.
- Empty Company, Location and LinkedInUrl fields will be completed.
- The LinkedIn evidence will be linked to the existing application.
- Both HTML archives will be preserved.
- No second application will be created.

If you decline, the LinkedIn evidence will remain pending and separate.
"@

# Button actions.
$associationDialog.FindName('YesButton').Add_Click({
    $associationDialog.DialogResult = $true
})

$associationDialog.FindName('NoButton').Add_Click({
    $associationDialog.DialogResult = $false
})

$contentAssociationConfirmed = [bool]$associationDialog.ShowDialog()
				}
			}

			# --------------------------------------------------
			# Save LinkedIn evidence first as pending.
			# Confirmation, if accepted, will perform the actual
			# association.
			# --------------------------------------------------

			Save-LinkedInExternalEvidence `
				-Evidence $linkedInExternalEvidence `
				-ArchivedHtmlPath $htmlFilePath `
				-Application $null

			if ($contentAssociationConfirmed) {

				try {

					# Retrieve the evidence ID created or updated above.
					$evidenceKey = [string]$linkedInExternalEvidence.PartnerUrlKey

					$savedEvidence = @(
						Invoke-DbQuery `
							-Query "SELECT Id FROM AnnouncementLinks WHERE PartnerUrlKey=@key AND SecondarySource='LinkedIn' ORDER BY Id DESC LIMIT 1;" `
							-Parameters @{ key = $evidenceKey }
					)

					if ($savedEvidence.Count -eq 0) {
						throw 'The LinkedIn evidence was saved, but its database ID could not be retrieved.'
					}

					$announcementLinkId = [int]$savedEvidence[0].Id

					Confirm-LinkedInContentAssociation `
						-ApplicationId $existingApplicationId `
						-AnnouncementLinkId $announcementLinkId `
						-LinkedInData $linkedinData `
						-LinkedInUrlFallback ([string]$linkedInExternalEvidence.LinkedInUrl)

					[System.Windows.MessageBox]::Show(
						"LinkedIn evidence successfully associated with existing application ID $existingApplicationId.`n`nBoth HTML archives have been preserved.",
						'Association completed',
						'OK',
						'Information'
					) | Out-Null
				}
				catch {

					Write-Warning (
						"[JAT Association] LinkedIn content association failed: $($_.Exception.Message)"
					)

					[System.Windows.MessageBox]::Show(
						"The LinkedIn evidence was archived, but its association could not be completed.`n`n$($_.Exception.Message)",
						'Association failed',
						'OK',
						'Warning'
					) | Out-Null
				}
			}
			elseif ($null -ne $contentCandidate -and $isValidContentCandidate) {

				[System.Windows.MessageBox]::Show(
					'The LinkedIn evidence has been archived as pending. The existing application has not been modified.',
					'Association declined',
					'OK',
					'Information'
				) | Out-Null
			}
			elseif ($existingExternalApplication) {

				[System.Windows.MessageBox]::Show(
					"LinkedIn publication linked to the existing external application (ID $($existingExternalApplication.Id)). No second application was created; both HTML archives are retained.",
					'Publication linked',
					'OK',
					'Information'
				) | Out-Null
			}
			else {

				[System.Windows.MessageBox]::Show(
					'LinkedIn capture archived as a pending external association. No application was created.',
					'Association pending',
					'OK',
					'Information'
				) | Out-Null
			}
		        } else {

            if ($enrichmentApplicationId -gt 0) {

                # Enrich the existing application without creating a new row.
                Update-ExistingApplication `
                    -ApplicationId $enrichmentApplicationId `
                    -Data $record

                [System.Windows.MessageBox]::Show(
                    "Existing application ID $enrichmentApplicationId successfully enriched.`n`nExisting information and the original HTML archive have been preserved. No new application was created.",
                    'Application enriched',
                    'OK',
                    'Information'
                ) | Out-Null
            }
            else {

                $newApplicationId = Add-Application -Data $record

                if ($newApplicationId -gt 0) {
        # --------------------------------------------------
        # Confirm LinkedIn content-based association.
        # --------------------------------------------------

                if ($null -ne $jatAnalysisResult) {
$linkedinResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Extraction.LinkedIn'
            $externalAssociationResult = Get-JatAnalysisModuleResult -AnalysisResult $jatAnalysisResult -ModuleId 'Association.ExternalSource'

            $associationDecision = ''

            if ($null -ne $externalAssociationResult) {
                $associationDecision = [string]$externalAssociationResult.Data.Decision
            }

            $contentCandidate = $null

            # Case 1: exact external URL match.
            if (
                $associationDecision -eq 'ExplicitExternalMatch' -and
                $null -ne $pendingLinkedInEvidence
            ) {
                $contentCandidate = [PSCustomObject]@{
                    AnnouncementLinkId = [int]$pendingLinkedInEvidence.Id
                    ApplicationId      = $null
                    SecondaryUrl       = [string]$pendingLinkedInEvidence.SecondaryUrl
                    CommonPassages     = @()
                }
            }

            # Case 2: content-based match.
            elseif (
                $associationDecision -eq 'ContentMatchCandidate' -and
                $linkedInContentCandidates.Count -eq 1
            ) {
                $contentCandidate = $linkedInContentCandidates[0]
            }

            $isValidContentCandidate = (
                $null -ne $linkedinResult -and
                $null -ne $externalAssociationResult -and
                $null -ne $contentCandidate -and
                [int]$contentCandidate.AnnouncementLinkId -gt 0 -and
                $null -eq $contentCandidate.ApplicationId
            )

            if ($isValidContentCandidate) {

                $linkedinData = $linkedinResult.Data

                $companyName = [string]$linkedinData.Company
                $jobTitle = [string]$linkedinData.JobTitle
                
				$associationEvidenceDescription = ''

				if ($associationDecision -eq 'ExplicitExternalMatch') {
					$associationEvidenceDescription = 'Exact external URL match confirmed.'
				}
				else {
					$passageCount = @($contentCandidate.CommonPassages).Count
					$associationEvidenceDescription = "Common passages found: $passageCount"
				}

                $confirmationMessage = @"
A LinkedIn publication appears to describe the same job announcement as the external page you are importing.

LinkedIn company: $companyName
LinkedIn job title: $jobTitle
Evidence: $associationEvidenceDescription

Do you want to associate this LinkedIn evidence with the new application (ID $newApplicationId)?

If you accept:
- Empty Company, Location and LinkedInUrl fields will be completed.
- The LinkedIn evidence will be linked to this application.
- Both HTML archives will be preserved.

If you decline, the application and LinkedIn evidence will remain separate.
"@

                $answer = [System.Windows.MessageBox]::Show(
                    $confirmationMessage,
                    'Confirm LinkedIn association',
                    'YesNo',
                    'Question'
                )

                if ($answer -eq [System.Windows.MessageBoxResult]::Yes) {

                    try {
                        $associationResult = Confirm-LinkedInContentAssociation `
                            -ApplicationId $newApplicationId `
                            -AnnouncementLinkId $contentCandidate.AnnouncementLinkId `
                            -LinkedInData $linkedinData `
                            -LinkedInUrlFallback ([string]$contentCandidate.SecondaryUrl)

                        if ($associationResult.Success) {
                            [System.Windows.MessageBox]::Show(
                                "LinkedIn evidence successfully associated with application ID $newApplicationId.",
                                'Association completed',
                                'OK',
                                'Information'
                            ) | Out-Null
                        }
                    }
                    catch {
                        Write-Warning (
                            "[JAT Association] LinkedIn content association failed: $($_.Exception.Message)"
                        )

                        [System.Windows.MessageBox]::Show(
                            "The application was created, but the LinkedIn association could not be completed.`n`n$($_.Exception.Message)",
                            'Association failed',
                            'OK',
                            'Warning'
                        ) | Out-Null
                    }
                }
            }
        }

        # --------------------------------------------------
        # Link pending France Travail evidence.
        # --------------------------------------------------

        if ($source -eq 'Hellowork' -and $url) {
            $linkedCount = Link-PendingFranceTravailEvidence `
                -ApplicationId $newApplicationId `
                -HelloworkUrl $url

            if ($linkedCount -gt 0) {
                [System.Windows.MessageBox]::Show(
                    "$linkedCount pending France Travail publication(s) linked to this Hellowork application.",
                    'Publications linked',
                    'OK',
                    'Information'
                ) | Out-Null
            }
        }

    }    
				}
			}
            $dialog.DialogResult = $true
            $dialog.Close()
        } catch {
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Import failed', 'OK', 'Warning') | Out-Null
        }
    })

    $null = $dialog.ShowDialog()
    Refresh-Grid
}

function Show-ManualEntryDialog {
    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add application manually" Height="650" Width="720"
        MinHeight="580" MinWidth="620" WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="150"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TextBlock Grid.Row="0" Grid.ColumnSpan="2" Text="Required fields are marked with *. The HTML page is required and will be archived with this application." TextWrapping="Wrap" Foreground="#667085" Margin="0,0,0,16"/>
      <TextBlock Grid.Row="1" Text="Job title *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualJobTitle" Grid.Row="1" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="2" Text="Company" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualCompany" Grid.Row="2" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="3" Text="Location" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualLocation" Grid.Row="3" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="4" Text="Reference" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualReference" Grid.Row="4" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="5" Text="Published date" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualPublishedDate" Grid.Row="5" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="Optional; format français JJ/MM/AAAA, par exemple 03/11/2026"/>
      <TextBlock Grid.Row="6" Text="Candidate date *" VerticalAlignment="Center" Margin="0,5"/>
      <DatePicker x:Name="ManualCandidateDate" Grid.Row="6" Grid.Column="1" Height="30" Margin="0,4" SelectedDateFormat="Short"/>
      <TextBlock Grid.Row="7" Text="Source *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualSource" Grid.Row="7" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="For example: Apec, Hellowork, Indeed, France Travail"/>
      <StackPanel Grid.Row="8" Grid.ColumnSpan="2" Margin="0,12,0,0">
        <TextBlock Text="Job posting HTML file (.htm / .html) *" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <DockPanel>
          <Button x:Name="ManualBrowseButton" Content="Browse..." Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
          <TextBox x:Name="ManualHtmlPath" Height="30" IsReadOnly="True" VerticalContentAlignment="Center"/>
        </DockPanel>
      </StackPanel>
    </Grid>
    <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="ManualCancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="ManualSaveButton" Content="Save application" Width="150" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $dialog = [Windows.Markup.XamlReader]::Load($reader)
    $dialog.Owner = $script:Window

    $jobTitleBox = $dialog.FindName('ManualJobTitle')
    $companyBox = $dialog.FindName('ManualCompany')
    $locationBox = $dialog.FindName('ManualLocation')
    $referenceBox = $dialog.FindName('ManualReference')
    $publishedDateBox = $dialog.FindName('ManualPublishedDate')
    $candidateDatePicker = $dialog.FindName('ManualCandidateDate')
    $sourceBox = $dialog.FindName('ManualSource')
    $htmlPathBox = $dialog.FindName('ManualHtmlPath')

    $candidateDatePicker.SelectedDate = (Get-Date).Date

    $dialog.FindName('ManualBrowseButton').Add_Click({
        $picker = New-Object Microsoft.Win32.OpenFileDialog
        $picker.Title = 'Select the saved job posting HTML page'
        $picker.Filter = 'HTML pages (*.htm;*.html)|*.htm;*.html|All files (*.*)|*.*'
        $picker.CheckFileExists = $true
        if (Test-Path -LiteralPath $script:SavedPagesPath -PathType Container) {
            $picker.InitialDirectory = $script:SavedPagesPath
        }
        if ($picker.ShowDialog($dialog)) { $htmlPathBox.Text = $picker.FileName }
    })

    $dialog.FindName('ManualCancelButton').Add_Click({ $dialog.DialogResult = $false; $dialog.Close() })
    $dialog.FindName('ManualSaveButton').Add_Click({
        try {
            $title = $jobTitleBox.Text.Trim()
            $source = $sourceBox.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($title)) { throw 'Job title is required.' }
            if (-not $candidateDatePicker.SelectedDate) { throw 'Candidate date is required.' }
            if ([string]::IsNullOrWhiteSpace($source)) { throw 'Source is required.' }

            $sourcePath = $htmlPathBox.Text.Trim()
            if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw 'Select the HTML file for this job posting.' }
            $extension = [System.IO.Path]::GetExtension($sourcePath).ToLowerInvariant()
            if ($extension -notin @('.htm', '.html')) { throw 'The selected file must have an .htm or .html extension.' }

            $record = [pscustomobject]@{
                Company = $companyBox.Text.Trim()
                JobTitle = $title
                Location = $locationBox.Text.Trim()
                Reference = $referenceBox.Text.Trim()
                PublishedDate = ConvertTo-StorageDate -DateText $publishedDateBox.Text.Trim() -AllowEmpty -FieldLabel 'Published date'
                CandidateDate = ([datetime]$candidateDatePicker.SelectedDate).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                Source = $source
                Status = 'To review'
                RefusalBy = ''
                ImportMethod = 'Manual'
                HtmlFilePath = ''
            }

            $duplicate = Find-ApplicationDuplicate -Data $record
            if ($duplicate) {
                $candidatePath = [System.IO.Path]::GetFullPath($sourcePath)
                $archiveRoot = [System.IO.Path]::GetFullPath($script:SavedPostingsPath).TrimEnd('\') + '\'
                if (-not $candidatePath.StartsWith($archiveRoot, [StringComparison]::OrdinalIgnoreCase)) {
                    Remove-Item -LiteralPath $candidatePath -Force
                }
                [System.Windows.MessageBox]::Show(
                    'This application already exists. Manual entry cancelled. The selected new HTML file has been deleted.',
                    'Duplicate application', 'OK', 'Information'
                ) | Out-Null
                $dialog.DialogResult = $false
                $dialog.Close()
                return
            }

            $potentialDuplicate = Find-PotentialApplicationDuplicate -Data $record
            if ($potentialDuplicate) {
                $answer = [System.Windows.MessageBox]::Show(
                    "A record with the same job title and source already exists (ID $($potentialDuplicate.Id)), but some identifying fields are incomplete. Save this entry anyway?",
                    'Possible duplicate', 'YesNo', 'Warning'
                )
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
            }

            # Move the original capture unchanged into the application's archive.
            $sourcePath = [System.IO.Path]::GetFullPath($sourcePath)
            $archivePath = Get-ArchivedPostingPath -Source $source -Company $record.Company -FileName ([System.IO.Path]::GetFileName($sourcePath)) #$archivePath = Get-ArchivedPostingPath -Source $source -FileName ([System.IO.Path]::GetFileName($sourcePath))
            if ([string]::Equals($sourcePath, [System.IO.Path]::GetFullPath($archivePath), [StringComparison]::OrdinalIgnoreCase)) {
                $htmlFilePath = $archivePath
            } elseif (Test-Path -LiteralPath $archivePath -PathType Leaf) {
                $sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash
                $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
                if ($sourceHash -ne $archiveHash) {
                    throw "An archive file with the same name already exists but has different content: $archivePath. The source file was not moved. Rename or archive the existing file manually, then retry."
                }
                Remove-Item -LiteralPath $sourcePath -Force
                $htmlFilePath = $archivePath
            } else {
                [System.IO.File]::Move($sourcePath, $archivePath)
                $htmlFilePath = $archivePath
            }

            $record.HtmlFilePath = $htmlFilePath
            Add-Application -Data $record
            $dialog.DialogResult = $true
            $dialog.Close()
        } catch {
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Manual entry failed', 'OK', 'Warning') | Out-Null
        }
    })

    $null = $dialog.ShowDialog()
    Refresh-Grid
}

function Show-EditApplicationDialog {
    $selected = $script:Grid.SelectedItem
    if (-not $selected) {
        [System.Windows.MessageBox]::Show('Select an application to edit.', 'No application selected', 'OK', 'Information') | Out-Null
        return
    }

    $current = Invoke-DbQuery -Query @'
SELECT Id, Company, JobTitle, Location, Reference, PublishedDate, CandidateDate, Source, HtmlFilePath
FROM Applications WHERE Id = @id;
'@ -Parameters @{ id = [int]$selected.Id } | Select-Object -First 1
    if (-not $current) { return }

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Edit application" Height="610" Width="720"
        MinHeight="560" MinWidth="620" WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="155"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <TextBlock Grid.ColumnSpan="2" Text="Correct the application details below. Fields marked * are required." TextWrapping="Wrap" Foreground="#667085" Margin="0,0,0,16"/>
      <TextBlock Grid.Row="1" Text="Job title *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditJobTitle" Grid.Row="1" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="2" Text="Company" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditCompany" Grid.Row="2" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="3" Text="Location" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditLocation" Grid.Row="3" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="4" Text="Reference" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditReference" Grid.Row="4" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="5" Text="Published date" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditPublishedDate" Grid.Row="5" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="Format français JJ/MM/AAAA, par exemple 03/11/2026"/>
      <TextBlock Grid.Row="6" Text="Candidate date *" VerticalAlignment="Center" Margin="0,5"/>
      <DatePicker x:Name="EditCandidateDate" Grid.Row="6" Grid.Column="1" Height="30" Margin="0,4" SelectedDateFormat="Short"/>
      <TextBlock Grid.Row="7" Text="Source *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditSource" Grid.Row="7" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="8" Text="HTML file" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditHtmlPath" Grid.Row="8" Grid.Column="1" Height="30" Margin="0,4" IsReadOnly="True" VerticalContentAlignment="Center" ToolTip="The archived HTML file remains associated with this application."/>
    </Grid>
    <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="EditCancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="EditSaveButton" Content="Save changes" Width="130" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $dialog = [Windows.Markup.XamlReader]::Load($reader)
    $dialog.Owner = $script:Window

    $dialog.FindName('EditJobTitle').Text = [string]$current.JobTitle
    $dialog.FindName('EditCompany').Text = [string]$current.Company
    $dialog.FindName('EditLocation').Text = [string]$current.Location
    $dialog.FindName('EditReference').Text = [string]$current.Reference
    $dialog.FindName('EditPublishedDate').Text = ConvertTo-FrenchDisplayDate ([string]$current.PublishedDate)
    $dialog.FindName('EditSource').Text = [string]$current.Source
    $dialog.FindName('EditHtmlPath').Text = [string]$current.HtmlFilePath

    $candidateDate = [datetime]::Today
    if (-not [string]::IsNullOrWhiteSpace([string]$current.CandidateDate)) {
        $parsedDate = [datetime]::MinValue
        if ([datetime]::TryParse([string]$current.CandidateDate, [ref]$parsedDate)) { $candidateDate = $parsedDate.Date }
    }
    $dialog.FindName('EditCandidateDate').SelectedDate = $candidateDate

    $dialog.FindName('EditCancelButton').Add_Click({ $dialog.DialogResult = $false; $dialog.Close() })
    $dialog.FindName('EditSaveButton').Add_Click({
        try {
            $title = $dialog.FindName('EditJobTitle').Text.Trim()
            $source = $dialog.FindName('EditSource').Text.Trim()
            $datePicker = $dialog.FindName('EditCandidateDate')
            if ([string]::IsNullOrWhiteSpace($title)) { throw 'Job title is required.' }
            if (-not $datePicker.SelectedDate) { throw 'Candidate date is required.' }
            if ([string]::IsNullOrWhiteSpace($source)) { throw 'Source is required.' }

            $publishedDateText = [string]$dialog.FindName('EditPublishedDate').Text
            $publishedDateStorage = ConvertTo-StorageDate -DateText $publishedDateText -AllowEmpty -FieldLabel 'Published date'

            $record = [pscustomobject]@{
                Company = $dialog.FindName('EditCompany').Text.Trim()
                JobTitle = $title
                Location = $dialog.FindName('EditLocation').Text.Trim()
                Reference = $dialog.FindName('EditReference').Text.Trim()
                PublishedDate = $publishedDateStorage
                CandidateDate = ([datetime]$datePicker.SelectedDate).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                Source = $source
            }
            $duplicate = Find-ApplicationDuplicate -Data $record -ExcludeId ([int]$current.Id)
            if ($duplicate) {
                [System.Windows.MessageBox]::Show(
                    'These details match another existing application. Changes were not saved.',
                    'Duplicate application', 'OK', 'Warning'
                ) | Out-Null
                return
            }

            $potentialDuplicate = Find-PotentialApplicationDuplicate -Data $record -ExcludeId ([int]$current.Id)
            if ($potentialDuplicate) {
                $answer = [System.Windows.MessageBox]::Show(
                    "Another record has the same job title and source (ID $($potentialDuplicate.Id)) with incomplete identifying details. Save these changes anyway?",
                    'Possible duplicate', 'YesNo', 'Warning'
                )
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
            }

            Update-ApplicationFields -Id ([int]$current.Id) -Data $record
            $dialog.DialogResult = $true
            $dialog.Close()
        } catch {
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Update failed', 'OK', 'Warning') | Out-Null
        }
    })

    $null = $dialog.ShowDialog()
    Refresh-Grid
}

function Export-ToExcel {
    try {
        if (-not (Get-Module -ListAvailable -Name ImportExcel)) {
            throw "The ImportExcel module is not installed.`nInstall it with: Install-Module ImportExcel -Scope CurrentUser"
        }
        Import-Module ImportExcel -ErrorAction Stop
        $rows = @(Get-ApplicationRows)
        if ($rows.Count -eq 0) { throw 'There are no applications to export.' }

        $path = Join-Path $script:ExportPath ("Job_Applications_{0}.xlsx" -f (Get-Date -Format 'yyyyMMdd_HHmm'))
        $exportRows = $rows | Select-Object Id, Company, JobTitle, Location, Reference,
            @{Name='PublishedDate';Expression={ ConvertTo-FrenchDisplayDate ([string]$_.PublishedDate) }},
            @{Name='CandidateDate';Expression={ ConvertTo-FrenchDisplayDate ([string]$_.CandidateDate) }},
            Source, Status, RefusalBy, ImportMethod
        $exportRows | Export-Excel -Path $path -WorksheetName 'Applications' -AutoSize -AutoFilter -FreezeTopRow -BoldTopRow -TableName 'Applications'
        [System.Windows.MessageBox]::Show("Export completed:`n$path", 'Excel export', 'OK', 'Information') | Out-Null
    } catch {
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Excel export', 'OK', 'Warning') | Out-Null
    }
}

function Show-StatusDialog {
    $selected = $script:Grid.SelectedItem
    if (-not $selected) {
        [System.Windows.MessageBox]::Show('Select an application in the table first.', 'Change status', 'OK', 'Information') | Out-Null
        return
    }

    $statuses = @('To review','Applied','Awaiting response','Interview','Rejected','Accepted')
    $statusWindow = New-Object Windows.Window
    $statusWindow.Title = "Change status - $($selected.Company)"
    $statusWindow.Width = 390
    $statusWindow.Height = 220
    $statusWindow.WindowStartupLocation = 'CenterOwner'
    $statusWindow.Owner = $script:Window

    $panel = New-Object Windows.Controls.StackPanel
    $panel.Margin = '16'
    $label = New-Object Windows.Controls.TextBlock
    $label.Text = 'New status'
    $label.Margin = '0,0,0,6'
    $combo = New-Object Windows.Controls.ComboBox
    $combo.ItemsSource = $statuses
    $combo.SelectedItem = $selected.Status
    $combo.Margin = '0,0,0,10'
    $reasonLabel = New-Object Windows.Controls.TextBlock
    $reasonLabel.Text = 'If rejected: who declined?'
    $reasonLabel.Margin = '0,0,0,6'
    $reason = New-Object Windows.Controls.ComboBox
    $reason.ItemsSource = @('Recruiter','Candidate')
    $reason.SelectedItem = $selected.RefusalBy
    $reason.Margin = '0,0,0,12'
    $button = New-Object Windows.Controls.Button
    $button.Content = 'Save'
    $button.Width = 110
    $button.HorizontalAlignment = 'Right'
    $panel.Children.Add($label) | Out-Null
    $panel.Children.Add($combo) | Out-Null
    $panel.Children.Add($reasonLabel) | Out-Null
    $panel.Children.Add($reason) | Out-Null
    $panel.Children.Add($button) | Out-Null
    $statusWindow.Content = $panel

    $combo.Add_SelectionChanged({
        $reason.IsEnabled = ($combo.SelectedItem -eq 'Rejected')
        $reasonLabel.IsEnabled = $reason.IsEnabled
    })
    $reason.IsEnabled = ($selected.Status -eq 'Rejected')
    $reasonLabel.IsEnabled = $reason.IsEnabled

    $button.Add_Click({
        if ($combo.SelectedItem -eq 'Rejected' -and -not $reason.SelectedItem) {
            [System.Windows.MessageBox]::Show('Select who declined the application.', 'Missing information', 'OK', 'Warning') | Out-Null
            return
        }
        Update-ApplicationStatus -Id ([int]$selected.Id) -Status ([string]$combo.SelectedItem) -RefusalBy ([string]$reason.SelectedItem)
        $statusWindow.DialogResult = $true
        $statusWindow.Close()
    })
    $null = $statusWindow.ShowDialog()
    Refresh-Grid
}

function Show-ApplicationDetails {
    $selected = $script:Grid.SelectedItem
    if (-not $selected) { return }

    $row = Invoke-DbQuery -Query 'SELECT HtmlFilePath, JobTitle FROM Applications WHERE Id = @id;' -Parameters @{ id = [int]$selected.Id } | Select-Object -First 1
    if (-not $row) { return }

    $pagePath = [string]$row.HtmlFilePath
    Open-ArchivedHtml -Path $pagePath -SourceLabel ([string]$selected.Source)
}

function Get-JatAnalysisObjectValue {
    param([Parameter()][AllowNull()][object]$Object,[Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Get-JatAnalysisModuleResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$AnalysisResult,[Parameter(Mandatory)][string]$ModuleId)

    $results = @($AnalysisResult.Results)
    $directResult = @($results | Where-Object { [string]$_.ModuleId -ieq $ModuleId } | Select-Object -First 1)
    if ($directResult.Count -gt 0) { return $directResult[0] }

    $masterId = ''
    $dataKey = ''
    switch ($ModuleId) {
        'Extraction.LinkedIn' { $masterId = 'Master.Extraction'; $dataKey = 'LinkedIn' }
        'Extraction.GenericHtml' { $masterId = 'Master.Extraction'; $dataKey = 'ExtractedData' }
        'Association.ExternalSource' { $masterId = 'Master.Association'; $dataKey = 'ExternalAssociation' }
        'Association.intervieweb' { $masterId = 'Master.Association'; $dataKey = 'Intervieweb' }
        default { return $null }
    }

    $masterResult = @($results | Where-Object { [string]$_.ModuleId -ieq $masterId } | Select-Object -First 1)
    if ($masterResult.Count -eq 0) { return $null }

    $masterData = Get-JatAnalysisObjectValue -Object $masterResult[0] -Name 'Data'
    $childData = Get-JatAnalysisObjectValue -Object $masterData -Name $dataKey
    if ($ModuleId -eq 'Extraction.LinkedIn' -and $null -eq $childData) {
        $captureSource = [string](Get-JatAnalysisObjectValue -Object $masterData -Name 'CaptureSource')
        if ($captureSource -ieq 'linkedin') {
            $childData = Get-JatAnalysisObjectValue -Object $masterData -Name 'ExtractedData'
        }
    }
    if ($null -eq $childData) { return $null }

    return [PSCustomObject]@{
        ModuleId = $ModuleId
        Status = [string](Get-JatAnalysisObjectValue -Object $masterResult[0] -Name 'Status')
        Data = $childData
        NeedsLegacyFallback = [bool](Get-JatAnalysisObjectValue -Object $masterResult[0] -Name 'NeedsLegacyFallback')
        Diagnostics = @(Get-JatAnalysisObjectValue -Object $masterResult[0] -Name 'Diagnostics')
    }
}

function Start-Application {
    # Restore the last explicitly selected environment from EnvProdHomol.json.
    # A missing/invalid config never silently falls back to production.
    Load-AppConfig
    Initialize-Database

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Job Tracker" Height="760" Width="1250"
        MinHeight="560" MinWidth="1200" WindowStartupLocation="CenterScreen"
        Background="#F3F5F8" FontFamily="Segoe UI">
  <DockPanel x:Name="RootDockPanel" Background="#F3F5F8">
    <Border x:Name="HeaderBorder" DockPanel.Dock="Top" Background="#202B3C" Padding="18">
      <DockPanel>
        <StackPanel>
          <TextBlock Text="JOB TRACKER" Foreground="White" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock Text="Simple job tracking" Foreground="#C8D2E0" FontSize="12" Margin="0,3,0,0"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
          <Border x:Name="EnvironmentBadge" Background="#D7F5E5" CornerRadius="4" Padding="10,7" Margin="0,0,10,0">
            <TextBlock x:Name="EnvironmentBadgeText" Text="PROD" Foreground="#14532D" FontWeight="Bold" FontSize="11"/>
          </Border>
          <Button x:Name="SwitchDatabaseButton" Content="Switch HOMOL" Padding="12,8" Margin="0,0,12,0"/>
          <Button x:Name="AddButton" Content="+ Add job posting" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="ManualAddButton" Content="Add manually" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="EditButton" Content="Edit selected" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="SavedPageButton" Content="Import saved page" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="DeleteSelectedTestButton" Content="Delete selected (HOMOL)" Padding="14,8" Margin="0,0,8,0" Visibility="Collapsed" Background="#FDE2E2" Foreground="#991B1B" ToolTip="Deletes only the selected row from the TEST database. Archived HTML files are preserved."/>
          <Button x:Name="StatusButton" Content="Change status" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="ExportButton" Content="Export to Excel" Padding="14,8"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Grid x:Name="MainContentGrid" Margin="18" Background="#F3F5F8">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <UniformGrid Columns="4" Margin="0,0,0,14">
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="TOTAL" Foreground="#667085" FontSize="11"/><TextBlock x:Name="TotalText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="ACTIVE" Foreground="#667085" FontSize="11"/><TextBlock x:Name="ActiveText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="INTERVIEWS" Foreground="#667085" FontSize="11"/><TextBlock x:Name="InterviewText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14">
          <StackPanel><TextBlock Text="REJECTED" Foreground="#667085" FontSize="11"/><TextBlock x:Name="RejectedText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
      </UniformGrid>
      <Border Grid.Row="1" Background="White" CornerRadius="6" Padding="10">
        <DataGrid x:Name="ApplicationsGrid" AutoGenerateColumns="False" IsReadOnly="True"
                  CanUserAddRows="False" CanUserDeleteRows="False" SelectionMode="Single"
                  HeadersVisibility="Column" GridLinesVisibility="Horizontal"
                  AlternatingRowBackground="#F7F9FC" RowHeight="34">
          <DataGrid.Columns>
            <DataGridTextColumn Header="Company" Binding="{Binding Company}" Width="1.2*"/>
            <DataGridTextColumn Header="Job title" Binding="{Binding JobTitle}" Width="1.5*"/>
            <DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="*"/>
            <DataGridTextColumn Header="Location check" Binding="{Binding LocationReview}" Width="105"/>
            <DataGridTextColumn Header="Reference" Binding="{Binding Reference}" Width="110"/>
            <DataGridTextColumn Header="Published" Binding="{Binding PublishedDateDisplay}" Width="105"/>
            <DataGridTextColumn Header="Candidate date" Binding="{Binding CandidateDateDisplay}" Width="105"/>
            <DataGridTemplateColumn Header="Source" Width="105">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <Button Content="{Binding Source}" Tag="PrimarySource" Padding="3,1"
                          Background="Transparent" BorderThickness="0" Foreground="#1769AA"
                          Cursor="Hand" HorizontalAlignment="Left" ToolTip="Open the archived primary-source HTML page"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Secondary source" Width="125">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <Button Content="{Binding SourceSecondary}" Tag="SecondarySource" Padding="3,1"
                          Background="Transparent" BorderThickness="0" Foreground="#1769AA"
                          Cursor="Hand" HorizontalAlignment="Left" ToolTip="Open the archived secondary-source HTML page"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="150"/>
          </DataGrid.Columns>
        </DataGrid>
      </Border>
      <TextBlock Grid.Row="2" Text="Double-click a row to view the full job posting." Foreground="#667085" Margin="2,10,0,0"/>
    </Grid>
  </DockPanel>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $script:Window = [Windows.Markup.XamlReader]::Load($reader)
    $script:Grid = $script:Window.FindName('ApplicationsGrid')
$script:Grid.AddHandler([System.Windows.Controls.Button]::ClickEvent, [System.Windows.RoutedEventHandler]{
        param($sender, $eventArgs)
        $sourceButton = $eventArgs.OriginalSource
        if (-not ($sourceButton -is [System.Windows.Controls.Button])) { return }
        $applicationRow = $sourceButton.DataContext
        if (-not $applicationRow) { return }
        switch ([string]$sourceButton.Tag) {
            'PrimarySource' {
                Open-ArchivedHtml -Path ([string]$applicationRow.HtmlFilePath) -SourceLabel ([string]$applicationRow.Source)
                $eventArgs.Handled = $true
            }
            'SecondarySource' {
                if (-not [string]::IsNullOrWhiteSpace([string]$applicationRow.SourceSecondary)) {
                    Open-ArchivedHtml -Path ([string]$applicationRow.SecondaryHtmlFilePath) -SourceLabel ([string]$applicationRow.SourceSecondary)
                }
                $eventArgs.Handled = $true
            }
        }
    })
    $script:TotalText = $script:Window.FindName('TotalText')
    $script:ActiveText = $script:Window.FindName('ActiveText')
    $script:InterviewText = $script:Window.FindName('InterviewText')
    $script:RejectedText = $script:Window.FindName('RejectedText')

    $script:Window.FindName('SwitchDatabaseButton').Add_Click({ Switch-DatabaseEnvironment })
    Update-EnvironmentVisuals

    $script:Window.FindName('AddButton').Add_Click({ Show-ImportDialog })
    $script:Window.FindName('ManualAddButton').Add_Click({ Show-ManualEntryDialog })
    $script:Window.FindName('EditButton').Add_Click({ Show-EditApplicationDialog })
    $script:Window.FindName('SavedPageButton').Add_Click({ Show-ImportDialog -SavedPageMode })
    $script:Window.FindName('DeleteSelectedTestButton').Add_Click({ Remove-SelectedTestApplication })
    $script:Window.FindName('StatusButton').Add_Click({ Show-StatusDialog })
    $script:Window.FindName('ExportButton').Add_Click({ Export-ToExcel })
    $script:Grid.Add_MouseDoubleClick({ Show-ApplicationDetails })

    Refresh-Grid

    # The pipe listener runs on a background .NET thread. Requests are queued and
    # consumed on the WPF dispatcher so all UI work stays on the UI thread.
    [JobTrackerIpc]::Start($script:PipeName)
    $script:PipeTimer = New-Object Windows.Threading.DispatcherTimer
    $script:PipeTimer.Interval = [TimeSpan]::FromMilliseconds(300)
    $script:PipeTimer.Add_Tick({
        $message = [JobTrackerIpc]::Dequeue()
        if ([string]::IsNullOrWhiteSpace($message)) { return }
        try {
            $request = ConvertFrom-Json -InputObject $message -ErrorAction Stop
            switch ([string]$request.action) {
                'activate' {
                    if ($script:Window.WindowState -eq [Windows.WindowState]::Minimized) {
                        $script:Window.WindowState = [Windows.WindowState]::Normal
                    }
                    $script:Window.Activate()
                }
                'capture' {
                    $capturePath = [string]$request.path
                    if ([string]::IsNullOrWhiteSpace($capturePath) -or -not (Test-Path -LiteralPath $capturePath -PathType Leaf)) {
                        throw 'The capture request does not contain a valid HTML file path.'
                    }
                    if ([IO.Path]::GetExtension($capturePath).ToLowerInvariant() -notin @('.html', '.htm')) {
                        throw 'Only .htm and .html capture files are supported.'
                    }
                    $capturePath = [IO.Path]::GetFullPath($capturePath)
                    $captureRoot = [IO.Path]::GetFullPath($script:SavedPagesPath).TrimEnd('\') + '\'
                    if (-not $capturePath.StartsWith($captureRoot, [StringComparison]::OrdinalIgnoreCase)) {
                        throw 'The capture file must be inside the JobApplicationTracker download folder.'
                    }
                    if ($script:Window.WindowState -eq [Windows.WindowState]::Minimized) {
                        $script:Window.WindowState = [Windows.WindowState]::Normal
                    }
                    $script:Window.Activate()
                    Show-ImportDialog -FilePath $capturePath
                }
                default {
                    throw 'Unknown local IPC request.'
                }
            }
        } catch {
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Chrome capture request', 'OK', 'Warning') | Out-Null
        }
    })
    $script:PipeTimer.Start()

    try {
        $null = $script:Window.ShowDialog()
    } finally {
        if ($script:PipeTimer) { $script:PipeTimer.Stop() }
        [JobTrackerIpc]::Stop()
        Clear-TemporaryCaptureFiles
    }
}

try {
    Start-Application
} finally {
    if ($script:OwnsInstanceMutex -and $script:InstanceMutex) {
        try { $script:InstanceMutex.ReleaseMutex() } catch { }
        $script:InstanceMutex.Dispose()
    }
}