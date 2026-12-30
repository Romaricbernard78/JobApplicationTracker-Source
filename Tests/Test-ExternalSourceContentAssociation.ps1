Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$modulePlannerPath = Join-Path $projectRoot 'Core/ModulePlanner.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'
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

function Invoke-JatAssociationScenario {
    param([Parameter(Mandatory)][hashtable]$Context)

    $metadata = @{
        'jat-capture-source' = 'linkedin'
        'jat-extraction-hint' = 'linkedin'
        'jat-association-hint' = 'external-source'
        'jat-source-url' = [string]$Context.LinkedInSource.SourceUrl
    }

    $partnerUrl = [string]$Context.LinkedInSource.PartnerUrl
    $applyLink = ''
    if (-not [string]::IsNullOrWhiteSpace($partnerUrl)) {
        $encodedPartnerUrl = [uri]::EscapeDataString($partnerUrl)
        $applyLink = "<a href=`"https://www.linkedin.com/safety/go?url=$encodedPartnerUrl`">Postuler</a>"
    }

    $bodyHtml = [string]$Context.Html
    $html = @"
<html>
<head>
<meta name="jat-capture-source" content="linkedin">
<meta name="jat-source-url" content="$($metadata['jat-source-url'])">
<meta name="jat-association-hint" content="external-source">
</head>
<body>$applyLink$bodyHtml</body>
</html>
"@

    # Resolve the exported command from the imported module object. This
    # avoids relying on command-name visibility inside this helper function.
    $moduleManagerModule = Get-Module | Where-Object {
        $_.Path -eq $moduleManagerPath
    } | Select-Object -First 1

    if ($null -eq $moduleManagerModule) {
        throw 'ModuleManager was not found in the current test session.'
    }

    $registryCommand = $moduleManagerModule.ExportedCommands['Get-JatModuleRegistry']
    if ($null -eq $registryCommand) {
        throw 'ModuleManager does not export Get-JatModuleRegistry.'
    }

    $registry = & $registryCommand -ProjectRoot $projectRoot
    $plan = Get-JatModulePlan -Metadata $metadata -Registry $registry -ProjectRoot $projectRoot -HasExternalSource $true

    $engineContext = @{
        Html = $html
        SourcePath = [string]$Context.LinkedInSource.ArchivePath
        SourceUrl = [string]$Context.LinkedInSource.SourceUrl
        Metadata = $metadata
        ExternalSource = $Context.ExternalSource
    }

    return Invoke-JatIsolatedAnalysis -Plan $plan -Context $engineContext -ProjectRoot $projectRoot
}

function New-JatLinkedInHtml {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Description)
    return @"
<html><body><div data-testid="expandable-text-box"><div class="description-content"><p>$Description</p></div></div></body></html>
"@
}

function New-JatExternalHtml {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Description)
    return @"
<html><body><div itemprop="description"><div class="description-content"><p>$Description</p></div></div></body></html>
"@
}

function Invoke-JatContentScenario {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$LinkedInDescription,
        [Parameter(Mandatory)][AllowEmptyString()][string]$ExternalDescription,
        [string]$PartnerUrl = '',
        [string]$ExternalUrl = 'https://careers.example.test/jobs/12345'
    )
    $linkedInSource = @{
        Source = 'LinkedIn'
        SourceUrl = 'https://www.linkedin.com/jobs/view/4490000000/'
        PartnerUrl = $PartnerUrl
        PartnerUrlKey = ''
        ArchivePath = 'Annonces_test/LinkedIn_fixture.html'
    }
    $externalSource = @{
        Source = 'Company website'
        SourceUrl = $ExternalUrl
        CanonicalUrl = $ExternalUrl
        ArchivePath = 'Annonces_test/External_fixture.html'
        Html = (New-JatExternalHtml -Description $ExternalDescription)
    }
    $context = @{
        LinkedIn = $linkedInSource
        LinkedInSource = $linkedInSource
        ExternalSource = $externalSource
        Html = (New-JatLinkedInHtml -Description $LinkedInDescription)
    }
    return Invoke-JatAssociationScenario -Context $context
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - External Content Association Tests' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

