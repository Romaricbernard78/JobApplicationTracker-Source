Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'
$passed = 0
$failed = 0

function Write-JatTestResult {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$Condition, [string]$Details = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($Details)) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatTokenSequence {
    param([Parameter(Mandatory)][int]$Count, [Parameter(Mandatory)][string]$Prefix)
    $tokens = [System.Collections.Generic.List[string]]::new()
    for ($index = 0; $index -lt $Count; $index++) { $tokens.Add(('{0}{1:D5}' -f $Prefix, $index)) }
    return [string]::Join(' ', $tokens)
}

function New-JatHtmlDescription {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$SourceType)
    if ($SourceType -eq 'LinkedIn') { return '<div data-testid="expandable-text-box">' + $Text + '</div>' }
    return '<div itemprop="description">' + $Text + '</div>'
}

function Measure-JatComparison {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$FirstText, [Parameter(Mandatory)][string]$SecondText, [Parameter(Mandatory)][bool]$ExpectedCommonPassage)
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    $process.Refresh()
    $memoryBefore = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
    $firstHtml = New-JatHtmlDescription -Text $FirstText -SourceType LinkedIn
    $secondHtml = New-JatHtmlDescription -Text $SecondText -SourceType External
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = Compare-JatExternalHtmlCaptures -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8
    $stopwatch.Stop()
    $process.Refresh()
    $memoryAfter = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
    $memoryDelta = [math]::Round($memoryAfter - $memoryBefore, 1)
    $actualCommonPassage = [bool]$result.HasCommonPassages
    $valid = ($actualCommonPassage -eq $ExpectedCommonPassage)
    Write-Host ''
    Write-Host $Name -ForegroundColor Yellow
    Write-Host ("  Tokens LinkedIn : {0}" -f $result.LinkedInWordCount)
    Write-Host ("  Tokens externe  : {0}" -f $result.ExternalWordCount)
    Write-Host ("  Temps           : {0:N2} secondes" -f $stopwatch.Elapsed.TotalSeconds)
    Write-Host ("  Mémoire privée  : {0:N1} Mo avant / {1:N1} Mo après (delta {2:N1} Mo)" -f $memoryBefore, $memoryAfter, $memoryDelta)
    Write-Host ("  Passages trouvés: {0}" -f $result.CommonPassages.Count)
    Write-JatTestResult -Name "$Name - résultat fonctionnel attendu" -Condition $valid -Details ("Attendu HasCommonPassages={0}, obtenu {1}" -f $ExpectedCommonPassage, $actualCommonPassage)
    return [PSCustomObject]@{ Name = $Name; Seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 2); MemoryBeforeMB = $memoryBefore; MemoryAfterMB = $memoryAfter; MemoryDeltaMB = $memoryDelta; LinkedInWords = $result.LinkedInWordCount; ExternalWords = $result.ExternalWordCount; CommonPassageCount = $result.CommonPassages.Count; Passed = $valid }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Description Performance Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''
Write-Host 'Note: les comparaisons 3 000 et 5 000 mots peuvent prendre du temps et utiliser' -ForegroundColor DarkYellow
Write-Host 'une quantité importante de mémoire. Les mesures sont indicatives et dépendent du PC.' -ForegroundColor DarkYellow
Write-Host ''
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { Write-Host "[FAIL] Module not found: $modulePath" -ForegroundColor Red; exit 1 }
try {
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $command = Get-Command -Name Compare-JatExternalHtmlCaptures -ErrorAction Stop
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition ($null -ne $command)
}
catch { Write-JatTestResult -Name 'ExternalSource module loaded' -Condition $false -Details $_.Exception.Message; exit 1 }

$measurements = [System.Collections.Generic.List[object]]::new()
foreach ($count in @(1000, 3000, 5000)) {
    $first = New-JatTokenSequence -Count $count -Prefix 'alpha'
    $second = New-JatTokenSequence -Count $count -Prefix 'bravo'
    $measurements.Add((Measure-JatComparison -Name "Échelle sans correspondance - $count mots par description" -FirstText $first -SecondText $second -ExpectedCommonPassage $false))
}

$longFirstPrefix = New-JatTokenSequence -Count 450 -Prefix 'left'
$longSecondPrefix = New-JatTokenSequence -Count 450 -Prefix 'right'
$longFirstSuffix = New-JatTokenSequence -Count 450 -Prefix 'taila'
$longSecondSuffix = New-JatTokenSequence -Count 450 -Prefix 'tailb'
$sharedPassage = 'technical support team maintains secure computer systems for business users during scheduled maintenance operations'
$nearMatchFirst = "$longFirstPrefix $sharedPassage $longFirstSuffix"
$nearMatchSecond = "$longSecondPrefix $sharedPassage $longSecondSuffix"
$measurements.Add((Measure-JatComparison -Name 'Descriptions longues avec un passage commun de 16 mots' -FirstText $nearMatchFirst -SecondText $nearMatchSecond -ExpectedCommonPassage $true))

$repeatedText = ('support network infrastructure security ' * 125).Trim()
$measurements.Add((Measure-JatComparison -Name 'Descriptions avec vocabulaire fortement répétitif (500 mots)' -FirstText $repeatedText -SecondText $repeatedText -ExpectedCommonPassage $true))

Remove-Module -Name ExternalSource -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Performance test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
Write-Host ''
Write-Host 'Measured results (informational; no hardware-specific time limit is enforced):' -ForegroundColor Cyan
$measurements | Select-Object Name, Seconds, MemoryBeforeMB, MemoryAfterMB, MemoryDeltaMB, CommonPassageCount | Format-Table -AutoSize -Wrap
if ($failed -eq 0) { Write-Host ''; Write-Host 'All description performance tests completed with expected functional results.' -ForegroundColor Green; exit 0 }
else { Write-Host ''; Write-Host 'One or more description performance tests returned an unexpected result.' -ForegroundColor Red; exit 1 }