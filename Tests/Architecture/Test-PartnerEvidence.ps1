[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatPartnerEvidenceTest {
    param([string]$Name,[scriptblock]$Test)
    try { & $Test; $script:Passed++; Write-Host "[PASS] $Name" -ForegroundColor Green }
    catch { $script:Failed++; $script:Failures.Add($Name+' : '+$_.Exception.Message); Write-Host "[FAIL] $Name" -ForegroundColor Red; Write-Host $_.Exception.Message }
}

$sourceRoot=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$module=Import-Module -Name (Join-Path $sourceRoot 'Core/PartnerEvidence.psm1') -Force -PassThru -ErrorAction Stop
$commands=$module.ExportedCommands

Assert-JatPartnerEvidenceTest -Name 'Announcement URL key removes tracking queries and normalizes hosts' -Test {
    $key=& $commands['Get-JatNormalizedAnnouncementUrlKey'] -Url 'https://www.example.test/jobs/123/?utm_source=linkedin'
    if ($key -ne 'example.test/jobs/123') { throw "Unexpected normalized key: $key" }
}
Assert-JatPartnerEvidenceTest -Name 'Intervieweb language variants resolve to the same stable key' -Test {
    $fr=& $commands['Get-JatNormalizedAnnouncementUrlKey'] -Url 'https://company.intervieweb.it/jobs/123/fr'
    $en=& $commands['Get-JatNormalizedAnnouncementUrlKey'] -Url 'https://company.intervieweb.it/jobs/123/en'
    if ($fr -ne $en -or $fr -ne 'company.intervieweb.it/jobs/123') { throw 'Intervieweb language normalization changed.' }
}
Assert-JatPartnerEvidenceTest -Name 'Invalid and non-HTTP announcement URLs are rejected' -Test {
    if ((& $commands['Get-JatNormalizedAnnouncementUrlKey'] -Url 'javascript:alert(1)') -ne '' -or (& $commands['Get-JatNormalizedAnnouncementUrlKey'] -Url 'not a url') -ne '') {
        throw 'Invalid URL was accepted.'
    }
}

$franceTravailHtml=@'
<a id="idLienPartenaire" data-value="HELLOWORK" href="https://www.hellowork.com/fr-fr/emplois/123.html">Voir l'offre</a>
<a id="detail-apply" href="/candidat/offres?foo=1&amp;t:ac=ABC123">Postuler</a>
'@
$franceTravail=& $commands['Get-JatFranceTravailPartnerEvidence'] -Html $franceTravailHtml
Assert-JatPartnerEvidenceTest -Name 'France Travail partner and reference are extracted from their explicit anchors' -Test {
    if ($franceTravail.PartnerName -ne 'HELLOWORK' -or $franceTravail.PartnerUrl -ne 'https://www.hellowork.com/fr-fr/emplois/123.html' -or $franceTravail.FranceTravailReference -ne 'ABC123') {
        throw 'France Travail partner evidence did not match the expected values.'
    }
}

$partner='https://careers.example.test/jobs/123'
$encoded=[uri]::EscapeDataString($partner)
$linkedinHtml="<a aria-label='Postuler sur le site de l’entreprise' href='https://www.linkedin.com/safety/go?url=$encoded'>Postuler</a>"
$evidence=& $commands['Get-JatLinkedInExternalPartnerEvidence'] -Html $linkedinHtml -LinkedInUrl 'https://www.linkedin.com/jobs/view/1234567890/'
Assert-JatPartnerEvidenceTest -Name 'LinkedIn Apply safety/go link resolves to one stable external partner' -Test {
    if ($evidence.PartnerUrl -ne $partner -or $evidence.PartnerUrlKey -ne 'careers.example.test/jobs/123' -or $evidence.PartnerHost -ne 'careers.example.test') {
        throw 'LinkedIn external partner evidence changed.'
    }
    if ($evidence.LinkedInUrl -ne 'https://www.linkedin.com/jobs/view/1234567890/') { throw 'LinkedIn listing URL was not preserved.' }
}

$davidsonUrl='https://www.davidson.fr/nos-offres/technicien-support-123'
$encodedDavidson=[uri]::EscapeDataString($davidsonUrl)
$davidsonHtml="<a href='https://www.linkedin.com/safety/go?url=$encodedDavidson'>Postuler</a>"
$davidson=& $commands['Get-JatLinkedInDavidsonPartnerEvidence'] -Html $davidsonHtml -LinkedInUrl 'https://www.linkedin.com/jobs/view/1234567890/'
Assert-JatPartnerEvidenceTest -Name 'LinkedIn Davidson destination is decoded and restricted to the official job path' -Test {
    if ($davidson.PartnerUrl -ne $davidsonUrl -or $davidson.PartnerUrlKey -ne 'www.davidson.fr/nos-offres/technicien-support-123' -or $davidson.LinkedInUrl -ne 'https://www.linkedin.com/jobs/view/1234567890/') {
        throw 'Davidson partner evidence did not match the expected stable URL.'
    }
}

$wrongDavidson=& $commands['Get-JatLinkedInDavidsonPartnerEvidence'] -Html "<a href='https://attacker.example/nos-offres/123'>Postuler</a>"
Assert-JatPartnerEvidenceTest -Name 'Non-Davidson destinations are not accepted as Davidson partner evidence' -Test {
    if ($wrongDavidson.PartnerUrl -or $wrongDavidson.PartnerUrlKey) { throw 'A non-Davidson destination was accepted.' }
}

$unsafeHtml="<a aria-label='Postuler sur le site de l’entreprise' href='https://www.linkedin.com/safety/go?url=$([uri]::EscapeDataString('https://static.licdn.com/image.png'))'>Postuler</a>"
$unsafe=& $commands['Get-JatLinkedInExternalPartnerEvidence'] -Html $unsafeHtml
Assert-JatPartnerEvidenceTest -Name 'LinkedIn CDN resources are rejected as partner destinations' -Test {
    if ($unsafe.PartnerUrl -or $unsafe.PartnerUrlKey) { throw 'A CDN asset was accepted as an external job destination.' }
}

$ambiguousHtml="<a aria-label='Postuler sur le site de l’entreprise' href='https://www.linkedin.com/safety/go?url=$encoded'>Postuler</a><a aria-label='Postuler sur le site de l’entreprise' href='https://www.linkedin.com/safety/go?url=$([uri]::EscapeDataString('https://other.example.test/jobs/9'))'>Postuler</a>"
$ambiguous=& $commands['Get-JatLinkedInExternalPartnerEvidence'] -Html $ambiguousHtml
Assert-JatPartnerEvidenceTest -Name 'Ambiguous LinkedIn destinations are never selected automatically' -Test {
    if ($ambiguous.PartnerUrl -or $ambiguous.PartnerUrlKey) { throw 'Ambiguous partner destinations were selected.' }
}

Remove-Module -Name $module.Name -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) { foreach($failure in $script:Failures){Write-Host $failure}; exit 1 }
exit 0
