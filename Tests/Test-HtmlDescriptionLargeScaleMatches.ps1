Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatMatchResult {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$Condition, [string]$Details = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if ($Details) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatUniqueTokens {
    param([Parameter(Mandatory)][int]$Count, [Parameter(Mandatory)][string]$Prefix)
    $items = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Count; $i++) { $items.Add(('{0}{1:D5}' -f $Prefix, $i)) }
    return ,$items
}

function New-JatHtml {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][ValidateSet('LinkedIn','External')][string]$Type)
    if ($Type -eq 'LinkedIn') { return '<div data-testid="expandable-text-box">' + $Text + '</div>' }
    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatLargeMatch {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][System.Collections.Generic.List[string]]$FirstTokens,
        [Parameter(Mandatory)][System.Collections.Generic.List[string]]$SecondTokens,
        [Parameter(Mandatory)][string[]]$ExpectedPassages,
        [Parameter(Mandatory)][int]$ExpectedFirstStart,
        [Parameter(Mandatory)][int]$ExpectedSecondStart
    )
    $firstText = [string]::Join(' ', $FirstTokens.ToArray())
    $secondText = [string]::Join(' ', $SecondTokens.ToArray())
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = Compare-JatExternalHtmlCaptures -LinkedInHtml (New-JatHtml -Text $firstText -Type LinkedIn) -ExternalHtml (New-JatHtml -Text $secondText -Type External) -MinimumWords 8
    $watch.Stop()

    $actualTexts = @($result.CommonPassages | ForEach-Object { $_.Text })
    $allExpected = $true
    foreach ($passage in $ExpectedPassages) {
        if ($actualTexts -cnotcontains $passage) { $allExpected = $false }
    }
    $expectedPositionWordCount = ($ExpectedPassages[0] -split '\\s+').Count
    $positionFound = @($result.CommonPassages | Where-Object {
        $_.FirstStartIndex -eq $ExpectedFirstStart -and
        $_.SecondStartIndex -eq $ExpectedSecondStart -and
        $_.WordCount -eq $expectedPositionWordCount
    }).Count -gt 0
    $valid = $result.HasCommonPassages -and $allExpected -and $positionFound

    Write-Host ""
    Write-Host $Name -ForegroundColor Yellow
    Write-Host ("  Tokens LinkedIn  : {0}" -f $result.LinkedInWordCount)
    Write-Host ("  Tokens externe   : {0}" -f $result.ExternalWordCount)
    Write-Host ("  Temps            : {0:N2} secondes" -f $watch.Elapsed.TotalSeconds)
    Write-Host ("  Passages trouvés : {0}" -f $result.CommonPassages.Count)
    $actualMetadata = @($result.CommonPassages | ForEach-Object {
        "First=$($_.FirstStartIndex), Second=$($_.SecondStartIndex), Words=$($_.WordCount)"
    }) -join '; '
    Write-JatMatchResult -Name "$Name - passages and positions preserved" -Condition $valid -Details ("Expected: {0}; actual: {1}; expected start indexes: {2}/{3}, expected words: {4}; actual metadata: {5}" -f ($ExpectedPassages -join ' | '), ($actualTexts -join ' | '), $ExpectedFirstStart, $ExpectedSecondStart, $expectedPositionWordCount, $actualMetadata)
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host " JobApplicationTracker - Large Scale Match Tests" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Only the experimental two-row module is loaded." -ForegroundColor DarkYellow
Write-Host "The original full-matrix implementation is not run." -ForegroundColor DarkYellow

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-JatMatchResult -Name 'Experimental module exists' -Condition $false -Details $modulePath
    exit 1
}
Import-Module -Name $modulePath -Force -ErrorAction Stop
Write-JatMatchResult -Name 'Experimental module loaded' -Condition ($null -ne (Get-Command Compare-JatExternalHtmlCaptures -ErrorAction Stop))

$shared = 'technical support team maintains secure computer systems for business users during scheduled maintenance operations'
$sharedTokens = $shared.Split(' ')

foreach ($count in @(10000, 20000)) {
    $first = New-JatUniqueTokens -Count $count -Prefix 'first'
    $second = New-JatUniqueTokens -Count $count -Prefix 'other'
    $firstStart = [int]($count / 3)
    $secondStart = [int](2 * $count / 3)
    for ($i = 0; $i -lt $sharedTokens.Count; $i++) {
        $first.Insert($firstStart + $i, $sharedTokens[$i])
        $second.Insert($secondStart + $i, $sharedTokens[$i])
    }
    Invoke-JatLargeMatch -Name "$count words - one shared 12-word passage" -FirstTokens $first -SecondTokens $second -ExpectedPassages @($shared) -ExpectedFirstStart $firstStart -ExpectedSecondStart $secondStart
}

# A repeated passage appears twice in the first description and once in the second.
# Insert in descending index order so the intended token indexes remain stable.
$first = New-JatUniqueTokens -Count 10000 -Prefix 'multiA'
$second = New-JatUniqueTokens -Count 10000 -Prefix 'multiB'
$passageOne = 'network security support operations for critical business applications working day across regions'
$passageTwo = 'technical infrastructure monitoring ensures reliable service availability for users during business hours'
$p1 = $passageOne.Split(' ')
$p2 = $passageTwo.Split(' ')
$first.InsertRange(7000, [string[]]$p1)
$first.InsertRange(1500, [string[]]$p1)
$first.InsertRange(8000, [string[]]$p2)
$second.InsertRange(7500, [string[]]$p1)
$second.InsertRange(2500, [string[]]$p2)
$secondPassageOneStart = 7500 + $p2.Count
Invoke-JatLargeMatch -Name '10000 words - two distinct passages and repeated occurrence' -FirstTokens $first -SecondTokens $second -ExpectedPassages @($passageOne, $passageTwo) -ExpectedFirstStart 1500 -ExpectedSecondStart $secondPassageOneStart

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host " Large scale match test summary" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
Remove-Module -Name ExternalSource.Experimental -Force -ErrorAction SilentlyContinue
if ($failed -eq 0) {
    Write-Host "All large-scale common-passage tests passed." -ForegroundColor Green
    exit 0
}
Write-Host "One or more large-scale common-passage tests failed." -ForegroundColor Red
exit 1
