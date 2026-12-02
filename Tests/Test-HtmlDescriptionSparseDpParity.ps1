Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$sparsePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Sparse.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatSparseResult {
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

function New-JatHtml {
    param(
        [AllowEmptyString()][Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type
    )

    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }

    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatSparseComparison {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [AllowEmptyString()][Parameter(Mandatory)][string]$First,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Second,
        [Parameter(Mandatory)][int]$MinimumWords = 8
    )

    $firstHtml = New-JatHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatHtml -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords $MinimumWords)
}

function New-JatTokenText {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string]$Prefix
    )

    $tokens = [string[]]::new($Count)
    for ($index = 0; $index -lt $Count; $index++) {
        $tokens[$index] = "$Prefix$index"
    }
    return [string]::Join(' ', $tokens)
}

function New-JatRepeatedText {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string[]]$Pattern
    )

    $tokens = [string[]]::new($Count)
    for ($index = 0; $index -lt $Count; $index++) {
        $tokens[$index] = $Pattern[$index % $Pattern.Count]
    }
    return [string]::Join(' ', $tokens)
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Sparse DP Parity'
Write-Host '========================================' -ForegroundColor Cyan
Write-Host 'Production module is not loaded or modified by this test.'

foreach ($modulePath in @($baselinePath, $sparsePath)) {
    Write-JatSparseResult -Name "Module exists: $(Split-Path -Leaf $modulePath)" -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)
}

