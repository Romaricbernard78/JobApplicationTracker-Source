[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

$files = @(
    (Join-Path $projectRoot 'Core/AnalysisJob.psm1'),
    (Join-Path $projectRoot 'Core/ImportWorkflow.psm1'),
    (Join-Path $projectRoot 'Core/Engine.psm1'),
    (Join-Path $projectRoot 'Core/ApplicationRepository.psm1'),
    (Join-Path $projectRoot 'Core/SourceRegistry.psm1'),
    (Join-Path $projectRoot 'Core/SiteRulesRepository.psm1'),
    (Join-Path $projectRoot 'Core/Configuration.psm1'),
    (Join-Path $projectRoot 'Core/DateFormatting.psm1'),
    (Join-Path $projectRoot 'Core/PartnerEvidence.psm1'),
    (Join-Path $projectRoot 'Core/Export.psm1'),
    (Join-Path $projectRoot 'Core/ExternalApiAdapters.psm1'),
    (Join-Path $projectRoot 'Core/ArchivePaths.psm1'),
    (Join-Path $projectRoot 'Core/AssociationRepository.psm1'),
    (Join-Path $projectRoot 'Modules/Persistence/SQLite/SQLite.psm1'),
    (Join-Path $projectRoot 'Modules/Interface/GUI/GUI.psm1'),
    (Join-Path $projectRoot 'SuiviCandidatures.ps1')
)

foreach ($path in $files) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ('Required application file is missing: ' + $path)
    }

    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors) | Out-Null
    if (@($errors).Count -gt 0) {
        $messages = @($errors | ForEach-Object { $_.Message + ' at line ' + $_.Extent.StartLineNumber })
        throw (($path + ' parse errors: ') + ($messages -join ' | '))
    }
}

$analysisJobText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/AnalysisJob.psm1') -Raw -Encoding UTF8
if ($analysisJobText -match 'Modules[/\\]Association[/\\]Intervieweb\.psm1') {
    throw 'AnalysisJob still invokes an association child directly.'
}

$engineText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/Engine.psm1') -Raw -Encoding UTF8
if ($engineText -match 'Extraction\.LinkedIn|LinkedInSource') {
    throw 'Engine still contains platform-specific LinkedIn context coupling.'
}

$appText = Get-Content -LiteralPath (Join-Path $projectRoot 'SuiviCandidatures.ps1') -Raw -Encoding UTF8
$importWorkflowText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/ImportWorkflow.psm1') -Raw -Encoding UTF8
if (
    $importWorkflowText -notmatch 'function Invoke-JatManualApplicationSave' -or
    $importWorkflowText -notmatch 'function Invoke-JatEditedApplicationSave' -or
    $importWorkflowText -notmatch 'Save-JatImportCaptureArchive -SelectedTabIndex 2' -or
    $appText -notmatch '\$script:SaveManualApplicationCommand' -or
    $appText -notmatch '\$script:SaveEditedApplicationCommand' -or
    $appText -notmatch 'SaveManualApplicationCommand -FormData \$FormData' -or
    $appText -notmatch 'SaveEditedApplicationCommand -FormData \$FormData'
) {
    throw 'Manual add/edit validation, duplicate handling, and archive persistence must be orchestrated by Core/ImportWorkflow.psm1.'
}

