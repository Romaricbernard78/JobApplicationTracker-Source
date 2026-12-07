[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatDateFormattingTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/DateFormatting.psm1') -Force -PassThru -ErrorAction Stop
$storage=$module.ExportedCommands['ConvertTo-JatStorageDate']
$display=$module.ExportedCommands['ConvertTo-JatFrenchDisplayDate']

Assert-JatDateFormattingTest -Name 'French date is normalized to ISO storage format' -Test {
    if ((& $storage -DateText '07/12/2026') -ne '2026-12-07') { throw 'French date conversion failed.' }
}
Assert-JatDateFormattingTest -Name 'ISO date remains stable for storage' -Test {
    if ((& $storage -DateText '2026-12-07') -ne '2026-12-07') { throw 'ISO date conversion failed.' }
}
Assert-JatDateFormattingTest -Name 'Non-breaking spaces introduced by copy and paste are normalized' -Test {
    $dateWithSpaces = '07' + [char]0x00A0 + '/12' + [char]0x202F + '/2026'
    if ((& $storage -DateText $dateWithSpaces) -ne '2026-12-07') { throw 'Whitespace normalization failed.' }
}
Assert-JatDateFormattingTest -Name 'Empty published date is allowed only when requested' -Test {
    if ((& $storage -DateText '' -AllowEmpty) -ne '') { throw 'Allowed empty date changed.' }
    $rejected=$false
    try { $null=& $storage -DateText '' } catch { $rejected=$true }
    if (-not $rejected) { throw 'Required empty date was accepted.' }
}
Assert-JatDateFormattingTest -Name 'Invalid dates are rejected rather than silently normalized' -Test {
    $rejected=$false
    try { $null=& $storage -DateText '31/02/2026' } catch { $rejected=$true }
    if (-not $rejected) { throw 'Invalid calendar date was accepted.' }
}
Assert-JatDateFormattingTest -Name 'Storage dates are formatted for French display' -Test {
    if ((& $display -DateText '2026-12-07') -ne '07/12/2026') { throw 'French display date conversion failed.' }
}
Assert-JatDateFormattingTest -Name 'Unknown display values are preserved for review' -Test {
    if ((& $display -DateText 'date inconnue') -ne 'date inconnue' -or (& $display -DateText '') -ne '') { throw 'Unknown or empty display value changed.' }
}

Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
