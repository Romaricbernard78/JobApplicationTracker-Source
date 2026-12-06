[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatCaptureCleanupTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/ImportWorkflow.psm1') -Force -PassThru -ErrorAction Stop
$commands=$module.ExportedCommands
$root=Join-Path ([System.IO.Path]::GetTempPath()) ('jat-capture-cleanup-'+[Guid]::NewGuid().ToString('N'))
$captureRoot=Join-Path $root 'Capture'
$archiveRoot=Join-Path $root 'Annonces'
try {
    New-Item -ItemType Directory -Path $captureRoot,$archiveRoot -Force | Out-Null
    $temporaryHtml=Join-Path $captureRoot 'temporary.htm'
    $pendingHtml=Join-Path $captureRoot 'pending.html'
    $plainText=Join-Path $captureRoot 'notes.txt'
    $archivedHtml=Join-Path $archiveRoot 'company' 'posting.htm'
    Set-Content -LiteralPath $temporaryHtml -Value '<html>temporary</html>' -Encoding UTF8
    Set-Content -LiteralPath $pendingHtml -Value '<html>queued</html>' -Encoding UTF8
    Set-Content -LiteralPath $plainText -Value 'keep' -Encoding UTF8
    New-Item -ItemType Directory -Path (Split-Path -Parent $archivedHtml) -Force | Out-Null
    Set-Content -LiteralPath $archivedHtml -Value '<html>archive</html>' -Encoding UTF8

    $result=& $commands['Clear-JatTemporaryCaptureFiles'] -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -PendingCapturePaths @($pendingHtml)
    Assert-JatCaptureCleanupTest -Name 'Shutdown cleanup deletes temporary HTML but preserves queued captures, non-HTML files and archives' -Test {
        if (Test-Path -LiteralPath $temporaryHtml) { throw 'Temporary HTML capture was not deleted.' }
        if (-not (Test-Path -LiteralPath $pendingHtml)) { throw 'Queued Chrome capture was deleted.' }
        if (-not (Test-Path -LiteralPath $plainText)) { throw 'Non-HTML file was deleted.' }
        if (-not (Test-Path -LiteralPath $archivedHtml)) { throw 'Archived HTML was deleted.' }
        if ($result.DeletedPaths.Count -ne 1 -or $result.PreservedPaths.Count -ne 1) { throw 'Cleanup result counts are incorrect.' }
    }

    $outsidePath=Join-Path $root 'outside.htm'
    Set-Content -LiteralPath $outsidePath -Value '<html>outside</html>' -Encoding UTF8
    $null=& $commands['Clear-JatTemporaryCaptureFiles'] -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -PendingCapturePaths @()
    Assert-JatCaptureCleanupTest -Name 'Cleanup is limited to direct files in the dedicated capture folder' -Test {
        if (-not (Test-Path -LiteralPath $outsidePath)) { throw 'A file outside the capture folder was deleted.' }
    }

    $invalidRootResult=& $commands['Clear-JatTemporaryCaptureFiles'] -CaptureRoot (Join-Path $root 'missing') -ArchiveRoot $archiveRoot -PendingCapturePaths @()
    Assert-JatCaptureCleanupTest -Name 'Missing capture folders are handled without touching archives' -Test {
        if ($invalidRootResult.DeletedPaths.Count -ne 0 -or -not (Test-Path -LiteralPath $archivedHtml)) {
            throw 'Missing capture folder handling changed archive data.'
        }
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
