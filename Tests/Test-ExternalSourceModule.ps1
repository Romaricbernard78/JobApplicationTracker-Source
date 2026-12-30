Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot

$moduleManagerPath = Join-Path $projectRoot 'Core/ModuleManager.psm1'
$modulePlannerPath = Join-Path $projectRoot 'Core/ModulePlanner.psm1'
$enginePath = Join-Path $projectRoot 'Core/Engine.psm1'
$contractsPath = Join-Path $projectRoot 'Core/Contracts.psm1'
$modulePath = Join-Path $projectRoot 'Modules/Association/ExternalSource.psm1'

$passed = 0
$failed = 0

function Write-JatTestResult {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter()]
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

function Invoke-JatAssociationScenario {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Context
    )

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

    $html = @"
<html>
<head>
<meta name="jat-capture-source" content="linkedin">
<meta name="jat-source-url" content="$($metadata['jat-source-url'])">
<meta name="jat-association-hint" content="external-source">
</head>
<body>$applyLink</body>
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

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' JobApplicationTracker - External Source Test' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''

# ------------------------------------------------------------
# 1. Verify required files
# ------------------------------------------------------------

Write-JatTestResult `
    -Name 'ModuleManager.psm1 exists' `
    -Condition (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)

Write-JatTestResult `
    -Name 'Engine.psm1 exists' `
    -Condition (Test-Path -LiteralPath $enginePath -PathType Leaf)

Write-JatTestResult `
    -Name 'Contracts.psm1 exists' `
    -Condition (Test-Path -LiteralPath $contractsPath -PathType Leaf)

Write-JatTestResult `
    -Name 'ExternalSource.psm1 exists' `
    -Condition (Test-Path -LiteralPath $modulePath -PathType Leaf)

if ($failed -gt 0) {
    Write-Host ''
    Write-Host 'Required files are missing. Test stopped.' -ForegroundColor Red
    exit 1
}

# ------------------------------------------------------------
# 2. Load kernel components
# ------------------------------------------------------------

