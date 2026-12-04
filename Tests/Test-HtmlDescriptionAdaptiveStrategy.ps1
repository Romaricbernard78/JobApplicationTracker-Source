Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$sparsePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
$adaptivePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Adaptive.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatAdaptiveResult {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Condition,
        [string]$Details = ''
    )

    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if ($Details) {
            Write-Host "       $Details" -ForegroundColor DarkRed
        }
    }
}

function New-JatAdaptiveHtml {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type
    )

    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }

    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatAdaptiveComparison {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [Parameter(Mandatory)][AllowEmptyString()][string]$First,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Second
    )

    $firstHtml = New-JatAdaptiveHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatAdaptiveHtml -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

function ConvertTo-JatComparableOutput {
    param([Parameter(Mandatory)][object]$Result)

    return [PSCustomObject]@{
        LinkedInWordCount = $Result.LinkedInWordCount
        ExternalWordCount = $Result.ExternalWordCount
        LinkedInDescription = $Result.LinkedInDescription
        ExternalDescription = $Result.ExternalDescription
        HasCommonPassages = $Result.HasCommonPassages
        CommonPassages = @($Result.CommonPassages)
    }
}

function Test-JatExactParity {
    param(
        [Parameter(Mandatory)][object]$Baseline,
        [Parameter(Mandatory)][object]$Sparse,
        [Parameter(Mandatory)][object]$Adaptive
    )

    $baselineJson = ConvertTo-Json -InputObject (ConvertTo-JatComparableOutput -Result $Baseline) -Depth 12 -Compress
    $sparseJson = ConvertTo-Json -InputObject (ConvertTo-JatComparableOutput -Result $Sparse) -Depth 12 -Compress
    $adaptiveJson = ConvertTo-Json -InputObject (ConvertTo-JatComparableOutput -Result $Adaptive) -Depth 12 -Compress

    return ($baselineJson -ceq $sparseJson -and $baselineJson -ceq $adaptiveJson)
}

function New-JatAdaptiveSequence {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string[]]$Vocabulary,
        [Parameter(Mandatory)][int]$Seed
    )

    $random = [System.Random]::new($Seed)
    $tokens = [string[]]::new($Count)

    for ($index = 0; $index -lt $Count; $index++) {
        $tokens[$index] = $Vocabulary[$random.Next(0, $Vocabulary.Count)]
    }

    return [string]::Join(' ', $tokens)
}

function Get-JatAdaptiveMedian {
    param([Parameter(Mandatory)][double[]]$Values)

    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)

    if (($sorted.Count % 2) -eq 1) {
        return [double]$sorted[$middle]
    }

    return ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2.0
}

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Adaptive DP Strategy Test'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Only experimental modules are loaded. Production is not modified.'

foreach ($modulePath in @($baselinePath, $sparsePath, $adaptivePath)) {
    Write-JatAdaptiveResult -Name "Module exists: $(Split-Path -Leaf $modulePath)" -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)
}

if (-not (Test-Path -LiteralPath $baselinePath) -or
    -not (Test-Path -LiteralPath $sparsePath) -or
    -not (Test-Path -LiteralPath $adaptivePath)) {
    throw 'One or more experimental modules are missing.'
}

$baselineModule = Import-Module -Name $baselinePath -Force -PassThru -ErrorAction Stop
$sparseModule = Import-Module -Name $sparsePath -Force -PassThru -ErrorAction Stop
$adaptiveModule = Import-Module -Name $adaptivePath -Force -PassThru -ErrorAction Stop

$commands = @(Get-Command -Name Compare-JatExternalHtmlCaptures -All -ErrorAction Stop)
$baselineCommand = @($commands | Where-Object { $_.ModuleName -eq $baselineModule.Name })
$sparseCommand = @($commands | Where-Object { $_.ModuleName -eq $sparseModule.Name })
$adaptiveCommand = @($commands | Where-Object { $_.ModuleName -eq $adaptiveModule.Name })