$importDialogStart = $appText.IndexOf('function Show-ImportDialog', [StringComparison]::Ordinal)
$manualSaveStart = $appText.IndexOf('function Save-ManualApplication', $importDialogStart, [StringComparison]::Ordinal)
if ($importDialogStart -lt 0 -or $manualSaveStart -le $importDialogStart) {
    throw 'Show-ImportDialog boundaries could not be located for architecture assertions.'
}
$importDialogText = $appText.Substring($importDialogStart, $manualSaveStart - $importDialogStart)
if (
    -not $importWorkflowText.Contains('function Invoke-JatImportAssociationWorkflow') -or
    -not $importWorkflowText.Contains('function Invoke-JatImportCompletionWorkflow') -or
    -not $importWorkflowText.Contains('Invoke-JatImportAssociationWorkflow -IsFranceTravailPartner') -or
    -not $appText.Contains('$script:SaveImportWorkflowCommand') -or
    -not $appText.Contains('SaveImportWorkflowCommand -PreparedImport') -or
    -not $appText.Contains('$associationOperations') -or
    $importDialogText.Contains('if ($duplicate)') -or
    $importDialogText.Contains('if ($potentialDuplicate)') -or
    $importDialogText.Contains('Invoke-JatImportAssociationWorkflow') -or
    $importDialogText.Contains('Save-JatImportCaptureArchive -SelectedTabIndex')
) {
    throw 'Association, archive and import-completion decisions must be orchestrated by Core/ImportWorkflow.psm1.'
}
if (
    $importWorkflowText -notmatch 'function Invoke-JatImportSaveWorkflow' -or
    $importWorkflowText -notmatch 'Extraction warning:' -or
    $importWorkflowText -notmatch "Name 'ConfirmYesNo'" -or
    $appText -match 'Extraction warning:'
) {
    throw 'Extraction-warning confirmation must be orchestrated by Core, with the GUI host supplying only the confirmation operation.'
}
if (
    $importWorkflowText -notmatch 'function Invoke-JatImportPreflightExtraction' -or
    $importWorkflowText -notmatch 'function Resolve-JatImportPartnerEvidence' -or
    $importWorkflowText -notmatch 'function Invoke-JatImportSaveWorkflow' -or
    -not $appText.Contains('$script:SaveImportWorkflowCommand') -or
    -not $appText.Contains('SaveImportWorkflowCommand -PreparedImport') -or
    -not $importWorkflowText.Contains('Resolve-JatImportPartnerEvidence -Source $source') -or
    -not $importWorkflowText.Contains('Invoke-JatImportPreflightExtraction -Html $JatHtml -SourceUrl $Url -ExternalCandidates $externalContentCandidateInputs') -or
    -not $importWorkflowText.Contains('$preflightLinkedInData.PartnerUrlKey') -or
    -not $importWorkflowText.Contains('-PreflightAnalysisResult $PartnerEvidence.PreflightAnalysisResult')
) {
    throw 'LinkedIn partner URL discovery must use the Engine extraction preflight before external-page lookup.'
}
if ($appText -match '(?m)^function\s+Invoke-DbQuery\s*\{') {
    throw 'The host must not retain a direct database-query fallback; Persistence.SQLite owns all query execution.'
}
if ($appText -match '(?m)^\s*Invoke-SqliteQuery\s+-DataSource') {
    throw 'The host must not execute PSSQLite queries directly.'
}

$partnerEvidenceText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/PartnerEvidence.psm1') -Raw -Encoding UTF8
if (
    $partnerEvidenceText -notmatch 'function Get-JatNormalizedAnnouncementUrlKey' -or
    $partnerEvidenceText -notmatch 'function Get-JatFranceTravailPartnerEvidence' -or
    $partnerEvidenceText -notmatch 'function Get-JatLinkedInExternalPartnerEvidence' -or
    $partnerEvidenceText -notmatch 'function Get-JatLinkedInDavidsonPartnerEvidence' -or
    $appText -notmatch '\$script:PartnerEvidenceCommands' -or
    $appText -notmatch 'Get-JatLinkedInExternalPartnerEvidence'
) {
    throw 'Partner URL normalization and HTML evidence extraction must be provided by Core/PartnerEvidence.psm1.'
}

$dateFormattingText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/DateFormatting.psm1') -Raw -Encoding UTF8
if (
    $dateFormattingText -notmatch 'function ConvertTo-JatStorageDate' -or
    $dateFormattingText -notmatch 'function ConvertTo-JatFrenchDisplayDate' -or
    $appText -notmatch '\$script:ConvertToStorageDateCommand' -or
    $appText -notmatch '\$script:ConvertToFrenchDisplayDateCommand' -or
    $appText -match '(?m)^function ConvertTo-(StorageDate|FrenchDisplayDate)\s*\{'
) {
    throw 'Date parsing and display formatting must be provided by Core/DateFormatting.psm1.'
}

