# Audit task: Dispatch Diary Flutter app — the v4.0.x line

You are auditing a production Flutter Android app used on a noisy tyre-dispatch
bay floor. Stance: you are the operator holding the phone, wearing gloves,
mid-scan. You have no patience for friction and no tolerance for silent data
errors.

## Where everything lives
- Repo: /home/kiddow/Desktop/Work/Despatch Diary (git, branch `nightly-build`
  and `main` are current; branch `truck-hub` holds a FAILED older experiment
  you may reference for comparison but must not treat as canonical).
- App: flutter_app/ (Flutter). Supabase project files: supabase/.

## Read these first (in order)
1. docs/mvp-tracking.md — the decision register (D1-D22), RULES v2 (RV1-RV9),
   status board, session log S-001..S-021. This is the source of truth for
   intent.
2. docs/invoice-scanning-recon.md — the ORIGINAL scanner's decoded contract
   (state model, scan pipeline, error messages, GraphQL SDL).
3. design/truck-screen-prototype.html — the UI prototype the screen must match
   (open in a browser; it is interactive).
4. docs/ibt-scanning-recon.md and docs/tyre-classification-synopsis.md —
   backend ground truth.

## The work under audit (the v4.0.0+ line)
The app was reset to a known-working baseline (v3.8.1) and re-released as
v4.0.0 (DB schema bumped to v9/v10 for data safety). Since then, these were
added — audit ALL of them:
- lib/presentation/screens/truck_screen.dart (+ test/truck_screen_test.dart)
  — the new truck screen: staging, accordions, tyre blocks, silent
  truck-level routing, offload, truck details sheet.
- lib/dispatch/ibt_scan_api.dart — stream-aware commits
  (createDispatchDeliveryINV_V2/DIBT_V2/IBT_V2), slip_id payload,
  parseCommitResponse keying, undoDispatchDelivery, resolveOperatorId with
  the configured-despatcher change (legacy fallback).
- lib/dispatch/dispatch_api.dart — fetchTruckLoad (getTruckLoad hydration),
  TruckLoadManifest/TruckIbtLine, fetchTyreBySlipNumber, SlipTyre.copyWith.
- lib/data/services/diagnostics_service.dart +
  lib/presentation/screens/diagnostics_screen.dart +
  supabase/migrations/20261130000000_error_logs.sql — the error-capture
  pipeline.
- lib/data/services/database_service.dart — schema v9/v10 migrations.
- The Today-screen entry point for the truck screen.

## Rules the work must satisfy (from the tracker)
- RV1: operator = configured despatcher from Settings; NO badge gate; NO
  hardcoded operator in any new code path.
- RV2: the TRUCK is the unit. A tyre on ANY document of the truck scans
  silently under the right document. There must be NO switch-context
  dialogue and NO per-document toggling.
- RV3: a tyre on a DIFFERENT truck must never silently load.
- RV4: the unload/offload confirmation dialogue is kept.
- RV5/RV6: per-stream commit mutations; offload via undoDispatchDelivery
  with a loaded:0 fallback.
- RV9: error banners persist until the next scan or a tap; success banners
  auto-dismiss; duplicate document numbers refused; slip numbers over UIDs
  in the UI; binary sounds + haptics on every verdict.
- Invoice scope: NO cash features (user directive).
- Non-destructive: the truck screen is ADDITIVE; existing screens (stocks,
  scraps, counter) must behave exactly as before.

## What to deliver
A prioritised findings list. Each finding needs:
- Severity: CRITICAL (data integrity / crash) / MAJOR (wrong behaviour) /
  MINOR (friction) / NIT.
- File:line evidence (exact references — no speculation without a cite).
- One-line description and a concrete suggested fix.
Also include a short "what's solid" section (things that are genuinely
correct), like the best audits do. Read-only: do NOT modify any files.

## Specific attack surfaces to examine
1. State correctness in truck_screen.dart: session-uids, loaded marking,
   offload paths, re-scan semantics, the scan queue, mounted-check safety,
   async races (two scans, staging while scanning).
2. The commit layer: is the right mutation used per stream? Is slip_id
   always populated when known? Does parseCommitResponse handle the
   per-stream response keys? What happens on partial network failure?
3. Diagnostics pipeline: unhandled-error capture correctness, flush
   batching, anything sensitive ever logged, the Supabase migration's RLS.
4. Prototype parity: does the Flutter screen match the HTML prototype in
   structure, flow and wording? List every divergence that matters to an
   operator.
5. Database migrations v9/v10: fresh-install AND upgrade paths (the codebase
   has a history of onCreate/onUpgrade divergence bugs).
6. The routing decision (entry_route.dart): confirm truck-load entries still
   go where the tracker says, and the new screen doesn't shadow anything.

Rank the final list by operator impact, like the previous external UX audit
did. Be concrete and evidence-based; verify every claim against the code
before writing it.
