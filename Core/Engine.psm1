Set-StrictMode -Version Latest

# --------------------------------------------------
# Core dependencies
# --------------------------------------------------

$moduleManagerPath = Join-Path $PSScriptRoot 'ModuleManager.psm1'

if (-not (Test-Path -LiteralPath $moduleManagerPath -PathType Leaf)) {
    throw "Module manager not found: $moduleManagerPath"
}

Import-Module `
    -Name $moduleManagerPath `
    -Force `
    -ErrorAction Stop

$hierarchicalExecutorPath = Join-Path $PSScriptRoot 'HierarchicalExecutor.psm1'
if (-not (Test-Path -LiteralPath $hierarchicalExecutorPath -PathType Leaf)) {
    throw "Hierarchical executor not found: $hierarchicalExecutorPath"
}
Import-Module -Name $hierarchicalExecutorPath -Force -ErrorAction Stop

function Invoke-JatIsolatedAnalysis {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Plan,

        [Parameter(Mandatory)]
        [hashtable]$Context,

        [Parameter()]
        [string]$ProjectRoot,

        [Parameter()]
        [scriptblock]$Persist
    )

    # --------------------------------------------------
    # Initialisation
    # --------------------------------------------------

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = Split-Path -Parent $PSScriptRoot
    }

    $ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)

    $results = [System.Collections.Generic.List[object]]::new()

    $runspace = $null
    $powershell = $null

    $runspaceReleased = $false
    $persisted = $false
    $success = $false
    $requiresFallback = $false
    $errorMessage = $null

    # --------------------------------------------------
    # Vérification du plan
    # --------------------------------------------------

    if ($Plan.RequiresLegacyFallback) {
        return [PSCustomObject]@{
            Success                 = $false
            RequiresLegacyFallback = $true
            Persisted               = $false
            RunspaceReleased        = $true
            Results                 = @()
            Error                   = $null
        }
    }

    try {

        $activeRegistry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot
        if ($activeRegistry.SchemaVersion -eq 2) {
            return Invoke-JatHierarchicalAnalysis -Plan $Plan -Context $Context -ProjectRoot $ProjectRoot -Persist $Persist
        }

        if (@($Plan.Modules).Count -eq 0) {
            throw "Le plan d'analyse ne contient aucun module."
        }

        # --------------------------------------------------
        # Résolution des modules
        # --------------------------------------------------

        $registry = Get-JatModuleRegistry -ProjectRoot $ProjectRoot

        $moduleDefinitions = @()

        foreach ($module in $Plan.Modules) {

            $moduleId = [string]$module.Id

            $definition = Resolve-JatModuleDefinition `
                -ModuleId $moduleId `
                -ProjectRoot $ProjectRoot `
                -Registry $registry

            $modulePath = Resolve-JatModulePath `
                -ModuleId $moduleId `
                -ProjectRoot $ProjectRoot `
                -Registry $registry `
                -RequireExists

            $moduleDefinitions += [PSCustomObject]@{
                Id   = [string]$definition.Id
                Path = $modulePath
            }
        }

        # --------------------------------------------------
        # Préparation des données
        # --------------------------------------------------

        $contextJson = ConvertTo-Json `
            -InputObject $Context `
            -Depth 64 `
            -Compress `
            -ErrorAction Stop

        $modulesJson = ConvertTo-Json `
            -InputObject $moduleDefinitions `
            -Depth 16 `
            -Compress `
            -ErrorAction Stop

        $contractsPath = Join-Path $ProjectRoot 'Core/Contracts.psm1'

        if (-not (Test-Path -LiteralPath $contractsPath -PathType Leaf)) {
            throw "Contrat des modules introuvable : $contractsPath"
        }

        # --------------------------------------------------
        # Création du Runspace temporaire
        # --------------------------------------------------

        $initialSessionState = `
            [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()

        $runspace = `
            [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace(
                $initialSessionState
            )

        $runspace.Open()

        $powershell = [System.Management.Automation.PowerShell]::Create()

        $powershell.Runspace = $runspace

        # --------------------------------------------------
        # Script exécuté dans le Runspace
        # --------------------------------------------------

        $executionScript = {

            param(
                [string]$ContractsPath,
                [string]$ModulesJson,
                [string]$ContextJson
            )

            $moduleResults = `
                [System.Collections.Generic.List[object]]::new()

            $moduleResultsById = [ordered]@{}

            $response = $null

            try {

                # Chargement du contrat commun
                $null = Import-Module `
                    -Name $ContractsPath `
                    -Force `
                    -ErrorAction Stop

                # Récupération des modules sélectionnés
                $moduleList = @(
                    ConvertFrom-Json `
                        -InputObject $ModulesJson `
                        -AsHashtable `
                        -ErrorAction Stop
                )

                # Récupération du contexte initial
                $moduleContext = ConvertFrom-Json `
                    -InputObject $ContextJson `
                    -AsHashtable `
                    -ErrorAction Stop

                # --------------------------------------------------
                # Initialisation du contexte partagé entre modules
                # --------------------------------------------------

                # Les modules ne modifient pas directement les données
                # persistées. Ils peuvent toutefois exploiter les
                # résultats produits par les modules précédents.

                $moduleContext['ModuleResults'] = $moduleResultsById
                $moduleContext['PreviousResults'] = @()

                # ------------------------------------------
                # Exécution des modules
                # ------------------------------------------

                foreach ($definition in $moduleList) {

                    $moduleId = [string]$definition.Id
                    $modulePath = [string]$definition.Path

                    $loadedModule = $null
                    $moduleCommand = $null
                    $moduleResult = $null

                    try {

                        # ----------------------------------
                        # Mise à jour du contexte
                        # ----------------------------------

                        # Chaque module reçoit les résultats
                        # des modules exécutés précédemment.

                        $moduleContext['PreviousResults'] = @(
                            $moduleResults.ToArray()
                        )

                        $moduleContext['ModuleResults'] = $moduleResultsById

                        # ----------------------------------
						# Transmission du résultat LinkedIn
						# ----------------------------------

						# ExternalSource needs two distinct objects:
						# - LinkedIn contains the extracted job data.
						# - LinkedInSource describes the original HTML capture.

						if (
							$moduleResultsById.Contains('Extraction.LinkedIn') -and
							-not $moduleContext.ContainsKey('LinkedIn')
						) {

							$linkedinResult = $moduleResultsById['Extraction.LinkedIn']

							if (
								$null -ne $linkedinResult -and
								$null -ne $linkedinResult.Data
							) {
								$moduleContext['LinkedIn'] = $linkedinResult.Data
							}
						}

						if (
							$moduleResultsById.Contains('Extraction.LinkedIn') -and
							-not $moduleContext.ContainsKey('LinkedInSource')
						) {

							$linkedinCaptureUrl = [string]$moduleContext['SourceUrl']
							$linkedinCapturePath = [string]$moduleContext['SourcePath']

							$linkedinCaptureKey = ''

							if (-not [string]::IsNullOrWhiteSpace($linkedinCaptureUrl)) {

								try {
									$linkedinCaptureUri = [Uri]$linkedinCaptureUrl

									if ($linkedinCaptureUri.IsAbsoluteUri) {

										$linkedinCaptureKey = (
											$linkedinCaptureUri.Host.ToLowerInvariant() +
											$linkedinCaptureUri.AbsolutePath.TrimEnd('/')
										)
									}
								}
								catch {
									$linkedinCaptureKey = ''
								}
							}

							$moduleContext['LinkedInSource'] = @{
								Source = 'LinkedIn'
								SourceUrl = $linkedinCaptureUrl
								StableUrlKey = $linkedinCaptureKey
								ArchivePath = $linkedinCapturePath
								Metadata = $moduleContext['Metadata']
							}
						}

                        # ----------------------------------
                        # Chargement du module
                        # ----------------------------------

                        $null = Import-Module `
                            -Name $modulePath `
                            -Force `
                            -ErrorAction Stop

                        # Identification précise du module chargé
                        $loadedModule = Get-Module |
                            Where-Object {
                                $_.Path -eq $modulePath
                            } |
                            Select-Object -First 1

                        if ($null -eq $loadedModule) {
                            throw "Impossible de retrouver le module chargé : $moduleId"
                        }

                        # Recherche de la fonction dans CE module
                        # afin d'éviter les collisions de commandes.
                        $moduleCommand = $loadedModule.ExportedCommands['Invoke-JatModule']

                        if ($null -eq $moduleCommand) {
                            throw "Le module '$moduleId' n'exporte pas Invoke-JatModule."
                        }

                        # Exécution
                        $moduleResult = & $moduleCommand `
                            -Context $moduleContext

                        if ($null -eq $moduleResult) {
                            throw "Le module '$moduleId' n'a retourné aucun résultat."
                        }

                        # Vérification du contrat
                        if (-not (Test-JatModuleResult -Result $moduleResult)) {
                            throw "Le résultat du module '$moduleId' ne respecte pas le contrat JAT."
                        }

                        if ([string]$moduleResult.ModuleId -ine $moduleId) {
                            throw "Identifiant incohérent pour le module '$moduleId'."
                        }

                        # Conversion en données indépendantes
                        $plainResult = ConvertTo-JatPlainData `
                            -InputObject $moduleResult

                        # Conservation du résultat dans l'ordre d'exécution
                        $moduleResults.Add($plainResult)

                        # Conservation du résultat par identifiant
                        $moduleResultsById[$moduleId] = $plainResult

                    }
                    catch {

                        # Une erreur dans un module ne doit pas
                        # empêcher les autres modules de fonctionner.

                        $failedResult = [ordered]@{
                            ContractVersion = 1
                            ModuleId = $moduleId
                            Status = 'Failed'
                            Data = $null
                            Diagnostics = @(
                                $_.Exception.Message
                            )
                            NeedsLegacyFallback = $true
                            CompletedAt = [DateTimeOffset]::Now.ToString('o')
                        }

                        $moduleResults.Add($failedResult)

                        $moduleResultsById[$moduleId] = $failedResult

                    }
                    finally {

                        # Déchargement du module
                        if ($null -ne $loadedModule) {

                            Remove-Module `
                                -Name $loadedModule.Name `
                                -Force `
                                -ErrorAction SilentlyContinue
                        }

                        # Libération des références
                        $loadedModule = $null
                        $moduleCommand = $null
                        $moduleResult = $null
                    }
                }

                $response = [ordered]@{
                    Success = $true
                    Results = @($moduleResults.ToArray())
                    Error = $null
                }

            }
            catch {

                $response = [ordered]@{
                    Success = $false
                    Results = @($moduleResults.ToArray())
                    Error = $_.Exception.Message
                }

            }

            # Retour unique au noyau sous forme JSON
            ConvertTo-Json `
                -InputObject $response `
                -Depth 64 `
                -Compress
        }

        # --------------------------------------------------
        # Invocation du Runspace
        # --------------------------------------------------

        $null = $powershell.AddScript(
            $executionScript.ToString()
        )

        $null = $powershell.AddArgument($contractsPath)
        $null = $powershell.AddArgument($modulesJson)
        $null = $powershell.AddArgument($contextJson)

        $rawOutput = $powershell.Invoke()

        # Verify PowerShell execution state and collect all available diagnostics.
		if ($powershell.HadErrors) {

			$errorDetails = [System.Collections.Generic.List[string]]::new()

			$errorDetails.Add(
				"InvocationState: $($powershell.InvocationStateInfo.State)"
			)

			$errorDetails.Add(
				"ErrorStreamCount: $($powershell.Streams.Error.Count)"
			)

			# Capture the invocation reason when available.
			if ($null -ne $powershell.InvocationStateInfo.Reason) {

				$errorDetails.Add(
					"InvocationReason: $($powershell.InvocationStateInfo.Reason.ToString())"
				)
			}

			# Capture all PowerShell error records.
			foreach ($errorRecord in $powershell.Streams.Error) {

				$errorDetails.Add(
					"ErrorRecord: $($errorRecord | Format-List * -Force | Out-String)"
				)

				if ($null -ne $errorRecord.Exception) {
					$errorDetails.Add(
						"Exception: $($errorRecord.Exception.ToString())"
					)
				}

				if ($errorRecord.InvocationInfo) {
					$errorDetails.Add(
						"Position: $($errorRecord.InvocationInfo.PositionMessage)"
					)
				}

				if ($errorRecord.ScriptStackTrace) {
					$errorDetails.Add(
						"StackTrace: $($errorRecord.ScriptStackTrace)"
					)
				}
			}

			# Capture raw output for additional diagnosis.
			$rawOutputDetails = @(
				$rawOutput | ForEach-Object {
					if ($null -eq $_) {
						'<NULL>'
					}
					else {
						$_.ToString()
					}
				}
			)

			$errorDetails.Add(
				"RawOutput: $($rawOutputDetails -join ' | ')"
			)

			throw (
				"Runspace execution diagnostics:`n" +
				($errorDetails -join "`n")
			)
		}

        if ($rawOutput.Count -ne 1) {
            throw "Nombre de réponses inattendu du Runspace : $($rawOutput.Count)."
        }

        # Conversion de la réponse JSON
        $response = ConvertFrom-Json `
            -InputObject ([string]$rawOutput[0]) `
            -AsHashtable `
            -ErrorAction Stop

        if (-not $response.Success) {
            throw "Échec de l'analyse : $($response.Error)"
        }

        foreach ($result in @($response.Results)) {
            $results.Add($result)
        }

        # --------------------------------------------------
        # Vérification des résultats
        # --------------------------------------------------

        $requiresFallback = @(
            $results | Where-Object {
                $_.NeedsLegacyFallback -eq $true -or
                $_.Status -eq 'Failed'
            }
        ).Count -gt 0

        if ($requiresFallback) {

            $requiresFallback = $true
            $persisted = $false

        }
        elseif ($null -ne $Persist) {

            # ----------------------------------------------
            # Persistance par le noyau
            # ----------------------------------------------

            # Le callback reçoit un paramètre nommé -Results.
            # SQLite reste sous la responsabilité du noyau.

            $persistResult = & $Persist -Results @(
                $results.ToArray()
            )

            if ($persistResult -eq $false) {
                throw "La persistance des résultats a échoué."
            }

            $persisted = $true

        }
        else {

            # Aucun callback : les résultats sont disponibles,
            # mais aucune persistance n'est déclarée.

            $persisted = $false
        }

        $success = $true

    }
    catch {

        $success = $false
        $requiresFallback = $true
        $persisted = $false

        $errorMessage = $_.Exception.Message
    }

    finally {

        # --------------------------------------------------
        # Libération de l'instance PowerShell
        # --------------------------------------------------

        if ($null -ne $powershell) {

            try {
                $powershell.Stop()
            }
            catch {
                # Le traitement peut déjà être terminé.
            }

            try {
                $powershell.Dispose()
                $powershell = $null
            }
            catch {
                $runspaceReleased = $false
            }
        }

        # --------------------------------------------------
        # Fermeture du Runspace
        # --------------------------------------------------

        if ($null -ne $runspace) {

            try {

                $runspace.Close()
                $runspace.Dispose()

                $runspace = $null

            }
            catch {

                $runspaceReleased = $false
            }
        }

        # Aucun Runspace restant : ressources libérées.
        if ($null -eq $runspace -and $null -eq $powershell) {
            $runspaceReleased = $true
        }
    }

    # --------------------------------------------------
    # Résultat final retourné au noyau
    # --------------------------------------------------

    return [PSCustomObject]@{
        Success                 = $success
        RequiresLegacyFallback = $requiresFallback
        Persisted               = $persisted
        RunspaceReleased        = $runspaceReleased
        Results                 = @($results.ToArray())
        Error                   = $errorMessage
    }
}

Export-ModuleMember -Function @(
    'Invoke-JatIsolatedAnalysis'
)