Write-JatTestResult -Name 'ModuleManager.psm1 exists' -Condition (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)
Write-JatTestResult -Name 'Engine.psm1 exists' -Condition (Test-Path -LiteralPath $enginePath -PathType Leaf)
Write-JatTestResult -Name 'ExternalSource.psm1 exists' -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)

if ($failed -gt 0) {
    Write-Host 'Required files are missing. Test stopped.' -ForegroundColor Red
    exit 1
}

try {
    Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop
    Import-Module -Name $modulePlannerPath -Force -ErrorAction Stop
    Import-Module -Name $enginePath -Force -ErrorAction Stop
    Write-JatTestResult -Name 'Kernel components loaded' -Condition $true
} catch {
    Write-JatTestResult -Name 'Kernel components loaded' -Condition $false -Details $_.Exception.Message
    exit 1
}

$sharedPassage = 'Vous assurez le support technique des utilisateurs et contribuez au maintien en conditions operationnelles des infrastructures informatiques.'
$linkedinDescription = "Au sein de notre equipe informatique, vous intervenez au quotidien. $sharedPassage Vous participez egalement aux projets internes."
$externalDescription = "Rejoignez notre service informatique. $sharedPassage Vous travaillez avec les equipes reseaux et securite."

Write-Host ''
Write-Host 'Scenario 1 - Common description passage' -ForegroundColor Yellow
$scenario1 = $null
try {
    $scenario1 = Invoke-JatContentScenario -LinkedInDescription $linkedinDescription -ExternalDescription $externalDescription
    Write-JatTestResult -Name 'Scenario 1 isolated analysis completed' -Condition ($null -ne $scenario1 -and $scenario1.Success -eq $true) -Details $(if ($null -ne $scenario1) { [string]$scenario1.Error } else { 'No analysis result returned.' })
} catch {
    Write-JatTestResult -Name 'Scenario 1 isolated analysis completed' -Condition $false -Details $_.Exception.Message
}
if ($null -ne $scenario1 -and $scenario1.Success) {
    $results1 = @($scenario1.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })
    Write-JatTestResult -Name 'Scenario 1 returns one Master.Association result' -Condition ($results1.Count -eq 1)
    if ($results1.Count -eq 1) {
        $result1 = $results1[0]
        $data1 = $result1.Data.ExternalAssociation
        Write-JatTestResult -Name 'Scenario 1 correct module identifier' -Condition ($result1.ModuleId -eq 'Master.Association')
        Write-JatTestResult -Name 'Scenario 1 Partial status' -Condition ($result1.Status -eq 'Partial')
        Write-JatTestResult -Name 'Scenario 1 classified as content candidate' -Condition ($data1.Decision -eq 'ContentMatchCandidate') -Details "Actual decision: $($data1.Decision)"
        Write-JatTestResult -Name 'Scenario 1 not automatically confirmed' -Condition ($data1.IsMatch -eq $false)
        Write-JatTestResult -Name 'Scenario 1 DescriptionContent method' -Condition ($data1.MatchMethod -eq 'DescriptionContent')
        Write-JatTestResult -Name 'Scenario 1 external source is primary' -Condition ($data1.PrimarySource.Source -eq 'Company website')
        Write-JatTestResult -Name 'Scenario 1 LinkedIn is secondary' -Condition ($data1.SecondarySource.Source -eq 'LinkedIn')
        Write-JatTestResult -Name 'Scenario 1 both archives preserved' -Condition ($data1.PreserveBothArchives -eq $true)
        Write-JatTestResult -Name 'Scenario 1 core validation required' -Condition ($data1.RequiresCoreValidation -eq $true)
        Write-JatTestResult -Name 'Scenario 1 common passages returned' -Condition (@($data1.CommonPassages).Count -gt 0)
        Write-JatTestResult -Name 'Scenario 1 no database update requested' -Condition ($data1.UpdateExistingApplication -eq $false)
        Write-JatTestResult -Name 'Scenario 1 no new application requested' -Condition ($data1.CreateNewApplication -eq $false)
    }
    Write-JatTestResult -Name 'Scenario 1 runspace released' -Condition ($scenario1.RunspaceReleased -eq $true)
    Write-JatTestResult -Name 'Scenario 1 no persistence performed' -Condition ($scenario1.Persisted -eq $false)
}

