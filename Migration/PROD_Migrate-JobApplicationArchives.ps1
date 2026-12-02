#requires -Version 7.0
<#
.SYNOPSIS
    Classe les anciennes archives de candidatures par source puis par entreprise.
.DESCRIPTION
    Migration volontairement limitée à TEST. Sans -Apply, le script affiche une
    simulation. Avec -Apply, il sauvegarde la base PROD, déplace les fichiers et
    met à jour Applications.HtmlFilePath et AnnouncementLinks.EvidenceHtmlPath.
    Les captures LinkedIn sans ApplicationId utilisent PartnerName ; si celui-ci
    est vide, le dossier entreprise_inconnue est utilisé.
#>
[CmdletBinding()]
param(
    [switch]$Apply
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$AppRoot = Split-Path -Parent $PSScriptRoot
$DbPath = Join-Path $AppRoot 'Database\candidatures.db'
$ArchiveRoot = Join-Path $AppRoot 'Annonces'

if (-not (Test-Path -LiteralPath $DbPath -PathType Leaf)) {
    throw "Base PROD introuvable : $DbPath"
}
if (-not (Test-Path -LiteralPath $ArchiveRoot -PathType Container)) {
    throw "Dossier d'archives introuvable : $ArchiveRoot"
}

# La base doit être fermée dans JobApplicationTracker pendant toute la migration.
$appProcesses = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.CommandLine -and $_.CommandLine -match '(?i)SuiviCandidatures\.ps1'
})
if ($appProcesses.Count -gt 0) {
    throw "JobApplicationTracker semble encore ouvert. Ferme l'application avant de lancer la migration. Aucun changement effectué."
}

$walPath = "$DbPath-wal"
if ((Test-Path -LiteralPath $walPath -PathType Leaf) -and (Get-Item -LiteralPath $walPath).Length -gt 0) {
    throw "Un fichier SQLite WAL non vide est présent : $walPath. Ouvre puis ferme proprement l'application, puis relance le script. Aucun changement effectué."
}

Import-Module PSSQLite -ErrorAction Stop

function Get-ArchiveSourceFolderName {
    param([AllowNull()][string]$Source)
    if ([string]::IsNullOrWhiteSpace($Source)) { return 'source_inconnue' }
    $value = $Source.Trim().ToLowerInvariant()
    $knownFolders = @{
        'france travail' = 'france_travail'; 'francetravail' = 'france_travail'
        'pôle emploi' = 'france_travail'; 'pole emploi' = 'france_travail'
        'pole-emploi' = 'france_travail'; 'indeed' = 'indeed'
        'hellowork' = 'hellowork'; 'linkedin' = 'linkedin'
        'département de saône-et-loire' = 'company_website'
        'apec' = 'apec'; 'welcome to the jungle' = 'welcome_to_the_jungle'
        'wttj' = 'welcome_to_the_jungle'; 'monster' = 'monster'
        'meteojob' = 'meteojob'; 'michael page' = 'michael_page'
        'michaelpage' = 'michael_page'; 'agrial' = 'company_website'
        'lesjeudis' = 'lesjeudis'; 'welljob' = 'welljob'
        'jobijoba' = 'jobijoba'; 'chooseyourboss' = 'chooseyourboss'
        'talent.com' = 'talent_com'; 'optioncarriere' = 'optioncarriere'
        'cadremploi' = 'cadremploi'; 'leboncoin' = 'leboncoin'
        'jenesuispasuncv' = 'jenesuispasuncv'; 'company website' = 'company_website'
    }
    if ($knownFolders.ContainsKey($value)) { return $knownFolders[$value] }
    $normalized = $Source.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)
        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne '_') {
            [void]$builder.Append('_')
        }
    }
    $folder = $builder.ToString().Trim('_')
    if ([string]::IsNullOrWhiteSpace($folder)) { return 'source_inconnue' }
    return $folder
}

function Get-ArchiveCompanyFolderName {
    param([AllowNull()][string]$Company)
    if ([string]::IsNullOrWhiteSpace($Company)) { return 'entreprise_inconnue' }
    $normalized = $Company.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)
        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne '_') {
            [void]$builder.Append('_')
        }
    }
    $folder = $builder.ToString().Trim('_')
    if ([string]::IsNullOrWhiteSpace($folder)) { return 'entreprise_inconnue' }
    if ($folder.Length -gt 80) { $folder = $folder.Substring(0, 80).TrimEnd('_') }
    if ($folder -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])$') { $folder += '_' }
    return $folder
}

function ConvertTo-FullPathSafe {
    param([Parameter(Mandatory)][string]$Path)
    return [System.IO.Path]::GetFullPath($Path.Trim())
}

