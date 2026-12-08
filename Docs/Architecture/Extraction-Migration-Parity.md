# Extraction migration and legacy parity

## Current execution model

The schema 2 extraction pipeline is split into three children under `Master.Extraction`:

1. **LinkedIn capture**: the planner selects `Extraction.LinkedIn`. The specialized LinkedIn child remains isolated from generic employer-page parsing.
2. **Other HTML captures**: the planner selects `Extraction.GenericHtml`, followed by `Extraction.SiteRules`.
3. **Site-specific overrides**: `Extraction.SiteRules` depends on `Extraction.GenericHtml`. It receives the generic result and returns only explicit field overrides and fields to clear. The master applies those changes after generic extraction.

The Engine still sees only master-module results. Child modules are invoked through the master's controlled dispatcher.

## Migration safety

Legacy fallback is intentionally still enabled.

- `Extraction.GenericHtml` returns `NeedsLegacyFallback = true`.
- A matched `Extraction.SiteRules` rule also returns `NeedsLegacyFallback = true`.
- An unmatched site-rules child returns `Skipped` without independently requesting fallback.
- A failed site-rules child leaves the generic result intact and forces legacy fallback.
- `Master.Extraction` merges only explicit site-rule fields; it does not persist extraction output itself.
- The legacy extractor must not be removed until field parity is demonstrated on representative archived captures and the Engine can safely persist without fallback.

LinkedIn-to-employer association remains a separate workflow. External content matches still require manual confirmation; extraction evidence does not authorize automatic attachment.

## Migrated coverage

### LinkedIn child

The child now covers the following legacy behaviors:

- JSON-LD `JobPosting` parsing, including nested `@graph` and schema type URLs.
- JSON-LD title and employer precedence over visible fallback text.
- Multiple JSON-LD locations, string addresses, country objects and legacy French-country formatting.
- Publication-date parsing with an ISO date-prefix fallback.
- LinkedIn header location and relative publication-date handling based on capture time.
- Republished listing detection and clearing of the original publication date.
- Apply evidence only from the actual LinkedIn Apply button, including `/safety/go` destination decoding.
- Rejection of unrelated external links and ambiguous multiple Apply destinations.
- LinkedIn listing ID remains separate from the employer's job reference.

Primary tests:

- `Tests/Architecture/Test-LinkedInExtractionParity.ps1`
- `Tests/Test-LinkedInModule.ps1`
- `Tests/Architecture/Test-RealMasterModules.ps1`

### Generic HTML child

The generic child now covers:

- JSON-LD `JobPosting` data and common metadata fallbacks.
- Open Graph title, site name, description and URL.
- `geo.placename` location and `job:identifier` reference metadata.
- Publication metadata and datePosted fallback.
- Canonical URL resolution.
- Generic Apply link extraction and relative URL resolution, rejecting non-web schemes.
- The legacy mojibake repair table for extracted text.

Primary tests:

- `Tests/Architecture/Test-ExtractionChildren.ps1`
- `Tests/Test-GenericHtmlModule.ps1`
- `Tests/Architecture/Test-GenericHtmlExtractionParity.ps1`

### Site-specific child

Migrated source rules:

| Rule | Migrated behavior |
| --- | --- |
| Gestmax / Département de Saône-et-Loire | Employer, title, reference and location |
| Davidson | Employer and title normalization; clears unconfirmed location; recovers the official URL from SingleFile/canonical metadata when the host does not supply `SourceUrl` |
| REEL / Intervieweb | Resolves the recruiting company as REEL, normalizes title and clears the internal ATS reference |
| Bouygues Telecom / SuccessFactors | Employer, location and publication date |
| France Travail | `data-cy` fields, title/reference fallbacks and relative publication date |
| Indeed | Title parsing and structured company/location panel |
| Michael Page | Avoids treating the publisher as the hiring employer; extracts JN reference |
| Hellowork | Title, company, location, BreadcrumbList job name, publication date and reference |
| Agrial / CSOD | Title, location, reference, posting date and LMDC recruiting entity |
| jenesuispasuncv | Optional public recruitment API enrichment; direct/enveloped JSON, field precedence and ISO date-prefix fallback |
| Welljob | Visible title, location/postcode and explicit reference |
| Cadremploi | Title and location from the page title |
| Apec | Title, city and department from the page title |
| Meteojob | Role, town/postcode and employer from the page title |
| LesJeudis | Title, employer and location from title/Open Graph description |
| Sanofi / employer pages | Shared “Offre d'emploi pour le poste … chez …” title convention |

Primary tests:

- `Tests/Architecture/Test-SiteRulesExtraction.ps1`
- `Tests/Architecture/Test-RealMasterModules.ps1`
- `Tests/Architecture/Test-ImportWorkflow.ps1` (rule context propagation)

## Shared HTML parsing helpers

