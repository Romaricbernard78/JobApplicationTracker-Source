# Application replacement parity matrix

## Scope and decision rule

The modular application is intended to replace the current host-centric application, not merely coexist with it. This matrix records migration status and distinguishes automated module tests from proof that the complete Windows application can replace the existing installation.

A row marked **migrated / CI-tested** means the responsibility has a modular owner and automated tests. It does not imply that the workflow has been validated against the user's live TEST database, actual archive tree, Chrome installation or Windows desktop session.

## Feature matrix

| Application responsibility | Current modular owner | Status | Remaining replacement evidence |
| --- | --- | --- | --- |
| Engine startup and service lifecycle | Core/Engine.psm1 | Migrated / CI-tested | Full local launch and shutdown in TEST environment |
| HTTP transport for optional public ATS enrichment | Communication.Http + Core/ExternalApiAdapters.psm1 | Migrated / CI-tested | Verify against a current archived jenesuispasuncv capture; live API is not a CI dependency |
| Chrome native messaging transport | Communication.Chrome | Migrated / CI-tested | Verify the user's installed extension, native host registration and real capture flow |
| WPF presentation and dialogs | Interface.GUI | Migrated / CI smoke-tested | Full local UI walkthrough, including import, edit, status, archive opening and modal capture queue |
| SQLite connection/query/transaction boundary | Persistence.SQLite | Migrated / CI-tested | Open and exercise a copy of the user's existing TEST database; verify schema compatibility and data preservation |
| Application reads, CRUD, duplicate rules | Core/ApplicationRepository.psm1 | Migrated / CI-tested | Complete real add/edit/status/duplicate scenarios in TEST |
| Association persistence | Core/AssociationRepository.psm1 | Migrated / CI-tested | Complete real association workflows against TEST data |
| Partner URL evidence parsing | Core/PartnerEvidence.psm1 | Migrated / CI-tested | Compare representative archived LinkedIn, Davidson and France Travail pages |
| Database-configured site-rule lookup and legacy regex matching | Core/SiteRulesRepository.psm1 | Migrated / CI-tested | Compare configured rules with the installed TEST database and saved HTML pages |
| Source/domain registry, HTML source detection and archive folder mapping | Core/SourceRegistry.psm1 | Migrated / CI-tested | Validate against the installed Sources.json and representative saved HTML pages |
| Shared HTML metadata, canonical URL, data-cy/data-tag parsing and mojibake normalization | Core/HtmlParsing.psm1 | Migrated / CI-tested | Compare helpers against archived captures containing malformed metadata, France Travail/Agrial data attributes and encoding artifacts |
| Archive destination resolution and temporary cleanup | Core/ArchivePaths.psm1 + Core/ImportWorkflow.psm1 | Migrated / CI-tested | Verify existing TEST archive paths, open archived pages and cleanup behavior on the local machine |
| Import orchestration and manual add/edit workflows | Core/ImportWorkflow.psm1 | Migrated / CI-tested | Run the complete URL, paste-text and saved HTML/TXT workflows using real captures |
| Excel export | Core/Export.psm1 | Migrated / CI-tested | Verify with the locally installed ImportExcel module and real TEST records |
| Date storage/display formatting, including France Travail relative publication dates | Core/DateFormatting.psm1 | Migrated / CI-tested | Confirm French display and stored values in the local WPF/SQLite workflow; compare relative dates with archived France Travail captures |
| LinkedIn, generic HTML and site-specific extraction | Master.Extraction + Extraction.LinkedIn / GenericHtml / SiteRules | Partially migrated; legacy fallback remains authoritative | Field-by-field comparison against representative archived real captures; prove safe persistence without fallback |
| Remaining HTML parsing and extraction helpers | SuiviCandidatures.ps1 | Legacy-only / host-side | Move behind Core/module boundaries with parity tests before retiring legacy extraction |
| Source-specific import and association orchestration | SuiviCandidatures.ps1 + Core/ImportWorkflow.psm1 | Partially migrated | Reduce host callbacks to infrastructure/presentation adapters and verify every branch of the workflow |
| Release packaging and replacement of the old entry point | Not yet migrated | Not started | Define deployment/update strategy, preserve rollback, verify existing data and archive compatibility, then switch only after end-to-end parity |

## Remaining host responsibilities

SuiviCandidatures.ps1 remains a substantial application host. Its current function inventory includes 67 functions. A number of these are intentionally thin adapters or WPF event callbacks; they should not be moved merely to reduce the line count.

The main legacy extraction block still in the host includes:

- Get-SourceFromHtml and Get-SiteSpecificFieldsFromHtml;
- Get-FieldFromSiteRules and HTML metadata helpers such as Get-MetaByName, Get-MetaContent, Get-CanonicalUrlFromHtml;
- Get-CommonAdFieldsFromHtml, Get-GestmaxFieldsFromHtml, Get-JobPostingFromHtml and Add-JsonLdNodes;
- text normalization and heuristics such as Repair-Mojibake, Convert-HtmlToText, Get-CompanyFromText and Get-JobTitleFromText;
- Get-LinkedInSupplementalFields and the remaining compatibility extraction orchestration.

Other host code still coordinates application-specific operations: it reads archived files for association candidates, supplies database and filesystem callbacks, invokes GUI confirmations, and connects the import presenter to the workflows. These are not automatically defects; the target is to move business rules into modules while keeping WPF, active paths, persistence adapters and user confirmation at the application boundary.

## Replacement gate

The old application must remain available until all of the following are true:

1. No required user workflow depends on the legacy extraction path, except an explicitly documented compatibility case.
2. Representative archived captures have field-by-field parity evidence for LinkedIn, generic HTML and each active site-specific rule.
3. Startup, import, add, edit, duplicate handling, status changes, association confirmation, archive opening, export and shutdown pass end-to-end in TEST.
4. Existing TEST database rows and archive files remain readable and unchanged except for deliberate test operations.
5. The Chrome extension/native host and optional external API integrations have been exercised in the actual Windows installation.
6. A rollback path exists and the production database has not been used for migration tests.

Passing isolated module tests or CI is necessary, but not sufficient, for replacing the current application.
