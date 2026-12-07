# JobApplicationTracker module architecture

## Runtime topology

The application uses registry schema 2. The Engine is the only component that selects and executes business masters. It never schedules a child module directly.

    Application host
        |
        v
      Engine
        |-----------------------------|
        |                             |
        v                             v
    Master.Extraction             Master.Association
        |                             |
        |                             +--> Association.ExternalSource
        |                             |
        |                             +--> Association.intervieweb
        |
        +--> Extraction.LinkedIn
        |
        +--> Extraction.GenericHtml

    Engine-managed services
        |
        +--> Communication.Http
        |
        +--> Communication.Chrome
        |
        +--> Persistence.SQLite
        |
        +--> Interface.GUI

The Chrome extension remains an external component. Communication.Chrome only transports messages between the extension/native host and the application; it does not capture pages or perform extraction.

## Module roles

### Master

A master is a business orchestrator. It receives the capture context and the list of child modules selected for it. It may invoke only those children through the InvokeChildModule dispatcher supplied by Engine.

A master returns one normalized New-JatModuleResult. Child results are aggregated into the master's Data and are not exposed as top-level Engine results.

Current masters:

- Master.Extraction: chooses LinkedIn or GenericHtml and aggregates the extracted job data.
- Master.Association: coordinates external-source matching and Intervieweb identification. It preserves the external association decision and marks candidates that require core/manual validation.

### Child

A child performs one specialized operation. It does not receive a child dispatcher and cannot invoke sibling or cross-master children directly.

The dispatcher verifies:

- the caller is the current master;
- the target child is enabled and selected in the plan;
- the child belongs to that master;
- child dependencies have already completed;
- the call and response satisfy the module-call contracts.

Child dependencies may point to another child under the same master or to a previously executed master. Cross-master child-to-child dependencies are rejected; cross-domain exchange is expressed as a master dependency and is mediated by Engine.

### Service

A service is a long-lived application component, not a request-time business module. It exposes Start-JatService and Stop-JatService.

Current services:

- Communication.Http: owns outbound HTTP requests. It permits HTTPS on explicitly allowlisted hosts, restricts requests to GET with a bounded timeout, rejects non-standard ports and URL user-info/fragments, and disables automatic redirects so a response cannot silently move the request to another host.
- Communication.Chrome: owns the Windows named-pipe transport.
- Persistence.SQLite: owns the PSSQLite query and transaction boundaries, schema creation, source seeding, compatibility migrations and default site-rule seeding. It enforces foreign keys for each query and accepts the active TEST/PRODUCTION database path per operation.
- Interface.GUI: owns the GUI lifecycle boundary and receives Engine callbacks.

The host imports PSSQLite before Engine startup and injects its Invoke-SqliteQuery and New-SQLiteConnection commands into Engine context. Engine starts Persistence.SQLite before Interface.GUI; the persistence service registers its query, database-initialization and transaction commands with the host. The host no longer exposes a direct Invoke-DbQuery fallback or executes PSSQLite queries itself. Repository modules receive the Engine-managed query command and active database path. Initialize-Database only prepares application directories and delegates schema creation, source seeding, compatibility migrations and default site-rule seeding to Persistence.SQLite. The service receives the host's source-resolution callback for legacy URL migration. The Core/ApplicationRepository.psm1 module now owns application-row retrieval, exact and potential duplicate rules, insert, enrichment-only update, status update and editable-field update operations. The host supplies the active database path and Engine-managed query command; it retains WPF presentation and application-specific source resolution. Source/domain URL resolution, HTML source classification, source-domain enumeration and archive-folder lookup now live in Core/SourceRegistry.psm1. SiteExtractionRules reads and legacy fallback regex matching are isolated in Core/SiteRulesRepository.psm1. Configuration persistence and strict environment/path validation live in Core/Configuration.psm1; the host retains only the initial WPF environment prompt and applies the validated paths. Excel row projection and export execution are isolated in Core/Export.psm1, while the host retains the ImportExcel availability check and user feedback. The optional je ne suis pas un CV API adapter and its short success/failure cache now live in Core/ExternalApiAdapters.psm1; it receives the request command registered by Communication.Http. The HTTP service is injected into the adapter for deterministic tests, while production requests are made only through the Engine-managed service. Archive company slugs and archive-path orchestration live in Core/ArchivePaths.psm1 and continue to delegate path validation to ImportWorkflow. Shutdown cleanup is also owned by ImportWorkflow: it removes only temporary .htm/.html files from the dedicated capture folder, preserves queued Chrome captures, and refuses to delete anything under the archive root. ApplicationRepository also owns edit/detail reads; AssociationRepository owns pending-evidence lookups used by import workflow. Core/AssociationRepository.psm1 now owns the principal LinkedIn, Davidson and France Travail AnnouncementLinks queries, evidence upserts and pending-link operations. File/archive inspection remains host-side. Manual LinkedIn content association now runs through AssociationRepository and the Persistence.SQLite transaction command, preserving the atomic application-update/evidence-link operation and rollback on conflict.

