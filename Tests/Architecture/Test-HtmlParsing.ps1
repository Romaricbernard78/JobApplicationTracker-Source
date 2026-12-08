[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $projectRoot 'Core/HtmlParsing.psm1'
$module = Import-Module -Name $modulePath -Force -PassThru -ErrorAction Stop
$commands = $module.ExportedCommands
if ($commands.Count -ne 4) { throw "Expected four HtmlParsing commands; found $($commands.Count)." }

$passed = 0
$failed = 0
function Assert-JatHtmlParsing {
    param([string]$Name,[scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
    }
}

$meta = '<meta name="description" content="Technicien &amp; support"><meta content="2026-12-01" name="datePublished">'
$description = & $commands['Get-JatMetaByName'] -Html $meta -Name 'description'
$reverseOrder = & $commands['Get-JatMetaByName'] -Html $meta -Name 'datePublished'
$missing = & $commands['Get-JatMetaByName'] -Html $meta -Name 'keywords'
Assert-JatHtmlParsing -Name 'Meta-by-name extraction decodes entities and accepts either attribute order' -Test {
    if ($description -ne 'Technicien & support' -or $reverseOrder -ne '2026-12-01' -or $missing -ne '') {
        throw 'Meta-by-name extraction did not preserve the legacy result.'
    }
}

$metaFirst = & $commands['Get-JatMetaContent'] -Html '<meta property="og:url" content="https://jobs.example.test/1?a=1&amp;b=2">' -Pattern '<meta\b[^>]*(?:property|name)=["'']og:url["''][^>]*content=["''](.*?)["'']'
$noMatch = & $commands['Get-JatMetaContent'] -Html '<html></html>' -Pattern '<meta name="description" content="(.*?)">'
Assert-JatHtmlParsing -Name 'Generic meta-content extraction is case-insensitive, multiline-capable and HTML-decodes values' -Test {
    if ($metaFirst -ne 'https://jobs.example.test/1?a=1&b=2' -or $noMatch -ne '') {
        throw 'Meta-content extraction changed.'
    }
}

$canonicalCases = @(
    @{ Html='<meta property="og:url" content="https://og.example.test/job/1"><link rel="canonical" href="https://canonical.example.test/job/1">'; Expected='https://og.example.test/job/1' },
    @{ Html='<meta content="https://og.example.test/job/2" property="og:url">'; Expected='https://og.example.test/job/2' },
    @{ Html='<link rel="canonical" href="https://canonical.example.test/job/3">'; Expected='https://canonical.example.test/job/3' },
    @{ Html='<link href="https://canonical.example.test/job/4" rel="canonical">'; Expected='https://canonical.example.test/job/4' }
)
foreach ($case in $canonicalCases) {
    $actual = & $commands['Get-JatCanonicalUrlFromHtml'] -Html $case.Html
    Assert-JatHtmlParsing -Name "Canonical URL precedence/resolution: $($case.Expected)" -Test {
        if ($actual -ne $case.Expected) { throw "Expected '$($case.Expected)', got '$actual'." }
    }
}
$unsafeCanonical = & $commands['Get-JatCanonicalUrlFromHtml'] -Html '<link rel="canonical" href="javascript:alert(1)">'
$relativeCanonical = & $commands['Get-JatCanonicalUrlFromHtml'] -Html '<link rel="canonical" href="/jobs/5">'
Assert-JatHtmlParsing -Name 'Canonical URL parser rejects non-web and relative URLs' -Test {
    if ($unsafeCanonical -or $relativeCanonical) { throw 'An unsafe or relative canonical URL was accepted.' }
}

$mojibake = [string][char]0x00C3 + [char]0x00A9 + 'quipe ' + [char]0x00C3 + [char]0xA0 + ' M' + [char]0x00C3 + [char]0xA2 + 'con'
$repaired = & $commands['Repair-JatMojibake'] -Text $mojibake
$empty = & $commands['Repair-JatMojibake'] -Text ''
$nullValue = & $commands['Repair-JatMojibake'] -Text $null
Assert-JatHtmlParsing -Name 'Mojibake repair preserves the legacy French accent mapping and null/empty handling' -Test {
    if ($repaired -ne 'équipe à Mâcon') { throw "Unexpected repaired text '$repaired'." }
    if (-not [string]::IsNullOrEmpty($empty)) { throw 'Empty input did not remain empty.' }
    if (-not [object]::ReferenceEquals($nullValue,$null)) { throw 'Null input did not remain null.' }
}


$dataCyQuoted = & $commands['Get-JatDataCyText'] -Html '<div data-cy="job.title"> Technicien <span>N2</span> &amp; réseau </div>' -Name 'job.title'
$dataCyUnquoted = & $commands['Get-JatDataCyText'] -Html '<span data-cy=numeroOffre> 12345 </span>' -Name 'numeroOffre'
$dataCyMissing = & $commands['Get-JatDataCyText'] -Html '<div data-cy="other">value</div>' -Name 'numeroOffre'
Assert-JatHtmlParsing -Name 'Data-cy extraction supports quoted and unquoted attributes, nested markup and escaped names' -Test {
    if ($dataCyQuoted -ne 'Technicien N2 & réseau' -or $dataCyUnquoted -ne '12345' -or $dataCyMissing -ne '') {
        throw 'Data-cy extraction changed or failed to normalize the value.'
    }
}

$dataTag = & $commands['Get-JatDataTagText'] -Html "<div data-tag='ReqTitle'> Technicien <span>N2</span> &amp; réseau </div>" -Name 'ReqTitle'
$dataTagMissing = & $commands['Get-JatDataTagText'] -Html '<div data-tag="Other">value</div>' -Name 'ReqTitle'
Assert-JatHtmlParsing -Name 'Data-tag extraction decodes entities and normalizes nested visible text' -Test {
    if ($dataTag -ne 'Technicien N2 & réseau' -or $dataTagMissing -ne '') {
        throw 'Data-tag extraction changed or failed to normalize the value.'
    }
}

Write-Host ''
Write-Host "HTML parsing tests: $passed passed, $failed failed."
if ($failed -gt 0) { exit 1 }