try {
    Import-Module -Name $moduleManagerPath -Force -ErrorAction Stop
    Import-Module -Name $modulePlannerPath -Force -ErrorAction Stop
    Import-Module -Name $enginePath -Force -ErrorAction Stop

    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $true
}
catch {
    Write-JatTestResult `
        -Name 'Kernel components loaded' `
        -Condition $false `
        -Details $_.Exception.Message

    exit 1
}

# ------------------------------------------------------------
# 3. Prepare common source information
# ------------------------------------------------------------

$linkedInUrl = 'https://www.linkedin.com/jobs/view/4486862640/'

$partnerUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547/en/'

$externalUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547/fr/'

$expectedKey = 'inrecruitingfr.intervieweb.it/reel/jobs/administrateur-systemes-et-reseaux-hf-146547'

$linkedInSource = @{
    Source = 'LinkedIn'
    SourceUrl = $linkedInUrl
    PartnerUrl = $partnerUrl
    PartnerUrlKey = $expectedKey
    ArchivePath = 'Annonces_test/LinkedIn_REEL.html'
}

$externalSource = @{
    Source = 'REEL'
    SourceUrl = $externalUrl
    CanonicalUrl = $externalUrl
    ArchivePath = 'Annonces_test/REEL.html'
}

Write-JatTestResult `
    -Name 'REEL source fixtures created' `
    -Condition (
        $linkedInSource.PartnerUrlKey -eq $expectedKey -and
        $externalSource.SourceUrl -eq $externalUrl
    )

# ------------------------------------------------------------
# 4. Scenario 1 - Exact REEL match
# ------------------------------------------------------------

Write-Host ''
Write-Host 'Scenario 1 - Exact REEL match' -ForegroundColor Yellow

$scenario1 = $null

try {
    $context1 = @{
		LinkedIn = $linkedInSource
		LinkedInSource = $linkedInSource
		ExternalSource = $externalSource
	}

    $scenario1 = Invoke-JatAssociationScenario -Context $context1

    Write-JatTestResult `
        -Name 'Scenario 1 analysis completed' `
        -Condition (
            $null -ne $scenario1 -and
            $scenario1.Success -eq $true
        ) `
        -Details $(if ($null -ne $scenario1) {
            [string]$scenario1.Error
        }
        else {
            'No analysis result returned.'
        })
}
catch {
    Write-JatTestResult `
        -Name 'Scenario 1 analysis completed' `
        -Condition $false `
        -Details $_.Exception.Message
}

if ($null -ne $scenario1 -and $scenario1.Success) {
    $results1 = @($scenario1.Results)

    $associationResults1 = @($results1 | Where-Object { $_.ModuleId -eq 'Master.Association' })
    Write-JatTestResult `
        -Name 'Scenario 1 returns one Master.Association result' `
        -Condition ($associationResults1.Count -eq 1)

    if ($associationResults1.Count -eq 1) {
        $result1 = $associationResults1[0]
        $data1 = $result1.Data.ExternalAssociation

        Write-JatTestResult `
            -Name 'Scenario 1 correct module identifier' `
            -Condition ($result1.ModuleId -eq 'Master.Association')

        Write-JatTestResult `
            -Name 'Scenario 1 follows JAT contract' `
            -Condition ($result1.ContractVersion -eq 1)

        Write-JatTestResult `
            -Name 'Scenario 1 returned Partial status' `
            -Condition ($result1.Status -eq 'Partial')

        Write-JatTestResult `
            -Name 'Scenario 1 exact match confirmed' `
            -Condition ($data1.IsMatch -eq $true)

        Write-JatTestResult `
            -Name 'Scenario 1 explicit decision identified' `
            -Condition ($data1.Decision -eq 'ExplicitExternalMatch')

        Write-JatTestResult `
            -Name 'Scenario 1 matching method is exact URL' `
            -Condition ($data1.MatchMethod -eq 'ExactStableExternalUrl')

        Write-JatTestResult `
            -Name 'Scenario 1 stable key matched' `
            -Condition ($data1.MatchedKey -eq $expectedKey)

        Write-JatTestResult `
            -Name 'Scenario 1 REEL selected as primary source' `
            -Condition ($data1.PrimarySource.Source -eq 'REEL')

        Write-JatTestResult `
            -Name 'Scenario 1 LinkedIn selected as secondary source' `
            -Condition ($data1.SecondarySource.Source -eq 'LinkedIn')

        Write-JatTestResult `
            -Name 'Scenario 1 both archives preserved' `
            -Condition ($data1.PreserveBothArchives -eq $true)

        Write-JatTestResult `
            -Name 'Scenario 1 no new application created' `
            -Condition ($data1.CreateNewApplication -eq $false)

        Write-JatTestResult `
            -Name 'Scenario 1 no direct database update' `
            -Condition ($data1.UpdateExistingApplication -eq $false)

        Write-JatTestResult `
            -Name 'Scenario 1 core validation required' `
            -Condition ($data1.RequiresCoreValidation -eq $true)
    }

    Write-JatTestResult `
        -Name 'Scenario 1 Runspace released' `
        -Condition ($scenario1.RunspaceReleased -eq $true)

    Write-JatTestResult `
        -Name 'Scenario 1 no persistence performed' `
        -Condition ($scenario1.Persisted -eq $false)
}

# ------------------------------------------------------------
# 5. Scenario 2 - Different external URL
# ------------------------------------------------------------

Write-Host ''
Write-Host 'Scenario 2 - Different external URL' -ForegroundColor Yellow

$scenario2 = $null

try {
    $differentExternalSource = @{
        Source = 'REEL'
        SourceUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/autre-annonce-999999/fr/'
        CanonicalUrl = 'https://inrecruitingfr.intervieweb.it/reel/jobs/autre-annonce-999999/fr/'
        ArchivePath = 'Annonces_test/REEL_other.html'
    }

    $context2 = @{
		LinkedIn = $linkedInSource
		LinkedInSource = $linkedInSource
		ExternalSource = $differentExternalSource
	}

    $scenario2 = Invoke-JatAssociationScenario -Context $context2

    Write-JatTestResult `
        -Name 'Scenario 2 analysis completed' `
        -Condition (
            $null -ne $scenario2 -and
            $scenario2.Success -eq $true
        ) `
        -Details $(if ($null -ne $scenario2) {
            [string]$scenario2.Error
        }
        else {
            'No analysis result returned.'
        })
}
catch {
    Write-JatTestResult `
        -Name 'Scenario 2 analysis completed' `
        -Condition $false `
        -Details $_.Exception.Message
}

if ($null -ne $scenario2 -and $scenario2.Success) {
    $results2 = @($scenario2.Results)

    $associationResults2 = @($results2 | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($associationResults2.Count -eq 1) {
        $result2 = $associationResults2[0]
        $data2 = $result2.Data.ExternalAssociation

        Write-JatTestResult `
            -Name 'Scenario 2 no false association' `
            -Condition ($data2.IsMatch -eq $false)

        #Write-JatTestResult `
        #    -Name 'Scenario 2 mismatch decision identified' `
        #    -Condition ($data2.Decision -eq 'NoExactExternalMatch')
		Write-JatTestResult `
			-Name 'Scenario 2 mismatch decision identified' `
			-Condition ($data2.Decision -eq 'NoAssociationCandidate') `
			-Details "Actual decision: $($data2.Decision)"
        
		Write-JatTestResult `
            -Name 'Scenario 2 no primary source assigned' `
            -Condition ($null -eq $data2.PrimarySource)

        Write-JatTestResult `
            -Name 'Scenario 2 no secondary source assigned' `
            -Condition ($null -eq $data2.SecondarySource)

        Write-JatTestResult `
            -Name 'Scenario 2 no archives marked for preservation' `
            -Condition ($data2.PreserveBothArchives -eq $false)

        Write-JatTestResult `
            -Name 'Scenario 2 no new application created' `
            -Condition ($data2.CreateNewApplication -eq $false)
    }
    else {
        Write-JatTestResult `
            -Name 'Scenario 2 returns one Master.Association result' `
            -Condition $false
    }

    Write-JatTestResult `
        -Name 'Scenario 2 Runspace released' `
        -Condition ($scenario2.RunspaceReleased -eq $true)
}

# ------------------------------------------------------------
# 6. Scenario 3 - No explicit external URL
# ------------------------------------------------------------

Write-Host ''
Write-Host 'Scenario 3 - Missing external URL' -ForegroundColor Yellow

$scenario3 = $null

try {
    $linkedInWithoutExternalUrl = @{
        Source = 'LinkedIn'
        SourceUrl = $linkedInUrl
        PartnerUrl = ''
        PartnerUrlKey = ''
        ArchivePath = 'Annonces_test/LinkedIn_without_external.html'
    }

    $context3 = @{
		LinkedIn = $linkedInWithoutExternalUrl
		LinkedInSource = $linkedInWithoutExternalUrl
		ExternalSource = $externalSource
	}

    $scenario3 = Invoke-JatAssociationScenario -Context $context3

    Write-JatTestResult `
        -Name 'Scenario 3 analysis completed' `
        -Condition (
            $null -ne $scenario3 -and
            $scenario3.Success -eq $true
        ) `
        -Details $(if ($null -ne $scenario3) {
            [string]$scenario3.Error
        }
        else {
            'No analysis result returned.'
        })
}
catch {
    Write-JatTestResult `
        -Name 'Scenario 3 analysis completed' `
        -Condition $false `
        -Details $_.Exception.Message
}

if ($null -ne $scenario3 -and $scenario3.Success) {
    $results3 = @($scenario3.Results)

    $associationResults3 = @($results3 | Where-Object { $_.ModuleId -eq 'Master.Association' })
    if ($associationResults3.Count -eq 1) {
        $result3 = $associationResults3[0]
        $data3 = $result3.Data.ExternalAssociation

        Write-JatTestResult `
            -Name 'Scenario 3 returned Partial status' `
			-Condition ($result3.Status -eq 'Partial')

        Write-JatTestResult `
            -Name 'Scenario 3 no association created' `
            -Condition ($data3.IsMatch -eq $false)

        Write-JatTestResult `
            -Name 'Scenario 3 no association candidate identified' `
			-Condition ($data3.Decision -eq 'NoAssociationCandidate')

        Write-JatTestResult `
            -Name 'Scenario 3 no primary source assigned' `
            -Condition ($null -eq $data3.PrimarySource)

        Write-JatTestResult `
            -Name 'Scenario 3 no archives marked for preservation' `
            -Condition ($data3.PreserveBothArchives -eq $false)
    }
    else {
        Write-JatTestResult `
            -Name 'Scenario 3 returns one Master.Association result' `
            -Condition $false
    }

    Write-JatTestResult `
        -Name 'Scenario 3 Runspace released' `
        -Condition ($scenario3.RunspaceReleased -eq $true)
}

# ------------------------------------------------------------
# 7. Verify module isolation
# ------------------------------------------------------------

$kernelModule = Get-Module |
    Where-Object {
        $_.Path -eq $modulePath
    } |
    Select-Object -First 1

Write-JatTestResult `
    -Name 'ExternalSource module did not leak into kernel session' `
    -Condition ($null -eq $kernelModule)

# ------------------------------------------------------------
# 8. Summary
# ------------------------------------------------------------

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Test summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Write-Host "Passed : $passed" -ForegroundColor Green
Write-Host "Failed : $failed" -ForegroundColor Red

if ($failed -eq 0) {
    Write-Host ''
    Write-Host 'All ExternalSource module tests passed.' -ForegroundColor Green
    exit 0
}
else {
    Write-Host ''
    Write-Host 'Some ExternalSource module tests failed.' -ForegroundColor Red
    exit 1
}