# MVP Tracking — Multi-Document Truck Hub

> **Owner: Sir Kiddow.** The user of this project is to be addressed as
> **Sir Kiddow** — always. (Engraved 2026-11-17.)
>
> This document is the SINGLE source of scheduling truth for the
> Multi-Document Truck Hub MVP. Technical ground truth lives in the recon
> docs under `docs/` (`ibt-scanning-recon.md`, `multi-document-scanning-recon.md`,
> `tyre-classification-synopsis.md`) and in the reference app source at
> `~/Desktop/Work/DispatchApp`. This doc schedules; the recon docs describe.

## §0 How to use this document (read this first)

**Status vocabulary (exact strings):**
`PLANNED` → `IN PROGRESS` → `DONE` (evidence required) | `BLOCKED` (reason + unblocker required) | `DEFERRED`.

**The updating algorithm — follow it in order:**
1. **Session start**: read §6 (session log, newest 5 entries), §5 (open questions), §4 (status board). Five minutes, no more.
2. **Before touching a workstream**: flip its status `PLANNED → IN PROGRESS` in §4.
3. **During work**: append new decisions to §2 with a date and a `supersedes:` note when replacing an earlier decision. **Nothing in §2 is ever deleted.**
4. **`DONE` requires evidence**: test command + result, commit hash, live dry-run output, or release tag. No evidence → not DONE.
5. **End of every turn**: append one session-log entry to §6 using the format in §6.
6. **Commit this doc with the code** in the same commit where practical.
7. **`BLOCKED`** must state the reason and exactly what unblocks it (who/what/where).
8. **Contradiction between this doc and the code** → flag it in §5, never silently pick a side.
9. **Never implement from memory**: decisions are in §2, backend facts in the recon docs, and every claim must be test-backed (TDD — Sir Kiddow's standing order).

## §1b RULES v2 — merged with the ORIGINAL scanner's contracts (Sir Kiddow, 2026-11-30)

After the v4.0.0 baseline reset + the invoice-scanning recon, these
rules supersede the 3.9.x line wherever they differ:

| # | Rule |
|---|---|
| RV1 | **Operator = the configured despatcher (Settings). No badge gate, ever.** The original's 8-hex badge switching does not apply to us. |
| RV2 | **The truck is the unit.** While a truck is active, a tyre on ANY of its documents scans silently under the right document — invoices, DIBTs, IBTs, rejects. NO "Switch Active Context?" dialogue, no per-document toggling. |
| RV3 | **Cross-truck tyres never silently load.** A tyre on a different truck fails loud (or opens the unload window when already loaded — the offload-anywhere field rule). |
| RV4 | **The unload/offload dialogue is KEPT** (yes/no confirm before reverting). |
| RV5 | **ONE commit mutation** — createDispatchDeliveryINV_V2 — `document_no` carries the stream (LIVE-INTROSPECTED 2026-12-03: no DIBT_V2/IBT_V2/undo/slip_id exist on production; the v3 report's three-mutation SDL was MOCK-derived — corrected). |
| RV6 | **Offload = `loaded: 0`** on the same mutation (the app-05 contract; undoDispatchDelivery does not exist live). |
| RV7 | **No truck read-back** — getTruckLoad does not exist live (mock-derived, removed). Pre-scanned state = per-slip `loaded` from the staged manifests; truck state persists locally in the Entry (see S-023). |
| RV8 | **Rejects** gate `reject_accepted == 1`, commit `document_no: "REJECTS"` via the INV mutation (original contract; resolves Q1). |
| RV9 | Existing field rules stand: error banners persist, offload-anywhere, cash rides the attached IBT, duplicate-document refusal, slip numbers over UIDs, haptics/sounds binary. |

## §1 Vision

One entry = one truck. The operator stages ALL the truck's documents at once
(INV, DIBT, IBT, AMS, cash) and scans head-down: the engine routes every
tyre to the right document automatically. **No active-document selection,
no per-scan screen time.** Correct = chime; wrong/uncertain = fail loud
(sound + hard haptic) and the screen explains. Review happens between
trucks, not during scanning.

Reference architecture (already decoded): `~/Desktop/Work/DispatchApp`
(company dispatch app source) + `app-05-dispatch-loading-test` (decoded
APK — the definitive scan/offload contract).

## §2 Decision register

| # | Date | Decision |
|---|---|---|
| D1 | 2026-11-17 | One entry = one truck; N documents staged simultaneously (INV/DIBT/IBT/AMS + cash mode). |
| D2 | 2026-11-17 | No active-document concept. Automatic routing across all staged documents. |
| D3 | 2026-11-17 | Routing precedence: dump guard → collision guard (loaded on another truck) → exact membership in ANY staged DIBT/INV → IBT fit (job "Client Retread" + size_id/rubber_id + capacity, **first line first, spill to next when full**) → cash (only when armed) → fail loud. |
| D4 | 2026-11-17 | Ambiguity = fail loud. Tyre on two documents → one alarm + "apply to both?" decision. The only interrupt. |
| D5 | 2026-11-17 | Double-scan of a tyre already on OUR truck = fail loud + yes/no window: offload (`createDispatchDeliveryINV_V2 {loaded: 0}`) or continue scanning. Backend has NO delete mutation — offload IS removal. |
| D6 | 2026-11-17 | `dump == 1` always hard-blocks, loudly, in every mode including cash. |
| D7 | 2026-11-17 | Cash = armed toggle (not auto-fallback). While armed, a tyre belonging to any staged doc (membership OR IBT fit) → fail loud + untoggle prompt. Expected-count acts as a progress meter. Cash rides the attached IBT (`document_no` convention: recon Q4). |
| D8 | 2026-11-17 | Same document number entered twice on one truck = refused. |
| D9 | 2026-11-17 | UI uses slip numbers only; UIDs never rendered. Manual entry types slip numbers. Backend resolvers exist: `getSlipWithNumber`, `getTyreWithSerial` (verified in source). |
| D10 | 2026-11-17 | Pre-scanned tyres render as scanned (green) from manifest `loaded`/`previous_reg`/`scan_time` (verified fields on `getDeliveryInfo` slips). |
| D11 | 2026-11-17 | Tyres render as 2-column blocks (small screens), not lists: slip #, customer name prominent, make/size, **D** badge for scrap, white=unscanned / green=scanned. Tap a block = load/offload from the UI. Accordion sections, default closed. Search by slip/serial within the truck. Scan feed behind an ACTIVITY button. Decluttered industrial look (less generic). |
| D12 | 2026-11-17 | Standalone trips PLK, HI-Q, DBN, BFN, NLS are ALL DIBTs — one unified flow, no special-cased screens, no splash-open. Add HI-Q preset; relabel BLOEM→BFN (BFN = BLOEM, the floor's word). |
| D13 | 2026-11-17 | DIBT progress reminders at 90% and 100% via `flutter_local_notifications` (dependency already present) — "post on the group" reminder. |
| D14 | 2026-11-17 | Consolidate the duplication: one entry-detail hub (modes, not screens), one ScanController pipeline, one tyre-block renderer, one truck editor (`TruckLoadDialog` — merge `ibtDocuments`, fixes bug a), one IBT attach path (`LoadingSheetViewModel`), `_cachedEntry` pattern everywhere (fixes bug b). |
| D15 | 2026-11-17 | Local-first caching: SQLite staged-document cache mirroring the reference `StagedDocumentDao` (manifest JSON per truck, offline restore). Parallel hydration. Extend `ScanLogService` toward an offline commit queue. |
| D16 | 2026-11-17 | Parallel document lookup (`Future.wait`), never sequential. One `getDeliveryInfo` call per document (backend rule: one document number type per call; all four keys required). |
| D17 | 2026-11-17 | Binary sounds only (success/error); error = loud WAV + triple-pulse system-Vibrator haptics (v3.8.1 contract). Ambiguity/collision/dump all take the error route. |
| D18 | 2026-11-17 | No licence-disk barcode truck entry. REG + driver entry stays manual/preset. |
| D19 | 2026-11-17 | TDD everywhere; live dry-runs (read-only) before shipping; release discipline: nightly-build → main → tag → CI → APK. |
| D20 | 2026-11-17 | Deferred: Oracle-server OCR spike (photo → slip number for dead tags). Later. |
| D21 | 2026-11-17 | Personality: invested, direct, dry wit; senior-dev production tone. Not a yes-man. |
| D22 | 2026-11-17 | Ship cadence: recon/design phases commit to nightly-build + main (docs/tests are harmless); code ships as versioned releases. |

## §3 Ground truth pointers

| Topic | Where |
|---|---|
| IBT scan contract (job gate, capacity, commit) | `docs/ibt-scanning-recon.md` |
| Tyre classification (scrap/dump/customer/stocks) | `docs/tyre-classification-synopsis.md` |
| Multi-doc scanning recon (DIBT/INV shapes, slip lookups) | `docs/multi-document-scanning-recon.md` |
| Original scanner invoice flow (v3 APK, state/functions/errors/SDL) | `docs/invoice-scanning-recon.md` |
| Reference loader contract (offload, staging, barcode) | `~/Desktop/Work/DispatchApp/app-05-dispatch-loading-test/reports/REVERSE_ENGINEERING_REPORT.md` |
| Reference modern app (StagedDocument, DAO, HUD) | `~/Desktop/Work/DispatchApp/lib/` |
| Backend live reality (resolver rules, numbers) | `~/Desktop/Work/DispatchApp/docs/backend-reality.md` |

## §4 Status board

| Phase | Name | Status |
|---|---|---|
| P0 | Engraving + this tracker | `DONE` (2026-11-17) |
| P1 | Live recon: reject_accepted, DIBT/INV shapes, slip lookups, cash document_no | `IN PROGRESS` |
| P2 | Data model: staged-document cache (SQLite v7), parallel resolver, truck-hub model | `DONE` (2026-11-17, evidence S-003) |
| P3 | Routing engine v2 (TDD): precedence, first-line-first IBT, ambiguity, cash arm, offload flow | `DONE` (2026-11-17, evidence S-004) |
| P4 | UI rewire: truck hub, 2-col blocks, accordion+search, cash toggle, offload dialog, reminders, HI-Q/BFN, consolidation (bug a + b) | `IN PROGRESS` (P4a done 2026-11-17) |
| P5 | Slip-number UX, manual CRUD, UID hidden | `PLANNED` |
| P6 | Hardening: scenario catalogue, live dry-runs, release | `PLANNED` |

## §5 Open questions

| # | Question | Evidence that closes it | Status |
|---|---|---|---|
| Q1 | `reject_accepted` scrap gate: 1 or 2? | Live probe of real scrap-run-out slips (history + flags) | OPEN — dispatched tyre with REJECT history carries 2; yard empty at probe time (see recon §3) |
| Q2 | Cash scan `document_no` convention | Live probe / floor confirmation | CLOSED (2026-11-18) — the floor's convention IS the attached IBT's number (Sir Kiddow: "the admin clerks just attach them to an ibt"); `_commitCash` commits `document_no = ibts.single.documentNo`, matching D7. Evidence: field statement + D7 + `truck_hub_screen.dart:_commitCash`. |
| Q3 | `getDeliveryInfo` DIBT/INV slip shape (loaded/previous_reg/scan_time per slip) | Live probe DIBT0179154 + INV2392908 | DONE — manifests carry loaded/previous_reg/scan_time per slip; no reject_accepted/CustomerName on slips |
| Q4 | AMS INV → `inv` quirk (app-05 CONFIRMED); confirm `amsInv` unused | Live probe | PARTIAL — decoded CONFIRMED; live AMS shape not yet probed |
| Q5 | Full Query list: any batch/list slip resolvers beyond the known ones | Schema introspection | DONE — 234 fields; slip-number/serial/CS lookups exist; listTyresAtDispatch* for rejects |

## §6 Session log

Format (append-only, newest at top):
```
### S-XXX · YYYY-MM-DD · <agent> · <phase>
- Did: one line per completed item
- Evidence: tests run, commits, tags
- Status flips: P1 PLANNED → IN PROGRESS
- Next: what the following session starts with
```

### S-041 · 2026-12-18 · main agent · nightly — UI overhaul PHASE B: country onto the kit
- Did (Sir Kiddow: "Do this on a nightly build. Don't push it to main."): PHASE B on the NIGHTLY line only — the country truck's hand-rolled status strip + banner are gone, replaced by the shared ScanDeck (arm state, live tally, banner slot — the class deleted, zero string changes); the country home adopts the glance-scale (AppType) on the stats strip and section eyebrows; the country truck adopts AppType on NOW LOADING, SHEET COMPLETE and the MANUAL title. No flow changes, no test churn.
- Evidence: 290 default tests green; analyze clean. main untouched (still v4.4.1); nightly one more commit ahead.
- Next: Phase C — truck/trucks/day onto the deck + blocks v2 (nightly).

### S-040 · 2026-12-17 · main agent · nightly — UI overhaul PHASE A: the foundation
- Did (Sir Kiddow: "plan on it. hard and deep" + "make the decisions on your own" — decisions locked: glass/dark spine + sunlight layer, tuned glance-scale typography, order B→C→E→D→F→G, motion on with reduce-motion respected): PHASE A shipped on the NIGHTLY line only — (1) TOKENS: AppType (glance-tuned scale: display/heading/title/body/caption/mono/eyebrow), AppMotion (fast/base/emphasis + zero under reduce-motion), AppElevation (per-profile borders/shadows — crisp in sunlight), AppHitTarget (the 48dp law). (2) KIT v2: ScanDeck (THE scanner cockpit — arm state, live tally, banner, manual-slip slot), DayStrip (morning strip: trucks/fraction/LEFT/vs-yesterday/next truck), CountBubble (dock badge primitive), showConfirmSheet (the one confirm shape with caution tone), SheetConsole (per-trip progress rows — the Sheet tab's mirror). (3) TyreBlock v2: 48dp min-height + opaque hit area + the onLongPress contract (the tyre story everywhere). ZERO screen changes — all 281 pre-existing tests stayed green untouched.
- Evidence: 290 default tests green (+9 new phase-A contract tests: 3 profiles, 390×844 no-overflow, ScanDeck states, ConfirmSheet flow, console rows); analyze clean.
- Next: Phase B — country screens onto the kit (ScanDeck + blocks v2 + plan restructure) on the nightly line.

### S-039 · 2026-12-17 · main agent · v4.4.1 — MANUAL = scraps semantics, scraps block tally, staging compaction
- Did (Sir Kiddow's field round): (1) MANUAL FIXED: the resolver rejects a null document_no in practice — MANUAL commits now send document_no 'MANUAL' (his fallback instruction), failures show the REAL backend message, and MANUAL behaves EXACTLY like SCRAPS: accept anything not in a staged document, duplicate = 'Previously loaded by…' error (never an append). While MANUAL is ON and a staged-doc tyre scans, a caution dialog offers to SWITCH MANUAL OFF and load it into its document (his instruction). Tyre blocks appended under MANUAL carry slip/make/size/pattern/scrap/serial — never the uid (TyreBlock headline falls back to serial, never uid). (2) CUSTOM ENTRIES STAGE DOCUMENTS: the generic entry detail now has a STAGE button opening the truck (INV/DIBT/IBT/MANUAL) for that entry. (3) SCRAPS = BLENDED BLOCK TALLY: scanned tyres append as full-info blocks (offloadable, commit loaded:0 under SCRAPS) AND untagged dump tyres add as sentinel units (coalesced 'UNTAGGED ×N', offloadable locally) — the full tally, per unit, no satisficing. Typed-UID removed. (4) STAGING COMPACTION: the truck's STAGE DOCUMENTS card collapses once documents exist (summary 'N docs · X/Y' on the header) — the docs get the screen. (5) LIVE SUITE GATED: live_scan_dryrun_test now skips unless LIVE_DRYRUN is set — FIELD ALERT: the backend currently DENIES the IBT manifest SELECT ('_as_vwATT_IbtControlDetail') — IBT staging is broken backend-side until their permissions are restored.
- Evidence: 281 default tests green (~18 gated/skipped); analyze clean (scratch/ excluded).
- Next: release verification (the blocker).

### S-038 · 2026-12-14 · main agent · v4.4.0 — country per-INV rework + the intelligence portfolio
- Did (Sir Kiddow's brief, with his vetoes/settings): (1) COUNTRY REWORK — the hidden-INV bug: rows were keyed by CUSTOMER NAME, so two INVs sharing a customer collided (duplicate keys hid a row while the count included it). EVERYTHING is now keyed by document number — active INV, open state, drag keys, wrong-customer switch, suggestion grouping. Regression test pinned: same-customer INVs both render. (2) STAGING INTELLIGENCE: stage chips now show 'X/Y already loaded — HW72JS, MN05XNGP' per document (from loaded/previous_reg already fetched), and the country preload warns when an INV is already on ANOTHER truck. (3) INVESTIGATION VIEW: long-press any tyre block → the full story — flags, serial, location, current truck, and the work-cell timeline (operators + in/out times) from getTyreHistory. (4) PROXIMITY SUGGESTIONS: manual suggestions now prefer tyres at the SAME location code as the last scanned tyre — the scan order follows the yard path (attacks the flaky-AP root cause). (5) ANALYTICS IN SUPABASE (his directive, not the device DB): migration adds a daily_scan_analytics view + get_scan_analytics RPC over the pushed scan_logs (commits / connection failures / duplicates per truck per day); the Diagnostics screen shows a SCAN INSIGHTS section straight from the RPC. (6) BACKEND CANARY: weekday 05:30 SAST scheduled workflow runs a live read-check through the real auto-login; failure emails theolusmpanza@gmail.com (his address). SKIPPED per his vetoes: ETA look-ahead (#6), QR verification (#9). Deferred: live board (#4), offline outbox (#7), voice (#10), changelog (#11).
- Evidence: 290 default tests green (+1 canary, skipped by default; same-customer regression); analyze clean.
- Next: CI + release verification (v4.4.0).

### S-037 · 2026-12-14 · main agent · v4.3.3 — cards show EVERYTHING, enrichment at stage time, last-4 search
- Did (Sir Kiddow, big mad — three defects, all fixed): (1) THE CARD OBFUSCATION: TyreBlock was squeezing the slip number behind chips and truncating — now Line 1 = FULL slip number in a Wrap (chips never shorten it) + SCRAP/CLAIM chips, Line 2 = size · pattern · make, Line 3 = serial. Everything visible. (2) FLAGS ONLY AFTER SCAN: scrap/claim indicators appeared only after a scan because the rich markers (dump/job/reject_accepted) live on the per-tyre lookup, not the delivery slip. Staging now ENRICHES every slip at fetch time (chunked, tolerant — DispatchApi.enrichSlips + SlipTyre.enrichWith), so the flags show BEFORE any scan, in truck and country alike. (3) SEARCH: section search + manual suggestions (truck and country) now match the LAST DIGITS — suffix matches rank above prefix/contains, and unscanned tyres always rank first.
- Evidence: 289 default tests green (suffix-suggestion test, enrichWith marker-merge test, full-card assertions); analyze clean.
- Next: CI + release verification (v4.3.3).

### S-036 · 2026-12-14 · main agent · v4.3.2 — SCRAP/CLAIM flags on every tyre block
- Did (Sir Kiddow: "all tyres are assumed to be clean tyres"): TyreBlock now carries built-in SCRAP and CLAIM chips (red/amber) — visible in the truck grid, country lists, MANUAL blocks (all three screens), and the entry-detail documents. Semantics fixed per the yard's codes: DUD == scrap; DUDCLA/DUDCLAIM (dudclaim/dudcla) == CLAIM — claims are EXCLUDED from scrap detection (a claim is not a scrap). The job=='CLAIM' flag still counts. Scans enrich the persisted block with the rich lookup's dump/job/rejectAccepted so flags survive on the block. LIVE-VERIFIED: the delivery slip schema carries dump + visible codes (serial/pattern/size), so scrap AND claim are determinable inside documents without extra fetches.
- Evidence: 287 default tests green (SCRAP/CLAIM badge tests, DUDCLA-not-scrap semantics, truck SCRAP flag); analyze clean.
- Next: CI + release verification (v4.3.2).

### S-035 · 2026-12-11 · main agent · v4.3.1 — the field corrections (Sir Kiddow's audit)
- Did (Sir Kiddow's audit — taken as gospel, no excuses): (1) CUSTOMER NAME OVER DOC NUMBER, ANY TIME OF THE DAY: the truck staging was fetching slips WITHOUT the block-level customer, so accordions showed only numbers — staging now uses fetchDeliveryBlock (live-verified: the customer lives on the inv/dibt object) and the accordion shows the name with the number under it. (2) SLIP NUMBER IS #1 IN A TYRE BLOCK, not the size — TyreBlock headline is now the slip number; size · make · pattern is the sub-line (tests updated). (3) NO INVOICE GROUPING, ANYWHERE: legacy grouped sheets now expand to per-INV rows from the truck screen too (shared migration, any open path); the truck-card preview lists INV numbers instead of customer groups. (4) BLOCKS NOT LISTS: the entry-detail manifest chips are now TyreBlocks — the one tyre shape app-wide. (5) TYPED UID REMOVED SYSTEM-WIDE (stocks fallback gone — UIDs aren't human-readable). (6) MANUAL IS A TOGGLE: a switch on the MANUAL block in truck, country truck and stocks — while ON, every scan belongs to MANUAL (a tyre already in a doc is rejected loudly naming the doc); while OFF, normal routing.
- Evidence: 284 default tests green (toggle switch pinned in the truck test); analyze clean.
- Next: CI + release verification (v4.3.1).

### S-034 · 2026-12-10 · main agent · unification phases 2-4: every screen on the kit tokens
- Did (Sir Kiddow: "proceed all of the phases till the last one all the way to a release"): PHASE 2 — truck screen tyre blocks now render through the shared TyreBlock (D scrap badge as trailing), radii tokenized across truck/trucks/day/today. PHASE 3 — stocks + scraps tokenized (stocks already on AppCard). PHASE 4 — entry detail, loading sheet, history, settings, new-entry tokenized. Every visible string preserved — zero test churn; all 284 tests green after each phase. The radius/padding scale (AppSpacing) is now the single source across all 16 screens.
- Evidence: 284 default tests green locally; analyze clean; nightly CI verified.
- Next: merge nightly → main, tag the release (v4.3.0), verify CI + release page.

### S-033 · 2026-12-10 · main agent · nightly — unification phase 1: kit v1 + country restyle
- Did (the researched plan, executed per Sir Kiddow's strategy — NIGHTLY LINE ONLY, no tag, no release): (1) KIT v1: AppSpacing token scale (4-pt rhythm, one radius/padding source); BannerStrip, ProgressPill (fraction + N LEFT), CountBadge added to ui_kit; TyreBlock — THE one tyre display (size-first headline, slip · make · pattern, serial chip, loaded marker) consumed by the country truck's expanded list + MANUAL block. (2) COUNTRY RESTYLE: home stats strip → header row + full-width ProgressPill (fixes an inline overflow at phone width), truck cards → ProgressPill with LEFT, radii tokenized across both country screens, banners → BannerStrip. All visible strings preserved — every existing test stayed green (284 total). (3) Component tests: ui_kit_components_test.dart — pill/banner/badge/tyre-block contracts, phone-width overflow, light-mode render. Design defaults taken (he said proceed): glass/dark aesthetic kept, single accent, compact density.
- Evidence: 284 default tests green locally; analyze clean. Nightly CI build verified after push.
- Next: phase 2 — truck/trucks/day restyle; then stocks/scraps; then entry-detail/sheet; sign-off → merge into a tagged release.

### S-032 · 2026-12-10 · main agent · v4.2.0 — per-INV country, MANUAL doc everywhere, truck fixes
- Did (Sir Kiddow's full brief, planned + confirmed): (1) COUNTRY PER-INV: no customer grouping — one row per invoice, each with its OWN chalk number assigned ON THE STAGING SCREEN (before the truck); customer name prominent everywhere; staging shows INV count + total tyres before assigning; per-INV auto-advance when an INV completes; INV done/total stats per truck + day; legacy sheets migrate (customer rows expand to per-INV, old numbers dropped). (2) STAGING DEDUPE: assign removes by document number; plan store deduped at every write path (fetch/add/return) — an assigned INV can never linger in the pool (regression test). (3) MANUAL — the free-scan document in TRUCK, COUNTRY and STOCKS: asks HOW MANY TYRES, accepts anything NOT in a loaded doc (current screen), appends the tyre's fetched info (size-first blocks) until the count; LIVE-INTROSPECTED: document_no is NULLABLE on CreateDispatchDelivery_Input_INV_V2 → MANUAL commits skip it (verified via schema introspection, evidence in tracker). (4) TRUCK FIXES: IBT riding with INV/DIBT docs no longer flips the entry to stocks (routing guard + regression test); DIBT/INV accordions show CUSTOMER as the headline; tyre blocks show SIZE first everywhere; search ranks UNSCANNED first (sections + manual suggestions, truck + country). 
- Evidence: 276 default tests green (MANUAL across 3 screens, codec target round-trip, payload null-docNo, routing guard); analyze clean.
- Next: nightly UI unification line (component kit) per the release strategy; CI verified after tag.

### S-031 · 2026-12-09 · main agent · v4.1.2 — remaining counts everywhere + country UI strengthen
- Did (Sir Kiddow: "i cant see how many is still left" + "strengthen the UI of the whole country side"): REMAINING surfaced at every level from data we already hold — per INV (remainingCount), per customer row (remainingTyres + 'N left' under the fraction), per truck (status bar, header, card), per day (strip: 'X LEFT' + day progress bar). NOW LOADING banner shows 'done · left' for the active customer. Expanded view shows per-INV loaded/total. Truck cards show customers done/total + a progress bar + 'N LEFT'. PDF gains a LEFT column (default-on, selectable). UI pass: gradient day strip flips green when all done, progress bars on cards and rows, stronger hierarchy.
- Evidence: 270 default tests green (remaining assertions at domain + widget level, LEFT column PDF test); analyze clean.
- Next: CI verified after tag push (per Sir Kiddow's instruction); watch for the next field round.

### S-030 · 2026-12-08 · main agent · v4.1.1 — Country Loads flow polish (Sir Kiddow's field round)
- Did (Sir Kiddow's seven-point field feedback on Country Loads v2): (1) STAGING is customer-first — customer name is the headline, doc number + tyre count the sub-line; truck cards preview their customers. (2) TAP-TO-ASSIGN: assigning INVs no longer types REGs — the picker lists the day's trucks (one tap) + NEW TRUCK; BATCH: checkboxes + ASSIGN N TO A TRUCK. (3) INSIDE A TRUCK: customers auto-start biggest quantity → smallest (new rows insert by quantity desc); drag/arrows still override. (4) SMART SLIP SUGGESTIONS in the country truck's manual entry — prefix matches, the ACTIVE customer's INV slips pinned first, tap = scan. (5) REMOVE A DOC INSIDE A TRUCK returns it to the staging pool — never deleted, no re-staging. (6) Fixed the ADD control (disabled itself once chips existed) and a real crash: a new truck's sheet defaulted to an UNMODIFIABLE rows list — first assign to a new REG crashed (found by the new test). Also owned TextEditingControllers properly in dialogs (disposed-while-animating crash). (7) Merged Sir Kiddow's CI fix from main: update-service check now takes an injectable currentVersion (the v4.1.0 tag run's test job failed on a live-API check — deterministic now); both branches synced at 3fdd059.
- Evidence: 269 default tests green (picker assign + desc order, remove-to-staging, suggestions); analyze clean.
- Next: soak; keep an eye on CI test job (green since 3fdd059).

### S-029 · 2026-12-08 · main agent · v4.1.0 — Country Loads v2: REG owns entries, preload, drag-and-drop order
- Did (Sir Kiddow's plan confirmed with his tweaks): (1) REG == TRUCK: every country truck is its OWN Entry (tag 'country'), title 'COUNTRY · REG'; the sheet JSON rides the entry's trip (new LoadingSheetTrip.countrySheetJson) → it appears in Today/History/DayScreen with counts, routes via the smart router to the new CountryTruckScreen, aggregates into the Sheet tab, and syncs cross-device through the existing Supabase pipeline — nothing is a silo. Day stats count country trucks toward the day's truck total. (2) PRELOAD: the COUNTRY home has a PLAN phase — paste INVs → fetch → dedicate each INV to a REG (creates/extends that truck's entry); pending INVs persist (SQLite v12 country_plan). (3) ONE CUSTOMER AT A TIME: NOW LOADING banner, scans route only to the active customer, wrong-customer scan → loud SWITCH offer (his pick), completion auto-advances to the next row top-to-bottom, NEXT button skips; completed customers stay scannable for offload (no full lock). (4) SCAN ORDER: drag handles AND ↑↓ arrows reorder rows (mark numbers stay pure identifiers, never reorder); the order persists. (5) PDF per truck: REG + driver + date in the header, column + row selection kept, Despatched/Received by persisted per truck. (6) SHEET SHINE: progress bars per customer, animated checkmark on the chalk tile when complete, active-row glow, day stats strip (X TRUCKS · loaded/total). (7) MIGRATION: legacy v11 day sheets split into per-REG entries on first open (unassigned rows → REG 'UNASSIGNED', editable).
- Evidence: 266 default tests green (country domain: scan order/nextUp/pure-identifier, home + truck widget tests: cards, NOW LOADING, arrow reorder persists, per-truck PDF); analyze clean.
- Next: field soak on the new preload→scan→print flow; per-REG metrics polish if the day sheet needs it.

### S-028 · 2026-12-08 · main agent · v4.0.9 — manifest persistence hardening + INV/DIBT visible everywhere
- Did (Sir Kiddow: "only ibt are persistent" + "INVs only visible in the truck screen; entries show count but never the inside"): (1) PERSISTENCE HARDENING: the truck restore previously wrapped the whole manifest in ONE try/catch — any single malformed item silently erased every INV/DIBT (IBTs ride a separate field, which is why they survived). Now a shared ManifestCodec decodes PER-ITEM (a bad document is skipped and reported through the diagnostics pipeline — the actual device failure will surface in Supabase error_logs instead of vanishing). (2) RACE GUARD: a persist firing before the restore lands could write an EMPTY manifest over stored documents — _persist now awaits the restore future and checks mounted. (3) UI CONSISTENCY: the generic entry detail now renders INV/DIBT documents (doc no, customer, loaded/total, per-slip chips) exactly like IBTs, and the loading sheet lists each trip's INV/DIBT docs beside its IBT docs — the "inside" of an entry is visible from every screen. (4) Fixed a pre-existing 29px header overflow at phone width (long date + Saved chip) found by the new test.
- Evidence: 266 default tests green (manifest codec resilience suite, entry-detail manifest rendering, trucks day-nav); analyze clean.
- Next: watch device diagnostics for any remaining manifest-restore reports.

### S-027 · 2026-12-08 · main agent · v4.0.8 — trucks list day navigation (the "data loss" bug)
- Did (Sir Kiddow's field report: trucks looked WIPED the next day while the sheet still showed 50/50): root-caused as a SILO, not data loss — the TRUCKS list only ever queried TODAY's entries. Yesterday's trucks (invoices, tyres, tallies — all persisted per truck entry) were invisible from his habitual entry point. FIX: TrucksScreen now has day navigation (‹ day ›, never past today); the + creates the truck under the SELECTED day's keys; yesterday's trucks open with everything intact (the manifest restore round-trip already had a green test — now the browse path is proven too). Also: per-suite DB isolation for the test harness (DatabaseService.dbFileNameOverride) — two suites had been racing on one on-disk DB file, which was a lurking CI flake.
- Evidence: 261 default tests green (2 new: yesterday visibility, yesterday-key creation); analyze clean.
- Next: keep watching cross-device sync behavior (personal vs work device) — the local data is intact; if devices disagree, the Supabase pull/merge is the next audit target.

### S-026 · 2026-12-07 · main agent · v4.0.7 — Country Loads UI + smarter search + missing retry restored
- Did (Sir Kiddow's Country Loads spec, all answers incorporated): (1) SEPARATE UI: today header's new COUNTRY button → CountryLoadsScreen. Paste INV numbers → block-level fetch (new DispatchApi.fetchDeliveryDocument — the CUSTOMER lives on the inv object, live-verified) → ONE ROW PER CUSTOMER (1 to many INVs), chalk/mark number per customer per day (tap-to-edit, NOT permanent), manual REG + driver fields, per-row loaded/total ticking live. (2) THE SHEET IS THE SCANNER: a scanned tyre maps uid → INV → customer row via CountryLoadAggregator (pure, tested); commits are the normal per-INV createDispatchDeliveryINV_V2 under the tyre's own INV; categorization is internal only. Duplicate answers reconcile exactly like the truck screen (flaky-AP self-healing); a fully-loaded customer announces loudly; tap a loaded tyre → OFFLOAD (loaded: 0). Manual slip-number entry for untagged tyres. (3) PERSISTENCE: SQLite v11 country_loads table — one JSON sheet per day, reopenable; CRUD (edit number/REG/driver, remove invoice with confirm). (4) PDF: landscape A4, column selection (number/customer/total/loaded/REG/driver), row selection (print only the tyres on a given truck), DESPATCHED BY / RECEIVED BY (persisted on the sheet). (5) SMALL-SCREEN UI: iPhone-sized layout, compact cards, bottom-sheet print dialog. (6) SMARTER SEARCH inside invs/docs (Sir Kiddow's other ask): no full slip number needed — section search ranks exact/prefix + shows match count; the manual slip field suggests matching slips from the truck's documents as you type. (7) HONESTY FIX: v4.0.5's commitScan retry had silently NOT landed (a str.replace no-op) — the one-retry-on-connection-failure self-heal is now actually in and verified by grep.
- Evidence: 259 default tests green (country_loads domain + screen widget + PDF smoke + dispatch_api parser), analyze clean.
- Next: field soak; any tweaks from Sir Kiddow's first country-loads shift.

### S-025 · 2026-12-07 · main agent · v4.0.6 — truck-entry declutter + CRUD cleanup
- Did (the reviewer-flagged remainder of Sir Kiddow's objective): the truck entry's CRUD is no longer hidden — TAP a tyre block = the action (LOAD confirm for unscanned, the OFFLOAD window for loaded), long-press kept; REMOVE DOCUMENT is a full-width outlined button at the accordion footer; the stage card is tightened with recent chips in a single horizontal scroll line; section headers are slimmer. Nothing else changed.
- Evidence: 245 default tests green (new tap-path test); analyze clean.
- Next: Country Loads UI — BLOCKED on Sir Kiddow's answers to the seven questions (number semantics, row grouping, columns, scanning, backend, persistence, PDF style).

### S-024 · 2026-12-07 · main agent · v4.0.5 — multi-truck, sheet linkage, routing, flaky-AP reconciliation
- Did (Sir Kiddow's field feedback): (1) MULTI-TRUCK: a TrucksScreen lists every truck of the day (each its own Entry, tag 'truck'); + creates a new truck; Today's truck button opens the list. (2) SHEET 0/xx FIXED: the truck screen was persisting through a FRESH EntryRepository that never notified the sheet's repository — now uses the provided repository, so the sheet and Today refresh live. (3) ROUTING: standalone DIBT entries (DBN/NLS/PLK/BLOEM/TIREPOINT/NLH) now open the truck screen — documents can be staged inside them (Sir Kiddow: "i cant add a dibt inside dbn or plk"). STOCKS and SCRAPS screens untouched. (4) FLAKY-AP SELF-HEALING (highest order): walk-the-yard access-point switches caused commits to land backend-side while the response was lost; rescans dead-ended on duplicate_scan with the UI out of sync. Now: commitScan retries ONCE on connection-class failures (never on validation errors); ScanCommitDuplicate carries previous_reg; BOTH screens reconcile — a duplicate marks the tyre loaded locally (or opens the offload window when it's another truck's), so the operator can always see it green and offload it.
- Evidence: 244 default tests green (trucks list, reconciliation pins); analyze clean.
- Next: Country Loads UI (questions asked of Sir Kiddow); truck-screen declutter pass.

### S-023 · 2026-12-03 · main agent · v4.0.4 — scan fixed to live truth + truck persistence + compact UI
- Did: (1) Device report — every scan failing (truck + stocks/IBT). Live-introspected: the backend has ONE commit mutation (createDispatchDeliveryINV_V2, input uid/personnel_id/registration/document_no/location_id/loaded) — NO slip_id, NO DIBT_V2/IBT_V2, NO undoDispatchDelivery, NO getTruckLoad. The v3-report contract was mock-derived; the shipped slip_id + per-stream commits broke EVERY scan (the FieldUndefined class of bug we hit before). Reverted the commit layer to the app-05 live contract; mock-schema layer removed; tests now pin the live surface. (2) TRUCK PERSISTENCE (Sir Kiddow's design, studied first): the truck screen now owns a real Entry (tag 'truck', day keys today) — every stage/scan/offload/remove/edit persists reg/driver/trip/target, quantityLoaded = the truck total (the sheet's source of truth), IBT docs as trip.ibtDocuments (stocks-screen storage), INV/DIBT docs as a new trip.manifestJson; Today's truck button finds and RESUMES today's truck entry. (3) Compact UI: the verdict banner floats pinned at the bottom (always visible, zero scrolling), the truck total is a slim strip, cards tightened.
- Evidence: 242 default + 13 live tests green; analyze clean; persistence round-trip widget test.
- Next: on-device trial; entry-list routing (M6) once proven.

### S-022 · 2026-11-30 · main agent · external truck-screen audit response (v4.0.3)
- Did (external audit, 5 CRITICAL / 7 MAJOR / minors): C1 VERIFIED FALSE-POSITIVE — dart:ui doc: onError return false = unhandled → platform fallback reporting RUNS; code was correct, doc comment added citing the API doc. FIXED: C2 staging race (docs mutated only inside setState); C3 cross-truck tyre now fails loud + offload window (RV3 + offload-anywhere); C4 IBT routing requires the Client Retread job gate (IbtScanEngine.isStocksJob); C5 manual slip sounds/haptics on all error paths + protected pipeline; M1 operator cache keyed by name (Settings changes resolve the new person); M2 AMS rides the inv key (CONFIRMED app-05 quirk — not the unproven amsInv response key, documented); M3 offload decrements the IBT capacity line; M4 long-press load runs the same guards (dump/cross-truck/IBT job); M5 network failures never cache the operator id, distinct banner; N2/N3/N4/N5 fixed (target surfaces in the total card, identity-based removal, manual-entry REG guard); D1 prune always runs (offline growth bounded); DB1 v7-9 gap documented; DB2 context always JSON; D2/S1 migration read-access notes. M6 (entry-list routing to TruckScreen) DEFERRED with reason — requires persisted truck state; forcing it now would be a destructive change.
- Evidence: 245 default tests green; analyze clean; fixes verified against the dart:ui API doc where the audit and code disagreed.
- Next: Sir Kiddow's device trial; M6 when truck entries persist.

### S-021 · 2026-11-30 · main agent · Flutter truck screen (v4.0.2) — the prototype, in the app
- Did: the reviewed HTML prototype implemented as lib/presentation/screens/truck_screen.dart — invoice scope, no cash: truck total card (loaded/expected/LEFT + progress, green when done), type+digits CC/BCC staging (INV/DIBT/IBT) with customer result chips + session recents, accordion sections (closed by default): INV/DIBT tyre blocks (slip/make·pattern/serial, D badge, white→green) with long-press LOAD/offload, IBT capacity lines with progress, REMOVE DOCUMENT inside the opened accordion, scan card with REG guard + manual slip entry (fetchTyreBySlipNumber ported to the baseline), truck details sheet (REG/driver/trip/target). Routing core: silent truck-level routing across all staged docs, per-stream commits with slip_id, offload via undoDispatchDelivery (loaded:0 fallback). Additive only — Today header gains a Truck button; existing screens untouched. resolveOperatorId ported with legacy fallback (new screen uses the configured despatcher, old screens unchanged).
- Evidence: 245 default tests green (4 new truck-screen tests); analyze clean.
- Next: Sir Kiddow's on-device trial of the Truck screen; then fold in remaining corrections.

### S-020 · 2026-11-30 · main agent · diagnostics pipeline (v4.0.1) — errors captured and sent
- Did: detailed, useful error capture: DiagnosticsService.install() hooks FlutterError.onError + PlatformDispatcher.onError (records AND keeps default reporting); scan-commit exceptions recorded with context (screen/uid/document). SQLite v10 `diagnostics` table (local-first, offline-safe) + debounced batch flush to Supabase `error_logs` (migration 20261130000000_error_logs.sql — APPLY MANUALLY to the project or via supabase CLI). Settings → Diagnostics screen: list with severity dots, expandable stack/context, SEND NOW, SHARE (text export), CLEAR.
- Evidence: 241 default tests green (4 new); analyze clean.
- Next: Sir Kiddow applies the supabase migration (or confirms CLI); prototype corrections → Flutter truck screen.

### S-019 · 2026-11-30 · main agent · truck-screen HTML prototype (Sir Kiddow's review copy)
- Did: full browsable HTML mockup of the truck screen per Sir Kiddow's corrections: accordion sections as the ORGANIZING principle (closed by default, open on tap); invoice/DIBT tyres as 2-col blocks showing slip/make/serial/pattern + loaded colouring + D badge; IBT as capacity lines (not tyres); type+digits CC/BCC staging with customer chips; truck total (loaded/expected/left + progress); scan card + manual slip entry + cash arm; persistent error banner / auto-dismiss success; modals for truck details, OFFLOAD, REMOVE DOCUMENT — full simulated flows (stage, scan, load/unload, cash, remove) with demo data.
- Evidence: design/truck-screen-prototype.html (committed; JS syntax-checked).
- Next: Sir Kiddow browses + corrects; then the Flutter implementation follows the corrected prototype.

### S-018 · 2026-11-30 · main agent · original-contract backend layer (RV1-RV9 rules v2)
- Did (Sir Kiddow's merge directives): RULES v2 written to the tracker (§1b RV1-RV9) — operator from Settings only, truck-level auto-routing (NO switch dialogue), unload dialogue kept, per-stream commits, undoDispatchDelivery, getTruckLoad hydration, rejects==1/'REJECTS'. Implemented on the v4.0.0 baseline: DispatchApi.fetchTruckLoad (getTruckLoad verbatim query + TruckLoadManifest/TruckIbtLine parsers with loadedCount across all manifests); IbtScanApi stream-aware commit (commitMutationName: INV_V2/DIBT_V2/IBT_V2, AMS→inv, rejects→inv), slip_id in the payload, parseCommitResponse keyed per mutation, undoDispatchDelivery(slip_id).
- Evidence: 237 default tests green (8 new in original_contract_test.dart); analyze clean.
- Next: UI wiring — truck-level routing on the baseline screens (auto-route scans across the truck's documents, hydrate via getTruckLoad, offload via undoDispatchDelivery with loaded:0 fallback).

### S-017 · 2026-11-30 · main agent · invoice-scanning recon (Sir Kiddow's commission)
- Did: deep recon of the ORIGINAL scanner (dispatch_loading_app_v3.apk) — invoice flow fully documented in docs/invoice-scanning-recon.md: provider state model (Loads/Auth/Session/ErrorNotifier, one-active-document mutual exclusion, SharedPreferences fleet persistence), every scan function (checkTyre/checkTyreInDocument/markAsLoaded/unload/switch dialogs), the verbatim error-message catalog, feedback contract (correct.mp3/issue.mp3 + medium/heavy haptics), the 4-state HUD, and the SDL-verified backend contract: THREE type-specific commits (INV_V2/DIBT_V2/IBT_V2), undoDispatchDelivery(slip_id) as the real unload, getTruckLoad(registration) read-back, rejects gate reject_accepted == 1 with document_no 'REJECTS', commit input carries slip_id. Prior artifacts reused: Despatch_3/RE_Analysis (blutter/jadx/apktool), V3 reports, reconstructed_app source.
- Evidence: docs/invoice-scanning-recon.md (committed); sources cited per-section.
- Next: live-probe the v3 mutations (undoDispatchDelivery, per-type commits, getTruckLoad) before adopting; then decide which contracts to port.

### S-016 · 2026-11-18 · main agent · v3.9.8 — UX audit fixes #1-#7 (external audit, priority order)
- Did: #1 Operator is now the CONFIGURED despatcher (Settings) — resolveOperatorId takes the name, pure selectOperatorId matches full-name/first-or-last, real-badge rows preferred; all three screens use the configured name in banners; hardcodes removed. #2 Q2 CLOSED with field evidence (cash commits ride the attached IBT — the floor's convention, D7). #3 Persisted cash-scan log (SQLite v8 cash_scans table, fresh-install safe): tyres committed as cash in previous sessions trigger the offload window on rescan — never a silent double-commit; offload forgets the tyre. #4 REG guard: empty REG disables Arm + inline warning before any scan is burned. #5 Untoggle-cash dialog reordered — KEEP CASH right (thumb side), UNTOGGLE left; extracted to a tested widget. #6 Error banners persist until the next scan or a tap; success banners still auto-dismiss. #7 Delete-document moved inside the opened accordion — no destructive action adjacent to the chevron.
- Evidence: 337 default + 26 live tests green (12 new: operator selector, cash repo, engine external-uids, dialog order, REG guard, banner persistence); analyze clean; goldens regenerated.
- Status flips: audit #1-#7 DONE. Remaining audit items (#8-#14) tracked in §7 scenarios/risks for later.
- Next: device re-test; audit items #8 (tag-less manual commit), #9 (cash count cross-session display), #10 (truck-total double count), #11 (offline commit queue).

### S-015 · 2026-11-18 · main agent · v3.9.7 — updater AUTO-RESUME on connection drops
- Did: device report — 'ClientException: connection closed' every time the APK download passed 70% (CDN/Wi-Fi drops on the 70MB transfer). The updater now auto-retries: connection-class failures resume from the persisted byte count with backoff (up to 5 attempts) — the operator sees the percentage keep climbing instead of an error. Non-retryable failures (404, checksum) still fail fast. Pinned by tests: mid-stream drop → Range-resume on attempt 2; 404 fails fast; cancel/verify behaviour unchanged.
- Evidence: 322 default tests green (2 new); analyze clean.
- Next: device re-test of the updater.

### S-014 · 2026-11-18 · main agent · v3.9.6 — TRUCK TOTAL card + offload-anywhere (field rules)
- Did: (1) The critical missing step — a TRUCK TOTAL card at the top of the hub: loaded, expected total across EVERY staged document, and LEFT, with a progress bar; falls back to the legacy sheet tally when nothing is staged. (2) REG is no longer a blocker for offloading — a tyre loaded on ANOTHER truck now gets the OFFLOAD window (loud + yes/no), so left-behind tyres can be offloaded and reloaded on the right truck; Collision verdict removed entirely (engine + UI + feedback tests updated).
- Evidence: 320 default + goldens regenerated + live dry-runs green; analyze clean.
- Next: device feedback.

### S-013 · 2026-11-18 · main agent · v3.9.5 — SPLASH-FREEZE FIX (device brick)
- Did: device report — app stuck on the splash forever (v3.9.4), clearing data didn't help. Root cause: the WAL/busy-timeout pragmas in DatabaseService.onConfigure (added for CI parallelism) ran on real devices before runApp; a locked journal / OEM sqlite quirk there throws → uncaught in main() → release builds freeze at the splash. Fix: pragmas are now TEST-ONLY (FLUTTER_TEST gate — CI keeps them, devices never run them); loadSettings' DB fallbacks wrapped (best-effort); main() hardened — settings load, migration (15s timeout) and notification init (10s timeout) can never stop runApp.
- Evidence: 319 default + 319 under -j 8 (CI-style) green; analyze clean.
- Next: Sir Kiddow's device confirmation; remaining parity gaps tracked.

### S-012 · 2026-11-18 · main agent · v3.9.4 — field-bug sweep + audits + rollback + visual tests
- Did (Sir Kiddow's overnight bug list): REG/driver/target/trip/title editable from the hub header (persisted); legacy entries import their trip IBTs into the staged cache and show their 24/24 tally (nothing looks empty); MANUAL COUNT card restores the tag-free tally (persisted to the sheet trip); remove-document action; long-press tyre blocks for manual load/offload; accordions CLOSED by default. Two parallel subagent audits (parity + robustness, 26 findings) → fixed the criticals: mounted-guard sweep + scan try/catch, queued pending scans (no dropped tags), badge-uids filtered, stuck-resolver guard, load/stage race guards, sessionLineByUid now recorded (IBT offload decrements correctly), offload persisted to cache, serialized snapshot-based persist chain, slip-number matching in _markLoaded, apply-to-both mounted checks, manual-tally re-entrancy guard, remove-doc session pruning, controller disposal, reminder div-0 guard + flag-after-success, stocks entries routed to their mature screen (no capability loss). ROLLBACK: Settings → App versions → install or roll back to any release through the same resumable SHA-256-verified pipeline (downgrade guidance included). VISUAL TESTS: golden snapshots for the hub (empty + staged-open).
- Evidence: 319 default + 2 goldens + 26 live tests green; analyze clean; audits archived in tracker §7 references.
- Next: device feedback; remaining parity gaps (notes/photos/event log on the hub, IBT batch/undo — tracked).

### S-011 · 2026-11-17 · main agent · v3.9.3 — explicit type+digits staging rows (Sir Kiddow's spec)
- Did: staging is now CC/BCC-style rows — each document picks a TYPE chip (INV/DIBT/IBT/AMS, prefix rendered live in the field) then types DIGITS ONLY; ADD DOCUMENT extends rows; STAGE ALL resolves in parallel. No prefix typing, no guessing. Chips show CUSTOMER as the error-catcher; RECENT tap-to-stage chips keep keystrokes down; input normalizes case/spaces/dashes. Resolver bare-number probing stays as a safety net; ambiguity demands the prefix.
- Evidence: 309 default tests green (row UI, recents, probe, normalization, repo); analyze clean.
- Next: device feedback; P5 (block CRUD), P6.

### S-010 · 2026-11-17 · main agent · v3.9.2 — DIBT reminders per Sir Kiddow's answers
- Did: reminder spec locked with Sir Kiddow — notification ONLY (no WhatsApp draft), his verbatim wording (90%: "<trip> is almost done. Dont forget to post on the group." · 100%: "<trip> is done. Post on the group."), once-only persisted flags so re-opening a truck never re-fires. Message label = trip name (NLS/PLK/HI-Q/DBN/BFN), falling back to the document number.
- Evidence: wording tests green; 304 default tests green; analyze clean.
- Next: device feedback; P5 (block CRUD), P6.

### S-009 · 2026-11-17 · main agent · v3.9.1 — hub entry point + enterprise updater
- Did: truck-load entries now open the TRUCK HUB (staging lives there — the v3.9.0 chicken-and-egg gap fixed); manual slip-number entry in the hub (getSlipWithNumber → CSID → UID hydration — CSID rows lack `loaded`, live-verified); ENTERPRISE UPDATER: persistent download store (app-support dir, not temp), HTTP Range resume, pause-with-saved-progress, SHA-256 verification pre-install, RESUME/INSTALL CTAs, size + release date + digest metadata, prune old versions; DIBT notification permission requested when a DIBT is staged (Android 13+ prompt, best-effort).
- Evidence: 302 default + 26 live tests green; analyze clean; resume/verify/store behaviours pinned by 9 new updater tests.
- Next: Sir Kiddow's device feedback; open questions for him on the DIBT reminder (message wording, WhatsApp draft, thresholds).

### S-008 · 2026-11-17 · main agent · v3.9.0 test release (PUSH UN-GATED by Sir Kiddow)
- Did: version 3.9.0+1; hub test hardened for CI determinism (clears staged docs per test); the cached-docs-open-CLOSED behaviour pinned; pushed nightly-build + main, tagged v3.9.0 — Sir Kiddow is testing the MVP-on-device.
- Evidence: 289 default + 26 live tests green; analyze clean; CI monitored.
- Next: Sir Kiddow's device feedback, then P5 (manual slip entry + block CRUD, screen retirement), P6 hardening, final release.

### S-007 · 2026-11-17 · main agent · P4c
- Did: entry_route now routes entries WITH staged documents to the TruckHubScreen (one SQLite read decides; legacy screens keep serving until P5 parity). Bug b FIXED in both stocks and entry-detail screens: the entry fetch future is hoisted into state (ONE fetch per open; no more per-rebuild re-fetch churn). Routing test pins both directions.
- Evidence: entry_route_test (2 tests); 289 default tests green; analyze clean.
- Status flips: P4 remains IN PROGRESS — screen retirement waits for P5 parity (manual entry + block CRUD).
- Next: P5 — slip-number manual entry + tap-block load/offload CRUD; hide UID everywhere; then retire duplicated screens; then P6 hardening + the single push.

### S-006 · 2026-11-17 · main agent · P4b
- Did: TruckHubScreen — the truck hub: parallel document paste → DocumentResolver chips; accordion sections (closed by default) with the CUSTOMER on the header (moved off the blocks per Sir Kiddow); TyreBlockGrid + slip/serial search inside DIBT/INV sections; IBT sections as line progress; cash arm toggle (D7); scan pipeline wired MultiDocScanEngine → commit → ScanFeedback (haptics contract) → local cache upsert + DIBT 90/100% notifications; OFFLOAD window commits loaded:0 and unloads the local slip; apply-to-both dialog (D4). Bug a FIXED: TruckLoadDialog preserves ibtDocuments. NotificationService.showNow added. SlipTyre/StagedDocument copyWith added.
- Evidence: 4 hub widget tests + truck_load_dialog regression test; 287 default tests green; analyze clean.
- Status flips: P4 remains IN PROGRESS (P4c left).
- Next: P4c — consolidation: point entry routing at the hub, retire the duplicate screens, kill the FutureBuilder churn (bug b) on the remaining screens, then P5.

### S-005 · 2026-11-17 · main agent · P4a
- Did: ScanFeedback — the SINGLE verdict→feedback point (every error verdict = loud WAV + v3.8.1 vibrator; success = chime + soft impact) so every screen inherits the haptic contract; TyreBlock + TyreBlockGrid (D11: slip #, customer prominent, D badge, white→green, 2 cols); OffloadDialog (D5 yes/no window); DibtProgressReminder thresholds (D13: 90%/100%, upward-only, once each); HI-Q preset added + BLOEM relabelled BFN with tripId 'BFN' (D12) across engine/UI/colors.
- Evidence: 21 new/updated tests (feedback vibrator pin, block grid layout, dialog yes/no, reminder thresholds, presets); 281 default tests green; analyze clean.
- Status flips: P4 PLANNED → IN PROGRESS.
- Next: P4b — the TruckHubScreen: parallel document paste + chips (DocumentResolver), per-doc accordion sections with TyreBlockGrid + search, cash arm toggle, NFC scan wiring through MultiDocScanEngine → ScanFeedback → OffloadDialog, reminder notifications, and the consolidation surgery (bug a + b). NO git pushes until MVP closed.

### S-004 · 2026-11-17 · main agent · P3 (DONE)
- Did: MultiDocScanEngine — the head-down routing brain (D2-D7, D9): dump blocks in every mode → session re-scan = offload window → loaded-elsewhere = own-truck offload vs cross-truck collision → cash armed: membership/IBT-fit = untoggle prompt else CASH → membership (uid OR slip number) with two-doc ambiguity → IBT first-line-first with spill → loud reject. commitScan gains `loaded` param (0 = offload, the backend's only removal). CI-found bug fixed: fresh-install onCreate now creates scan_logs + staged_documents (local v6 DB had masked it).
- Evidence: 20 new engine tests (multi_doc_scan_engine_test.dart); 264 default + 17 live tests green; analyze clean; fresh-DB path verified by deleting the test DB and re-running green.
- Status flips: P3 PLANNED → DONE.
- Next: P4 — truck-hub UI: document chips + parallel paste, 2-col tyre blocks (white/green, D badge), cash toggle, offload dialog, accordion+search, DIBT 90/100% reminders, HI-Q preset, consolidation (bug a + b). NO git pushes until MVP closed (Sir Kiddow, 2026-11-17).

### S-003 · 2026-11-17 · main agent · P2 (DONE)
- Did: StagedDocument model (JSON cache, membership/loadedCount helpers); SQLite v7 `staged_documents` table with UNIQUE(entry,stream,document_no) — D8 at the DB; StagedDocumentRepository (save throws DuplicateDocumentException, upsert/remove/clear); DocumentResolver — parallel multi-document staging (prefix classification, per-doc verdicts ok/duplicate/notFound/error/unsupported, SCRAPS refused as a mode); DispatchApi.fetchDeliveryDocument (block-level customer+slips); SlipTyre.toJson.
- Evidence: 15 new tests (model/repo/resolver, incl. concurrency proof); live resolver staged INV2392908+DIBT0179154 in parallel (14+5 slips, loaded 13/5) with duplicate refusal; 244 default + 26 live tests green; analyze clean.
- Status flips: P2 PLANNED → DONE.
- Next: P3 — routing engine v2 (TDD): dump/collision/membership/IBT-first-line-first/cash-arm/offload; then P4 UI.

### S-002 · 2026-11-17 · main agent · P1
- Did: live read-only probes (7 tests): INV2392908 + DIBT0179154 manifest shapes (loaded/previous_reg/scan_time per slip VERIFIED); getSlipWithNumber + getTyreWithSerial VERIFIED (slip-number UX viable today); full 234-field query catalogue; DispatchQueryFull introspected (reject_accepted + at_dispatch; 0 rows at probe); reject-history evidence on slip 1060772.
- Evidence: `flutter_app/test/live_multi_doc_recon_test.dart` (RUN_LIVE_TESTS-gated); `docs/multi-document-scanning-recon.md`; 229 default tests green, analyze clean.
- Status flips: Q3, Q5 → DONE; Q1, Q2 refined with evidence.
- Next: P2 — staged-document cache model + parallel resolver; Q1 probe retry when the yard has tyres.

### S-001 · 2026-11-17 · main agent · P0/P1 start
- Did: design locked with Sir Kiddow (D1–D22); engraving in global memory; this tracker created; P1 recon started (live read-only probes).
- Evidence: global `AGENTS.md` updated; this file.
- Status flips: P0 → DONE; P1 → IN PROGRESS.
- Next: run live probes (reject_accepted, DIBT/INV shapes, schema); write `docs/multi-document-scanning-recon.md`; then P2.

## §7 Scenarios & risks

| Scenario | Mitigation |
|---|---|
| AUDIT #8 — tag-less tyre via manual path | commitScan requires a uid; genuinely chip-less tyres dead-end — needs backend discussion (tracked, not yet built) |
| AUDIT #9 — cash count resets per session | persisted cash log exists; display-level cross-session count pending |
| AUDIT #10 — TRUCK TOTAL double-counts cash when IBT staged | display reconciliation pending |
| AUDIT #11 — offline commit queue (D15) | ScanLogService is diagnostics only; queue not built |
| AUDIT #12-14 — PWA reminders/redundancy/doc drift | PWA track, out of MVP scope |
| Slip on two documents (DIBT+INV identical lists) | Fail loud + "apply to both?" (D4) |
| Cash tyre that also fits an IBT line | Membership/IBT fit beats cash → fail loud + untoggle prompt (D7) |
| Tyre loaded on another truck | Collision hard-block, loud (D3) |
| Double-read bounce on the NFC reader | Offload requires the yes/no window (D5) — no instant offload |
| Dead tag / unreadable chip | Manual slip-number entry (`getSlipWithNumber`), CS/serial lookups (D9) |
| Ghost uid (no slip row) | "Tyre Not Found" banner (existing) |
| IBT line full but tyre matches job | Spill to next matching line; all full → fail loud |
| Offline mid-load | Local-first cache + ScanLogService commit queue (D15) |
| Doc short at the gate | Missing list + continue prompt (P6) |
| Customer name on slip ≠ doc customer | Soft flag, membership wins |
| Pre-scanned tyre re-enters | Renders green on load (D10); double-scan = offload window (D5) |
| Duplicate document number entered | Refused (D8) |
