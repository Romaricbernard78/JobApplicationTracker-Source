$ErrorActionPreference = "Stop"

$appRoot = "D:\programation\JobApplicationTracker"
$testDb = Join-Path $appRoot "Database\candidatures_test.db"
$appScript = "D:\programation\Github\JobApplicationTracker-Source\SuiviCandidatures.ps1"
$modulePath = Join-Path $appRoot "Modules\Persistence\Applications\Applications.psm1"

$tempRoot = Join-Path $env:TEMP ("JAT_AdapterTest_" + [guid]::NewGuid().ToString("N"))
$tempDb = Join-Path $tempRoot "candidatures_test.db"

if (-not (Test-Path $testDb -PathType Leaf)) { throw "Base TEST introuvable." }
if (-not (Test-Path $appScript -PathType Leaf)) { throw "Script source introuvable." }
if (-not (Test-Path $modulePath -PathType Leaf)) { throw "Module Applications introuvable." }

$originalHashBefore = (Get-FileHash $testDb -Algorithm SHA256).Hash

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    Copy-Item -LiteralPath $testDb -Destination $tempDb

    Import-Module PSSQLite -ErrorAction Stop
    Import-Module $modulePath -Force -ErrorAction Stop

    Write-Host "`n=== EXTRACTION DE L'ADAPTATEUR DEPUIS LE DEPOT SOURCE ===" -ForegroundColor Cyan

    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile(
        $appScript,
        [ref]$tokens,
        [ref]$parseErrors
    )
    if ($parseErrors.Count -gt 0) { throw "Erreurs de parsing dans le script source." }

    $functionAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq "Add-ApplicationWithPersistence"
    }, $true)

    if ($null -eq $functionAst) {
        throw "Fonction Add-ApplicationWithPersistence introuvable dans le script source."
    }

    Invoke-Expression $functionAst.Extent.Text

    $script:DbPath = $tempDb
    $script:AddJatApplicationCommand = Get-Command Add-JatApplication -ErrorAction Stop

    Write-Host "[PASS] Adaptateur extrait du dépôt et commande de persistance chargée." -ForegroundColor Green

    Write-Host "`n=== TEST DE CREATION ===" -ForegroundColor Cyan

    $marker = "JAT_ADAPTER_TEST_" + [guid]::NewGuid().ToString("N")
    $data = [PSCustomObject]@{
        Company       = $marker
        JobTitle      = "Test adaptateur persistence"
        Location      = "Lyon"
        Reference     = "TEST-ADAPTER"
        PublishedDate = "2026-12-31"
        CandidateDate = "2026-12-31"
        Source        = "Test"
        Status        = "To review"
        RefusalBy     = ""
        ImportMethod  = "AdapterTest"
        HtmlFilePath  = ""
        ApplyUrl      = "https://example.com/test-adapter"
        LinkedInUrl   = ""
        Republished   = $false
        Clic_postuler = $false
    }

    $applicationId = Add-ApplicationWithPersistence -Data $data
    if ($applicationId -isnot [int] -or $applicationId -le 0) {
        throw "L'adaptateur n'a pas retourné un identifiant entier positif."
    }
    Write-Host "[PASS] Identifiant retourné : $applicationId" -ForegroundColor Green

    Write-Host "`n=== VERIFICATION SQLITE ===" -ForegroundColor Cyan
    $rows = @(
        Invoke-SqliteQuery -DataSource $tempDb -Query @'
SELECT Id, Company, JobTitle, CandidateDate
FROM Applications
WHERE Company = @company;
'@ -SqlParameters @{ company = $marker }
    )

    if ($rows.Count -ne 1 -or [int]$rows[0].Id -ne $applicationId) {
        throw "La candidature créée n'a pas été retrouvée correctement dans la copie SQLite."
    }
    Write-Host "[PASS] Candidature retrouvée dans la copie SQLite." -ForegroundColor Green

    Write-Host "`n=== TEST DU REFUS DE CREATION ===" -ForegroundColor Cyan
    $script:AddJatApplicationCommand = {
        param($DatabasePath, $Data)
        [PSCustomObject]@{ Success = $false; ApplicationId = 0; Created = $false }
    }

    $failureDetected = $false
    try { Add-ApplicationWithPersistence -Data $data | Out-Null }
    catch { $failureDetected = $true }

    if (-not $failureDetected) { throw "L'adaptateur aurait dû refuser un résultat Success=false." }
    Write-Host "[PASS] Success=false correctement refusé." -ForegroundColor Green

    Write-Host "`n=== TEST DE L'IDENTIFIANT INVALIDE ===" -ForegroundColor Cyan
    $script:AddJatApplicationCommand = {
        param($DatabasePath, $Data)
        [PSCustomObject]@{ Success = $true; ApplicationId = 0; Created = $true }
    }

    $invalidIdDetected = $false
    try { Add-ApplicationWithPersistence -Data $data | Out-Null }
    catch { $invalidIdDetected = $true }

    if (-not $invalidIdDetected) { throw "L'adaptateur aurait dû refuser ApplicationId=0." }
    Write-Host "[PASS] Identifiant invalide correctement refusé." -ForegroundColor Green

    Write-Host "`n=== VERIFICATION DE LA BASE TEST ORIGINALE ===" -ForegroundColor Cyan
    $originalHashAfter = (Get-FileHash $testDb -Algorithm SHA256).Hash
    if ($originalHashBefore -ne $originalHashAfter) {
        throw "ATTENTION : la base TEST originale a changé."
    }
    Write-Host "[PASS] Base TEST originale strictement inchangée." -ForegroundColor Green

    Write-Host "`nTOUS LES TESTS SONT TERMINES." -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}
