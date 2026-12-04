Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$sparsePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatRefinementResult {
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

function New-JatRefinementHtml {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type
    )

    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }

    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatRefinementComparison {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [Parameter(Mandatory)][AllowEmptyString()][string]$First,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Second
    )

    $firstHtml = New-JatRefinementHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatRefinementHtml -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

function New-JatRefinementSequence {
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

function Measure-JatRefinementPairDensity {
    param(
        [Parameter(Mandatory)][string[]]$FirstTokens,
        [Parameter(Mandatory)][string[]]$SecondTokens
    )

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $firstCounts = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    $secondCounts = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)

    foreach ($token in $FirstTokens) {
        if ($firstCounts.ContainsKey($token)) {
            $firstCounts[$token]++
        } else {
            $firstCounts[$token] = 1
        }
    }

    foreach ($token in $SecondTokens) {
        if ($secondCounts.ContainsKey($token)) {
            $secondCounts[$token]++
        } else {
            $secondCounts[$token] = 1
        }
    }

    [long]$candidatePairs = 0
    foreach ($entry in $firstCounts.GetEnumerator()) {
        if ($secondCounts.ContainsKey($entry.Key)) {
            $candidatePairs += [long]$entry.Value * [long]$secondCounts[$entry.Key]
        }
    }

    [long]$totalPairs = [long]$FirstTokens.Count * [long]$SecondTokens.Count
    $densityPercent = if ($totalPairs -gt 0) {
        100.0 * [double]$candidatePairs / [double]$totalPairs
    } else {
        0.0
    }
    $watch.Stop()

    return [PSCustomObject]@{
        CandidatePairs = $candidatePairs
        TotalPairs = $totalPairs
        DensityPercent = $densityPercent
        ElapsedMilliseconds = $watch.Elapsed.TotalMilliseconds
    }
}

function Get-JatRefinementMedian {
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
Write-Host ' JobApplicationTracker - Adaptive DP Crossover Refinement'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Only experimental modules are loaded. Production is not modified.'

foreach ($modulePath in @($baselinePath, $sparsePath)) {
    Write-JatRefinementResult -Name "Module exists: $(Split-Path -Leaf $modulePath)" -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)
}

if (-not (Test-Path -LiteralPath $baselinePath) -or -not (Test-Path -LiteralPath $sparsePath)) {
    throw 'One or both experimental modules are missing.'
}

$baselineModule = Import-Module -Name $baselinePath -Force -PassThru -ErrorAction Stop
$sparseModule = Import-Module -Name $sparsePath -Force -PassThru -ErrorAction Stop
$commands = @(Get-Command -Name Compare-JatExternalHtmlCaptures -All -ErrorAction Stop)
$baselineCommand = @($commands | Where-Object { $_.ModuleName -eq $baselineModule.Name })
$sparseCommand = @($commands | Where-Object { $_.ModuleName -eq $sparseModule.Name })

if ($baselineCommand.Count -ne 1 -or $sparseCommand.Count -ne 1) {
    throw "Unable to resolve comparison commands. Baseline=$($baselineCommand.Count), sparse=$($sparseCommand.Count)"
}

$baselineCommand = $baselineCommand[0]
$sparseCommand = $sparseCommand[0]
Write-JatRefinementResult -Name 'Both experimental implementations loaded' -Condition ($null -ne $baselineCommand -and $null -ne $sparseCommand)

# Warm both implementations before measuring.
$warmup = 'alpha beta gamma delta epsilon zeta eta theta'
[void](Invoke-JatRefinementComparison -Command $baselineCommand -First $warmup -Second $warmup)
[void](Invoke-JatRefinementComparison -Command $sparseCommand -First $warmup -Second $warmup)

$scenarios = @(
    [PSCustomObject]@{ Tokens = 1000; Densities = @(1.25, 1.50, 1.75, 2.00) }
    [PSCustomObject]@{ Tokens = 3000; Densities = @(1.50, 1.75, 2.00, 2.50, 3.00) }
    [PSCustomObject]@{ Tokens = 5000; Densities = @(1.50, 1.75, 2.00, 2.50, 3.00, 4.00) }
)
$repeatCount = 3
$results = [System.Collections.Generic.List[object]]::new()
$scenarioNumber = 0