Engine starts background services before the GUI and stops services in reverse order. Service dependencies are declared in the registry and checked before startup.

## Engine and module-call contracts

Core/Contracts.psm1 provides:

- the existing module result contract;
- New-JatModuleCallRequest / Test-JatModuleCallRequest;
- New-JatModuleCallResponse / Test-JatModuleCallResponse.

Requests contain a correlation GUID, caller ID, target ID, operation and normalized payload. Responses preserve the correlation ID, target ID, status, data, diagnostics and NeedsLegacyFallback.

The hierarchical executor runs modules sequentially in an isolated PowerShell runspace. Each master receives previous master results through ModuleResults. Its children are invoked sequentially through the dispatcher. Only master results return to the kernel/persistence layer.

Schema 1 remains supported by the legacy flat execution path for compatibility tests and migration scenarios.
In that compatibility path, Engine exposes prior outputs only through the generic ModuleResults dictionary. A consuming module resolves the specific prior result it needs; Engine contains no LinkedIn-specific context injection.

## GUI and Chrome lifecycle

At application startup, the host calls Start-JatEngine.

1. Engine starts Communication.Http, Communication.Chrome and Persistence.SQLite according to service priority and declared dependencies.
2. Communication.Http registers its allowlisted request command with the host; Persistence.SQLite registers its query, initialization and transaction commands.
3. Engine creates an Engine-mediated receiver callback for Chrome messages.
4. Engine starts Interface.GUI last and supplies the GUI host callback, the Chrome receiver and the Engine request-submission callback.
5. The GUI host runs until the WPF window closes.
6. Engine stops services in reverse startup order, unregistering HTTP and persistence commands and releasing Chrome communication.

Interface.GUI owns the WPF presentation and window lifecycle in Modules/Interface/GUI/GUI.psm1. Its current responsibilities include:

- main-window XAML, creation, event binding, grid rendering, counters and environment-specific styling;
- status, manual-entry and edit-application dialog presentation and interaction;
- LinkedIn association confirmation, including the location-coherence warning;
- archived HTML opening and user-facing message boxes;
- import-dialog control lookup, form-value collection, preview rendering, URL-fetch/browse/text-preview/cancel/save event subscriptions, owner assignment, modal display and close lifecycle;
- the WPF DispatcherTimer that pumps Engine-delivered Chrome requests and activates the main window.

SuiviCandidatures.ps1 remains the application host and dependency-wiring boundary. It supplies callbacks for SQLite reads/writes, source-specific evidence lookup, archive-path resolution, Engine requests and user-facing confirmations. Core/ImportWorkflow.psm1 now owns the reusable import use-case orchestration rather than leaving the full workflow inside the GUI event handler.

The import workflow module currently owns:

