Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$originalPath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Experimental.psm1'
$experimentalPath = Join-Path $projectRoot 'Modules/Association/ExternalSource.Optimized.Experimental.psm1'
$passed = 0
$failed = 0

function Write-JatParityResult {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$Condition, [string]$Details = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($Details)) { Write-Host "       $Details" -ForegroundColor DarkRed }
    }
}

function New-JatTokens {
    param([Parameter(Mandatory)][int]$Count, [Parameter(Mandatory)][string]$Prefix)
    $items = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Count; $i++) { $items.Add(('{0}{1:D5}' -f $Prefix, $i)) }
    return [string]::Join(' ', $items)
}

function New-JatHtml {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][ValidateSet('LinkedIn', 'External')][string]$Type)
    if ($Type -eq 'LinkedIn') { return '<div data-testid="expandable-text-box">' + $Text + '</div>' }
    return '<div itemprop="description">' + $Text + '</div>'
}

function Invoke-JatComparator {
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [Parameter(Mandatory)][string]$First,
        [Parameter(Mandatory)][string]$Second
    )
    $firstHtml = New-JatHtml -Text $First -Type LinkedIn
    $secondHtml = New-JatHtml -Text $Second -Type External
    return (& $Command -LinkedInHtml $firstHtml -ExternalHtml $secondHtml -MinimumWords 8)
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - Passage Construction Optimization Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

foreach ($path in @($originalPath, $experimentalPath)) {
    Write-JatParityResult -Name "Module exists: $(Split-Path -Leaf $path)" -Condition (Test-Path -LiteralPath $path -PathType Leaf)
}
if (-not (Test-Path -LiteralPath $originalPath) -or -not (Test-Path -LiteralPath $experimentalPath)) { exit 1 }

$originalModule = Import-Module -Name $originalPath -Force -PassThru -ErrorAction Stop
$experimentalModule = Import-Module -Name $experimentalPath -Force -PassThru -ErrorAction Stop
$comparisonCommands = @(
    Get-Command -Name Compare-JatExternalHtmlCaptures -All -ErrorAction Stop
)

$originalCommand = @(
    $comparisonCommands | Where-Object { $_.ModuleName -eq $originalModule.Name }
)
$experimentalCommand = @(
    $comparisonCommands | Where-Object { $_.ModuleName -eq $experimentalModule.Name }
)

if ($originalCommand.Count -ne 1 -or $experimentalCommand.Count -ne 1) {
    throw "Unable to resolve exactly one comparison command per module. Original: $($originalCommand.Count); Experimental: $($experimentalCommand.Count)."
}

$originalCommand = $originalCommand[0]
$experimentalCommand = $experimentalCommand[0]
Write-JatParityResult -Name 'Both comparison implementations loaded' -Condition ($null -ne $originalCommand -and $null -ne $experimentalCommand)

$parityCases = @(
    [PSCustomObject]@{ Name = 'No common words'; First = 'alpha bravo charlie delta echo foxtrot golf hotel'; Second = 'india juliet kilo lima mike november oscar papa' },
    [PSCustomObject]@{ Name = 'One common passage at threshold'; First = 'alpha bravo charlie delta echo foxtrot golf hotel india'; Second = 'juliet alpha bravo charlie delta echo foxtrot golf hotel kilo' },
    [PSCustomObject]@{ Name = 'Several distinct passages'; First = 'alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima'; Second = 'alpha bravo charlie delta xray yankee zulu oscar papa queen king lima' },
    [PSCustomObject]@{ Name = 'Repeated vocabulary'; First = ('support network infrastructure security ' * 30).Trim(); Second = ('support network infrastructure security ' * 30).Trim() },
    [PSCustomObject]@{ Name = 'Repeated passage at multiple positions'; First = 'one two three four five six seven eight alpha beta gamma delta epsilon zeta eta theta nine ten eleven twelve thirteen fourteen fifteen sixteen'; Second = 'alpha beta gamma delta epsilon zeta eta theta one two three four five six seven eight alpha beta gamma delta epsilon zeta eta theta' },
    [PSCustomObject]@{ Name = 'French accents and punctuation'; First = "L’équipe technique assure la sécurité des systèmes informatiques et des réseaux professionnels"; Second = 'equipe technique assure la securite des systemes informatiques et des reseaux professionnels' },
    [PSCustomObject]@{ Name = '600 identical tokens'; First = ('echo ' * 600).Trim(); Second = ('echo ' * 600).Trim() },
    [PSCustomObject]@{ Name = '900 identical tokens'; First = ('echo ' * 900).Trim(); Second = ('echo ' * 900).Trim() },
    [PSCustomObject]@{ Name = '1200 identical tokens'; First = ('echo ' * 1200).Trim(); Second = ('echo ' * 1200).Trim() }
)