foreach ($scenario in $scenarios) {
    foreach ($targetDensity in $scenario.Densities) {
        $scenarioNumber++
        $tokenCount = [int]$scenario.Tokens
        $vocabularySize = [math]::Max(2, [int][math]::Round(100.0 / $targetDensity))
        $vocabulary = [string[]]::new($vocabularySize)

        for ($index = 0; $index -lt $vocabularySize; $index++) {
            $vocabulary[$index] = "term$index"
        }

        $firstText = New-JatRefinementSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (36000 + $scenarioNumber)
        $secondText = New-JatRefinementSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (48000 + $scenarioNumber)
        $firstTokens = $firstText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
        $secondTokens = $secondText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
        $density = Measure-JatRefinementPairDensity -FirstTokens $firstTokens -SecondTokens $secondTokens

        $baselineTimes = [System.Collections.Generic.List[double]]::new()
        $sparseTimes = [System.Collections.Generic.List[double]]::new()
        $parity = $true
        $baselinePassages = -1
        $sparsePassages = -1

        for ($repeat = 1; $repeat -le $repeatCount; $repeat++) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            [GC]::Collect()

            if (($repeat % 2) -eq 1) {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $baseline = Invoke-JatRefinementComparison -Command $baselineCommand -First $firstText -Second $secondText
                $watch.Stop()
                $baselineTimes.Add($watch.Elapsed.TotalMilliseconds)

                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $sparse = Invoke-JatRefinementComparison -Command $sparseCommand -First $firstText -Second $secondText
                $watch.Stop()
                $sparseTimes.Add($watch.Elapsed.TotalMilliseconds)
            } else {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $sparse = Invoke-JatRefinementComparison -Command $sparseCommand -First $firstText -Second $secondText
                $watch.Stop()
                $sparseTimes.Add($watch.Elapsed.TotalMilliseconds)

                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $baseline = Invoke-JatRefinementComparison -Command $baselineCommand -First $firstText -Second $secondText
                $watch.Stop()
                $baselineTimes.Add($watch.Elapsed.TotalMilliseconds)
            }

            $baselineJson = ConvertTo-Json -InputObject $baseline -Depth 12 -Compress
            $sparseJson = ConvertTo-Json -InputObject $sparse -Depth 12 -Compress

            if ($baselineJson -cne $sparseJson) {
                $parity = $false
            }

            $baselinePassages = $baseline.CommonPassages.Count
            $sparsePassages = $sparse.CommonPassages.Count
        }

        $baselineMedian = Get-JatRefinementMedian -Values $baselineTimes.ToArray()
        $sparseMedian = Get-JatRefinementMedian -Values $sparseTimes.ToArray()
        $ratio = if ($sparseMedian -gt 0) { $baselineMedian / $sparseMedian } else { [double]::PositiveInfinity }

        Write-JatRefinementResult -Name "Exact output parity - $tokenCount tokens / target $targetDensity%" -Condition $parity -Details "Baseline passages=$baselinePassages; sparse passages=$sparsePassages"

        $results.Add([PSCustomObject]@{
            Tokens = $tokenCount
            TargetDensityPercent = $targetDensity
            ActualDensityPercent = [math]::Round($density.DensityPercent, 4)
            CandidatePairs = $density.CandidatePairs
            DensityCalculationMs = [math]::Round($density.ElapsedMilliseconds, 3)
            TwoRowMedianMs = [math]::Round($baselineMedian, 2)
            SparseMedianMs = [math]::Round($sparseMedian, 2)
            TwoRowOverSparse = [math]::Round($ratio, 2)
            SparseFaster = ($sparseMedian -lt $baselineMedian)
            Passages = $sparsePassages
            ExactParity = $parity
        })

        Write-Host ("Measured {0} tokens at target {1}% (actual {2:N4}%): TwoRow {3:N2} ms, Sparse {4:N2} ms, density calculation {5:N3} ms" -f $tokenCount, $targetDensity, $density.DensityPercent, $baselineMedian, $sparseMedian, $density.ElapsedMilliseconds)
    }
}

Write-Host ''
Write-Host 'Refined crossover matrix (medians of 3 runs):' -ForegroundColor Cyan
$results | Sort-Object Tokens, TargetDensityPercent | Format-Table -AutoSize

Write-Host ''
Write-Host 'Estimated crossover intervals:' -ForegroundColor Cyan
foreach ($scenario in $scenarios) {
    $rows = @($results | Where-Object { $_.Tokens -eq $scenario.Tokens } | Sort-Object ActualDensityPercent)
    $lastSparseWin = @($rows | Where-Object { $_.SparseFaster } | Select-Object -Last 1)
    $firstTwoRowWin = @($rows | Where-Object { -not $_.SparseFaster } | Select-Object -First 1)

    if ($lastSparseWin.Count -gt 0 -and $firstTwoRowWin.Count -gt 0) {
        Write-Host ("{0} tokens: crossover lies approximately between {1:N4}% (Sparse faster) and {2:N4}% (TwoRow faster)." -f $scenario.Tokens, $lastSparseWin[0].ActualDensityPercent, $firstTwoRowWin[0].ActualDensityPercent)
    } elseif ($lastSparseWin.Count -gt 0) {
        Write-Host ("{0} tokens: Sparse remained faster through the maximum tested density ({1:N4}%)." -f $scenario.Tokens, $lastSparseWin[0].ActualDensityPercent)
    } elseif ($firstTwoRowWin.Count -gt 0) {
        Write-Host ("{0} tokens: TwoRow was already faster at the minimum tested density ({1:N4}%)." -f $scenario.Tokens, $firstTwoRowWin[0].ActualDensityPercent)
    } else {
        Write-Host ("{0} tokens: no crossover observed in this measurement range." -f $scenario.Tokens)
    }
}

Write-Host ''
Write-Host 'Density calculation overhead:' -ForegroundColor Cyan
$results |
    Group-Object -Property Tokens |
    ForEach-Object {
        $values = @($_.Group | ForEach-Object { $_.DensityCalculationMs })
        [PSCustomObject]@{
            Tokens = [int]$_.Name
            AverageDensityCalculationMs = [math]::Round(($values | Measure-Object -Average).Average, 3)
            MaximumDensityCalculationMs = [math]::Round(($values | Measure-Object -Maximum).Maximum, 3)
        }
    } |
    Format-Table -AutoSize

Write-Host ''
Write-Host 'Interpretation:' -ForegroundColor Cyan
Write-Host '  TwoRowOverSparse > 1 : Sparse DP was faster.'
Write-Host '  TwoRowOverSparse < 1 : Two-row DP was faster.'
Write-Host '  Density is measured as equal-token position pairs / all possible position pairs.'
Write-Host '  Timings are medians of three runs; density calculation is timed separately.'
Write-Host '  Random sequences control vocabulary overlap; they do not represent every real description.'

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -gt 0) {
    throw 'One or more adaptive refinement parity checks failed.'
}

Write-Host 'Adaptive DP crossover refinement completed.' -ForegroundColor Green
