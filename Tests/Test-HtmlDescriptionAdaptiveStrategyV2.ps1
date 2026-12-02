Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePaths = @{
    TwoRow = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
    Sparse = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
    AdaptiveV1 = Join-Path $projectRoot 'Modules/Association/ExternalSource.Adaptive.Experimental.psm1'
    AdaptiveV2 = Join-Path $projectRoot 'Modules/Association/ExternalSource.AdaptiveV2.Experimental.psm1'
}
$passed = 0
$failed = 0

function Write-JatAdaptiveV2Result {
    param([string]$Name, [bool]$Condition, [string]$Details = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if ($Details) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatAdaptiveV2Html {
    param([AllowEmptyString()][string]$Text, [ValidateSet('LinkedIn', 'External')][string]$Type)
    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }
    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatAdaptiveV2Comparison {
    param([System.Management.Automation.CommandInfo]$Command, [AllowEmptyString()][string]$First, [AllowEmptyString()][string]$Second)
    $firstHtml = New-JatAdaptiveV2Html -Text $First -Type LinkedIn
    $secondHtml = New-JatAdaptiveV2Html -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

function ConvertTo-JatAdaptiveV2Comparable {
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

function Test-JatAdaptiveV2Parity {
    param([object[]]$Results)
    $reference = ConvertTo-Json -InputObject (ConvertTo-JatAdaptiveV2Comparable -Result $Results[0]) -Depth 12 -Compress
    for ($index = 1; $index -lt $Results.Count; $index++) {
        $candidate = ConvertTo-Json -InputObject (ConvertTo-JatAdaptiveV2Comparable -Result $Results[$index]) -Depth 12 -Compress
        if ($reference -cne $candidate) { return $false }
    }
    return $true
}

function New-JatAdaptiveV2Sequence {
    param([int]$Count, [string[]]$Vocabulary, [int]$Seed)
    $random = [System.Random]::new($Seed)
    $tokens = [string[]]::new($Count)
    for ($index = 0; $index -lt $Count; $index++) {
        $tokens[$index] = $Vocabulary[$random.Next(0, $Vocabulary.Count)]
    }
    return [string]::Join(' ', $tokens)
}

function Get-JatAdaptiveV2Median {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)
    if (($sorted.Count % 2) -eq 1) { return [double]$sorted[$middle] }
    return ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2.0
}

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Adaptive DP Strategy V2 Test'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Only experimental modules are loaded. Production is not modified.'

foreach ($name in $modulePaths.Keys) {
    $exists = Test-Path -LiteralPath $modulePaths[$name] -PathType Leaf
    Write-JatAdaptiveV2Result -Name "Module exists: $(Split-Path -Leaf $modulePaths[$name])" -Condition $exists
    if (-not $exists) { throw "Missing module: $($modulePaths[$name])" }
}

$loaded = @{}
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
    $loaded[$name] = Import-Module -Name $modulePaths[$name] -Force -PassThru -ErrorAction Stop
}
$commands = @{}
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
    $found = @(Get-Command -Name Compare-JatExternalHtmlCaptures -All | Where-Object { $_.ModuleName -eq $loaded[$name].Name })
    if ($found.Count -ne 1) { throw "Unable to resolve $name command; found $($found.Count)." }
    $commands[$name] = $found[0]
}
Write-JatAdaptiveV2Result -Name 'All four experimental implementations loaded' -Condition ($commands.Count -eq 4)

$warmup = 'alpha beta gamma delta epsilon zeta eta theta'
foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
    [void](Invoke-JatAdaptiveV2Comparison -Command $commands[$name] -First $warmup -Second $warmup)
}

Write-Host ''
Write-Host 'Randomized exact parity checks:' -ForegroundColor Cyan
$randomFailures = 0
for ($case = 1; $case -le 120; $case++) {
    $random = [System.Random]::new(170000 + $case)
    $firstCount = $random.Next(0, 151)
    $secondCount = $random.Next(0, 151)
    $vocabularySize = $random.Next(3, 40)
    $vocabulary = [string[]]::new($vocabularySize)
    for ($index = 0; $index -lt $vocabularySize; $index++) { $vocabulary[$index] = "random$index" }

    $first = New-JatAdaptiveV2Sequence -Count $firstCount -Vocabulary $vocabulary -Seed (180000 + $case)
    $second = New-JatAdaptiveV2Sequence -Count $secondCount -Vocabulary $vocabulary -Seed (190000 + $case)
    $outputs = @()
    foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
        $outputs += Invoke-JatAdaptiveV2Comparison -Command $commands[$name] -First $first -Second $second
    }
    if (-not (Test-JatAdaptiveV2Parity -Results $outputs)) {
        $randomFailures++
        Write-Host "[FAIL] Random case $case" -ForegroundColor Red
    }
}
Write-JatAdaptiveV2Result -Name '120 randomized cases: all four outputs identical' -Condition ($randomFailures -eq 0)

