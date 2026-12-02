Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$originalModulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'
$experimentalModulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Experimental.psm1'

$passed = 0
$failed = 0

function Write-JatRepetitionResult {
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

function New-JatRepeatedText {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string[]]$Pattern
    )

    $tokens = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Count; $i++) {
        $tokens.Add($Pattern[$i % $Pattern.Count])
    }

    return [string]::Join(' ', $tokens.ToArray())
}

function New-JatComparisonHtml {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type
    )

    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }

    return '<div itemprop="description">' + $Text + '</div>'
}

function ConvertTo-JatComparableJson {
    param([Parameter(Mandatory)][object]$Value)
    return ConvertTo-Json -InputObject $Value -Depth 10 -Compress
}

Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Repetition Stress Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host 'The original module is used only for moderate-size parity checks.'
Write-Host 'Large stress cases use only the experimental two-row implementation.'
Write-Host ''

if (-not (Test-Path -LiteralPath $originalModulePath)) {
    throw "Original module not found: $originalModulePath"
}
if (-not (Test-Path -LiteralPath $experimentalModulePath)) {
    throw "Experimental module not found: $experimentalModulePath"
}

$originalModule = Import-Module -Name $originalModulePath -Force -PassThru
$experimentalModule = Import-Module -Name $experimentalModulePath -Force -PassThru

$originalCommand = Get-Command -Name 'Compare-JatExternalHtmlCaptures' -All |
    Where-Object { $_.ModuleName -eq $originalModule.Name } |
    Select-Object -First 1

$experimentalCommand = Get-Command -Name 'Compare-JatExternalHtmlCaptures' -All |
    Where-Object { $_.ModuleName -eq $experimentalModule.Name } |
    Select-Object -First 1

if ($null -eq $originalCommand -or $null -eq $experimentalCommand) {
    throw 'Unable to resolve both comparison commands.'
}

Write-JatRepetitionResult -Name 'Both implementations loaded' -Condition ($null -ne $originalCommand -and $null -ne $experimentalCommand)

# ------------------------------------------------------------
# Moderate-size exact parity checks for repetitive vocabulary
# ------------------------------------------------------------

$parityCases = @(
    [PSCustomObject]@{
        Name = 'One repeated token'
        FirstPattern = @('echo')
        SecondPattern = @('echo')
        Count = 350
        ExpectedHasMatches = $true
    },
    [PSCustomObject]@{
        Name = 'Three-token repeating cycle'
        FirstPattern = @('support', 'network', 'security')
        SecondPattern = @('support', 'network', 'security')
        Count = 351
        ExpectedHasMatches = $true
    },
    [PSCustomObject]@{
        Name = 'Repetitive vocabulary with different sequence'
        FirstPattern = @('alpha', 'beta', 'gamma', 'delta')
        SecondPattern = @('beta', 'alpha', 'delta', 'gamma')
        Count = 352
        ExpectedHasMatches = $false
    }
)

foreach ($case in $parityCases) {
    $firstText = New-JatRepeatedText -Count $case.Count -Pattern $case.FirstPattern
    $secondText = New-JatRepeatedText -Count $case.Count -Pattern $case.SecondPattern

    $firstLinkedInHtml = New-JatComparisonHtml -Text $firstText -Type LinkedIn
    $secondExternalHtml = New-JatComparisonHtml -Text $secondText -Type External

    $originalResult = & $originalCommand -LinkedInHtml $firstLinkedInHtml -ExternalHtml $secondExternalHtml -MinimumWords 8
    $experimentalResult = & $experimentalCommand -LinkedInHtml $firstLinkedInHtml -ExternalHtml $secondExternalHtml -MinimumWords 8

    $originalJson = ConvertTo-JatComparableJson -Value $originalResult
    $experimentalJson = ConvertTo-JatComparableJson -Value $experimentalResult
    $parity = $originalJson -ceq $experimentalJson
    $expectedMatchState = ($experimentalResult.HasCommonPassages -eq $case.ExpectedHasMatches)

    Write-JatRepetitionResult -Name "$($case.Name) - exact output parity" -Condition $parity -Details 'The complete wrapper outputs differ.'
    Write-JatRepetitionResult -Name "$($case.Name) - expected match state" -Condition $expectedMatchState -Details "Expected HasCommonPassages=$($case.ExpectedHasMatches); actual=$($experimentalResult.HasCommonPassages)"
    Write-Host ("  Tokens per description : {0}" -f $experimentalResult.LinkedInWordCount)
    Write-Host ("  Common passages        : {0}" -f $experimentalResult.CommonPassages.Count)
}

# ------------------------------------------------------------
# Large stress tests: experimental implementation only
# ------------------------------------------------------------

$stressCount = 1200
$stressCases = @(
    [PSCustomObject]@{
        Name = '1200 identical repeated tokens'
        FirstPattern = @('echo')
        SecondPattern = @('echo')
        ExpectedPassageCount = ($stressCount - 8 + 1)
    },
    [PSCustomObject]@{
        Name = '1200 tokens in a repeating three-word cycle'
        FirstPattern = @('support', 'network', 'security')
        SecondPattern = @('support', 'network', 'security')
        ExpectedPassageCount = -1
    }
)

foreach ($case in $stressCases) {
    $firstText = New-JatRepeatedText -Count $stressCount -Pattern $case.FirstPattern
    $secondText = New-JatRepeatedText -Count $stressCount -Pattern $case.SecondPattern

    $firstLinkedInHtml = New-JatComparisonHtml -Text $firstText -Type LinkedIn
    $secondExternalHtml = New-JatComparisonHtml -Text $secondText -Type External

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = & $experimentalCommand -LinkedInHtml $firstLinkedInHtml -ExternalHtml $secondExternalHtml -MinimumWords 8
    $watch.Stop()

    $hasMatches = $result.HasCommonPassages -and $result.CommonPassages.Count -gt 0
    $longestPassage = @($result.CommonPassages | Sort-Object -Property WordCount -Descending | Select-Object -First 1)
    $longestIsCorrect = $longestPassage.Count -eq 1 -and $longestPassage[0].WordCount -eq $stressCount
    $countIsCorrect = $case.ExpectedPassageCount -lt 0 -or $result.CommonPassages.Count -eq $case.ExpectedPassageCount

    Write-Host ''
    Write-Host $case.Name -ForegroundColor Yellow
    Write-Host ("  Tokens LinkedIn       : {0}" -f $result.LinkedInWordCount)
    Write-Host ("  Tokens externe        : {0}" -f $result.ExternalWordCount)
    Write-Host ("  Temps                 : {0:N2} secondes" -f $watch.Elapsed.TotalSeconds)
    Write-Host ("  Passages communs      : {0}" -f $result.CommonPassages.Count)
    if ($longestPassage.Count -eq 1) {
        Write-Host ("  Plus long passage     : {0} mots" -f $longestPassage[0].WordCount)
    }

    Write-JatRepetitionResult -Name "$($case.Name) - common passage detected" -Condition $hasMatches
    Write-JatRepetitionResult -Name "$($case.Name) - longest passage preserved" -Condition $longestIsCorrect
    if ($case.ExpectedPassageCount -ge 0) {
        Write-JatRepetitionResult -Name "$($case.Name) - unique passage count" -Condition $countIsCorrect -Details "Expected $($case.ExpectedPassageCount); actual $($result.CommonPassages.Count)"
    }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Repetition stress test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })

if ($failed -gt 0) {
    throw 'One or more repetition stress tests failed.'
}

Write-Host 'All repetition stress tests passed.' -ForegroundColor Green