if ($baselineCommand.Count -ne 1 -or $sparseCommand.Count -ne 1 -or $adaptiveCommand.Count -ne 1) {
    throw "Unable to resolve comparison commands. Baseline=$($baselineCommand.Count), sparse=$($sparseCommand.Count), adaptive=$($adaptiveCommand.Count)"
}

$baselineCommand = $baselineCommand[0]
$sparseCommand = $sparseCommand[0]
$adaptiveCommand = $adaptiveCommand[0]
Write-JatAdaptiveResult -Name 'All three experimental implementations loaded' -Condition ($null -ne $baselineCommand -and $null -ne $sparseCommand -and $null -ne $adaptiveCommand)

# Warm each implementation before measuring.
$warmup = 'alpha beta gamma delta epsilon zeta eta theta'
[void](Invoke-JatAdaptiveComparison -Command $baselineCommand -First $warmup -Second $warmup)
[void](Invoke-JatAdaptiveComparison -Command $sparseCommand -First $warmup -Second $warmup)
[void](Invoke-JatAdaptiveComparison -Command $adaptiveCommand -First $warmup -Second $warmup)

# Deterministic randomized parity: short sequences with varied vocabulary overlap.
Write-Host ''
Write-Host 'Randomized exact parity checks:' -ForegroundColor Cyan
$randomPassed = 0
$randomFailed = 0

for ($case = 1; $case -le 120; $case++) {
    $random = [System.Random]::new(70000 + $case)
    $firstCount = $random.Next(0, 121)
    $secondCount = $random.Next(0, 121)
    $vocabularySize = $random.Next(3, 35)
    $vocabulary = [string[]]::new($vocabularySize)

    for ($index = 0; $index -lt $vocabularySize; $index++) {
        $vocabulary[$index] = "word$index"
    }

    $firstText = New-JatAdaptiveSequence -Count $firstCount -Vocabulary $vocabulary -Seed (80000 + $case)
    $secondText = New-JatAdaptiveSequence -Count $secondCount -Vocabulary $vocabulary -Seed (90000 + $case)

    $baseline = Invoke-JatAdaptiveComparison -Command $baselineCommand -First $firstText -Second $secondText
    $sparse = Invoke-JatAdaptiveComparison -Command $sparseCommand -First $firstText -Second $secondText
    $adaptive = Invoke-JatAdaptiveComparison -Command $adaptiveCommand -First $firstText -Second $secondText

    if (Test-JatExactParity -Baseline $baseline -Sparse $sparse -Adaptive $adaptive) {
        $randomPassed++
    } else {
        $randomFailed++
        Write-Host "[FAIL] Random case $case" -ForegroundColor Red
    }
}

Write-JatAdaptiveResult -Name '120 randomized cases: baseline, sparse and adaptive outputs identical' -Condition ($randomFailed -eq 0) -Details "Passed=$randomPassed; Failed=$randomFailed"

# Crossover scenarios include the previously measured transition zones.
$scenarioDefinitions = @(
    [PSCustomObject]@{ Tokens = 1000; Densities = @(0.25, 0.75, 1.25, 1.50, 2.00) }
    [PSCustomObject]@{ Tokens = 3000; Densities = @(0.25, 0.75, 1.50, 1.75, 2.50) }
    [PSCustomObject]@{ Tokens = 5000; Densities = @(0.25, 0.75, 1.50, 1.75, 2.50) }
)
$repeatCount = 3
$results = [System.Collections.Generic.List[object]]::new()
$adaptiveStrategyCounts = @{ Sparse = 0; TwoRow = 0; Empty = 0 }
$scenarioNumber = 0

Write-Host ''
Write-Host 'Three-way performance comparison (medians of 3 runs):' -ForegroundColor Cyan