$scenarios = @(
    [PSCustomObject]@{ Tokens = 1000; Densities = @(0.25, 0.75, 1.25, 1.50, 2.00) }
    [PSCustomObject]@{ Tokens = 3000; Densities = @(0.25, 0.75, 1.50, 1.75, 2.50) }
    [PSCustomObject]@{ Tokens = 5000; Densities = @(0.25, 0.75, 1.50, 1.75, 2.50) }
)
$rows = [System.Collections.Generic.List[object]]::new()
$repeatCount = 3
$scenarioId = 0
$v2StrategyCounts = @{ Sparse = 0; TwoRow = 0; Empty = 0 }

Write-Host ''
Write-Host 'Four-way performance comparison (medians of 3 runs):' -ForegroundColor Cyan
foreach ($scenario in $scenarios) {
    foreach ($density in $scenario.Densities) {
        $scenarioId++
        $count = [int]$scenario.Tokens
        $vocabularySize = [math]::Max(2, [int][math]::Round(100.0 / $density))
        $vocabulary = [string[]]::new($vocabularySize)
        for ($index = 0; $index -lt $vocabularySize; $index++) { $vocabulary[$index] = "term$index" }

        $first = New-JatAdaptiveV2Sequence -Count $count -Vocabulary $vocabulary -Seed (210000 + $scenarioId)
        $second = New-JatAdaptiveV2Sequence -Count $count -Vocabulary $vocabulary -Seed (230000 + $scenarioId)
        $times = @{
            TwoRow = [System.Collections.Generic.List[double]]::new()
            Sparse = [System.Collections.Generic.List[double]]::new()
            AdaptiveV1 = [System.Collections.Generic.List[double]]::new()
            AdaptiveV2 = [System.Collections.Generic.List[double]]::new()
        }
        $parity = $true
        $lastV2 = $null

        for ($repeat = 1; $repeat -le $repeatCount; $repeat++) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            [GC]::Collect()
            $order = switch ($repeat) {
                1 { @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2') }
                2 { @('Sparse', 'AdaptiveV1', 'AdaptiveV2', 'TwoRow') }
                default { @('AdaptiveV1', 'AdaptiveV2', 'TwoRow', 'Sparse') }
            }
            $outputs = @{}
            foreach ($name in $order) {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $output = Invoke-JatAdaptiveV2Comparison -Command $commands[$name] -First $first -Second $second
                $watch.Stop()
                $times[$name].Add($watch.Elapsed.TotalMilliseconds)
                $outputs[$name] = $output
                if ($name -eq 'AdaptiveV2') { $lastV2 = $output }
            }
            if (-not (Test-JatAdaptiveV2Parity -Results @($outputs.TwoRow, $outputs.Sparse, $outputs.AdaptiveV1, $outputs.AdaptiveV2))) {
                $parity = $false
            }
        }

        $medians = @{}
        foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
            $medians[$name] = Get-JatAdaptiveV2Median -Values $times[$name].ToArray()
        }
        $strategy = [string]$lastV2.ComparisonStrategy
        if ($v2StrategyCounts.ContainsKey($strategy)) { $v2StrategyCounts[$strategy]++ }
        else { throw "Unexpected V2 strategy: $strategy" }

        Write-JatAdaptiveV2Result -Name "Four-way exact parity - $count tokens / target $density%" -Condition $parity
        $rows.Add([PSCustomObject]@{
            Tokens = $count
            TargetDensityPercent = $density
            V2Strategy = $strategy
            DecisionDensityPercent = [math]::Round($lastV2.CandidatePairDensityPercent, 4)
            TwoRowMedianMs = [math]::Round($medians.TwoRow, 2)
            SparseMedianMs = [math]::Round($medians.Sparse, 2)
            AdaptiveV1MedianMs = [math]::Round($medians.AdaptiveV1, 2)
            AdaptiveV2MedianMs = [math]::Round($medians.AdaptiveV2, 2)
            V2VsTwoRow = [math]::Round($medians.TwoRow / $medians.AdaptiveV2, 2)
            V2VsSparse = [math]::Round($medians.Sparse / $medians.AdaptiveV2, 2)
            FrequencyIndexMs = [math]::Round($lastV2.FrequencyIndexMs, 2)
            DecisionMs = [math]::Round($lastV2.DecisionMs, 2)
            PositionIndexMs = [math]::Round($lastV2.PositionIndexMs, 2)
            DpMs = [math]::Round($lastV2.DpMs, 2)
            PostProcessingMs = [math]::Round($lastV2.PostProcessingMs, 2)
        })
        if ($strategy -eq 'TwoRow') {
            Write-JatAdaptiveV2Result -Name "No positional index built when TwoRow is selected - $count tokens / $density%" -Condition ($lastV2.PositionIndexMs -eq 0)
        } elseif ($strategy -eq 'Sparse') {
            Write-JatAdaptiveV2Result -Name "Positional index built when Sparse is selected - $count tokens / $density%" -Condition ($lastV2.PositionIndexMs -gt 0)
        }
        Write-Host ("{0} tokens / {1}%: V2 selected {2}; TwoRow {3:N2} ms; Sparse {4:N2} ms; V1 {5:N2} ms; V2 {6:N2} ms" -f $count, $density, $strategy, $medians.TwoRow, $medians.Sparse, $medians.AdaptiveV1, $medians.AdaptiveV2)
    }
}

