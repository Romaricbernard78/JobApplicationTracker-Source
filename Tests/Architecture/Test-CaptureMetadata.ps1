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

foreach ($functionName in @('Get-MetaContent', 'Get-JatCaptureMetadata', 'Get-JatCapturedPages', 'Remove-TemporaryCaptureFile')) {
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
        $pageNames = @($pages | ForEach-Object { $_.Name })
        if ($pageNames -notcontains 'current.html') { throw 'Capture listing omitted current.html.' }
        if ($pageNames -notcontains 'legacy.htm') { throw 'Capture listing omitted legacy.htm.' }
        if ($pageNames -contains 'ignore.txt') { throw 'Capture listing unexpectedly included ignore.txt.' }
        if ($pages.Count -ne 2) { throw "Expected exactly 2 HTML captures, found $($pages.Count)." }
    } finally {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Assert-JatCapture 'Processed capture cleanup removes .html and .htm but preserves pending captures and nested archives' {
    $testRoot = Join-Path ([IO.Path]::GetTempPath()) ("JAT-CaptureCleanup-" + [guid]::NewGuid().ToString('N'))
    $captureRoot = Join-Path $testRoot 'JobApplicationTracker'
    $nested = Join-Path $captureRoot 'nested'
    $archiveRoot = Join-Path $captureRoot 'Annonces'
    New-Item -ItemType Directory -Path $nested -Force | Out-Null
    New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
    try {
        $htmlPath = Join-Path $captureRoot 'processed.html'
        $htmPath = Join-Path $nested 'processed.htm'
        $pendingPath = Join-Path $captureRoot 'pending.html'
        $textPath = Join-Path $captureRoot 'keep.txt'
        $archivePath = Join-Path $archiveRoot 'archived.html'
        Set-Content -LiteralPath $htmlPath -Value 'html'
        Set-Content -LiteralPath $htmPath -Value 'htm'
        Set-Content -LiteralPath $pendingPath -Value 'pending'
        Set-Content -LiteralPath $textPath -Value 'text'
        Set-Content -LiteralPath $archivePath -Value 'archive'
        $script:SavedPagesPath = $captureRoot
        $script:SavedPostingsPath = $archiveRoot

        if (-not (Remove-TemporaryCaptureFile -Path $htmlPath)) { throw 'Processed .html capture was not removed.' }
        if (-not (Remove-TemporaryCaptureFile -Path $htmPath)) { throw 'Processed .htm capture was not removed.' }
        if (Test-Path -LiteralPath $htmlPath) { throw 'Processed .html capture still exists.' }
        if (Test-Path -LiteralPath $htmPath) { throw 'Processed .htm capture still exists.' }
        if (-not (Test-Path -LiteralPath $pendingPath)) { throw 'Unimported pending capture was unexpectedly removed.' }
        if (-not (Test-Path -LiteralPath $textPath)) { throw 'Non-HTML file was unexpectedly removed.' }
        if (-not (Test-Path -LiteralPath $archivePath)) { throw 'Nested archive file was unexpectedly removed.' }
        if (Remove-TemporaryCaptureFile -Path $archivePath) { throw 'Nested archive was incorrectly reported as removable.' }
    } finally {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Assert-JatCapture 'Application no longer performs blanket capture cleanup at shutdown' {
    if ($applicationSource -match 'Clear-TemporaryCaptureFiles') {
        throw 'The application still invokes destructive blanket cleanup.'
    }
    if ($applicationSource -notmatch 'Remove-TemporaryCaptureFile -Path \\$fileBox\\.Text') {
        throw 'Processed captures are not cleaned after a successful import.'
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
