[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatManualWorkflowTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/ImportWorkflow.psm1') -Force -PassThru -ErrorAction Stop
$commands=$module.ExportedCommands
$root=Join-Path ([System.IO.Path]::GetTempPath()) ('jat-manual-workflow-'+[Guid]::NewGuid().ToString('N'))
$captureRoot=Join-Path $root 'Capture'
$archiveRoot=Join-Path $root 'Archives'
New-Item -ItemType Directory -Path $captureRoot,$archiveRoot -Force | Out-Null
$sourcePath=Join-Path $captureRoot 'manual.htm'
Set-Content -LiteralPath $sourcePath -Value '<html>manual capture</html>' -Encoding UTF8
$state=[ordered]@{Added=$null;Updated=$null;FindCalls=0;PotentialCalls=0}
$operations=@{
    NormalizePublishedDate={param($DateText) if ([string]::IsNullOrWhiteSpace($DateText)) { return '' }; return $DateText}.GetNewClosure()
    FindApplicationDuplicate={param($Data,$ExcludeId) $state.FindCalls++; return $null}.GetNewClosure()
    FindPotentialApplicationDuplicate={param($Data,$ExcludeId) $state.PotentialCalls++; return $null}.GetNewClosure()
    AddApplication={param($Data) $state.Added=$Data}.GetNewClosure()
    UpdateApplicationFields={param($Id,$Data) $state.Updated=[PSCustomObject]@{Id=$Id;Data=$Data}}.GetNewClosure()
    GetArchivePath={param($Source,$Company,$FileName) $folder=Join-Path (Join-Path $archiveRoot 'company_website') 'example_company'; New-Item -ItemType Directory -Path $folder -Force|Out-Null; Join-Path $folder $FileName}.GetNewClosure()
}
$form=[PSCustomObject]@{Company='Example Company';JobTitle='Support Technician';Location='Lyon';Reference='REF-1';PublishedDate='2026-12-01';CandidateDate='2026-12-07';Source='Company website';HtmlFilePath=$sourcePath;AllowPotentialDuplicate=$false}
try {
    $duplicateOps=$operations.Clone()
    $duplicateOps.FindApplicationDuplicate={param($Data) return [PSCustomObject]@{Id=8}}.GetNewClosure()
    $duplicateResult=& $commands['Invoke-JatManualApplicationSave'] -FormData $form -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $duplicateOps
    Assert-JatManualWorkflowTest -Name 'Exact duplicate blocks manual save and removes only a temporary capture' -Test {
        if ($duplicateResult.Status -ne 'Duplicate' -or (Test-Path -LiteralPath $sourcePath)) { throw 'Exact duplicate did not safely cancel the manual save.' }
        if ($state.Added) { throw 'Duplicate record was persisted.' }
    }

    Set-Content -LiteralPath $sourcePath -Value '<html>manual capture</html>' -Encoding UTF8
    $potentialOps=$operations.Clone()
    $potentialOps.FindPotentialApplicationDuplicate={param($Data) return [PSCustomObject]@{Id=22}}.GetNewClosure()
    $potentialResult=& $commands['Invoke-JatManualApplicationSave'] -FormData $form -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $potentialOps
    Assert-JatManualWorkflowTest -Name 'Potential duplicate requires explicit confirmation before archive and persistence' -Test {
        if ($potentialResult.Status -ne 'RequiresConfirmation' -or -not (Test-Path -LiteralPath $sourcePath) -or $state.Added) { throw 'Potential duplicate was archived or persisted before confirmation.' }
    }

    $saved=& $commands['Invoke-JatManualApplicationSave'] -FormData $form -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations
    Assert-JatManualWorkflowTest -Name 'Manual save archives the HTML capture before persisting a complete record' -Test {
        if ($saved.Status -ne 'Saved' -or -not $state.Added -or $state.Added.ImportMethod -ne 'Manual') { throw 'Manual application was not persisted.' }
        if (-not (Test-Path -LiteralPath $saved.HtmlFilePath) -or (Test-Path -LiteralPath $sourcePath)) { throw 'Manual archive move did not complete.' }
        if ($state.Added.HtmlFilePath -ne $saved.HtmlFilePath -or $state.Added.CandidateDate -ne '2026-12-07') { throw 'Archived path or candidate date was not persisted.' }
    }

    $editForm=[PSCustomObject]@{Id=41;Company='Example Company';JobTitle='Support Technician';Location='Lyon';Reference='REF-1';PublishedDate='';CandidateDate='2026-12-07';Source='Company website';AllowPotentialDuplicate=$true}
    $editResult=& $commands['Invoke-JatEditedApplicationSave'] -FormData $editForm -Operations $operations
    Assert-JatManualWorkflowTest -Name 'Edited application updates through injected persistence without touching archives' -Test {
        if ($editResult.Status -ne 'Saved' -or $state.Updated.Id -ne 41 -or $state.Updated.Data.JobTitle -ne 'Support Technician') { throw 'Edited application was not updated.' }
        if (-not (Test-Path -LiteralPath $saved.HtmlFilePath)) { throw 'Edit workflow modified the existing archive.' }
    }

    $missingTitleRejected=$false
    try { $bad=$form.PSObject.Copy(); $bad.JobTitle=''; $null=& $commands['Invoke-JatManualApplicationSave'] -FormData $bad -CaptureRoot $captureRoot -ArchiveRoot $archiveRoot -Operations $operations } catch { $missingTitleRejected=$true }
    Assert-JatManualWorkflowTest -Name 'Manual save rejects incomplete mandatory fields before persistence' -Test {
        if (-not $missingTitleRejected) { throw 'Missing job title was accepted.' }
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
