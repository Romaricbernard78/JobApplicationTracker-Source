[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatArchivePathTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/ArchivePaths.psm1') -Force -PassThru -ErrorAction Stop
$importModule=Import-Module -Name (Join-Path $sourceRoot 'Core/ImportWorkflow.psm1') -Force -PassThru -ErrorAction Stop
$commands=$module.ExportedCommands
$resolver=$importModule.ExportedCommands['Resolve-JatImportArchiveDestinationPath']
$root=Join-Path ([System.IO.Path]::GetTempPath()) ('jat-archive-'+[Guid]::NewGuid().ToString('N'))
try {
    $slug=& $commands['Get-JatArchiveCompanyFolderName'] -Company "École d'Ingénieurs / Support"
    $reserved=& $commands['Get-JatArchiveCompanyFolderName'] -Company 'CON'
    $empty=& $commands['Get-JatArchiveCompanyFolderName'] -Company ''
    $long=& $commands['Get-JatArchiveCompanyFolderName'] -Company ('A'*100)
    Assert-JatArchivePathTest -Name 'Company archive slugs normalize accents, reserved Windows names and length' -Test {
        if ($slug -ne 'ecole_d_ingenieurs_support' -or $reserved -ne 'con_' -or $empty -ne 'entreprise_inconnue' -or $long.Length -gt 80) {
            throw 'Company archive slug normalization changed.'
        }
    }

    $path=& $commands['Get-JatArchivedPostingPath'] -ArchiveRoot $root -SourceFolder 'france_travail' -Company 'Société Exemple' -FileName 'capture.htm' -DestinationResolverCommand $resolver
    Assert-JatArchivePathTest -Name 'Archive path creation delegates to the safe ImportWorkflow resolver' -Test {
        $expectedRoot=[System.IO.Path]::GetFullPath($root)
        $full=[System.IO.Path]::GetFullPath($path)
        if (-not $full.StartsWith($expectedRoot,[System.StringComparison]::OrdinalIgnoreCase)) { throw 'Archive path escaped its root.' }
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $path) -PathType Container)) { throw 'Archive directory was not created.' }
        if ($path -notmatch 'france_travail\\societe_exemple\\capture\.htm$') { throw 'Archive folder layout changed.' }
    }

    $traversalRejected=$false
    try {
        $null=& $commands['Get-JatArchivedPostingPath'] -ArchiveRoot $root -SourceFolder 'france_travail' -Company 'Employer' -FileName '..\outside.htm' -DestinationResolverCommand $resolver
    } catch { $traversalRejected=$true }
    Assert-JatArchivePathTest -Name 'Archive traversal attempts are rejected by the shared resolver' -Test {
        if (-not $traversalRejected) { throw 'A path traversal filename was accepted.' }
        if (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $root) 'outside.htm')) { throw 'A file was created outside the archive root.' }
    }
}
finally {
    Remove-Module -Name $importModule.Name -Force -ErrorAction SilentlyContinue
    Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
