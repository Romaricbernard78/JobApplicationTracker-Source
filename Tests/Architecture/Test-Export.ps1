[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:ExportedRows = [System.Collections.Generic.List[object]]::new()
$script:ExportOptions = $null
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Export-Excel {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)][object]$InputObject,
        [string]$Path,
        [string]$WorksheetName,
        [switch]$AutoSize,
        [switch]$AutoFilter,
        [switch]$FreezeTopRow,
        [switch]$BoldTopRow,
        [string]$TableName
    )
    begin {
        $script:ExportOptions = [PSCustomObject]@{
            Path=$Path; WorksheetName=$WorksheetName; AutoSize=[bool]$AutoSize
            AutoFilter=[bool]$AutoFilter; FreezeTopRow=[bool]$FreezeTopRow
            BoldTopRow=[bool]$BoldTopRow; TableName=$TableName
        }
    }
    process { $script:ExportedRows.Add($InputObject) }
}

function Assert-JatExportTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/Export.psm1') -Force -PassThru -ErrorAction Stop
$commands=$module.ExportedCommands
$exportCommand=Get-Command -Name 'Export-Excel' -CommandType Function -ErrorAction Stop
$formatDate={ param([string]$Value) if($Value){ return "FR:$Value" }; return '' }
$rows=@(
    [PSCustomObject]@{Id=1;Company="O'Brien";JobTitle='Admin systèmes';Location='Cluny';Reference='R-1';PublishedDate='2026-12-01';CandidateDate='2026-12-06';Source='LinkedIn';Status='Interview';RefusalBy='';ImportMethod='URL';HtmlFilePath='not-exported.htm'}
)
$path=Join-Path ([System.IO.Path]::GetTempPath()) 'JAT-export-test.xlsx'
try {
    $projected=& $commands['New-JatApplicationExportRows'] -Rows $rows -FormatDate $formatDate
    Assert-JatExportTest -Name 'Export projection contains only the agreed application fields and formats dates' -Test {
        $expected=@('Id','Company','JobTitle','Location','Reference','PublishedDate','CandidateDate','Source','Status','RefusalBy','ImportMethod')
        $actual=@($projected[0].PSObject.Properties.Name)
        if (($actual -join '|') -ne ($expected -join '|')) { throw 'Export field order or selection changed.' }
        if ($projected[0].PublishedDate -ne 'FR:2026-12-01' -or $projected[0].CandidateDate -ne 'FR:2026-12-06') {
            throw 'Export date formatting was not applied.'
        }
        if ($projected[0].Company -ne "O'Brien") { throw 'Apostrophes were not preserved.' }
    }

    $exportedPath=& $commands['Export-JatApplicationsToExcel'] -Rows $rows -Path $path -ExportCommand $exportCommand -FormatDate $formatDate
    Assert-JatExportTest -Name 'Excel export forwards the complete worksheet options and projected rows' -Test {
        if ($exportedPath -ne $path -or $script:ExportedRows.Count -ne 1) { throw 'The export command did not receive the row data.' }
        if ($script:ExportOptions.WorksheetName -ne 'Applications' -or -not $script:ExportOptions.AutoSize -or -not $script:ExportOptions.AutoFilter -or -not $script:ExportOptions.FreezeTopRow -or -not $script:ExportOptions.BoldTopRow -or $script:ExportOptions.TableName -ne 'Applications') {
            throw 'The worksheet formatting options changed.'
        }
    }

    $emptyRows = [object[]]@()
    $emptyRejected=$false
    try { $null=& $commands['Export-JatApplicationsToExcel'] -Rows $emptyRows -Path $path -ExportCommand $exportCommand -FormatDate $formatDate } catch { $emptyRejected=$_.Exception.Message -match 'no applications to export' }
    Assert-JatExportTest -Name 'Empty application lists are rejected before creating an export' -Test {
        if (-not $emptyRejected) { throw 'An empty export was accepted.' }
    }
}
finally { Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue }
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
