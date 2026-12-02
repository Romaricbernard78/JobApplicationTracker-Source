Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Profile.psm1'
$passed = 0
$failed = 0

function Write-JatProfileResult {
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
        if ($Details) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatRepeatedProfileText {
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

function New-JatDistinctProfileText {
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string]$Prefix
    )
    $tokens = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Count; $i++) {
        $tokens.Add(('{0}{1:D5}' -f $Prefix, $i))
    }
    return [string]::Join(' ', $tokens)
}

function New-JatProfileHtml {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][ValidateSet('LinkedIn','External')][string]$Type
    )
    if ($Type -eq 'LinkedIn') {
        return '<div data-testid="expandable-text-box">' + $Text + '</div>'
    }
    return '<div itemprop="description">' + $Text + '</div>'
}

Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - DP Scan vs Passage Construction Profiling' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host 'Profiling module only; production and experimental modules remain unchanged.'
Write-Host 'Compares a full run with a diagnostic scan-only run. The latter keeps the DP recurrence and match-boundary checks but skips passage strings and objects.'
Write-Host ''

if (-not (Test-Path -LiteralPath $modulePath)) {
    throw "Profiling module not found: $modulePath"
}

$profileModule = Import-Module -Name $modulePath -Force -PassThru
$profileCommand = Get-Command -Name 'Compare-JatExternalHtmlCaptures' -All |
    Where-Object { $_.ModuleName -eq $profileModule.Name } |
    Select-Object -First 1

if ($null -eq $profileCommand) {
    throw 'Unable to resolve profiling comparison command.'
}
Write-JatProfileResult -Name 'Profiling module loaded' -Condition ($null -ne $profileCommand)

$testCases = @(
    [PSCustomObject]@{ Count = 1000; Name = '1,000 distinct tokens - no match'; Repeated = $false; ExpectedPassages = 0 },
    [PSCustomObject]@{ Count = 3000; Name = '3,000 distinct tokens - no match'; Repeated = $false; ExpectedPassages = 0 },
    [PSCustomObject]@{ Count = 5000; Name = '5,000 distinct tokens - no match'; Repeated = $false; ExpectedPassages = 0 },
    [PSCustomObject]@{ Count = 600; Name = '600 identical tokens'; Repeated = $true; ExpectedPassages = 593 },
    [PSCustomObject]@{ Count = 900; Name = '900 identical tokens'; Repeated = $true; ExpectedPassages = 893 },
    [PSCustomObject]@{ Count = 1200; Name = '1200 identical tokens'; Repeated = $true; ExpectedPassages = 1193 }
)

foreach ($case in $testCases) {
    if ($case.Repeated) {
        $firstText = New-JatRepeatedProfileText -Count $case.Count -Pattern @('echo')
        $secondText = $firstText
    }
    else {
        $firstText = New-JatDistinctProfileText -Count $case.Count -Prefix 'alpha'
        $secondText = New-JatDistinctProfileText -Count $case.Count -Prefix 'bravo'
    }

    $linkedinHtml = New-JatProfileHtml -Text $firstText -Type LinkedIn
    $externalHtml = New-JatProfileHtml -Text $secondText -Type External

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $fullWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = & $profileCommand -LinkedInHtml $linkedinHtml -ExternalHtml $externalHtml -MinimumWords 8
    $fullWatch.Stop()

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $scanWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $scanOnly = & $profileCommand -LinkedInHtml $linkedinHtml -ExternalHtml $externalHtml -MinimumWords 8 -SkipPassageConstruction
    $scanWatch.Stop()

    $profile = $result.ComparisonProfile
    $scanProfile = $scanOnly.ComparisonProfile
    $valid = (
        $result.LinkedInWordCount -eq $case.Count -and
        $result.ExternalWordCount -eq $case.Count -and
        $result.CommonPassages.Count -eq $case.ExpectedPassages -and
        $profile.UniqueMatches -eq $result.CommonPassages.Count -and
        $profile.RawMatches -eq $scanProfile.RawMatches -and
        $scanOnly.CommonPassages.Count -eq 0 -and
        $scanProfile.PassageConstructionSkipped -eq $true
    )

    Write-Host ''
    Write-Host $case.Name -ForegroundColor Yellow
    $constructionDeltaMs = [math]::Max(0, $profile.ComparisonAndConstructionMs - $scanProfile.ComparisonAndConstructionMs)
    Write-Host ("  Full wrapper time              : {0:N2} s" -f $fullWatch.Elapsed.TotalSeconds)
    Write-Host ("  Scan-only wrapper time         : {0:N2} s" -f $scanWatch.Elapsed.TotalSeconds)
    Write-Host ("  Token normalization            : {0:N2} ms" -f $profile.NormalizationMs)
    Write-Host ("  Full DP + construction         : {0:N2} ms" -f $profile.ComparisonAndConstructionMs)
    Write-Host ("  DP scan without materializing  : {0:N2} ms" -f $scanProfile.ComparisonAndConstructionMs)
    Write-Host ("  Estimated materialization cost : {0:N2} ms" -f $constructionDeltaMs)
    Write-Host ("  Deduplication + sorting        : {0:N2} ms" -f $profile.DeduplicationAndSortingMs)
    Write-Host ("  Raw match candidates           : {0}" -f $profile.RawMatches)
    Write-Host ("  Unique passages                : {0}" -f $profile.UniqueMatches)

    Write-JatProfileResult -Name "$($case.Name) - expected token and passage counts" -Condition $valid -Details "Expected tokens=$($case.Count), passages=$($case.ExpectedPassages); actual tokens=$($result.LinkedInWordCount), passages=$($result.CommonPassages.Count)"
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Comparison phase profiling summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
if ($failed -gt 0) { throw 'One or more profiling checks failed.' }
Write-Host 'All profiling checks passed.' -ForegroundColor Green
