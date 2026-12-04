Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$sparsePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatCrossoverResult {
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

function New-JatCrossoverHtml {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type
    )

    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }

    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatCrossoverComparison {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [Parameter(Mandatory)][AllowEmptyString()][string]$First,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Second
    )

    $firstHtml = New-JatCrossoverHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatCrossoverHtml -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

function New-JatCrossoverSequence {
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

function Measure-JatPairDensity {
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

function Get-JatMedian {
    param(
        [Parameter(Mandatory)][double[]]$Values
    )

    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)

    if (($sorted.Count % 2) -eq 1) {
        return [double]$sorted[$middle]
    }

    return ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2.0
}

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Adaptive DP Crossover Matrix'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Only experimental modules are loaded. Production is not modified.'

foreach ($modulePath in @($baselinePath, $sparsePath)) {
    Write-JatCrossoverResult -Name "Module exists: $(Split-Path -Leaf $modulePath)" -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)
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
Write-JatCrossoverResult -Name 'Both experimental implementations loaded' -Condition ($null -ne $baselineCommand -and $null -ne $sparseCommand)

# Warm both modules before collecting measurements.
$warmup = 'alpha beta gamma delta epsilon zeta eta theta'
[void](Invoke-JatCrossoverComparison -Command $baselineCommand -First $warmup -Second $warmup)
[void](Invoke-JatCrossoverComparison -Command $sparseCommand -First $warmup -Second $warmup)

$tokenCounts = @(1000, 3000, 5000)
$targetDensities = @(0.25, 0.50, 0.75, 1.00, 1.25, 1.50)
$repeatCount = 3
$results = [System.Collections.Generic.List[object]]::new()
$scenarioNumber = 0

foreach ($tokenCount in $tokenCounts) {
    foreach ($targetDensity in $targetDensities) {
        $scenarioNumber++

        # For two independently sampled sequences from the same vocabulary,
        # expected equal-token pair density is approximately 1 / vocabulary size.
        $vocabularySize = [math]::Max(2, [int][math]::Round(100.0 / $targetDensity))
        $vocabulary = [string[]]::new($vocabularySize)

        for ($index = 0; $index -lt $vocabularySize; $index++) {
            $vocabulary[$index] = "term$index"
        }

        $firstText = New-JatCrossoverSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (12000 + $scenarioNumber)
        $secondText = New-JatCrossoverSequence -Count $tokenCount -Vocabulary $vocabulary -Seed (24000 + $scenarioNumber)
        $firstTokens = $firstText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
        $secondTokens = $secondText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)

        $density = Measure-JatPairDensity -FirstTokens $firstTokens -SecondTokens $secondTokens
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
                $baseline = Invoke-JatCrossoverComparison -Command $baselineCommand -First $firstText -Second $secondText
                $watch.Stop()
                $baselineTimes.Add($watch.Elapsed.TotalMilliseconds)

                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $sparse = Invoke-JatCrossoverComparison -Command $sparseCommand -First $firstText -Second $secondText
                $watch.Stop()
                $sparseTimes.Add($watch.Elapsed.TotalMilliseconds)
            } else {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $sparse = Invoke-JatCrossoverComparison -Command $sparseCommand -First $firstText -Second $secondText
                $watch.Stop()
                $sparseTimes.Add($watch.Elapsed.TotalMilliseconds)

                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $baseline = Invoke-JatCrossoverComparison -Command $baselineCommand -First $firstText -Second $secondText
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

        $baselineMedian = Get-JatMedian -Values $baselineTimes.ToArray()
        $sparseMedian = Get-JatMedian -Values $sparseTimes.ToArray()
        $ratio = if ($sparseMedian -gt 0) { $baselineMedian / $sparseMedian } else { [double]::PositiveInfinity }

        Write-JatCrossoverResult -Name "Exact output parity - $tokenCount tokens / target $targetDensity%" -Condition $parity -Details "Baseline passages=$baselinePassages; sparse passages=$sparsePassages"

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
Write-Host 'Crossover matrix (medians of 3 runs):' -ForegroundColor Cyan
$results | Sort-Object Tokens, TargetDensityPercent | Format-Table -AutoSize

Write-Host ''
Write-Host 'Density calculation overhead:' -ForegroundColor Cyan
$results |
    Group-Object -Property Tokens |
    ForEach-Object {
        $values = @($_.Group | ForEach-Object { $_.DensityCalculationMs })
        $average = ($values | Measure-Object -Average).Average
        $maximum = ($values | Measure-Object -Maximum).Maximum
        [PSCustomObject]@{
            Tokens = [int]$_.Name
            AverageDensityCalculationMs = [math]::Round($average, 3)
            MaximumDensityCalculationMs = [math]::Round($maximum, 3)
        }
    } |
    Format-Table -AutoSize

Write-Host ''
Write-Host 'Interpretation:' -ForegroundColor Cyan
Write-Host '  TwoRowOverSparse > 1 : Sparse DP was faster.'
Write-Host '  TwoRowOverSparse < 1 : Two-row DP was faster.'
Write-Host '  ActualDensityPercent : measured equal-token position pairs / all possible position pairs.'
Write-Host '  Timings are medians of three runs; density calculation is measured separately.'
Write-Host '  Random sequences are used to control vocabulary overlap, not to simulate all real job descriptions.'

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -gt 0) {
    throw 'One or more adaptive crossover parity checks failed.'
}

Write-Host 'Adaptive DP crossover matrix completed.' -ForegroundColor Green