Write-Host ''
Write-Host 'Scenario 2 - Different descriptions' -ForegroundColor Yellow
$scenario2 = $null
try {
    $scenario2 = Invoke-JatContentScenario -LinkedInDescription 'Vous assurez le support des utilisateurs et gerez les incidents informatiques du quotidien.' -ExternalDescription 'Nous recherchons un responsable commercial pour developper notre portefeuille clients et negocier les contrats.'
    Write-JatTestResult -Name 'Scenario 2 isolated analysis completed' -Condition ($null -ne $scenario2 -and $scenario2.Success -eq $true) -Details $(if ($null -ne $scenario2) { [string]$scenario2.Error } else { 'No analysis result returned.' })
} catch {
    Write-JatTestResult -Name 'Scenario 2 isolated analysis completed' -Condition $false -Details $_.Exception.Message
}
if ($null -ne $scenario2 -and $scenario2.Success) {
    $results2 = @($scenario2.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($results2.Count -eq 1) {
        $data2 = $results2[0].Data.ExternalAssociation
        Write-JatTestResult -Name 'Scenario 2 no association candidate' -Condition ($data2.Decision -eq 'NoAssociationCandidate') -Details "Actual decision: $($data2.Decision)"
        Write-JatTestResult -Name 'Scenario 2 no match confirmed' -Condition ($data2.IsMatch -eq $false)
        Write-JatTestResult -Name 'Scenario 2 no primary source' -Condition ($null -eq $data2.PrimarySource)
        Write-JatTestResult -Name 'Scenario 2 no secondary source' -Condition ($null -eq $data2.SecondarySource)
        Write-JatTestResult -Name 'Scenario 2 archives not marked for association' -Condition ($data2.PreserveBothArchives -eq $false)
        Write-JatTestResult -Name 'Scenario 2 no common passages' -Condition (@($data2.CommonPassages).Count -eq 0)
    } else {
        Write-JatTestResult -Name 'Scenario 2 returns one Master.Association result' -Condition $false -Details "Actual result count: $($results2.Count)"
    }
    Write-JatTestResult -Name 'Scenario 2 runspace released' -Condition ($scenario2.RunspaceReleased -eq $true)
}

Write-Host ''
Write-Host 'Scenario 3 - Short common passage' -ForegroundColor Yellow
$scenario3 = $null
try {
    $scenario3 = Invoke-JatContentScenario -LinkedInDescription 'Nous recherchons une personne motivee pour assurer le support informatique aux equipes internes.' -ExternalDescription 'Nous recherchons une personne motivee pour rejoindre notre equipe commerciale.'
    Write-JatTestResult -Name 'Scenario 3 isolated analysis completed' -Condition ($null -ne $scenario3 -and $scenario3.Success -eq $true) -Details $(if ($null -ne $scenario3) { [string]$scenario3.Error } else { 'No analysis result returned.' })
} catch {
    Write-JatTestResult -Name 'Scenario 3 isolated analysis completed' -Condition $false -Details $_.Exception.Message
}
if ($null -ne $scenario3 -and $scenario3.Success) {
    $results3 = @($scenario3.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($results3.Count -eq 1) {
        $data3 = $results3[0].Data.ExternalAssociation
        Write-JatTestResult -Name 'Scenario 3 short passage does not create candidate' -Condition ($data3.Decision -eq 'NoAssociationCandidate') -Details "Actual decision: $($data3.Decision)"
        Write-JatTestResult -Name 'Scenario 3 no match confirmed' -Condition ($data3.IsMatch -eq $false)
        Write-JatTestResult -Name 'Scenario 3 no primary source' -Condition ($null -eq $data3.PrimarySource)
    } else {
        Write-JatTestResult -Name 'Scenario 3 returns one Master.Association result' -Condition $false -Details "Actual result count: $($results3.Count)"
    }
    Write-JatTestResult -Name 'Scenario 3 runspace released' -Condition ($scenario3.RunspaceReleased -eq $true)
}

Write-Host ''
Write-Host 'Scenario 4 - Missing descriptions' -ForegroundColor Yellow
$scenario4 = $null
try {
    $scenario4 = Invoke-JatContentScenario -LinkedInDescription '' -ExternalDescription ''
    Write-JatTestResult -Name 'Scenario 4 isolated analysis completed' -Condition ($null -ne $scenario4 -and $scenario4.Success -eq $true) -Details $(if ($null -ne $scenario4) { [string]$scenario4.Error } else { 'No analysis result returned.' })
} catch {
    Write-JatTestResult -Name 'Scenario 4 isolated analysis completed' -Condition $false -Details $_.Exception.Message
}
if ($null -ne $scenario4 -and $scenario4.Success) {
    $results4 = @($scenario4.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($results4.Count -eq 1) {
        $data4 = $results4[0].Data.ExternalAssociation
        Write-JatTestResult -Name 'Scenario 4 missing descriptions produce no candidate' -Condition ($data4.Decision -eq 'NoAssociationCandidate') -Details "Actual decision: $($data4.Decision)"
        Write-JatTestResult -Name 'Scenario 4 no match confirmed' -Condition ($data4.IsMatch -eq $false)
        Write-JatTestResult -Name 'Scenario 4 no common passages' -Condition (@($data4.CommonPassages).Count -eq 0)
    } else {
        Write-JatTestResult -Name 'Scenario 4 returns one Master.Association result' -Condition $false -Details "Actual result count: $($results4.Count)"
    }
    Write-JatTestResult -Name 'Scenario 4 runspace released' -Condition ($scenario4.RunspaceReleased -eq $true)
}

Write-Host ''
Write-Host 'Scenario 5 - Exact URL precedence' -ForegroundColor Yellow
$scenario5 = $null
try {
    $scenario5 = Invoke-JatContentScenario -LinkedInDescription 'Description LinkedIn totalement differente et sans passage commun.' -ExternalDescription 'Description externe sans aucun contenu partage avec la publication LinkedIn.' -PartnerUrl 'https://careers.example.test/jobs/12345' -ExternalUrl 'https://careers.example.test/jobs/12345'
    Write-JatTestResult -Name 'Scenario 5 isolated analysis completed' -Condition ($null -ne $scenario5 -and $scenario5.Success -eq $true) -Details $(if ($null -ne $scenario5) { [string]$scenario5.Error } else { 'No analysis result returned.' })
} catch {
    Write-JatTestResult -Name 'Scenario 5 isolated analysis completed' -Condition $false -Details $_.Exception.Message
}
if ($null -ne $scenario5 -and $scenario5.Success) {
    $results5 = @($scenario5.Results | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($results5.Count -eq 1) {
        $data5 = $results5[0].Data.ExternalAssociation
        Write-JatTestResult -Name 'Scenario 5 exact URL match confirmed' -Condition ($data5.Decision -eq 'ExplicitExternalMatch') -Details "Actual decision: $($data5.Decision)"
        Write-JatTestResult -Name 'Scenario 5 is an explicit match' -Condition ($data5.IsMatch -eq $true)
        Write-JatTestResult -Name 'Scenario 5 stable URL match method' -Condition ($data5.MatchMethod -eq 'ExactStableExternalUrl')
        Write-JatTestResult -Name 'Scenario 5 both archives preserved' -Condition ($data5.PreserveBothArchives -eq $true)
    } else {
        Write-JatTestResult -Name 'Scenario 5 returns one Master.Association result' -Condition $false -Details "Actual result count: $($results5.Count)"
    }
    Write-JatTestResult -Name 'Scenario 5 runspace released' -Condition ($scenario5.RunspaceReleased -eq $true)
}

$kernelModule = Get-Module | Where-Object { $_.Path -eq $modulePath } | Select-Object -First 1
Write-JatTestResult -Name 'ExternalSource module did not leak into kernel session' -Condition ($null -eq $kernelModule)

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All ExternalSource content association tests passed.' -ForegroundColor Green
    exit 0
} else {
    Write-Host ''
    Write-Host 'Some ExternalSource content association tests failed.' -ForegroundColor Red
    exit 1
}