- source preparation and URL/text/saved-file preview extraction for URL, copy/paste and HTML/TXT imports;
- import completion orchestration in Core: duplicate detection, optional enrichment confirmation, archive persistence, modular analysis, manual association and dialog completion. SQLite, filesystem paths, WPF prompts and GUI callbacks remain supplied by the host as operations;
- Interface.GUI now owns the complete import dialog presenter: control lookup, preview rendering, URL/text/file event wiring, save/cancel buttons, owner-window propagation and modal lifecycle. The host supplies extraction, persistence and save-workflow callbacks without touching WPF controls;
- SingleFile/canonical URL precedence and JAT capture metadata stamping;
- normalized application-record construction and exact/potential duplicate assessment;
- HTML archive creation, move/copy behavior, enrichment preservation, collision checks (including preserving the selected source when an identical archive already exists), archive-root path containment and safe temporary-file deletion;
- strict TEST/PRODUCTION separation for SQLite databases, archive roots and export folders; the shared Downloads capture folder is temporary ingress only;
- centralized France Travail / LinkedIn partner-evidence resolution in Core/ImportWorkflow.psm1, with host callbacks for SQLite and legacy extraction operations;
- LinkedIn partner-destination preflight through Master.Extraction, followed by external-source lookup and analysis-context resolution (the old HTML parser remains only as a compatibility fallback);
- LinkedIn description-content candidate comparison through Master.Association / Association.ExternalSource. The host supplies at most 100 archived HTML candidates (maximum 50 MB total); it does not compare descriptions. The master returns candidate evidence to Core, which still requires explicit user confirmation and preserves both archives;
- modular Engine analysis and validated record merging, while preserving legacy fallback;
- manual LinkedIn and France Travail association workflows, including application creation/enrichment and pending-evidence linking.

The host receives plain import form data from Interface.GUI and supplies the concrete operations that depend on the running application (SQLite, file archive path resolution, extraction helpers and GUI confirmation callbacks). Interface.GUI remains presentation-only: it does not access SQLite, select business modules or call business children directly.

The Chrome request pump checks both the host processing gate and the GUI's modal-dialog depth before dequeuing. A capture is not processed while any modal GUI dialog is active, preventing a second import from appearing over another user interaction. On shutdown, the host first freezes Chrome ingress, then snapshots pending capture paths; temporary-file cleanup preserves files that were still queued.

The named-pipe transport:

- retains the existing per-user pipe-name convention;
- uses current-user-only pipe access;
- accepts JSON-line requests;
- limits a message to 1 MB and the pending queue to 100 requests;
- returns a queued acknowledgement;
- exposes a receiver to the GUI only through Engine.

The current wire contract is deliberately transport-only (request plus acknowledgement). The communication module is the extension boundary for a later correlated response/outbound-message channel; capture and extraction logic will remain outside this service.

The GUI does not dequeue messages while any modal dialog is open. This preserves sequential user validation: queued captures wait until the active modal interaction closes.

## Association safety

Association remains a candidate-generation operation, not an automatic attachment.

- URL/partner-key evidence is evaluated by the association children.
- Description comparison remains a secondary source of evidence.
- The association master sets AutoAssociationAllowed = false.
- Candidates requiring validation are marked for manual confirmation.
- Both source archives remain preserved.

The Engine does not let a child result bypass its master or the kernel's manual-confirmation path.

## Migration status

The schema 2 registry and real master modules are active on the architecture branch. The current LinkedIn and GenericHtml extraction children still request legacy fallback. Consequently, the Engine continues to signal NeedsLegacyFallback for those captures; this is intentional until extraction parity is proven. The legacy extraction path remains authoritative for persistence during that period.

The association master is already exercised against the real ExternalSource and Intervieweb children, including an exact partner-URL match and the manual-validation safeguards.

## Architecture tests

The workflow .github/workflows/powershell-architecture-tests.yml runs:

- registry role, parent, dependency and path validation;
- schema 1 and schema 2 planning;
- module-call contract validation;
- isolated hierarchical execution and dispatcher authorization;
- real extraction/association master integration;
- Engine-managed service startup, message routing and shutdown;
- Windows named-pipe runtime checks for Chrome queueing, non-destructive pending-path snapshots and ingress shutdown;
- WPF construction smoke tests for the main window and all dialog layouts, including import control lookup;
- isolated import preparation, record construction, duplicate assessment and archive handling;
- external-source/LinkedIn analysis-context resolution, modular analysis, record merge and manual association workflows;
- PowerShell parser checks for AnalysisJob.psm1, ImportWorkflow.psm1 and the WPF application host.

The integration tests use temporary project roots and fixture registries. They do not modify application databases or production data.
