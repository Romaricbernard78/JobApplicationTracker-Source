[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $sourceRoot 'Core/RecordMerger.psm1'

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    throw "RecordMerger module not found: $modulePath"
}

$module = Import-Module -Name $modulePath -Force -PassThru
$invokeMerge = $module.ExportedCommands['Invoke-JatRecordMerge']

$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatRecordMergerTest {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Test
    )

    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add("$Name : $($_.Exception.Message)")
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

function New-JatTestRecord {
    return [PSCustomObject]@{
        Company = ''
        JobTitle = ''
        Location = ''
        PublishedDate = ''
        ApplyUrl = ''
        LinkedInUrl = ''
        Republished = $false
        Clic_postuler = $false
        Reference = ''
    }
}

function New-JatTestLinkedInData {
    return [ordered]@{
        Company = 'Bouygues Telecom'
        JobTitle = 'Technicien Support N2 - Réseau Sécurité F/H'
        Location = 'Charnay-lès-Mâcon'
        PublishedDate = '2026-11-14'
        ApplyUrl = 'https://bouygues-telecom.contactrh.com/jobs/12/44574408/fr_FR'
        LinkedInUrl = 'https://www.linkedin.com/jobs/view/4490746598/'
        Republished = $false
        Clic_postuler = $true
        PartnerUrl = 'https://bouygues-telecom.contactrh.com/jobs/12/44574408/fr_FR'
        LinkedInJobId = '4490746598'
    }
}

Assert-JatRecordMergerTest -Name 'Schema 2 Master.Extraction LinkedIn aggregate is merged' -Test {
    $record = New-JatTestRecord
    $analysis = [PSCustomObject]@{
        RequiresLegacyFallback = $false
        Results = @(
            [PSCustomObject]@{
                ModuleId = 'Master.Extraction'
                Status = 'Partial'
                NeedsLegacyFallback = $false
                Data = [ordered]@{
                    CaptureSource = 'linkedin'
                    ExtractionModuleId = 'Extraction.LinkedIn'
                    LinkedIn = (New-JatTestLinkedInData)
                    ExtractedData = $null
                }
            },
            [PSCustomObject]@{
                ModuleId = 'Master.Association'
                Status = 'Partial'
                NeedsLegacyFallback = $false
                Data = @{}
            }
        )
    }

    $result = & $invokeMerge -Record $record -AnalysisResult $analysis

    if (-not $result.Applied) { throw 'The hierarchical LinkedIn data was not applied.' }
    if ($result.Record.Company -ne 'Bouygues Telecom') { throw 'Company was not merged.' }
    if ($result.Record.JobTitle -ne 'Technicien Support N2 - Réseau Sécurité F/H') { throw 'Job title was not merged.' }
    if ($result.Record.Location -ne 'Charnay-lès-Mâcon') { throw 'Location was not merged.' }
    if ($result.Record.Reference -ne '4490746598') { throw 'LinkedIn job ID was not used as Reference.' }
    if ($result.Record.Clic_postuler -ne $true) { throw 'Boolean extraction field was not merged.' }
    if ($result.Record.Republished -ne $false) { throw 'False Boolean value was not preserved.' }
    if (-not ($result.Diagnostics -contains 'LinkedIn extraction data resolved from Master.Extraction aggregate.')) {
        throw 'The hierarchical resolution diagnostic is missing.'
    }
}

Assert-JatRecordMergerTest -Name 'Schema 2 LinkedIn ExtractedData compatibility fallback is merged' -Test {
    $record = New-JatTestRecord
    $analysis = [PSCustomObject]@{
        RequiresLegacyFallback = $false
        Results = @(
            [PSCustomObject]@{
                ModuleId = 'Master.Extraction'
                Status = 'Success'
                NeedsLegacyFallback = $false
                Data = [ordered]@{
                    CaptureSource = 'linkedin'
                    LinkedIn = $null
                    ExtractedData = (New-JatTestLinkedInData)
                }
            }
        )
    }

    $result = & $invokeMerge -Record $record -AnalysisResult $analysis
    if (-not $result.Applied) { throw 'The ExtractedData compatibility path was not applied.' }
    if ($result.Record.Company -ne 'Bouygues Telecom') { throw 'Company was not merged from ExtractedData.' }
}

Assert-JatRecordMergerTest -Name 'Legacy flat Extraction.LinkedIn result remains supported' -Test {
    $record = New-JatTestRecord
    $analysis = [PSCustomObject]@{
        RequiresLegacyFallback = $false
        Results = @(
            [PSCustomObject]@{
                ModuleId = 'Extraction.LinkedIn'
                Status = 'Partial'
                NeedsLegacyFallback = $false
                Data = (New-JatTestLinkedInData)
            }
        )
    }

    $result = & $invokeMerge -Record $record -AnalysisResult $analysis
    if (-not $result.Applied) { throw 'The legacy flat result was not applied.' }
    if ($result.Record.Company -ne 'Bouygues Telecom') { throw 'Company was not merged from the flat result.' }
}

Assert-JatRecordMergerTest -Name 'Global legacy fallback still prevents modular merge' -Test {
    $record = New-JatTestRecord
    $record.Company = 'Original company'
    $record.JobTitle = 'Original job title'
    $record.Location = 'Original location'
    $record.Reference = 'ORIGINAL-REFERENCE'
    $originalRecordJson = $record | ConvertTo-Json -Depth 10 -Compress

    $analysis = [PSCustomObject]@{
        RequiresLegacyFallback = $true
        Results = @(
            [PSCustomObject]@{
                ModuleId = 'Master.Extraction'
                Status = 'Partial'
                NeedsLegacyFallback = $true
                Data = [ordered]@{
                    CaptureSource = 'linkedin'
                    LinkedIn = (New-JatTestLinkedInData)
                }
            }
        )
    }

    $result = & $invokeMerge -Record $record -AnalysisResult $analysis
    if ($result.Applied) { throw 'Modular data was applied despite global fallback.' }

    $resultRecordJson = $result.Record | ConvertTo-Json -Depth 10 -Compress
    if ($resultRecordJson -cne $originalRecordJson) {
        throw 'The returned record differs from the original record despite global fallback.'
    }
}

Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."

if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) {
        Write-Host $failure
    }
    exit 1
}

exit 0
