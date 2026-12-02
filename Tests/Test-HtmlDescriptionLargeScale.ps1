Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatLargeScaleResult {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Condition,
        [string]$Details = ''
    )

    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($Details)) {
            Write-Host "       $Details" -ForegroundColor DarkRed
        }
    }
}

function New-JatLargeScaleText {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string]$Prefix
    )

    $builder = [System.Text.StringBuilder]::new($Count * 12)
    for ($index = 0; $index -lt $Count; $index++) {
        if ($index -gt 0) { [void]$builder.Append(' ') }
        [void]$builder.Append($Prefix)
        [void]$builder.Append($index.ToString('D5'))
    }

    return $builder.ToString()
}

function Measure-JatLargeScaleComparison {
    param([Parameter(Mandatory)][int]$Count)

    Write-Host ''
    Write-Host "Starting comparison: $Count words per description" -ForegroundColor Yellow
    Write-Host 'The experimental two-row implementation is used; the original full matrix is deliberately not loaded.' -ForegroundColor DarkYellow

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()

    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    $process.Refresh()
    $privateBefore = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
    $workingBefore = [math]::Round($process.WorkingSet64 / 1MB, 1)

    $firstText = New-JatLargeScaleText -Count $Count -Prefix 'alpha'
    $secondText = New-JatLargeScaleText -Count $Count -Prefix 'bravo'
    $firstHtml = '<div data-testid="expandable-text-box">' + $firstText + '</div>'
    $secondHtml = '<div itemprop="description">' + $secondText + '</div>'

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = Compare-JatExternalHtmlCaptures -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8
    $stopwatch.Stop()

    $process.Refresh()
    $privateAfter = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
    $workingAfter = [math]::Round($process.WorkingSet64 / 1MB, 1)
    $peakWorking = [math]::Round($process.PeakWorkingSet64 / 1MB, 1)
    $privateDelta = [math]::Round($privateAfter - $privateBefore, 1)
    $workingDelta = [math]::Round($workingAfter - $workingBefore, 1)

    $valid = (
        $result.LinkedInWordCount -eq $Count -and
        $result.ExternalWordCount -eq $Count -and
        -not $result.HasCommonPassages -and
        $result.CommonPassages.Count -eq 0
    )

    Write-Host ("  Tokens LinkedIn       : {0}" -f $result.LinkedInWordCount)
    Write-Host ("  Tokens externe        : {0}" -f $result.ExternalWordCount)
    Write-Host ("  Temps                 : {0:N2} secondes" -f $stopwatch.Elapsed.TotalSeconds)
    Write-Host ("  Mémoire privée        : {0:N1} -> {1:N1} Mo (delta {2:N1} Mo)" -f $privateBefore, $privateAfter, $privateDelta)
    Write-Host ("  Working set           : {0:N1} -> {1:N1} Mo (delta {2:N1} Mo)" -f $workingBefore, $workingAfter, $workingDelta)
    Write-Host ("  Pic working set process: {0:N1} Mo (maximum depuis le démarrage de pwsh)" -f $peakWorking)
    Write-Host ("  Passages communs      : {0}" -f $result.CommonPassages.Count)

    Write-JatLargeScaleResult -Name "$Count words - counts and no-match result" -Condition $valid -Details 'Word counts or expected no-match result differ.'

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $process.Refresh()
    $privateAfterCleanup = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
    Write-Host ("  Mémoire privée après GC : {0:N1} Mo" -f $privateAfterCleanup)

    return [PSCustomObject]@{
        WordsPerSide = $Count
        Seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 2)
        PrivateBeforeMB = $privateBefore
        PrivateAfterMB = $privateAfter
        PrivateDeltaMB = $privateDelta
        WorkingBeforeMB = $workingBefore
        WorkingAfterMB = $workingAfter
        PeakWorkingSetMB = $peakWorking
        PrivateAfterGcMB = $privateAfterCleanup
        Passed = $valid
    }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Large Scale Description Test' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''
Write-Host 'Safety: only the experimental two-row module is loaded.' -ForegroundColor DarkYellow
Write-Host 'The original O(n*m) matrix implementation is intentionally not run at these sizes.' -ForegroundColor DarkYellow
Write-Host 'The 20,000-word comparison may take several minutes depending on the PC.' -ForegroundColor DarkYellow
Write-Host 'Memory values are process-level indicators, not an isolated allocation profiler.' -ForegroundColor DarkYellow

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-JatLargeScaleResult -Name 'Experimental module exists' -Condition $false -Details $modulePath
    exit 1
}

try {
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $command = Get-Command -Name Compare-JatExternalHtmlCaptures -ErrorAction Stop
    Write-JatLargeScaleResult -Name 'Experimental module loaded' -Condition ($null -ne $command)
}
catch {
    Write-JatLargeScaleResult -Name 'Experimental module loaded' -Condition $false -Details $_.Exception.Message
    exit 1
}

$measurements = [System.Collections.Generic.List[object]]::new()
foreach ($count in @(10000, 20000)) {
    $measurements.Add((Measure-JatLargeScaleComparison -Count $count))
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Large scale test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
$measurements | Select-Object WordsPerSide, Seconds, PrivateBeforeMB, PrivateAfterMB, PrivateDeltaMB, WorkingBeforeMB, WorkingAfterMB, PeakWorkingSetMB, PrivateAfterGcMB | Format-Table -AutoSize

Remove-Module -Name ExternalSource.Experimental -Force -ErrorAction SilentlyContinue

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'Large-scale experimental tests completed with expected functional results.' -ForegroundColor Green
    exit 0
}

Write-Host ''
Write-Host 'One or more large-scale tests failed.' -ForegroundColor Red
exit 1