$configurationText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/Configuration.psm1') -Raw -Encoding UTF8
if (
    $appText -notmatch 'function Load-AppConfig' -or
    -not $configurationText.Contains('$environment -notin @(''PRODUCTION'',''TEST'')') -or
    -not $configurationText.Contains('ProductionDatabase = ''Database/candidatures.db''') -or
    -not $configurationText.Contains('TestDatabase = ''Database/candidatures_test.db''') -or
    -not $configurationText.Contains('ProductionArchives = ''Annonces''') -or
    -not $configurationText.Contains('TestArchives = ''Annonces_test''') -or
    $configurationText -notmatch 'function Get-JatEnvironmentPaths' -or
    $appText -notmatch '\$script:GetEnvironmentPathsCommand' -or
    $appText -notmatch 'GetEnvironmentPathsCommand -AppRoot \$script:AppRoot -Environment' -or
    $appText -notmatch 'Load-AppConfig\s+Initialize-Database'
) {
    throw 'Environment selection must validate fixed TEST/PROD database and archive paths before database initialization.'
}
$archivePathsText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/ArchivePaths.psm1') -Raw -Encoding UTF8
if (
    $archivePathsText -notmatch 'function Get-JatArchivedPostingPath' -or
    $archivePathsText -notmatch '\$DestinationResolverCommand -ArchiveRoot \$ArchiveRoot' -or
    $appText -notmatch '\$script:ResolveImportArchiveDestinationCommand' -or
    $appText -notmatch '-DestinationResolverCommand \$script:ResolveImportArchiveDestinationCommand' -or
    $appText -notmatch '-ArchiveRoot \$script:SavedPostingsPath' -or
    $importWorkflowText -notmatch 'Resolved archive directory would escape the selected environment archive root'
) {
    throw 'Archive destinations must be validated against the selected environment archive root before directory creation.'
}
if (
    $appText -notmatch 'function Get-ExternalLinkedInContentCandidateInputs' -or
    $appText -notmatch 'Get-ExternalLinkedInContentCandidateInputs' -or
    $importWorkflowText -notmatch '-ExternalCandidates \$externalContentCandidateInputs' -or
    $importWorkflowText -notmatch '-PreflightContentCandidates @\(\$PartnerEvidence\.PreflightContentCandidates\)' -or
    -not $importWorkflowText.Contains("-ModuleId 'Master.Association'") -or
    $importWorkflowText -notmatch 'ContentMatchCandidates'
) {
    throw 'Content comparison inputs and results must flow through the Engine and Master.Association, not be compared in the application host.'
}
if (
    $importWorkflowText -notmatch 'function New-JatImportTextPreview' -or
    $importWorkflowText -notmatch 'function New-JatImportFilePreview' -or
    $importWorkflowText -notmatch 'function Invoke-JatImportUrlPreview' -or
    $appText -notmatch '\$script:BuildImportTextPreviewCommand' -or
    $appText -notmatch '\$script:BuildImportFilePreviewCommand' -or
    $appText -notmatch '\$script:AnalyzeImportUrlPreviewCommand' -or
    $appText -notmatch 'BuildImportTextPreviewCommand -Text' -or
    $appText -notmatch 'BuildImportFilePreviewCommand -FilePath' -or
    $appText -notmatch 'AnalyzeImportUrlPreviewCommand -Url'
) {
    throw 'URL, text and saved-file preview extraction must be delegated to Core/ImportWorkflow.psm1.'
}
$previewOperationsIndex = $appText.IndexOf('$importPreparationOperations = @{', [StringComparison]::Ordinal)
$filePreviewCallbackIndex = $appText.IndexOf('$previewSelectedImportFile = {', [StringComparison]::Ordinal)
if ($previewOperationsIndex -lt 0 -or $filePreviewCallbackIndex -lt 0 -or $previewOperationsIndex -gt $filePreviewCallbackIndex) {
    throw 'Import preview operations must be initialized before the file-preview callback is created.'
}
$externalCandidateLoaderStart = $appText.IndexOf('function Get-ExternalLinkedInContentCandidateInputs', [StringComparison]::Ordinal)
$externalCandidateLoaderEnd = $appText.IndexOf('function ', $externalCandidateLoaderStart + 10, [StringComparison]::Ordinal)
if ($externalCandidateLoaderStart -lt 0 -or $externalCandidateLoaderEnd -le $externalCandidateLoaderStart) {
    throw 'External LinkedIn archive input loader could not be located.'
}
$externalCandidateLoaderText = $appText.Substring($externalCandidateLoaderStart, $externalCandidateLoaderEnd - $externalCandidateLoaderStart)
$associationRepositoryText = Get-Content -LiteralPath (Join-Path $projectRoot 'Core/AssociationRepository.psm1') -Raw -Encoding UTF8
if (
    $externalCandidateLoaderText.Contains('Compare-JatExternalHtmlCaptures') -or
    -not $externalCandidateLoaderText.Contains('Get-JatExternalLinkedInContentCandidateRows') -or
    -not $associationRepositoryText.Contains('LIMIT 100') -or
    -not $externalCandidateLoaderText.Contains('50 MB')
) {
    throw 'The application must load a bounded set of external archives (100 rows, 50 MB) and leave description comparison to Association.ExternalSource.'
}
if (
    $importWorkflowText -notmatch 'function Resolve-JatImportPartnerEvidence' -or
    $importWorkflowText -notmatch 'Resolve-JatImportPartnerEvidence -Source \$source' -or
    $appText -notmatch '\$partnerEvidenceOperations' -or
    $importWorkflowText -notmatch 'GetFranceTravailPartnerEvidence' -or
    $importWorkflowText -notmatch 'GetLinkedInExternalPartnerEvidence' -or
    $importWorkflowText -notmatch 'FindExternalLinkedInTargetApplication'
) {
    throw 'France Travail and LinkedIn partner evidence resolution must be orchestrated by Core, with host-only I/O supplied through operations.'
}
if (
    $importWorkflowText -notmatch 'function Invoke-JatImportAnalysis' -or
    $importWorkflowText -notmatch 'Invoke-JatImportAnalysis -Html \$JatHtml' -or
    $appText -notmatch '\$analysisOperations' -or
    $appText -notmatch '\$script:SaveImportWorkflowCommand'
) {
    throw 'Modular capture analysis and record merging must be orchestrated by Core/ImportWorkflow.psm1.'
}
if (
    $importWorkflowText -notmatch 'function Resolve-JatImportAnalysisContext' -or
    $importWorkflowText -notmatch 'Resolve-JatImportAnalysisContext -Source \(\[string\]\$PreparedImport.Source\)' -or
    $appText -notmatch '\$analysisContextOperations' -or
    $appText -notmatch '\$script:SaveImportWorkflowCommand'
) {
    throw 'External-source and LinkedIn analysis-context resolution must be delegated to Core/ImportWorkflow.psm1.'
}
if (
    $importWorkflowText -notmatch 'function New-JatImportApplicationRecord' -or
    $importWorkflowText -notmatch 'function Get-JatImportDuplicateAssessment' -or
    $importWorkflowText -notmatch 'Get-JatImportDuplicateAssessment -Record \$Record' -or
    $appText -notmatch '\$script:CreateImportRecordCommand' -or
    $appText -notmatch '\$script:SaveImportWorkflowCommand'
) {
    throw 'Import record construction and duplicate assessment must be delegated to Core/ImportWorkflow.psm1.'
}
if (
    $importWorkflowText -notmatch 'function Save-JatImportCaptureArchive' -or
    $importWorkflowText -notmatch 'Save-JatImportCaptureArchive -SelectedTabIndex \$SelectedTabIndex' -or
    $appText -notmatch '\$getArchivePath = \{' -or
    $appText -notmatch 'GetArchivePath = \$getArchivePath' -or
    $appText -notmatch '\$script:SaveImportWorkflowCommand'
) {
    throw 'Import archive creation, move, copy and collision handling must be delegated to Core/ImportWorkflow.psm1.'
}
if (
    $importWorkflowText -notmatch 'function Invoke-JatImportPreparation' -or
    $importWorkflowText -notmatch 'function Add-JatImportCaptureMetadata' -or
    $appText -notmatch 'Core/ImportWorkflow\.psm1' -or
    $appText -notmatch '\$script:PrepareImportCommand' -or
    $appText -notmatch 'Invoke-JatImportPreparation' -or
    $appText -match 'jat-capture-source'
) {
    throw 'Import source preparation and capture metadata stamping must be owned by Core/ImportWorkflow.psm1.'
}
$guiText = Get-Content -LiteralPath (Join-Path $projectRoot 'Modules/Interface/GUI/GUI.psm1') -Raw -Encoding UTF8
if ($guiText -notmatch 'function New-JatMainWindow' -or $guiText -notmatch 'XamlReader') {
    throw 'Interface.GUI does not own the main WPF window layout and creation.'
}
if ($guiText -notmatch 'function Connect-JatMainWindow' -or $guiText -notmatch 'Add_MouseDoubleClick' -or $guiText -notmatch 'AddHandler') {
    throw 'Interface.GUI does not own the main-window event wiring.'
}
if ($guiText -notmatch 'RefreshRows = \$refreshRows' -or $appText -notmatch '\$script:RefreshGuiRows') {
    throw 'Main-grid presentation and counters are not delegated to Interface.GUI.'
}
if ($guiText -notmatch 'SetEnvironment = \$setEnvironment' -or $appText -notmatch '\$script:SetGuiEnvironment') {
    throw 'Environment-specific window presentation is not delegated to Interface.GUI.'
}
if (
    $appText -match '\.FindName\(' -or
    $appText -match '\$[A-Za-z0-9_]*(Box|Tabs|Button|Combo|Check)[A-Za-z0-9_]*\.(Text|SelectedIndex|IsChecked)' -or
    $appText -match '\$script:ConnectGuiImport'
) {
    throw 'The application host must not manipulate WPF controls directly; Interface.GUI owns control lookup and interaction.'
}
if (
    $guiText -notmatch 'ShowImportDialog = \$showImportDialog' -or
    $appText -notmatch '\[scriptblock\]\$ShowImportDialog' -or
    $appText -notmatch '\$script:ShowGuiImportDialog = \$ShowImportDialog' -or
    $appText -notmatch '-ShowImportDialog \$GuiContext\.ShowImportDialog'
) {
    throw 'The complete import dialog presenter must be routed from Interface.GUI through Engine to the application host.'
}
if (
    $guiText -notmatch 'function Show-JatImportDialog' -or
    $guiText -notmatch 'Set-JatImportPreview -PreviewControl \$controls\.PreviewBox' -or
    $appText -notmatch '\$script:ShowGuiImportDialog' -or
    $appText -match '\$previewBox\.Text'
) {
    throw 'Import dialog controls and preview presentation must be owned by the high-level Interface.GUI presenter.'
}
if ($appText -match '\[System\.Windows\.MessageBox\]::Show' -and ([regex]::Matches($appText, '\[System\.Windows\.MessageBox\]::Show')).Count -gt 5) {
    throw 'Application host still contains direct MessageBox calls instead of using the GUI presenter.'
}
if ($guiText -notmatch 'function Start-JatChromeRequestPump' -or $guiText -notmatch 'function Stop-JatChromeRequestPump' -or $guiText -notmatch 'StartChromeRequestPump = \$startChromePump' -or $appText -notmatch '\$script:StartGuiChromeRequestPump' -or $appText -match 'Windows\.Threading\.DispatcherTimer') {
    throw 'Chrome request-pump WPF lifecycle is not delegated to Interface.GUI.'
}
if (
    $guiText -notmatch '\$script:JatGuiModalState\s*=\s*\[PSCustomObject\]@\{\s*Depth\s*=\s*0\s*\}' -or
    $guiText -notmatch 'function Enter-JatGuiModalScope' -or
    $guiText -notmatch 'function Exit-JatGuiModalScope' -or
    $guiText -notmatch '\$modalState\s*=\s*\$script:JatGuiModalState[\s\S]*?if \(\$modalState\.Depth -gt 0\) \{ return \}' -or
    $guiText -notmatch 'Enter-JatGuiModalScope[\s\S]*?\$window\.ShowDialog\(\)[\s\S]*?Exit-JatGuiModalScope' -or
    $guiText -notmatch 'Enter-JatGuiModalScope[\s\S]*?\$dialog\.ShowDialog\(\)[\s\S]*?Exit-JatGuiModalScope' -or
    $guiText -notmatch 'Enter-JatGuiModalScope[\s\S]*?\$associationDialog\.ShowDialog\(\)[\s\S]*?Exit-JatGuiModalScope' -or
    $guiText -notmatch 'Enter-JatGuiModalScope[\s\S]*?\$Window\.ShowDialog\(\)[\s\S]*?Exit-JatGuiModalScope'
) {
    throw 'Chrome capture queue must remain paused while any GUI modal dialog is open, including nested confirmation dialogs.'
}
$messageBoxStart = $guiText.IndexOf('function Show-JatMessageBox', [StringComparison]::Ordinal)
$messageBoxEnd = $guiText.IndexOf('function ', $messageBoxStart + 10, [StringComparison]::Ordinal)
if ($messageBoxStart -lt 0 -or $messageBoxEnd -le $messageBoxStart) {
    throw 'GUI message box presenter could not be located.'
}
$messageBoxText = $guiText.Substring($messageBoxStart, $messageBoxEnd - $messageBoxStart)
if (-not $messageBoxText.Contains('Enter-JatGuiModalScope') -or -not $messageBoxText.Contains('Exit-JatGuiModalScope')) {
    throw 'Message boxes must participate in the GUI modal-depth gate so Chrome captures remain queued.'
}
if (
    $guiText -notmatch 'if \(-not \(& \$CanProcess\)\) \{ return \}' -or
    $appText -notmatch '\$canProcessChromeRequest\s*=\s*\{\s*return \(-not \$script:ImportDialogActive\)' -or
    $appText -notmatch '\$onImportDialogOpening\s*=\s*\{ \$script:ImportDialogActive = \$true \}' -or
    $appText -notmatch '\$onImportDialogClosed\s*=\s*\{ \$script:ImportDialogActive = \$false \}' -or
    $appText -notmatch 'OnOpening = \$onImportDialogOpening' -or
    $appText -notmatch 'OnClosed = \$onImportDialogClosed' -or
    $appText -notmatch 'ShowGuiImportDialog -Parameters \$presenterParameters' -or
    $guiText -notmatch 'Show-JatModalDialog -Window \$window -OnOpening \$OnOpening -OnClosed \$OnClosed'
) {
    throw 'Chrome capture dequeue must be gated by both GUI modal depth and the import-dialog lifecycle flag.'
}
if (
    $appText -notmatch '\$script:StopChromeReception\s*=\s*\$StopChromeReception' -or
    $appText -notmatch '-StopChromeReception \$GuiContext\.StopChromeReception' -or
    $appText -notmatch '& \$script:StopChromeReception' -or
    $appText -notmatch '\$chromeIngressFrozen\s*=\s*\$false' -or
    $appText -notmatch 'if \(\$chromeIngressFrozen\) \{[\s\S]*?Clear-TemporaryCaptureFiles'
) {
    throw 'Application shutdown must stop accepting Chrome captures before inspecting and cleaning temporary files.'
}

