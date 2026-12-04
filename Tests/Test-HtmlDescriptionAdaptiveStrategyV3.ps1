Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePaths = @{
    TwoRow = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
    Sparse = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
    AdaptiveV2 = Join-Path $projectRoot 'Modules/Association/ExternalSource.AdaptiveV2.Experimental.psm1'
    AdaptiveV3 = Join-Path $projectRoot 'Modules/Association/ExternalSource.AdaptiveV3.Experimental.psm1'
}
$passed = 0
$failed = 0

function Write-JatV3Result {
    param([string]$Name, [bool]$Condition, [string]$Details = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if ($Details) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatV3Html {
    param([AllowEmptyString()][string]$Text, [ValidateSet('LinkedIn', 'External')][string]$Type)
    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }
    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatV3Comparison {
    param([System.Management.Automation.CommandInfo]$Command,[AllowEmptyString()][string]$First,[AllowEmptyString()][string]$Second)
    $firstHtml = New-JatV3Html -Text $First -Type LinkedIn
    $secondHtml = New-JatV3Html -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

function ConvertTo-JatV3Comparable {
    param([object]$Result)
    return [PSCustomObject]@{
        LinkedInWordCount = $Result.LinkedInWordCount
        ExternalWordCount = $Result.ExternalWordCount
        LinkedInDescription = $Result.LinkedInDescription
        ExternalDescription = $Result.ExternalDescription
        HasCommonPassages = $Result.HasCommonPassages
        CommonPassages = @($Result.CommonPassages)
    }
}

function Test-JatV3Parity {
    param([object[]]$Results)
    $reference = ConvertTo-Json -InputObject (ConvertTo-JatV3Comparable -Result $Results[0]) -Depth 12 -Compress
    for ($index = 1; $index -lt $Results.Count; $index++) {
        $candidate = ConvertTo-Json -InputObject (ConvertTo-JatV3Comparable -Result $Results[$index]) -Depth 12 -Compress
        if ($reference -cne $candidate) { return $false }
    }
    return $true
}

function New-JatV3Sequence {
    param([int]$Count,[string[]]$Vocabulary,[int]$Seed)
    $random = [System.Random]::new($Seed)
    $tokens = [string[]]::new($Count)
    for ($index = 0; $index -lt $Count; $index++) { $tokens[$index] = $Vocabulary[$random.Next(0, $Vocabulary.Count)] }
    return [string]::Join(' ', $tokens)
}

function Get-JatV3Median {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)
    if (($sorted.Count % 2) -eq 1) { return [double]$sorted[$middle] }
    return ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2.0
}

function Get-JatV3Density {
    param([string]$First,[string]$Second)
    $firstTokens = @($First.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries))
    $secondTokens = @($Second.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries))
    $frequencies = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    foreach ($token in $secondTokens) {
        if ($frequencies.ContainsKey($token)) { $frequencies[$token]++ }
        else { $frequencies.Add($token, 1) }
    }
    [long]$pairs = 0
    foreach ($token in $firstTokens) {
        if ($frequencies.ContainsKey($token)) { $pairs += $frequencies[$token] }
    }
    [long]$total = [long]$firstTokens.Count * [long]$secondTokens.Count
    if ($total -eq 0) { return 0.0 }
    return 100.0 * [double]$pairs / [double]$total
}

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Adaptive V3 Shorter-Side Index'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Experimental only: no production modules or databases are modified.'

foreach ($name in $modulePaths.Keys) {
    $exists = Test-Path -LiteralPath $modulePaths[$name] -PathType Leaf
    Write-JatV3Result -Name "Module exists: $(Split-Path -Leaf $modulePaths[$name])" -Condition $exists
    if (-not $exists) { throw "Missing module: $($modulePaths[$name])" }
}

$loaded = @{}
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3')) {
    $loaded[$name] = Import-Module -Name $modulePaths[$name] -Force -PassThru -ErrorAction Stop
}
$commands = @{}
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3')) {
    $found = @(Get-Command -Name Compare-JatExternalHtmlCaptures -All | Where-Object { $_.ModuleName -eq $loaded[$name].Name })
    if ($found.Count -ne 1) { throw "Unable to resolve $name command; found $($found.Count)." }
    $commands[$name] = $found[0]
}
Write-JatV3Result -Name 'All four implementations loaded' -Condition ($commands.Count -eq 4)

$warmup = 'alpha beta gamma delta epsilon zeta eta theta'
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3')) {
    [void](Invoke-JatV3Comparison -Command $commands[$name] -First $warmup -Second $warmup)
}

Write-Host ''
Write-Host 'Asymmetric randomized exact parity checks:' -ForegroundColor Cyan
$randomFailures = 0
for ($case = 1; $case -le 80; $case++) {
    $random = [System.Random]::new(370000 + $case)
    $firstCount = $random.Next(1, 181)
    $secondCount = $random.Next(1, 181)
    if (($case % 2) -eq 0) { $firstCount = [math]::Max($firstCount, $secondCount * 3) }
    else { $secondCount = [math]::Max($secondCount, $firstCount * 3) }
    $vocabularySize = $random.Next(3, 45)
    $vocabulary = [string[]]::new($vocabularySize)
    for ($index = 0; $index -lt $vocabularySize; $index++) { $vocabulary[$index] = "asym$index" }
    $first = New-JatV3Sequence -Count $firstCount -Vocabulary $vocabulary -Seed (380000 + $case)
    $second = New-JatV3Sequence -Count $secondCount -Vocabulary $vocabulary -Seed (390000 + $case)
    $outputs = @()
    foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3')) {
        $outputs += Invoke-JatV3Comparison -Command $commands[$name] -First $first -Second $second
    }
    if (-not (Test-JatV3Parity -Results $outputs)) { $randomFailures++ }
}
Write-JatV3Result -Name '80 asymmetric randomized cases: all four outputs identical' -Condition ($randomFailures -eq 0)