$archiveRootFull = (ConvertTo-FullPathSafe $ArchiveRoot).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
$rows = @()

$appRows = @(Invoke-SqliteQuery -DataSource $DbPath -Query @'
SELECT Id, Company, Source, HtmlFilePath
FROM Applications
WHERE HtmlFilePath IS NOT NULL AND TRIM(HtmlFilePath) <> '';
'@)
foreach ($row in $appRows) {
    $rows += [pscustomobject]@{
        Table = 'Applications'; Id = [int]$row.Id; Column = 'HtmlFilePath'
        OldPath = [string]$row.HtmlFilePath; Source = [string]$row.Source
        Company = [string]$row.Company; Description = "Application ID $($row.Id)"
    }
}

$linkRows = @(Invoke-SqliteQuery -DataSource $DbPath -Query @'
SELECT al.Id, al.ApplicationId, al.SecondarySource, al.PartnerName,
       al.EvidenceHtmlPath, a.Company AS ApplicationCompany
FROM AnnouncementLinks al
LEFT JOIN Applications a ON a.Id = al.ApplicationId
WHERE al.EvidenceHtmlPath IS NOT NULL AND TRIM(al.EvidenceHtmlPath) <> '';
'@)
foreach ($row in $linkRows) {
    $company = [string]$row.ApplicationCompany
    if ([string]::IsNullOrWhiteSpace($company)) { $company = [string]$row.PartnerName }
    $rows += [pscustomobject]@{
        Table = 'AnnouncementLinks'; Id = [int]$row.Id; Column = 'EvidenceHtmlPath'
        OldPath = [string]$row.EvidenceHtmlPath; Source = [string]$row.SecondarySource
        Company = $company; Description = "AnnouncementLink ID $($row.Id)"
    }
}

# Build one move per physical file. If a file is referenced with conflicting
# source/company metadata, skip it rather than guessing which folder is correct.
$groups = @{}
foreach ($row in $rows) {
    try { $oldFull = ConvertTo-FullPathSafe $row.OldPath } catch { continue }
    if (-not $oldFull.StartsWith($archiveRootFull, [StringComparison]::OrdinalIgnoreCase)) { continue }
    $sourceFolder = Get-ArchiveSourceFolderName $row.Source
    $companyFolder = Get-ArchiveCompanyFolderName $row.Company
    $fileName = [IO.Path]::GetFileName($oldFull)
    $target = Join-Path (Join-Path (Join-Path $ArchiveRoot $sourceFolder) $companyFolder) $fileName
    $targetFull = ConvertTo-FullPathSafe $target
    if (-not $groups.ContainsKey($oldFull)) {
        $groups[$oldFull] = [pscustomobject]@{ OldPath = $oldFull; TargetPath = $targetFull; References = [System.Collections.Generic.List[object]]::new(); Conflict = $false }
    } elseif (-not [string]::Equals($groups[$oldFull].TargetPath, $targetFull, [StringComparison]::OrdinalIgnoreCase)) {
        $groups[$oldFull].Conflict = $true
    }
    $groups[$oldFull].References.Add($row)
}

$plan = [System.Collections.Generic.List[object]]::new()
foreach ($group in $groups.Values) {
    if ($group.Conflict) {
        $plan.Add([pscustomobject]@{ Status='CONFLIT_REFERENCES'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
        continue
    }
    if (-not (Test-Path -LiteralPath $group.OldPath -PathType Leaf)) {
        $plan.Add([pscustomobject]@{ Status='FICHIER_ABSENT'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
        continue
    }
    if ([string]::Equals($group.OldPath, $group.TargetPath, [StringComparison]::OrdinalIgnoreCase)) {
        $plan.Add([pscustomobject]@{ Status='DEJA_CLASSE'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
        continue
    }
    if (Test-Path -LiteralPath $group.TargetPath -PathType Leaf) {
        $oldHash = (Get-FileHash -LiteralPath $group.OldPath -Algorithm SHA256).Hash
        $newHash = (Get-FileHash -LiteralPath $group.TargetPath -Algorithm SHA256).Hash
        if ($oldHash -eq $newHash) {
            $plan.Add([pscustomobject]@{ Status='CIBLE_IDENTIQUE'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
        } else {
            $plan.Add([pscustomobject]@{ Status='CONFLIT_FICHIER'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
        }
        continue
    }
    $plan.Add([pscustomobject]@{ Status='A_DEPLACER'; OldPath=$group.OldPath; TargetPath=$group.TargetPath; References=$group.References })
}

$summary = $plan | Group-Object Status | Sort-Object Name | Select-Object @{n='Situation';e={$_.Name}}, Count
Write-Host "`nENVIRONNEMENT : PROD" -ForegroundColor Cyan
Write-Host "Base : $DbPath"
Write-Host "Archives : $ArchiveRoot"
Write-Host "Références trouvées : $($rows.Count)"
$summary | Format-Table -AutoSize

$actionable = @($plan | Where-Object { $_.Status -in @('A_DEPLACER','CIBLE_IDENTIQUE') })
if (-not $Apply) {
    Write-Host "`nSIMULATION uniquement : aucun fichier ni aucune donnée SQLite n'a été modifié." -ForegroundColor Yellow
    Write-Host "Pour appliquer après vérification : .\PROD_Migrate-JobApplicationArchives.ps1 -Apply"
    $plan | Where-Object { $_.Status -in @('A_DEPLACER','CIBLE_IDENTIQUE','CONFLIT_REFERENCES','CONFLIT_FICHIER','FICHIER_ABSENT') } |
        Select-Object Status, OldPath, TargetPath, @{n='Enregistrements';e={($_.References | ForEach-Object { $_.Description }) -join ', '}} |
        Format-Table -Wrap -AutoSize
    return
}

if ($actionable.Count -eq 0) {
    Write-Host 'Aucun déplacement ni changement de chemin à appliquer.' -ForegroundColor Green
    return
}
$confirmation = Read-Host "Pour confirmer la migration de PRODUCTION, saisir MIGRER-PRODUCTION"

if ($confirmation -cne 'MIGRER-PRODUCTION') {
    throw "Confirmation incorrecte. Migration annulée. Aucun changement effectué."
}
$backupPath = "$DbPath.backup_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
Copy-Item -LiteralPath $DbPath -Destination $backupPath -ErrorAction Stop
Write-Host "Sauvegarde créée : $backupPath" -ForegroundColor Green

$movedFiles = [System.Collections.Generic.List[object]]::new()
$updates = [System.Collections.Generic.List[object]]::new()
$connection = $null
$transaction = $null
try {
    foreach ($item in $actionable) {
        if ($item.Status -eq 'A_DEPLACER') {
            $targetDirectory = Split-Path -Parent $item.TargetPath
            New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
            if (Test-Path -LiteralPath $item.TargetPath) { throw "La destination est apparue pendant la migration : $($item.TargetPath)" }
            Move-Item -LiteralPath $item.OldPath -Destination $item.TargetPath -ErrorAction Stop
            $movedFiles.Add([pscustomobject]@{ OldPath=$item.OldPath; TargetPath=$item.TargetPath })
        }
        foreach ($reference in $item.References) {
            $updates.Add([pscustomobject]@{ Table=$reference.Table; Id=$reference.Id; Column=$reference.Column; NewPath=$item.TargetPath })
        }
    }

    $connection = New-SQLiteConnection -DataSource $DbPath
    $transaction = $connection.BeginTransaction()
    foreach ($update in $updates) {
        $command = $connection.CreateCommand()
        $command.Transaction = $transaction
        $command.CommandText = "UPDATE $($update.Table) SET $($update.Column) = @newPath WHERE Id = @id;"
        [void]$command.Parameters.AddWithValue('@newPath', $update.NewPath)
        [void]$command.Parameters.AddWithValue('@id', $update.Id)
        $affected = $command.ExecuteNonQuery()
        $command.Dispose()
        if ($affected -ne 1) { throw "Mise à jour SQLite inattendue pour $($update.Table) ID $($update.Id)." }
    }
    $transaction.Commit()
} catch {
    if ($transaction) { try { $transaction.Rollback() } catch {} }
    $movedForRollback = @($movedFiles.ToArray())
    [array]::Reverse($movedForRollback)
    foreach ($moved in $movedForRollback) {
        try {
            if ((Test-Path -LiteralPath $moved.TargetPath -PathType Leaf) -and -not (Test-Path -LiteralPath $moved.OldPath)) {
                Move-Item -LiteralPath $moved.TargetPath -Destination $moved.OldPath -ErrorAction Stop
            }
        } catch { Write-Warning "Restauration manuelle nécessaire : $($moved.TargetPath) -> $($moved.OldPath). $($_.Exception.Message)" }
    }
    throw "Migration SQLite échouée. Les déplacements effectués ont été restaurés autant que possible. Sauvegarde disponible : $backupPath. Détail : $($_.Exception.Message)"
} finally {
    if ($transaction) { $transaction.Dispose() }
    if ($connection) { $connection.Close(); $connection.Dispose() }
}

Write-Host "`nMigration PROD terminée." -ForegroundColor Green
Write-Host "Fichiers déplacés : $($movedFiles.Count)"
Write-Host "Chemins SQLite mis à jour : $($updates.Count)"
Write-Host "Sauvegarde : $backupPath"
Write-Host "Les conflits et fichiers absents n’ont pas été modifiés"