foreach ($case in $parityCases) {
    $oldResult = Invoke-JatComparator -Command $originalCommand -First $case.First -Second $case.Second
    $newResult = Invoke-JatComparator -Command $experimentalCommand -First $case.First -Second $case.Second
    $oldJson = ConvertTo-Json -InputObject $oldResult -Depth 12 -Compress
    $newJson = ConvertTo-Json -InputObject $newResult -Depth 12 -Compress
    Write-JatParityResult -Name "Exact output parity - $($case.Name)" -Condition ($oldJson -ceq $newJson) -Details 'The original and experimental outputs differ.'
}

Write-Host ''
Write-Host 'Performance comparison (two-row baseline then direct String.Join implementation)' -ForegroundColor Cyan
$performanceCases = @(
    [PSCustomObject]@{ Name = '1,000 words'; Count = 1000 },
    [PSCustomObject]@{ Name = '3,000 words'; Count = 3000 },
    [PSCustomObject]@{ Name = '5,000 words'; Count = 5000 },
    [PSCustomObject]@{ Name = '600 identical tokens'; Count = 600; Repeated = $true },
    [PSCustomObject]@{ Name = '900 identical tokens'; Count = 900; Repeated = $true },
    [PSCustomObject]@{ Name = '1,200 identical tokens'; Count = 1200; Repeated = $true }
)
$performanceResults = [System.Collections.Generic.List[object]]::new()

foreach ($case in $performanceCases) {
    if ($case.PSObject.Properties['Repeated'] -and $case.Repeated) {
        $first = ('echo ' * $case.Count).Trim()
        $second = $first
    } else {
        $first = New-JatTokens -Count $case.Count -Prefix 'alpha'
        $second = New-JatTokens -Count $case.Count -Prefix 'bravo'
    }

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $watchOriginal = [System.Diagnostics.Stopwatch]::StartNew()
    $originalResult = Invoke-JatComparator -Command $originalCommand -First $first -Second $second
    $watchOriginal.Stop()

    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    $watchExperimental = [System.Diagnostics.Stopwatch]::StartNew()
    $experimentalResult = Invoke-JatComparator -Command $experimentalCommand -First $first -Second $second
    $watchExperimental.Stop()

    $same = ((ConvertTo-Json -InputObject $originalResult -Depth 12 -Compress) -ceq (ConvertTo-Json -InputObject $experimentalResult -Depth 12 -Compress))
    Write-JatParityResult -Name "Performance result parity - $($case.Name)" -Condition $same

    $performanceResults.Add([PSCustomObject]@{
        Size = $case.Name
        OriginalSeconds = [math]::Round($watchOriginal.Elapsed.TotalSeconds, 2)
        OptimizedSeconds = [math]::Round($watchExperimental.Elapsed.TotalSeconds, 2)
        Speedup = if ($watchExperimental.Elapsed.TotalSeconds -gt 0) { [math]::Round($watchOriginal.Elapsed.TotalSeconds / $watchExperimental.Elapsed.TotalSeconds, 2) } else { [double]::PositiveInfinity }
        OriginalPassages = $originalResult.CommonPassages.Count
        OptimizedPassages = $experimentalResult.CommonPassages.Count
    })
}

Write-Host ''
Write-Host 'Performance summary:' -ForegroundColor Cyan
$performanceResults | Format-Table -AutoSize
Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red
if ($failed -eq 0) {
    Write-Host 'All algorithm parity checks passed.' -ForegroundColor Green
    exit 0
}
Write-Host 'One or more parity checks failed.' -ForegroundColor Red
exit 1
