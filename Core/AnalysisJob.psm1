Set-StrictMode -Version Latest

function Invoke-JatAnalysisJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Html,

        [Parameter()]
        [string]$SourcePath,

        [Parameter()]
        [string]$SourceUrl,

        [Parameter()]
        [string]$ExternalHtml,

        [Parameter()]
        [string]$ExternalSourcePath,

        [Parameter()]
        [string]$ExternalSourceUrl,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [scriptblock]$Persist,

        [Parameter()]
        [hashtable]$AdditionalContext = @{}
    )

    # --------------------------------------------------
    # 1. Initialisation
    # --------------------------------------------------

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = Split-Path -Parent $PSScriptRoot
    }

    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)

    $startedAt = [DateTimeOffset]::Now

    $diagnostics = [System.Collections.Generic.List[string]]::new()

    # --------------------------------------------------
    # 2. Vérification du contenu HTML principal
    # --------------------------------------------------

    if ([string]::IsNullOrWhiteSpace($Html)) {
        throw "Le contenu HTML est vide."
    }

    $htmlSize = [System.Text.Encoding]::UTF8.GetByteCount($Html)

    if ($htmlSize -gt 50MB) {
        throw "Le fichier HTML dépasse la taille maximale autorisée de 50 Mo."
    }

    $diagnostics.Add("Taille HTML principal : $htmlSize octets.")

    # --------------------------------------------------
    # 3. Chargement des composants du noyau
    # --------------------------------------------------

    $coreModules = @(
        'ModuleManager.psm1'
        'ModulePlanner.psm1'
        'Contracts.psm1'
        'Engine.psm1'
    )

    foreach ($moduleName in $coreModules) {

        $modulePath = Join-Path $ProjectRoot "Core/$moduleName"

        if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
            throw "Composant du noyau introuvable : $modulePath"
        }

        Import-Module `
            -Name $modulePath `
            -ErrorAction Stop
    }

    $diagnostics.Add("Composants du noyau chargés.")

    # --------------------------------------------------
    # 4. Lecture des métadonnées des captures
    # --------------------------------------------------

    $metadata = Get-JatHtmlMetadata -Html $Html

    $diagnostics.Add(
        "Nombre de métadonnées JAT principales détectées : $($metadata.Count)."
    )

    if ([string]::IsNullOrWhiteSpace($SourceUrl)) {
        $SourceUrl = [string]$metadata['jat-source-url']
    }

    $externalContext = $null
    $externalMetadata = @{}

    if (-not [string]::IsNullOrWhiteSpace($ExternalHtml)) {

        $externalHtmlSize = [System.Text.Encoding]::UTF8.GetByteCount(
            $ExternalHtml
        )

        if ($externalHtmlSize -gt 50MB) {
            throw "Le fichier HTML externe dépasse la taille maximale autorisée de 50 Mo."
        }

        $externalMetadata = Get-JatHtmlMetadata -Html $ExternalHtml

        if ([string]::IsNullOrWhiteSpace($ExternalSourceUrl)) {
            $ExternalSourceUrl = [string]$externalMetadata['jat-source-url']
        }

        $diagnostics.Add(
            "Capture HTML externe intégrée : $externalHtmlSize octets."
        )

        $diagnostics.Add(
            "Nombre de métadonnées JAT externes détectées : $($externalMetadata.Count)."
        )
    }

    # --------------------------------------------------
    # 5. Identification et normalisation des deux sources
    # --------------------------------------------------

    $mainIsLinkedIn = (
        [string]$metadata['jat-capture-source'] -ieq 'linkedin' -or
        [string]$metadata['jat-extraction-hint'] -ieq 'linkedin' -or
        $SourceUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
    )

    $externalIsLinkedIn = (
        [string]$externalMetadata['jat-capture-source'] -ieq 'linkedin' -or
        [string]$externalMetadata['jat-extraction-hint'] -ieq 'linkedin' -or
        $ExternalSourceUrl -match '(?i)^https?://(?:[a-z0-9-]+\.)?linkedin\.com/'
    )

    # Preserve the original capture order unless the LinkedIn capture
    # is explicitly identified as the external capture.
    $analysisHtml = $Html
    $analysisSourcePath = $SourcePath
    $analysisSourceUrl = $SourceUrl
    $analysisMetadata = $metadata

    $normalizedExternalHtml = $ExternalHtml
    $normalizedExternalSourcePath = $ExternalSourcePath
    $normalizedExternalSourceUrl = $ExternalSourceUrl
    $normalizedExternalMetadata = $externalMetadata

    if (
        -not [string]::IsNullOrWhiteSpace($ExternalHtml) -and
        -not $mainIsLinkedIn -and
        $externalIsLinkedIn
    ) {

        $analysisHtml = $ExternalHtml
        $analysisSourcePath = $ExternalSourcePath
        $analysisSourceUrl = $ExternalSourceUrl
        $analysisMetadata = $externalMetadata

        $normalizedExternalHtml = $Html
        $normalizedExternalSourcePath = $SourcePath
        $normalizedExternalSourceUrl = $SourceUrl
        $normalizedExternalMetadata = $metadata

        $diagnostics.Add(
            "Ordre des captures normalisé : LinkedIn devient la source d'extraction principale."
        )
    }
    elseif ($mainIsLinkedIn -and -not $externalIsLinkedIn) {

        $diagnostics.Add(
            "La capture principale est déjà LinkedIn."
        )
    }

    # Merge metadata without allowing external metadata to overwrite
    # explicitly identified LinkedIn metadata.
    $combinedMetadata = @{}

    foreach ($metadataKey in $normalizedExternalMetadata.Keys) {
        $combinedMetadata[[string]$metadataKey] = $normalizedExternalMetadata[$metadataKey]
    }

    foreach ($metadataKey in $analysisMetadata.Keys) {
        $combinedMetadata[[string]$metadataKey] = $analysisMetadata[$metadataKey]
    }

    $analysisMetadata = $combinedMetadata
	# Propagate LinkedIn identification to the module planner.
	if ($mainIsLinkedIn -or $externalIsLinkedIn) {
		$analysisMetadata['jat-capture-source'] = 'linkedin'
		$analysisMetadata['jat-extraction-hint'] = 'linkedin'
	}
    # Rebuild the external source context using the normalized order.
    if (
        -not [string]::IsNullOrWhiteSpace($normalizedExternalHtml) -or
        -not [string]::IsNullOrWhiteSpace($normalizedExternalSourcePath) -or
        -not [string]::IsNullOrWhiteSpace($normalizedExternalSourceUrl)
    ) {

        $normalizedExternalHtmlSize = 0

        if (-not [string]::IsNullOrWhiteSpace($normalizedExternalHtml)) {
            $normalizedExternalHtmlSize = [System.Text.Encoding]::UTF8.GetByteCount(
                $normalizedExternalHtml
            )
        }

        # Lightweight source naming only. Platform-specific interpretation
        # is performed later by the selected association master and children.
        $externalSourceName = $null

        if (-not [string]::IsNullOrWhiteSpace($normalizedExternalSourceUrl)) {
            try {
                $externalUri = [Uri]$normalizedExternalSourceUrl
                if ($externalUri.Scheme -notin @('http', 'https')) {
                    throw 'Unsupported external source URL scheme.'
                }

                if ($externalUri.IdnHost -match '(?i)(^|\.)intervieweb\.it$') {
                    if (
                        $externalUri.IdnHost -ieq 'inrecruitingfr.intervieweb.it' -and
                        $externalUri.AbsolutePath -match '(?i)^/reel/jobs/'
                    ) {
                        $externalSourceName = 'REEL'
                    }
                    else {
                        $externalSourceName = 'Intervieweb'
                    }
                }
                else {
                    $hostLabels = @($externalUri.Host.ToLowerInvariant().Split('.'))
                    $knownSubdomains = @(
                        'www', 'jobs', 'job', 'careers', 'career',
                        'recruitment', 'recrutement', 'recruit', 'apply',
                        'candidats', 'candidate'
                    )

                    while ($hostLabels.Count -gt 2 -and $hostLabels[0] -in $knownSubdomains) {
                        $hostLabels = @($hostLabels | Select-Object -Skip 1)
                    }

                    $domainLabel = $hostLabels[0]
                    if (-not [string]::IsNullOrWhiteSpace($domainLabel)) {
                        $textInfo = [System.Globalization.CultureInfo]::InvariantCulture.TextInfo
                        $externalSourceName = $textInfo.ToTitleCase($domainLabel)
                    }
                }

                if (-not [string]::IsNullOrWhiteSpace($externalSourceName)) {
                    $diagnostics.Add("Source externe identifiée : $externalSourceName.")
                }
            }
            catch {
                $diagnostics.Add("Impossible de déterminer le nom de la source externe depuis son URL : $($_.Exception.Message)")
            }
        }

        $externalContext = @{
            Html = $normalizedExternalHtml
            SourcePath = $normalizedExternalSourcePath
            SourceUrl = $normalizedExternalSourceUrl
            Source = $externalSourceName
            Metadata = $normalizedExternalMetadata
            HtmlSize = $normalizedExternalHtmlSize
        }
		if ($null -ne $externalContext) {
    $diagnostics.Add(
        "Source externe détectée : $($externalContext.SourceUrl)"
    )
}
    }
    # --------------------------------------------------
    # 6. Construction du contexte principal
    # --------------------------------------------------

    $analysisHtmlSize = [System.Text.Encoding]::UTF8.GetByteCount(
        $analysisHtml
    )

    $context = @{
        Html = $analysisHtml
        SourcePath = $analysisSourcePath
        SourceUrl = $analysisSourceUrl
        Metadata = $analysisMetadata
        ProjectRoot = $ProjectRoot
        HtmlSize = $analysisHtmlSize
        AnalysisStartedAt = $startedAt.ToString('o')
    }

    if ($null -ne $externalContext) {
        $context['ExternalSource'] = $externalContext
    }

    # --------------------------------------------------
    # 7. Complément du contexte
    # --------------------------------------------------

    if ($AdditionalContext.ContainsKey('ExternalCandidates')) {
        $externalCandidates = @($AdditionalContext['ExternalCandidates'])
        if ($externalCandidates.Count -gt 100) {
            throw 'External content-candidate batch exceeds the maximum of 100 captures.'
        }

        $externalCandidateBytes = 0L
        foreach ($candidate in $externalCandidates) {
            $candidateHtml = [string]$candidate.Html
            $externalCandidateBytes += [System.Text.Encoding]::UTF8.GetByteCount($candidateHtml)
            if ($externalCandidateBytes -gt 50MB) {
                throw 'External content-candidate batch exceeds the maximum total size of 50 MB.'
            }
        }

        $diagnostics.Add("External content candidates supplied to Master.Association: $($externalCandidates.Count).")
    }

    foreach ($key in $AdditionalContext.Keys) {

        if ($context.ContainsKey([string]$key)) {
            throw "La propriété de contexte '$key' est réservée au noyau."
        }

        $context[[string]$key] = $AdditionalContext[$key]
    }

    # --------------------------------------------------
    # 8. Construction du plan d'analyse
    # --------------------------------------------------

    $registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot

    $hasExternalCapture = (
        -not [string]::IsNullOrWhiteSpace($normalizedExternalHtml) -or
        -not [string]::IsNullOrWhiteSpace($normalizedExternalSourcePath) -or
        @($AdditionalContext['ExternalCandidates']).Count -gt 0
    )

	$plan = Get-JatModulePlan `
		-Metadata $analysisMetadata `
		-ProjectRoot $ProjectRoot `
		-Registry $registry `
		-HasExternalSource $hasExternalCapture

    foreach ($reason in $plan.Reasons) {
        $diagnostics.Add([string]$reason)
    }

    # --------------------------------------------------
    # 9. Aucun module spécialisé disponible
    # --------------------------------------------------

    if ($plan.RequiresLegacyFallback) {

        return [PSCustomObject]@{
            JobId = [Guid]::NewGuid().ToString()
            Success = $false
            RequiresLegacyFallback = $true
            Persisted = $false
            RunspaceReleased = $true
            ModuleIds = @()
            Results = @()
            Diagnostics = @($diagnostics.ToArray())
            Error = $null
            StartedAt = $startedAt.ToString('o')
            CompletedAt = [DateTimeOffset]::Now.ToString('o')
        }
    }

    $diagnostics.Add(
        "Modules sélectionnés : $($plan.ModuleIds -join ', ')."
    )

    # --------------------------------------------------
    # 10. Préparation de la persistance
    # --------------------------------------------------

    $persistCallback = $null

    if ($null -ne $Persist) {

        $persistCallback = {
            param(
                [object[]]$Results
            )

            & $Persist -Results $Results
        }.GetNewClosure()
    }

    # --------------------------------------------------
    # 11. Exécution isolée
    # --------------------------------------------------

    $engineResult = Invoke-JatIsolatedAnalysis `
        -Plan $plan `
        -Context $context `
        -ProjectRoot $ProjectRoot `
        -Persist $persistCallback

    # --------------------------------------------------
    # 12. Vérification du résultat
    # --------------------------------------------------

    if ($engineResult.RunspaceReleased -ne $true) {
        $diagnostics.Add(
            "ATTENTION : la libération du Runspace n'a pas été confirmée."
        )
    }

    if (-not $engineResult.Success) {
        $diagnostics.Add(
            "Échec du traitement : $($engineResult.Error)"
        )
    }

    if ($engineResult.RequiresLegacyFallback) {
        $diagnostics.Add(
            "Le moteur historique doit prendre le relais."
        )
    }

    if ($engineResult.Persisted) {
        $diagnostics.Add(
            "Persistance confirmée par le noyau."
        )
    }

    # --------------------------------------------------
    # 13. Résultat final
    # --------------------------------------------------

    return [PSCustomObject]@{
        JobId = [Guid]::NewGuid().ToString()

        Success = $engineResult.Success

        RequiresLegacyFallback = $engineResult.RequiresLegacyFallback

        Persisted = $engineResult.Persisted

        RunspaceReleased = $engineResult.RunspaceReleased

        ModuleIds = @($plan.ModuleIds)

        Results = @($engineResult.Results)

        Diagnostics = @($diagnostics.ToArray())

        Error = $engineResult.Error

        StartedAt = $startedAt.ToString('o')

        CompletedAt = [DateTimeOffset]::Now.ToString('o')
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatAnalysisJob'
)