Shared meta-by-name and regex-based metadata extraction, canonical URL resolution, and the legacy mojibake repair mapping now live in `Core/HtmlParsing.psm1`. The application host retains thin compatibility wrappers so existing extraction paths keep their current call signatures. Dedicated tests cover attribute ordering, entity decoding, canonical URL precedence and scheme validation, and French mojibake repair.

## Source classification and database-configured extraction rules

HTML source classification now lives in Core/SourceRegistry.psm1. It preserves REEL and Agrial exceptions, Open Graph publisher precedence, longest registered-domain matching, the restrictive Saône-et-Loire employment subdomain rule, Indeed detection and fallback URL resolution. The host now calls this module through a thin adapter; the source classification tests cover each branch.

## Database-configured extraction rules

Active `SiteExtractionRules` are now supplied to the extraction pipeline without giving child modules direct database access:

1. The host exposes a read-only `GetSiteExtractionRules` operation backed by `Get-SiteExtractionRulesForUrl`.
2. `Invoke-JatImportAnalysis` adds the returned rules to `AdditionalContext.SiteExtractionRules`.
   Before forwarding, `Core/ImportWorkflow.psm1` validates the source-domain match, supported field name, Regex selector type and pattern syntax; malformed or unrelated records are ignored.
3. `Master.Extraction` forwards the context to `Extraction.SiteRules`.
4. The child validates the host/domain, accepts only Regex rules, limits writes to the supported extraction fields, and fills only fields that are blank in the generic result.
5. Extracted values are sanitized, HTML-decoded and passed through the legacy mojibake repair.

Field-clearing order is explicit: Hellowork clears internal JSON-LD references before database rules so a configured or page-published reference can replace them. Davidson and REEL clear their unconfirmed fields after database rules, preserving the legacy final normalization.

The legacy fallback calls Core/SiteRulesRepository.psm1 for its database lookup and regex matching. The database is read-only during analysis; this migration does not write or modify stored rules.

## Public ATS API enrichment

The `jenesuispasuncv` response is now passed through the same host-context boundary:

1. `GetPublicApiEnrichment` is an optional host operation and runs only when the stored source is `jenesuispasuncv`.
2. The host calls the existing domain/UUID-restricted `Get-JenesuispasuncvApiFields` helper, with a bounded timeout.
3. The normalized response is placed in `AdditionalContext.JenesuispasuncvApiData`.
4. `Extraction.SiteRules` maps the API fields as authoritative values over HTML/JSON-LD guesses.
5. The host helper caches successful responses briefly and caches failures for a shorter period, avoiding a duplicate request when the legacy fallback runs immediately afterward.

The child module does not perform network requests. The adapter now receives its request command from the Engine-managed Communication.Http service. That service permits HTTPS GET requests only to its explicit host allowlist, requires port 443, bounds timeouts to 1–30 seconds and disables automatic redirects. CI exercises the service through an injected executor; the live public API remains optional and is not called by CI.

## Remaining legacy-only work

The following behaviors still require migration or parity evidence:

- Full comparison against archived real-world captures, including malformed HTML and source-specific changes.
- Live verification of the optional `jenesuispasuncv.fr` API against a current archived capture. The adapter is migrated and fixture-tested, but the live endpoint is not exercised by CI.

The generic diagnostic string lists the remaining blockers. Do not interpret the migrated fixture tests as proof that all sources are at parity.

## Next migration sequence

1. Add archived fixtures for each remaining source rule before moving its implementation.
2. Compare child output against the legacy result field-by-field on archived captures, including the optional public API response.
3. Verify the public API against a current `jenesuispasuncv.fr` capture without making CI depend on the live service.
4. Complete archived-capture field-by-field comparisons for representative real sources, including malformed HTML and source-specific changes.
5. Verify the optional public API against a current archived capture without making CI depend on the live service.
6. Keep fallback active until all required fields and safety behaviors are covered by tests.


## France Travail relative publication date

The page-level description parsing and relative-date calculation for France Travail have been moved into `Core/DateFormatting.psm1` as `ConvertFrom-JatFranceTravailRelativeDate`. The host remains responsible for extracting the `description` and `jat-captured-at` metadata from saved HTML, then delegates the calculation. The helper is deterministic when a capture timestamp is supplied and is covered for today, yesterday, minutes, hours, days, weeks, months, years, and unrelated descriptions. It deliberately does not inspect similar-job cards or use the current time when a valid capture timestamp is available.


## Shared data-attribute HTML parsing

The host-level `Get-DataCyText` and `Get-DataTagText` helpers have been moved into `Core/HtmlParsing.psm1` as `Get-JatDataCyText` and `Get-JatDataTagText`. The host keeps compatibility wrappers for the France Travail and Agrial extraction paths. Tests cover quoted/unquoted `data-cy`, quoted `data-tag`, escaped attribute names, nested visible text, HTML entity decoding, whitespace normalization and missing attributes. These helpers do not change the source-specific field interpretation performed by the host extraction rules.
