[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$applicationPath = Join-Path $sourceRoot 'SuiviCandidatures.ps1'
$applicationSource = Get-Content -LiteralPath $applicationPath -Raw -Encoding UTF8

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatCapture {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

$tokens = $null
$parseErrors = $null
$applicationAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $applicationPath,
    [ref]$tokens,
    [ref]$parseErrors
)
if ($parseErrors.Count -gt 0) {
    throw "SuiviCandidatures.ps1 contains PowerShell parse errors: $($parseErrors -join '; ')"
}

$functionAsts = @($applicationAst.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
}, $true))

foreach ($functionName in @('Get-MetaContent', 'Get-JatCaptureMetadata', 'Get-JatCapturedPages', 'Clear-TemporaryCaptureFiles')) {
    $functionAst = $functionAsts | Where-Object { $_.Name -eq $functionName } | Select-Object -First 1
    if (-not $functionAst) { throw "Required function not found in application: $functionName" }
    Invoke-Expression $functionAst.Extent.Text
}

Assert-JatCapture 'Chrome metadata URL is read and HTML entities are decoded' {
    $html = '<meta name="jat-source-url" content="https://jobs.example/offre/42?ref=linkedin&amp;team=it">'
    $metadata = Get-JatCaptureMetadata -Html $html
    if ($metadata.Url -ne 'https://jobs.example/offre/42?ref=linkedin&team=it') {
        throw "Unexpected source URL: $($metadata.Url)"
    }
}

Assert-JatCapture 'Chrome metadata is read when HTML attributes are reversed' {
    $html = '<meta content="https://jobs.example/offre/43?ref=company" name="jat-source-url">'
    $metadata = Get-JatCaptureMetadata -Html $html
    if ($metadata.Url -ne 'https://jobs.example/offre/43?ref=company') {
        throw "Unexpected source URL: $($metadata.Url)"
    }
}

Assert-JatCapture 'Legacy SingleFile url metadata remains supported' {
    $html = '<html>' + [Environment]::NewLine + 'url: https://legacy.example/jobs/7?source=singlefile' + [Environment]::NewLine + '</html>'
    $metadata = Get-JatCaptureMetadata -Html $html
    if ($metadata.Url -ne 'https://legacy.example/jobs/7?source=singlefile') {
        throw "Legacy capture URL was not recovered: $($metadata.Url)"
    }
}

Assert-JatCapture 'Non-HTTP metadata URL is rejected' {
    $metadata = Get-JatCaptureMetadata -Html '<meta name="jat-source-url" content="javascript:alert(1)">'
    if ($metadata.Url) { throw "Unexpected non-HTTP URL accepted: $($metadata.Url)" }
}

Assert-JatCapture 'Capture listing includes both .html and .htm files' {
    $testRoot = Join-Path ([IO.Path]::GetTempPath()) ("JAT-CaptureMetadata-" + [guid]::NewGuid().ToString('N'))
    $nested = Join-Path $testRoot 'nested'
    New-Item -ItemType Directory -Path $nested -Force | Out-Null
    try {
        Set-Content -LiteralPath (Join-Path $testRoot 'current.html') -Value 'html'
        Set-Content -LiteralPath (Join-Path $nested 'legacy.htm') -Value 'htm'
        Set-Content -LiteralPath (Join-Path $testRoot 'ignore.txt') -Value 'text'
        $script:SavedPagesPath = $testRoot
        $pages = @(Get-JatCapturedPages)
        if ($pages.Count -ne 2) { throw "Expected 2 HTML captures, found $($pages.Count)." }
        if (@($pages | Where-Object { $_.Extension -notin @('.html', '.htm') }).Count -gt 0) {
            throw 'Capture listing returned a non-HTML file.'
        }
    } finally {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Assert-JatCapture 'Temporary cleanup removes .html and .htm captures but preserves other files and archives' {
    $testRoot = Join-Path ([IO.Path]::GetTempPath()) ("JAT-CaptureCleanup-" + [guid]::NewGuid().ToString('N'))
    $captureRoot = Join-Path $testRoot 'JobApplicationTracker'
    $nested = Join-Path $captureRoot 'nested'
    $archiveRoot = Join-Path $testRoot 'Annonces'
    New-Item -ItemType Directory -Path $nested -Force | Out-Null
    New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
    try {
        $htmlPath = Join-Path $captureRoot 'current.html'
        $htmPath = Join-Path $nested 'legacy.htm'
        $textPath = Join-Path $captureRoot 'keep.txt'
        $archivePath = Join-Path $archiveRoot 'archived.html'
        Set-Content -LiteralPath $htmlPath -Value 'html'
        Set-Content -LiteralPath $htmPath -Value 'htm'
        Set-Content -LiteralPath $textPath -Value 'text'
        Set-Content -LiteralPath $archivePath -Value 'archive'
        $script:SavedPagesPath = $captureRoot

        Clear-TemporaryCaptureFiles

        if (Test-Path -LiteralPath $htmlPath) { throw '.html capture was not removed.' }
        if (Test-Path -LiteralPath $htmPath) { throw '.htm capture was not removed.' }
        if (-not (Test-Path -LiteralPath $textPath)) { throw 'Non-HTML file was unexpectedly removed.' }
        if (-not (Test-Path -LiteralPath $archivePath)) { throw 'Archived posting was unexpectedly removed.' }
    } finally {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Assert-JatCapture 'Old SingleFile helper names are fully retired while legacy format parsing remains' {
    if ($applicationSource -match 'Get-SingleFileMetadata|Get-SingleFilePages') {
        throw 'An obsolete SingleFile helper name remains in the application.'
    }
    if ($applicationSource -notmatch 'Legacy SingleFile fallback') {
        throw 'Legacy SingleFile URL fallback was removed.'
    }
    if ([regex]::Matches($applicationSource, "Get-MetaByName -Html \`$Html -Name 'jat-captured-at'").Count -lt 2) {
        throw 'Capture timestamp is no longer consumed by both relative-date extraction paths.'
    }
}

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
