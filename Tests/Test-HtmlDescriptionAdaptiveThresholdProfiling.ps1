Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$sparsePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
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

function Get-JatPairDensity {
    param(
        [Parameter(Mandatory)][string[]]$FirstTokens,
        [Parameter(Mandatory)][string[]]$SecondTokens
    )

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
    $density = if ($totalPairs -gt 0) { [double]$candidatePairs / [double]$totalPairs } else { 0.0 }

    return [PSCustomObject]@{
        CandidatePairs = $candidatePairs
        TotalPairs = $totalPairs
        DensityPercent = 100.0 * $density
    }
}

Write-Host ''
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Adaptive DP Threshold Study'
Write-Host '====================================================' -ForegroundColor Cyan
Write-Host 'Only experimental modules are loaded. Production is not modified.'

foreach ($modulePath in @($baselinePath, $sparsePath)) {
    Write-JatAdaptiveResult -Name "Module exists: $(Split-Path -Leaf $modulePath)" -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)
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
Write-JatAdaptiveResult -Name 'Both experimental implementations loaded' -Condition ($null -ne $baselineCommand -and $null -ne $sparseCommand)

# Small warm-up to reduce first-call/JIT effects.
$warmupFirst = 'alpha beta gamma delta epsilon zeta eta theta'
$warmupSecond = 'alpha beta gamma delta epsilon zeta eta theta'
[void](Invoke-JatAdaptiveComparison -Command $baselineCommand -First $warmupFirst -Second $warmupSecond)
[void](Invoke-JatAdaptiveComparison -Command $sparseCommand -First $warmupFirst -Second $warmupSecond)

# Each scenario uses 600 tokens per description. The shared vocabulary size
# controls the expected frequency of equal-token pairs, independently of
# whether those pairs form long contiguous passages.
$tokenCount = 600
$scenarioDefinitions = @(
    [PSCustomObject]@{ Name='No shared vocabulary'; VocabularySize=0 },
    [PSCustomObject]@{ Name='Very sparse - 600 shared terms'; VocabularySize=600 },
    [PSCustomObject]@{ Name='Sparse - 300 shared terms'; VocabularySize=300 },
    [PSCustomObject]@{ Name='Low-medium - 150 shared terms'; VocabularySize=150 },
    [PSCustomObject]@{ Name='Medium - 75 shared terms'; VocabularySize=75 },
    [PSCustomObject]@{ Name='Medium-high - 30 shared terms'; VocabularySize=30 },
    [PSCustomObject]@{ Name='High - 10 shared terms'; VocabularySize=10 },
    [PSCustomObject]@{ Name='Very high - 3 shared terms'; VocabularySize=3 },
    [PSCustomObject]@{ Name='Maximum - 1 shared term'; VocabularySize=1 }
)

$results = [System.Collections.Generic.List[object]]::new()
$scenarioIndex = 0

foreach ($scenario in $scenarioDefinitions) {
    $scenarioIndex++

    if ($scenario.VocabularySize -eq 0) {
        $firstVocabulary = [string[]]::new($tokenCount)
        $secondVocabulary = [string[]]::new($tokenCount)

        for ($index = 0; $index -lt $tokenCount; $index++) {
            $firstVocabulary[$index] = "first$index"
            $secondVocabulary[$index] = "second$index"
        }
    } else {
        $firstVocabulary = [string[]]::new($scenario.VocabularySize)
        $secondVocabulary = [string[]]::new($scenario.VocabularySize)

        for ($index = 0; $index -lt $scenario.VocabularySize; $index++) {
            $firstVocabulary[$index] = "shared$index"
            $secondVocabulary[$index] = "shared$index"
        }
    }

    $firstText = New-JatAdaptiveSequence -Count $tokenCount -Vocabulary $firstVocabulary -Seed (8100 + $scenarioIndex)
    $secondText = New-JatAdaptiveSequence -Count $tokenCount -Vocabulary $secondVocabulary -Seed (9200 + $scenarioIndex)
    $firstTokens = $firstText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
    $secondTokens = $secondText.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
    $density = Get-JatPairDensity -FirstTokens $firstTokens -SecondTokens $secondTokens

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $baselineWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $baseline = Invoke-JatAdaptiveComparison -Command $baselineCommand -First $firstText -Second $secondText
    $baselineWatch.Stop()

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $sparseWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $sparse = Invoke-JatAdaptiveComparison -Command $sparseCommand -First $firstText -Second $secondText
    $sparseWatch.Stop()

    $baselineJson = ConvertTo-Json -InputObject $baseline -Depth 12 -Compress
    $sparseJson = ConvertTo-Json -InputObject $sparse -Depth 12 -Compress
    $same = $baselineJson -ceq $sparseJson

    Write-JatAdaptiveResult -Name "Exact output parity - $($scenario.Name)" -Condition $same -Details "Baseline passages=$($baseline.CommonPassages.Count); sparse passages=$($sparse.CommonPassages.Count)"

    $speedup = if ($sparseWatch.Elapsed.TotalSeconds -gt 0) {
        $baselineWatch.Elapsed.TotalSeconds / $sparseWatch.Elapsed.TotalSeconds
    } else {
        [double]::PositiveInfinity
    }

    $results.Add([PSCustomObject]@{
        Scenario = $scenario.Name
        CandidatePairs = $density.CandidatePairs
        PairDensityPercent = [math]::Round($density.DensityPercent, 4)
        TwoRowSeconds = [math]::Round($baselineWatch.Elapsed.TotalSeconds, 3)
        SparseSeconds = [math]::Round($sparseWatch.Elapsed.TotalSeconds, 3)
        TwoRowOverSparse = [math]::Round($speedup, 2)
        Passages = $sparse.CommonPassages.Count
        ExactParity = $same
    })
}

Write-Host ''
Write-Host 'Measured crossover data (600 tokens per description):' -ForegroundColor Cyan
$results | Format-Table -AutoSize

Write-Host ''
Write-Host 'Interpretation:' -ForegroundColor Cyan
Write-Host '  TwoRowOverSparse > 1 : Sparse DP was faster.'
Write-Host '  TwoRowOverSparse < 1 : Two-row DP was faster.'
Write-Host '  PairDensityPercent   : equal-token position pairs / all possible position pairs.'
Write-Host '  This density is a workload indicator, not yet a production switching threshold.'

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -gt 0) {
    throw 'One or more adaptive threshold profiling checks failed.'
}

Write-Host 'Adaptive threshold profiling completed.' -ForegroundColor Green