if (
    $importWorkflowText -notmatch 'function Remove-JatTemporaryCaptureFile' -or
    $importWorkflowText -notmatch 'function Clear-JatTemporaryCaptureFiles' -or
    $importWorkflowText -notmatch '\$candidatePath\.StartsWith\(\$captureRootPath' -or
    $importWorkflowText -notmatch '\$candidatePath\.StartsWith\(\$archiveRootPath' -or
    $importWorkflowText -notmatch '\$preservedPathSet\.Contains\(\$fullPath\)' -or
    $importWorkflowText -notmatch 'Remove-JatTemporaryCaptureFile -Path \$fullPath' -or
    $appText -notmatch '\$script:RemoveTemporaryCaptureFileCommand' -or
    $appText -notmatch '\$script:ClearTemporaryCaptureFilesCommand' -or
    $appText -notmatch '-CaptureRoot \$script:SavedPagesPath' -or
    $appText -notmatch '-ArchiveRoot \$script:SavedPostingsPath'
) {
    throw 'Temporary capture deletion must be delegated to Core and restricted to the dedicated capture folder.'
}

if (
    $appText -notmatch '\$script:GetPendingChromeCapturePaths\s*=\s*\$GetPendingChromeCapturePaths' -or
    $appText -notmatch '-GetPendingChromeCapturePaths \$GuiContext\.GetPendingChromeCapturePaths' -or
    $appText -notmatch '\$script:GetPendingChromeCapturePaths -isnot \[scriptblock\]' -or
    $appText -notmatch 'ClearTemporaryCaptureFilesCommand -CaptureRoot \$script:SavedPagesPath -ArchiveRoot \$script:SavedPostingsPath -PendingCapturePaths \$pendingPaths' -or
    $importWorkflowText -notmatch '\$preservedPathSet\.Contains\(\$fullPath\)' -or
    $importWorkflowText -notmatch 'Remove-JatTemporaryCaptureFile -Path \$fullPath'
) {
    throw 'Shutdown cleanup must freeze Chrome ingress and delegate pending-capture preservation to Core.'
}