$scenarios = @(
    [PSCustomObject]@{ FirstCount = 500; SecondCount = 5000; Densities = @(0.25, 0.75, 1.50) }
    [PSCustomObject]@{ FirstCount = 1000; SecondCount = 6000; Densities = @(0.25, 0.75, 1.50) }
    [PSCustomObject]@{ FirstCount = 6000; SecondCount = 1000; Densities = @(0.25, 0.75, 1.50) }
    [PSCustomObject]@{ FirstCount = 300; SecondCount = 10000; Densities = @(0.25, 0.75, 1.50) }
    [PSCustomObject]@{ FirstCount = 10000; SecondCount = 300; Densities = @(0.25, 0.75, 1.50) }
)
$rows = [System.Collections.Generic.List[object]]::new()
$repeatCount = 3
$scenarioId = 0

Write-Host ''
Write-Host 'Asymmetric performance comparison (medians of 3 runs):' -ForegroundColor Cyan
foreach ($scenario in $scenarios) {
    foreach ($density in $scenario.Densities) {
        $scenarioId++
        $firstCount = [int]$scenario.FirstCount
        $secondCount = [int]$scenario.SecondCount
        $vocabularySize = [math]::Max(2, [int][math]::Round(100.0 / $density))
        $vocabulary = [string[]]::new($vocabularySize)
        for ($index = 0; $index -lt $vocabularySize; $index++) { $vocabulary[$index] = "term$index" }
        $first = New-JatV3Sequence -Count $firstCount -Vocabulary $vocabulary -Seed (410000 + $scenarioId)
        $second = New-JatV3Sequence -Count $secondCount -Vocabulary $vocabulary -Seed (430000 + $scenarioId)
        $actualDensity = Get-JatV3Density -First $first -Second $second
        $times = @{
            TwoRow = [System.Collections.Generic.List[double]]::new()
            Sparse = [System.Collections.Generic.List[double]]::new()
            AdaptiveV2 = [System.Collections.Generic.List[double]]::new()
            AdaptiveV3 = [System.Collections.Generic.List[double]]::new()
        }
        $parity = $true
        $lastV3 = $null
        for ($repeat = 1; $repeat -le $repeatCount; $repeat++) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            [GC]::Collect()
            $order = switch ($repeat) {
                1 { @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3') }
                2 { @('Sparse', 'AdaptiveV3', 'TwoRow', 'AdaptiveV2') }
                default { @('AdaptiveV2', 'TwoRow', 'AdaptiveV3', 'Sparse') }
            }
            $outputs = @{}
            foreach ($name in $order) {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $output = Invoke-JatV3Comparison -Command $commands[$name] -First $first -Second $second
                $watch.Stop()
                $times[$name].Add($watch.Elapsed.TotalMilliseconds)
                $outputs[$name] = $output
                if ($name -eq 'AdaptiveV3') { $lastV3 = $output }
            }
            if (-not (Test-JatV3Parity -Results @($outputs.TwoRow, $outputs.Sparse, $outputs.AdaptiveV2, $outputs.AdaptiveV3))) { $parity = $false }
        }
        $medians = @{}
        foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV2', 'AdaptiveV3')) {
            $medians[$name] = Get-JatV3Median -Values $times[$name].ToArray()
        }
        Write-JatV3Result -Name "Exact parity - $firstCount x $secondCount / $density% target" -Condition $parity
        $rows.Add([PSCustomObject]@{
            LinkedInTokens = $firstCount
            ExternalTokens = $secondCount
            Ratio = [math]::Round([double]$firstCount / [double]$secondCount, 3)
            TargetDensityPercent = $density
            ActualDensityPercent = [math]::Round($actualDensity, 4)
            V3Strategy = [string]$lastV3.ComparisonStrategy
            V3DecisionDensityPercent = [math]::Round($lastV3.CandidatePairDensityPercent, 4)
            TwoRowMedianMs = [math]::Round($medians.TwoRow, 2)
            SparseMedianMs = [math]::Round($medians.Sparse, 2)
            AdaptiveV2MedianMs = [math]::Round($medians.AdaptiveV2, 2)
            AdaptiveV3MedianMs = [math]::Round($medians.AdaptiveV3, 2)
            V3VsTwoRow = [math]::Round($medians.TwoRow / $medians.AdaptiveV3, 2)
            V3VsSparse = [math]::Round($medians.Sparse / $medians.AdaptiveV3, 2)
        })
        Write-Host ("{0} x {1} / target {2}% / actual {3:N3}%: V3={4}; TwoRow={5:N2} ms; Sparse={6:N2} ms; V2={7:N2} ms; V3={8:N2} ms" -f $firstCount, $secondCount, $density, $actualDensity, $lastV3.ComparisonStrategy, $medians.TwoRow, $medians.Sparse, $medians.AdaptiveV2, $medians.AdaptiveV3)
    }
}

Write-Host ''
Write-Host 'Adaptive V3 asymmetric performance summary:' -ForegroundColor Cyan
$rows | Sort-Object LinkedInTokens, ExternalTokens, TargetDensityPercent | Format-Table -AutoSize
Write-Host ''
Write-Host 'V3 builds its frequency index from the shorter description, scans the longer description,'
Write-Host 'then builds positional lists only if Sparse is selected. Production remains unchanged.'
Write-Host ''
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
if ($failed -gt 0) { throw 'One or more Adaptive V3 checks failed.' }
Write-Host 'Adaptive V3 asymmetric test completed.' -ForegroundColor Green