Write-Host ''
Write-Host 'Explicit edge scenarios:' -ForegroundColor Cyan
$repeated = [string]::Join(' ', [string[]]::new(600))
$repeatArray = [string[]]::new(600)
for ($index = 0; $index -lt 600; $index++) { $repeatArray[$index] = 'repeat' }
$repeated = [string]::Join(' ', $repeatArray)
$left = [string]::Join(' ', [string[]](1..600 | ForEach-Object { "left$_" }))
$right = [string]::Join(' ', [string[]](1..600 | ForEach-Object { "right$_" }))
$edges = @(
    [PSCustomObject]@{ Name = 'No shared vocabulary'; First = $left; Second = $right; Expected = 'Sparse' }
    [PSCustomObject]@{ Name = '600 identical tokens'; First = $repeated; Second = $repeated; Expected = 'TwoRow' }
)
foreach ($edge in $edges) {
    $outputs = @()
    foreach ($name in @('TwoRow', 'Sparse', 'AdaptiveV1', 'AdaptiveV2')) {
        $outputs += Invoke-JatAdaptiveV2Comparison -Command $commands[$name] -First $edge.First -Second $edge.Second
    }
    Write-JatAdaptiveV2Result -Name "Exact parity - $($edge.Name)" -Condition (Test-JatAdaptiveV2Parity -Results $outputs)
    Write-JatAdaptiveV2Result -Name "V2 expected strategy - $($edge.Name)" -Condition ($outputs[3].ComparisonStrategy -eq $edge.Expected) -Details "Expected=$($edge.Expected); Actual=$($outputs[3].ComparisonStrategy)"
}

Write-Host ''
Write-Host 'Adaptive V2 strategy counts:' -ForegroundColor Cyan
[PSCustomObject]@{ Sparse = $v2StrategyCounts.Sparse; TwoRow = $v2StrategyCounts.TwoRow; Empty = $v2StrategyCounts.Empty } | Format-List
Write-Host 'Performance and V2 phase timings:' -ForegroundColor Cyan
$rows | Sort-Object Tokens, TargetDensityPercent | Format-Table -AutoSize

Write-Host ''
Write-Host 'Interpretation:' -ForegroundColor Cyan
Write-Host '  V2 uses a frequency-only index for its decision phase.'
Write-Host '  Positional lists are built only when Sparse is selected.'
Write-Host '  V2 timings include frequency counting, decision, optional position index, DP and post-processing.'
Write-Host '  Phase timings are internal comparator measurements; outer medians include HTML extraction.'
Write-Host '  All implementations must return identical public comparison content.'

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
if ($failed -gt 0) { throw 'One or more Adaptive V2 checks failed.' }
Write-Host 'Adaptive DP strategy V2 test completed.' -ForegroundColor Green
