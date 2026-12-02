Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'
$passed = 0
$failed = 0

function Write-JatTestResult {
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
        if (-not [string]::IsNullOrWhiteSpace($Details)) {
            Write-Host "       $Details" -ForegroundColor DarkRed
        }
    }
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - HTML Edge Case Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Host "[FAIL] Module not found: $modulePath" -ForegroundColor Red
    exit 1
}

try {
    Import-Module -Name $modulePath -Force -ErrorAction Stop
    $command = Get-Command -Name Compare-JatExternalHtmlCaptures -ErrorAction Stop
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition ($null -ne $command)
} catch {
    Write-JatTestResult -Name 'ExternalSource module loaded' -Condition $false -Details $_.Exception.Message
    exit 1
}

Write-Host ''
Write-Host 'Case 1 - Exact minimum threshold' -ForegroundColor Yellow
$eightWords = 'alpha bravo charlie delta echo foxtrot golf hotel'
$eightResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$eightWords</div>" -ExternalHtml "<div itemprop='description'>$eightWords</div>" -MinimumWords 8
$sevenWords = 'alpha bravo charlie delta echo foxtrot golf'
$sevenResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$sevenWords</div>" -ExternalHtml "<div itemprop='description'>$sevenWords</div>" -MinimumWords 8
Write-JatTestResult -Name 'Exactly eight shared words are accepted' -Condition ($eightResult.HasCommonPassages -eq $true)
Write-JatTestResult -Name 'Seven shared words are rejected' -Condition ($sevenResult.HasCommonPassages -eq $false)

Write-Host ''
Write-Host 'Case 2 - Repeated common passage' -ForegroundColor Yellow
$repeatedPassage = 'technical support team maintains secure computer systems and assists internal users'
$repeatedFirst = "$repeatedPassage additional responsibilities follow. $repeatedPassage"
$repeatedSecond = "The role includes this work: $repeatedPassage"
$repeatedResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$repeatedFirst</div>" -ExternalHtml "<div itemprop='description'>$repeatedSecond</div>"
Write-JatTestResult -Name 'Repeated passage is detected' -Condition ($repeatedResult.HasCommonPassages -eq $true)
Write-JatTestResult -Name 'Repeated identical passage is returned only once' -Condition (@($repeatedResult.CommonPassages).Count -eq 1) -Details "Returned passages: $(@($repeatedResult.CommonPassages).Count)"

Write-Host ''
Write-Host 'Case 3 - Multiple distinct common passages' -ForegroundColor Yellow
$passageA = 'technical support team maintains secure computer systems for business users'
$passageB = 'network administrators monitor infrastructure availability during scheduled maintenance windows'
$multiFirst = "$passageA while handling incidents. Separate duties include $passageB every day."
$multiSecond = "The position covers $passageB and also $passageA for business users."
$multiResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$multiFirst</div>" -ExternalHtml "<div itemprop='description'>$multiSecond</div>"
Write-JatTestResult -Name 'Both distinct common passages are found' -Condition (@($multiResult.CommonPassages).Count -eq 2) -Details "Returned passages: $(@($multiResult.CommonPassages).Count)"
Write-JatTestResult -Name 'Common passages are ordered by descending word count' -Condition (@($multiResult.CommonPassages).Count -lt 2 -or $multiResult.CommonPassages[0].WordCount -ge $multiResult.CommonPassages[1].WordCount)

Write-Host ''
Write-Host 'Case 4 - Apostrophe and hyphen variants' -ForegroundColor Yellow
$punctuationFirst = "L'équipe assure le support-utilisateur et maintient les postes de travail au quotidien."
$punctuationSecond = "L equipe assure le support utilisateur et maintient les postes de travail au quotidien"
$punctuationResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$punctuationFirst</div>" -ExternalHtml "<div itemprop='description'>$punctuationSecond</div>"
Write-JatTestResult -Name 'Apostrophe and hyphen differences are normalized' -Condition ($punctuationResult.HasCommonPassages -eq $true) -Details "Common passages: $(@($punctuationResult.CommonPassages).Count)"

Write-Host ''
Write-Host 'Case 5 - Numeric tokens' -ForegroundColor Yellow
$numericPassage = 'support niveau 2 pour les applications métier version 2026'
$numericResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$numericPassage</div>" -ExternalHtml "<div itemprop='description'>$numericPassage</div>"
Write-JatTestResult -Name 'Numeric tokens are retained in matching passages' -Condition ($numericResult.HasCommonPassages -eq $true -and (@($numericResult.CommonPassages | Where-Object { $_.Text -match '2026' }).Count -gt 0))

Write-Host ''
Write-Host 'Case 6 - French oe ligature' -ForegroundColor Yellow
$ligatureFirst = 'le cœur du service informatique garantit la disponibilité des applications métiers'
$ligatureSecond = 'le coeur du service informatique garantit la disponibilité des applications métiers'
$ligatureResult = Compare-JatExternalHtmlCaptures -LinkedInHtml "<div data-testid='expandable-text-box'>$ligatureFirst</div>" -ExternalHtml "<div itemprop='description'>$ligatureSecond</div>"
Write-JatTestResult -Name 'oe ligature and oe spelling are treated equivalently' -Condition ($ligatureResult.HasCommonPassages -eq $true) -Details "Common passages: $(@($ligatureResult.CommonPassages).Count)"

Write-Host ''
Write-Host 'Case 7 - Embedded script and style content' -ForegroundColor Yellow
$cleanDescription = 'technical support team maintains secure computer systems and assists internal users'
$scriptHtml = @"
<div data-testid="expandable-text-box">
    <style>.hidden { display: none; }</style>
    <script>var irrelevant = 'javascript unrelated words';</script>
    <p>$cleanDescription</p>
</div>
"@
$cleanHtml = "<div itemprop='description'><p>$cleanDescription</p></div>"
$scriptResult = Compare-JatExternalHtmlCaptures -LinkedInHtml $scriptHtml -ExternalHtml $cleanHtml
Write-JatTestResult -Name 'Script and style elements are removed from extracted description' -Condition ($scriptResult.LinkedInDescription -notmatch 'javascript|display none|irrelevant')
Write-JatTestResult -Name 'Clean description still matches external capture' -Condition ($scriptResult.HasCommonPassages -eq $true)

Remove-Module -Name ExternalSource -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All HTML edge case tests passed.' -ForegroundColor Green
    exit 0
} else {
    Write-Host ''
    Write-Host 'Some HTML edge case tests failed.' -ForegroundColor Red
    exit 1
}