if (-not (Test-Path -LiteralPath $baselinePath) -or -not (Test-Path -LiteralPath $sparsePath)) {
    exit 1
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
Write-JatSparseResult -Name 'Both comparison implementations loaded' -Condition ($null -ne $baselineCommand -and $null -ne $sparseCommand)

# Exact deterministic edge cases.
$edgeCases = @(
    [PSCustomObject]@{ Name='No common words'; First='alpha beta gamma delta'; Second='one two three four'; Minimum=1 },
    [PSCustomObject]@{ Name='One passage at threshold'; First='before alpha beta gamma delta epsilon zeta eta theta after'; Second='other alpha beta gamma delta epsilon zeta eta theta end'; Minimum=8 },
    [PSCustomObject]@{ Name='Several distinct passages'; First='start alpha beta gamma delta epsilon zeta eta theta middle red blue green yellow orange purple black white end'; Second='other alpha beta gamma delta epsilon zeta eta theta and red blue green yellow orange purple black white final'; Minimum=8 },
    [PSCustomObject]@{ Name='Repeated vocabulary'; First='support network security support network security application database'; Second='support network security support network security application database'; Minimum=3 },
    [PSCustomObject]@{ Name='Repeated passage at multiple positions'; First='alpha beta gamma delta epsilon zeta eta theta middle alpha beta gamma delta epsilon zeta eta theta'; Second='start alpha beta gamma delta epsilon zeta eta theta end'; Minimum=8 },
    [PSCustomObject]@{ Name='French accents and punctuation'; First="l’équipe gère la sécurité réseau, les systèmes et les applications métier"; Second='équipe gere la securite reseau les systemes et les applications metier'; Minimum=8 },
    [PSCustomObject]@{ Name='Empty first description'; First=''; Second='alpha beta gamma delta epsilon zeta eta theta'; Minimum=1 },
    [PSCustomObject]@{ Name='Empty second description'; First='alpha beta gamma delta epsilon zeta eta theta'; Second=''; Minimum=1 },
    [PSCustomObject]@{ Name='Threshold above sequence length'; First='alpha beta gamma delta epsilon zeta eta theta'; Second='alpha beta gamma delta epsilon zeta eta theta'; Minimum=9 }
)

foreach ($case in $edgeCases) {
    $baseline = Invoke-JatSparseComparison -Command $baselineCommand -First $case.First -Second $case.Second -MinimumWords $case.Minimum
    $sparse = Invoke-JatSparseComparison -Command $sparseCommand -First $case.First -Second $case.Second -MinimumWords $case.Minimum
    $baselineJson = ConvertTo-Json -InputObject $baseline -Depth 12 -Compress
    $sparseJson = ConvertTo-Json -InputObject $sparse -Depth 12 -Compress
    Write-JatSparseResult -Name "Exact output parity - $($case.Name)" -Condition ($baselineJson -ceq $sparseJson) -Details "Baseline passages=$($baseline.CommonPassages.Count); sparse passages=$($sparse.CommonPassages.Count)"
}

# Deterministic randomized exact parity.
$random = [System.Random]::new(20261202)
$vocabulary = @('support','network','security','system','service','client','server','technical','incident','solution','project','team','user','application','database','infrastructure','maintenance','deployment','monitoring','documentation','analysis','management','process','operation','configuration','hardware','software','diagnostic','communication','procedure')
$randomFailures = [System.Collections.Generic.List[string]]::new()

for ($caseIndex = 1; $caseIndex -le 300; $caseIndex++) {
    $firstCount = $random.Next(0, 101)
    $secondCount = $random.Next(0, 101)
    $firstTokens = [System.Collections.Generic.List[string]]::new()
    $secondTokens = [System.Collections.Generic.List[string]]::new()

    for ($index = 0; $index -lt $firstCount; $index++) {
        $firstTokens.Add($vocabulary[$random.Next(0, $vocabulary.Count)])
    }
    for ($index = 0; $index -lt $secondCount; $index++) {
        $secondTokens.Add($vocabulary[$random.Next(0, $vocabulary.Count)])
    }

    if ($random.NextDouble() -lt 0.75) {
        $sharedLength = $random.Next(1, 26)
        $shared = [string[]]::new($sharedLength)
        for ($index = 0; $index -lt $sharedLength; $index++) {
            $shared[$index] = $vocabulary[$random.Next(0, $vocabulary.Count)]
        }
        $firstInsert = $random.Next(0, $firstTokens.Count + 1)
        $secondInsert = $random.Next(0, $secondTokens.Count + 1)
        for ($index = 0; $index -lt $sharedLength; $index++) {
            $firstTokens.Insert($firstInsert + $index, $shared[$index])
            $secondTokens.Insert($secondInsert + $index, $shared[$index])
        }
    }

    $minimum = $random.Next(1, 16)
    $firstText = [string]::Join(' ', $firstTokens.ToArray())
    $secondText = [string]::Join(' ', $secondTokens.ToArray())
    $baseline = Invoke-JatSparseComparison -Command $baselineCommand -First $firstText -Second $secondText -MinimumWords $minimum
    $sparse = Invoke-JatSparseComparison -Command $sparseCommand -First $firstText -Second $secondText -MinimumWords $minimum

    if ((ConvertTo-Json -InputObject $baseline -Depth 12 -Compress) -cne (ConvertTo-Json -InputObject $sparse -Depth 12 -Compress)) {
        $randomFailures.Add("Case $caseIndex (minimum=$minimum, first=$($firstTokens.Count), second=$($secondTokens.Count))")
    }
}
Write-JatSparseResult -Name 'Randomized exact output parity - 300 cases' -Condition ($randomFailures.Count -eq 0) -Details ($randomFailures -join '; ')

# Repetition parity: the most demanding distribution for a sparse approach.
$repeatCases = @(
    [PSCustomObject]@{ Name='350 identical tokens'; Count=350; Pattern=@('echo'); Minimum=8 },
    [PSCustomObject]@{ Name='351 tokens in three-word cycle'; Count=351; Pattern=@('support','network','security'); Minimum=8 },
    [PSCustomObject]@{ Name='352 tokens in four-word cycle'; Count=352; Pattern=@('alpha','beta','gamma','delta'); Minimum=8 }
)
foreach ($case in $repeatCases) {
    $text = New-JatRepeatedText -Count $case.Count -Pattern $case.Pattern
    $baseline = Invoke-JatSparseComparison -Command $baselineCommand -First $text -Second $text -MinimumWords $case.Minimum
    $sparse = Invoke-JatSparseComparison -Command $sparseCommand -First $text -Second $text -MinimumWords $case.Minimum
    $same = (ConvertTo-Json -InputObject $baseline -Depth 12 -Compress) -ceq (ConvertTo-Json -InputObject $sparse -Depth 12 -Compress)
    Write-JatSparseResult -Name "Repetition exact parity - $($case.Name)" -Condition $same
}

# Performance: sparse token distributions should benefit most.
$performanceCases = @(
    [PSCustomObject]@{ Name='1,000 distinct tokens - no match'; First=(New-JatTokenText -Count 1000 -Prefix 'alpha'); Second=(New-JatTokenText -Count 1000 -Prefix 'bravo') },
    [PSCustomObject]@{ Name='3,000 distinct tokens - no match'; First=(New-JatTokenText -Count 3000 -Prefix 'alpha'); Second=(New-JatTokenText -Count 3000 -Prefix 'bravo') },
    [PSCustomObject]@{ Name='5,000 distinct tokens - no match'; First=(New-JatTokenText -Count 5000 -Prefix 'alpha'); Second=(New-JatTokenText -Count 5000 -Prefix 'bravo') },
    [PSCustomObject]@{ Name='600 identical tokens - dense matches'; First=(New-JatRepeatedText -Count 600 -Pattern @('echo')); Second=(New-JatRepeatedText -Count 600 -Pattern @('echo')) }
)
$performance = [System.Collections.Generic.List[object]]::new()

foreach ($case in $performanceCases) {
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $watchBaseline = [System.Diagnostics.Stopwatch]::StartNew()
    $baseline = Invoke-JatSparseComparison -Command $baselineCommand -First $case.First -Second $case.Second -MinimumWords 8
    $watchBaseline.Stop()

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $watchSparse = [System.Diagnostics.Stopwatch]::StartNew()
    $sparse = Invoke-JatSparseComparison -Command $sparseCommand -First $case.First -Second $case.Second -MinimumWords 8
    $watchSparse.Stop()

    $same = (ConvertTo-Json -InputObject $baseline -Depth 12 -Compress) -ceq (ConvertTo-Json -InputObject $sparse -Depth 12 -Compress)
    Write-JatSparseResult -Name "Performance output parity - $($case.Name)" -Condition $same

    $performance.Add([PSCustomObject]@{
        Scenario = $case.Name
        TwoRowSeconds = [math]::Round($watchBaseline.Elapsed.TotalSeconds, 2)
        SparseSeconds = [math]::Round($watchSparse.Elapsed.TotalSeconds, 2)
        Speedup = if ($watchSparse.Elapsed.TotalSeconds -gt 0) { [math]::Round($watchBaseline.Elapsed.TotalSeconds / $watchSparse.Elapsed.TotalSeconds, 2) } else { [double]::PositiveInfinity }
        Passages = $sparse.CommonPassages.Count
    })
}

Write-Host ''
Write-Host 'Performance summary:' -ForegroundColor Cyan
$performance | Format-Table -AutoSize
Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -gt 0) {
    throw 'One or more sparse DP parity tests failed.'
}
Write-Host 'All sparse DP parity checks passed.' -ForegroundColor Green
