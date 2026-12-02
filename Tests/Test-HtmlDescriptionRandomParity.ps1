Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$originalPath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'
$experimentalPath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatRandomParityResult {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Condition,
        [string]$Details = ''
    )

    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($Details)) {
            Write-Host "       $Details" -ForegroundColor DarkRed
        }
    }
}

function New-JatRandomDescription {
    param(
        [Parameter(Mandatory)][System.Random]$Random,
        [Parameter(Mandatory)][int]$MinimumLength,
        [Parameter(Mandatory)][int]$MaximumLength,
        [Parameter(Mandatory)][string[]]$Vocabulary
    )

    $count = $Random.Next($MinimumLength, $MaximumLength + 1)
    $tokens = [System.Collections.Generic.List[string]]::new()

    for ($index = 0; $index -lt $count; $index++) {
        $tokens.Add($Vocabulary[$Random.Next(0, $Vocabulary.Count)])
    }

    return ,$tokens
}

function Add-JatSharedPassage {
    param(
        [AllowEmptyCollection()][Parameter(Mandatory)][System.Collections.Generic.List[string]]$Tokens,
        [Parameter(Mandatory)][string[]]$Passage,
        [Parameter(Mandatory)][System.Random]$Random
    )

    if ($Passage.Count -eq 0) {
        return
    }

    $insertAt = $Random.Next(0, $Tokens.Count + 1)
    for ($index = 0; $index -lt $Passage.Count; $index++) {
        $Tokens.Insert($insertAt + $index, $Passage[$index])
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

function Invoke-JatRandomComparator {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [AllowEmptyString()][Parameter(Mandatory)][string]$First,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Second,
        [Parameter(Mandatory)][ValidateRange(1, 100)][int]$MinimumWords
    )

    $firstHtml = New-JatHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatHtml -Text $Second -Type External

    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords $MinimumWords)
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Random Algorithm Parity'
Write-Host '========================================' -ForegroundColor Cyan

foreach ($path in @($originalPath, $experimentalPath)) {
    Write-JatRandomParityResult -Name "Module exists: $(Split-Path -Leaf $path)" -Condition (Test-Path -LiteralPath $path -PathType Leaf)
}

if (-not (Test-Path -LiteralPath $originalPath) -or -not (Test-Path -LiteralPath $experimentalPath)) {
    exit 1
}

$originalModule = Import-Module -Name $originalPath -Force -PassThru -ErrorAction Stop
$experimentalModule = Import-Module -Name $experimentalPath -Force -PassThru -ErrorAction Stop
$comparisonCommands = @(Get-Command -Name Compare-JatExternalHtmlCaptures -All -ErrorAction Stop)

$originalCommand = @($comparisonCommands | Where-Object { $_.ModuleName -eq $originalModule.Name })
$experimentalCommand = @($comparisonCommands | Where-Object { $_.ModuleName -eq $experimentalModule.Name })

if ($originalCommand.Count -ne 1 -or $experimentalCommand.Count -ne 1) {
    throw "Unable to resolve exactly one comparison command per module. Original: $($originalCommand.Count); Experimental: $($experimentalCommand.Count)."
}

$originalCommand = $originalCommand[0]
$experimentalCommand = $experimentalCommand[0]
Write-JatRandomParityResult -Name 'Both comparison implementations loaded' -Condition ($null -ne $originalCommand -and $null -ne $experimentalCommand)

$random = [System.Random]::new(20261120)
$vocabulary = @(
    'support', 'network', 'security', 'system', 'service',
    'client', 'server', 'technical', 'incident', 'solution',
    'project', 'team', 'user', 'application', 'database',
    'infrastructure', 'maintenance', 'deployment', 'monitoring',
    'documentation', 'analysis', 'management', 'process',
    'operation', 'configuration', 'hardware', 'software',
    'diagnostic', 'communication', 'procedure'
)

$caseCount = 300
$parityFailures = [System.Collections.Generic.List[string]]::new()
$passageCounts = [System.Collections.Generic.List[int]]::new()

Write-Host ''
Write-Host "Running $caseCount deterministic randomized comparisons..." -ForegroundColor Cyan

for ($caseIndex = 1; $caseIndex -le $caseCount; $caseIndex++) {
    $firstTokens = New-JatRandomDescription -Random $random -MinimumLength 0 -MaximumLength 100 -Vocabulary $vocabulary
    $secondTokens = New-JatRandomDescription -Random $random -MinimumLength 0 -MaximumLength 100 -Vocabulary $vocabulary

    # In most cases, inject a shared contiguous passage at independent positions.
    if ($random.NextDouble() -lt 0.75) {
        $sharedLength = $random.Next(1, 26)
        $sharedPassage = [string[]]::new($sharedLength)

        for ($tokenIndex = 0; $tokenIndex -lt $sharedLength; $tokenIndex++) {
            $sharedPassage[$tokenIndex] = $vocabulary[$random.Next(0, $vocabulary.Count)]
        }

        Add-JatSharedPassage -Tokens $firstTokens -Passage $sharedPassage -Random $random
        Add-JatSharedPassage -Tokens $secondTokens -Passage $sharedPassage -Random $random
    }

    # Occasionally duplicate an existing sequence to stress repeated-match handling.
    if ($firstTokens.Count -ge 8 -and $random.NextDouble() -lt 0.25) {
        $duplicateLength = [math]::Min($random.Next(8, 17), $firstTokens.Count)
        $duplicateStart = $random.Next(0, $firstTokens.Count - $duplicateLength + 1)
        $duplicate = [string[]]::new($duplicateLength)

        for ($tokenIndex = 0; $tokenIndex -lt $duplicateLength; $tokenIndex++) {
            $duplicate[$tokenIndex] = $firstTokens[$duplicateStart + $tokenIndex]
        }

        Add-JatSharedPassage -Tokens $firstTokens -Passage $duplicate -Random $random
    }

    $minimumWords = $random.Next(1, 16)
    $firstText = [string]::Join(' ', $firstTokens.ToArray())
    $secondText = [string]::Join(' ', $secondTokens.ToArray())

    $oldResult = Invoke-JatRandomComparator -Command $originalCommand -First $firstText -Second $secondText -MinimumWords $minimumWords
    $newResult = Invoke-JatRandomComparator -Command $experimentalCommand -First $firstText -Second $secondText -MinimumWords $minimumWords

    $oldJson = ConvertTo-Json -InputObject $oldResult -Depth 12 -Compress
    $newJson = ConvertTo-Json -InputObject $newResult -Depth 12 -Compress

    if ($oldJson -cne $newJson) {
        $parityFailures.Add("Case $caseIndex (minimum words: $minimumWords; first: $($firstTokens.Count); second: $($secondTokens.Count))")
    }

    $passageCounts.Add($oldResult.CommonPassages.Count)
}

Write-JatRandomParityResult -Name "Randomized exact output parity ($caseCount cases)" -Condition ($parityFailures.Count -eq 0) -Details ($parityFailures -join '; ')

Write-Host ''
Write-Host 'Randomized test coverage:' -ForegroundColor Cyan
Write-Host "  Cases tested              : $caseCount"
Write-Host "  MinimumWords range        : 1 to 15"
Write-Host "  Vocabulary size           : $($vocabulary.Count)"
Write-Host "  Maximum base description : 100 words per side"
Write-Host "  Shared passages injected  : approximately 75% of cases"
Write-Host "  Cases with common results : $(($passageCounts | Where-Object { $_ -gt 0 }).Count)"
Write-Host "  Maximum passages observed : $(($passageCounts | Measure-Object -Maximum).Maximum)"

if ($parityFailures.Count -gt 0) {
    Write-Host ''
    Write-Host 'First mismatches:' -ForegroundColor Red
    $parityFailures | Select-Object -First 10 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host 'All randomized algorithm parity checks passed.' -ForegroundColor Green
    exit 0
}

Write-Host 'One or more randomized parity checks failed.' -ForegroundColor Red
exit 1