foreach ($scenario in $scenarioDefinitions) {
    foreach ($targetDensity in $scenario.Densities) {
        $scenarioNumber++
        $tokenCount = [int]$scenario.Tokens
        $vocabularySize = [math]::Max(2, [int][math]::Round(100.0 / $targetDensity))
        $vocabulary = [string[]]::new($vocabularySize)

        for ($index = 0; $index -lt $vocabularySize; $index++) {
            $vocabulary[$index] = "term$index"
        }

        $firstText = New-JatAdaptiveSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (110000 + $scenarioNumber)
        $secondText = New-JatAdaptiveSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (130000 + $scenarioNumber)

        $baselineTimes = [System.Collections.Generic.List[double]]::new()
        $sparseTimes = [System.Collections.Generic.List[double]]::new()
        $adaptiveTimes = [System.Collections.Generic.List[double]]::new()
        $parity = $true
        $adaptiveResult = $null

        for ($repeat = 1; $repeat -le $repeatCount; $repeat++) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            [GC]::Collect()

            # Rotate execution order to reduce systematic order/JIT bias.
            $order = switch ($repeat) {
                1 { @('Baseline', 'Sparse', 'Adaptive') }
                2 { @('Sparse', 'Adaptive', 'Baseline') }
                default { @('Adaptive', 'Baseline', 'Sparse') }
            }

            $outputs = @{}
            foreach ($implementation in $order) {
                $command = switch ($implementation) {
                    'Baseline' { $baselineCommand }
                    'Sparse' { $sparseCommand }
                    'Adaptive' { $adaptiveCommand }
                }

                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $output = Invoke-JatAdaptiveComparison -Command $command -First $firstText -Second $secondText
                $watch.Stop()
                $elapsed = $watch.Elapsed.TotalMilliseconds
                $outputs[$implementation] = $output

                switch ($implementation) {
                    'Baseline' { $baselineTimes.Add($elapsed) }
                    'Sparse' { $sparseTimes.Add($elapsed) }
                    'Adaptive' {
                        $adaptiveTimes.Add($elapsed)
                        $adaptiveResult = $output
                    }
                }
            }

            if (-not (Test-JatExactParity -Baseline $outputs.Baseline -Sparse $outputs.Sparse -Adaptive $outputs.Adaptive)) {
                $parity = $false
            }
        }

        $baselineMedian = Get-JatAdaptiveMedian -Values $baselineTimes.ToArray()
        $sparseMedian = Get-JatAdaptiveMedian -Values $sparseTimes.ToArray()
        $adaptiveMedian = Get-JatAdaptiveMedian -Values $adaptiveTimes.ToArray()
        if ($adaptiveStrategyCounts.ContainsKey([string]$adaptiveResult.ComparisonStrategy)) {
            $adaptiveStrategyCounts[[string]$adaptiveResult.ComparisonStrategy]++
        } else {
            throw "Unexpected adaptive strategy: $($adaptiveResult.ComparisonStrategy)"
        }
        $adaptiveVsBaseline = if ($adaptiveMedian -gt 0) { $baselineMedian / $adaptiveMedian } else { [double]::PositiveInfinity }
        $adaptiveVsSparse = if ($adaptiveMedian -gt 0) { $sparseMedian / $adaptiveMedian } else { [double]::PositiveInfinity }

        Write-JatAdaptiveResult -Name "Three-way exact parity - $tokenCount tokens / target $targetDensity%" -Condition $parity

        $results.Add([PSCustomObject]@{
            Tokens = $tokenCount
            TargetDensityPercent = $targetDensity
            AdaptiveStrategy = $adaptiveResult.ComparisonStrategy
            DecisionDensityPercent = [math]::Round($adaptiveResult.CandidatePairDensityPercent, 4)
            TwoRowMedianMs = [math]::Round($baselineMedian, 2)
            SparseMedianMs = [math]::Round($sparseMedian, 2)
            AdaptiveMedianMs = [math]::Round($adaptiveMedian, 2)
            AdaptiveVsTwoRow = [math]::Round($adaptiveVsBaseline, 2)
            AdaptiveVsSparse = [math]::Round($adaptiveVsSparse, 2)
            ExactParity = $parity
        })

        Write-Host ("{0} tokens / target {1}%: selected {2}, TwoRow {3:N2} ms, Sparse {4:N2} ms, Adaptive {5:N2} ms, decision density {6:N4}%" -f $tokenCount, $targetDensity, $adaptiveResult.ComparisonStrategy, $baselineMedian, $sparseMedian, $adaptiveMedian, $adaptiveResult.CandidatePairDensityPercent)
    }
}

