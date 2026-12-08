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
$franceTravail=$module.ExportedCommands['ConvertFrom-JatFranceTravailRelativeDate']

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


Assert-JatDateFormattingTest -Name 'France Travail today is anchored to the capture timestamp' -Test {
    if ((& $franceTravail -Description "Offre publiée aujourd'hui sur France Travail" -CapturedAt '2026-12-07T23:40:00+01:00') -ne '2026-12-07') { throw 'Today relative date did not use the capture timestamp.' }
}
Assert-JatDateFormattingTest -Name 'France Travail yesterday uses the capture calendar date' -Test {
    if ((& $franceTravail -Description 'Offre publiée hier' -CapturedAt '2026-12-07T00:10:00+01:00') -ne '2026-12-06') { throw 'Yesterday relative date failed.' }
}
Assert-JatDateFormattingTest -Name 'France Travail relative units are converted from capture time' -Test {
    $cases = @(
        @{ Text='Offre publiée il y a 2 minutes'; Expected='2026-12-07' },
        @{ Text='Offre publiée il y a 3 heures'; Expected='2026-12-07' },
        @{ Text='Offre publiée il y a 4 jours'; Expected='2026-12-03' },
        @{ Text='Offre publiée il y a 2 semaines'; Expected='2026-11-23' },
        @{ Text='Offre publiée il y a 1 mois'; Expected='2026-11-07' },
        @{ Text='Offre publiée il y a 1 an'; Expected='2025-12-07' }
    )
    foreach ($case in $cases) {
        $actual = & $franceTravail -Description $case.Text -CapturedAt '2026-12-07T12:00:00+01:00'
        if ($actual -ne $case.Expected) { throw "Relative date '$($case.Text)' returned '$actual', expected '$($case.Expected)'." }
    }
}
Assert-JatDateFormattingTest -Name 'France Travail parser ignores descriptions without publication wording' -Test {
    if ((& $franceTravail -Description 'Découvrez nos offres similaires' -CapturedAt '2026-12-07T12:00:00+01:00') -ne '') { throw 'Unrelated description produced a publication date.' }
    if ((& $franceTravail -Description '' -CapturedAt '2026-12-07T12:00:00+01:00') -ne '') { throw 'Empty description produced a publication date.' }
}

Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