if ($guiText -notmatch 'function Show-JatMessageBox' -or $guiText -notmatch 'ShowMessageBox = \$showMessageBox' -or $appText -notmatch '\$script:ShowGuiMessageBox') {
    throw 'Application message-box presentation is not delegated to Interface.GUI.'
}
if ($guiText -notmatch 'function Show-JatMainWindow' -or $guiText -notmatch 'ShowMainWindow = \$showMainWindow' -or $appText -notmatch '\$script:ShowGuiMainWindow' -or $appText -match '\$script:Window\.ShowDialog\(\)') {
    throw 'Main-window modal lifecycle is not delegated to Interface.GUI.'
}
if ($guiText -notmatch 'function Show-JatModalDialog' -or $guiText -notmatch 'ShowModalDialog = \$showModalDialog' -or $appText -notmatch '\$script:ShowGuiModalDialog' -or $appText -match '\$dialog\.ShowDialog\(\)') {
    throw 'Import modal-dialog lifecycle is not delegated to Interface.GUI.'
}
if (
    $guiText -notmatch 'function Connect-JatImportSaveButton' -or
    $guiText -notmatch 'Connect-JatImportSaveButton -Button \$controls\.SaveButton' -or
    $appText -notmatch '\$script:ShowGuiImportDialog'
) {
    throw 'Import-save button event wiring must remain inside Interface.GUI.'
}
if (
    $guiText -notmatch 'function Close-JatDialog' -or
    $guiText -notmatch 'CloseDialog = \$closeDialog' -or
    $guiText -notmatch '\$window\.Owner = \$Owner' -or
    $appText -notmatch '\$script:CloseGuiDialog' -or
    $appText -notmatch '-CloseDialog \$GuiContext\.CloseDialog' -or
    $appText -match '\$dialog\.DialogResult' -or
    $appText -match '\$dialog\.Close\(\)' -or
    $appText -match '\$dialog\.Owner'
) {
    throw 'Import dialog owner assignment and close lifecycle must be delegated to Interface.GUI.'
}
if (
    $guiText -notmatch 'function Get-JatImportDialogControls' -or
    $guiText -notmatch 'Get-JatImportDialogControls -Window \$window' -or
    $appText -match '\$script:GetGuiImportDialogControls' -or
    $appText -match '\$importControls' -or
    $appText -match "\.FindName\('ImportTabs'\)" -or
    $appText -match "\.FindName\('PasteBox'\)" -or
    $appText -match "\.FindName\('SaveButton'\)"
) {
    throw 'Import dialog control lookup must be owned by Interface.GUI, not the application host.'
}
if (
    $guiText -notmatch '\$Tabs\.SelectedIndex' -or
    $guiText -notmatch '\$PasteBox\.Text' -or
    $guiText -notmatch '\$PasteUrlBox\.Text' -or
    $guiText -notmatch '\$FileBox\.Text' -or
    $guiText -notmatch '\$FileUrlBox\.Text' -or
    $guiText -notmatch 'Add-Member -MemberType NoteProperty -Name Window -Value \$window' -or
    $appText -notmatch 'param\(\$formData\)' -or
    $appText -notmatch '\$formData\.SelectedTabIndex' -or
    $appText -notmatch '\$dialog = \$formData\.Window'
) {
    throw 'Import form data must be collected and enriched with its owning window by Interface.GUI before reaching the host.'
}
if (
    $guiText -notmatch '\$Tabs\.SelectedIndex' -or
    $guiText -notmatch '\$PasteBox\.Text' -or
    $guiText -notmatch '\$PasteUrlBox\.Text' -or
    $guiText -notmatch '\$FileBox\.Text' -or
    $guiText -notmatch '\$FileUrlBox\.Text' -or
    $guiText -notmatch '& \$OnSave \$formData' -or
    $appText -notmatch 'param\(\$formData\)' -or
    $appText -notmatch '\$formData\.SelectedTabIndex'
) {
    throw 'Import form controls must be collected by Interface.GUI and passed to the application workflow as plain form data.'
}
if (
    $guiText -notmatch 'function Connect-JatDialogCancelButton' -or
    $guiText -notmatch 'Connect-JatDialogCancelButton -Button \$controls\.CancelButton -Window \$window' -or
    $appText -match '\$script:ConnectGuiCancelButton'
) {
    throw 'Import dialog cancellation is not delegated to Interface.GUI.'
}
if (
    $guiText -notmatch 'Connect-JatImportFetchButton -Button \$controls\.FetchButton' -or
    $guiText -notmatch 'Connect-JatImportTextPreview -TextControl \$controls\.PasteBox' -or
    $guiText -notmatch 'Connect-JatImportBrowseButton -Button \$controls\.BrowseButton' -or
    $appText -match '\$script:ConnectGuiImportFetch' -or
    $appText -match '\$script:ConnectGuiImportTextPreview' -or
    $appText -match '\$script:ConnectGuiImportBrowse'
) {
    throw 'Import dialog control event wiring is not delegated to Interface.GUI.'
}
if ($appText -match '\$updatePreview' -or $appText -match '\$previewBox\.Text') {
    throw 'The application host must not format or write import preview content directly.'
}
if ($guiText -notmatch 'function Show-JatLinkedInAssociationConfirmation' -or $guiText -notmatch 'ShowLinkedInAssociationConfirmation = \$showLinkedInAssociation' -or $appText -notmatch '\$script:ShowGuiLinkedInAssociationConfirmation') {
    throw 'LinkedIn association confirmation presentation is not delegated to Interface.GUI.'
}
if ($guiText -notmatch 'function Open-JatArchivedHtml' -or $guiText -notmatch 'OpenArchivedHtml = \$openArchivedHtml' -or $appText -notmatch '\$script:OpenGuiArchivedHtml') {
    throw 'Archived HTML opening and its user-facing errors are not delegated to Interface.GUI.'
}
if ($appText -match 'Open-ArchivedHtml\s+-Path' -or ([regex]::Matches($appText, '\$script:OpenGuiArchivedHtml')).Count -lt 3) {
    throw 'All archived-page actions must be routed through Interface.GUI.'
}
if ($guiText -notmatch 'function Show-JatEditApplicationDialog' -or $guiText -notmatch 'ShowEditApplicationDialog = \$showEditApplicationDialog' -or $appText -notmatch 'function Save-EditedApplication' -or $appText -notmatch '\$script:ShowGuiEditApplicationDialog') {
    throw 'Edit-application dialog presentation is not delegated to Interface.GUI or update logic is not isolated in the application host.'
}
if ($guiText -notmatch 'function Show-JatManualEntryDialog' -or $guiText -notmatch 'ShowManualEntryDialog = \$showManualEntryDialog' -or $appText -notmatch 'function Save-ManualApplication' -or $appText -notmatch '\$script:ShowGuiManualEntryDialog') {
    throw 'Manual-entry dialog presentation is not delegated to Interface.GUI or business saving is not isolated in the application host.'
}
if ($guiText -notmatch 'function Show-JatStatusDialog' -or $guiText -notmatch 'ShowStatusDialog = \$showStatusDialog' -or $appText -notmatch '\$script:ShowGuiStatusDialog') {
    throw 'Status dialog presentation and interaction are not delegated to Interface.GUI.'
}
if ($guiText -notmatch 'function New-JatDialog' -or $guiText -notmatch "'Import'" -or $guiText -notmatch "'ManualEntry'" -or $guiText -notmatch "'EditApplication'" -or $guiText -notmatch "'Status'") {
    throw 'Interface.GUI does not own all required application dialog layouts.'
}

if ($appText -notmatch 'CreateMainWindow') {
    throw 'The application host does not obtain its main window from Interface.GUI.'
}
if ($appText -notmatch 'ConnectMainWindow') {
    throw 'The application host does not delegate main-window event binding to Interface.GUI.'
}
if ($appText -match '\[JobTrackerIpc\]') {
    throw 'The application still owns a direct Chrome IPC transport implementation.'
}
if ($appText -notmatch 'Start-JatEngine') {
    throw 'The application does not start its services through Engine.'
}
if ($appText -notmatch 'ReceiveChromeRequest') {
    throw 'The GUI does not receive Chrome messages through the Engine callback.'
}
if ($appText -notmatch 'SubmitEngineRequest') {
    throw 'The GUI does not submit requests through Engine.'
}
if ($appText -notmatch 'ImportDialogActive') {
    throw 'The GUI does not serialize capture dialogs while awaiting user validation.'
}

Write-Host '[PASS] AnalysisJob and the WPF application parse without errors.'
Write-Host '[PASS] GUI startup and Chrome communication are delegated to Engine services.'