# Explicit edge scenarios: no shared vocabulary and a dense repeated-token case.
Write-Host ''
Write-Host 'Explicit edge scenarios:' -ForegroundColor Cyan
$repeatedTokens = [string[]]::new(600)
for ($index = 0; $index -lt $repeatedTokens.Length; $index++) {
    $repeatedTokens[$index] = 'repeat'
}
$repeatedText = [string]::Join(' ', $repeatedTokens)

$edgeScenarios = @(
    [PSCustomObject]@{
        Name = 'No shared vocabulary'
        First = [string]::Join(' ', [string[]](1..600 | ForEach-Object { "left$_" }))
        Second = [string]::Join(' ', [string[]](1..600 | ForEach-Object { "right$_" }))
    }
    [PSCustomObject]@{
        Name = '600 identical tokens'
        First = $repeatedText
        Second = $repeatedText
    }
)

foreach ($edge in $edgeScenarios) {
    $baseline = Invoke-JatAdaptiveComparison -Command $baselineCommand -First $edge.First -Second $edge.Second
    $sparse = Invoke-JatAdaptiveComparison -Command $sparseCommand -First $edge.First -Second $edge.Second
    $adaptive = Invoke-JatAdaptiveComparison -Command $adaptiveCommand -First $edge.First -Second $edge.Second
    $parity = Test-JatExactParity -Baseline $baseline -Sparse $sparse -Adaptive $adaptive

    Write-JatAdaptiveResult -Name "Exact parity - $($edge.Name)" -Condition $parity
    $expectedStrategy = if ($edge.Name -eq 'No shared vocabulary') { 'Sparse' } else { 'TwoRow' }
    Write-JatAdaptiveResult -Name "Expected strategy - $($edge.Name)" -Condition ($adaptive.ComparisonStrategy -eq $expectedStrategy) -Details "Expected=$expectedStrategy; Actual=$($adaptive.ComparisonStrategy)"
    Write-Host ("  Adaptive selected {0}; decision density {1:N4}%; passages {2}" -f $adaptive.ComparisonStrategy, $adaptive.CandidatePairDensityPercent, $adaptive.CommonPassages.Count)
}

Write-JatAdaptiveResult -Name 'Adaptive selected both Sparse and TwoRow during the matrix' -Condition ($adaptiveStrategyCounts.Sparse -gt 0 -and $adaptiveStrategyCounts.TwoRow -gt 0) -Details "Sparse=$($adaptiveStrategyCounts.Sparse); TwoRow=$($adaptiveStrategyCounts.TwoRow)"

Write-Host ''
Write-Host 'Adaptive strategy counts:' -ForegroundColor Cyan
[PSCustomObject]@{
    Sparse = $adaptiveStrategyCounts.Sparse
    TwoRow = $adaptiveStrategyCounts.TwoRow
    Empty = $adaptiveStrategyCounts.Empty
} | Format-List

Write-Host ''
Write-Host 'Performance summary:' -ForegroundColor Cyan
$results | Sort-Object Tokens, TargetDensityPercent | Format-Table -AutoSize

Write-Host ''
Write-Host 'Interpretation:' -ForegroundColor Cyan
Write-Host '  AdaptiveVsTwoRow > 1 : Adaptive was faster than TwoRow.'
Write-Host '  AdaptiveVsSparse > 1 : Adaptive was faster than Sparse.'
Write-Host '  DecisionDensityPercent is the accumulated candidate-pair density at decision time.'
Write-Host '  For TwoRow decisions it is an early-abort lower bound, not the full density.'
Write-Host '  Adaptive timings include index construction, decision and selected comparison.'
Write-Host '  All three implementations must return identical public comparison content.'

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -gt 0) {
    throw 'One or more adaptive strategy checks failed.'
}

Write-Host 'Adaptive DP strategy test completed.' -ForegroundColor Green
