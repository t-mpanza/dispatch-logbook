# Invoice Scanning Recon — The Original Scanner (dispatch_loading_app_v3.apk)

> Deep recon of how the ORIGINAL dispatch loading scanner handles
> invoices, commissioned 2026-11-30 ("everything, documented — state
> management, functions, error messages").
>
> Sources (all on-disk, verified):
> - APK: `~/Desktop/Work/Despatch_3/dispatch_loading_app_v3.apk`
>   (52,862,999 bytes, SHA-256 `44bf2cc7…7f9993`, Dart 3.7.0 AOT arm64,
>   package `com.example.dispatch_loading_app_new`, NOT obfuscated).
> - Decomposition artifacts: `Despatch_3/RE_Analysis/{apktool_out,
>   blutter_out, jadx_out}` + `raw_extract`.
> - Master reports: `REVERSE_ENGINEERING_REPORT_V3.md` +
>   `REVERSE_ENGINEERING_REPORT_V3_EXPANDED.md`.
> - Reconstructed source: `Despatch_3/reconstructed_app/lib/` (full
>   Flutter tree; CAVEAT — the reconstructor replaced live GraphQL
>   calls with MOCK payloads; flows, state and strings are faithful to
>   the blutter output, the data sources are not).
> - Mock backend: `Despatch_3/mock_backend/` (server.py used to re-test
>   the reconstructed app).

## 1. App identification

| Property | Value |
|---|---|
| APK | `dispatch_loading_app_v3.apk` (v3 of the loader; v2 → v3 driver migration) |
| Package | `com.example.dispatch_loading_app_new` |
| Dart | 3.7.0 / Flutter 3.29.3, release AOT, **unobfuscated** |
| Signing | Debug cert (`CN=Android Debug`) — shared build machine |
| minSdk / targetSdk | 21 / 35 |
| Structure | `main.dart`, `models/loads_models.dart`, `providers/{auth,loads,session,errors}.dart`, `screens/{auth,setup,receive,session,load,nav}_screen.dart`, `widgets/scan_hud.dart`, `services/feedback_service.dart`, `utility/extensions.dart`, `global_widgets/{error_popup,floating_action_bubble,simulation_sheet}.dart` |

## 2. State management — the whole model

### 2.1 Provider stack (flutter `provider`)

| Provider | File | State it owns |
|---|---|---|
| `Loads` (ChangeNotifier) | `providers/loads.dart` | Trucks, active truck/document/IBT/rejects/personnel; ALL scan reconciliation; SharedPreferences persistence |
| `Auth` | `providers/auth.dart` | Cognito session, userName, isSupervisor, `switchPersonnel()` |
| `Session` | `providers/session.dart` | Dispatch session (stocktake/prepare) |
| `ErrorNotifier` | `providers/errors.dart` | One global error: `Errors(title, message, hasError)` + `setError`/`clearError` → rendered by `error_popup.dart` |

### 2.2 `Loads` — field-by-field

```dart
List<Truck> _trucks;          // fleet (in-memory)
Truck? _activeTruck;          // ONE active truck
Document? _activeDocument;    // ONE active INV or DIBT (dibtData alias)
Ibt? _activeIbt;              // ONE active IBT  (ibtData alias)
Personnel? _activePersonnel;  // badge-signed operator
Rejects? _activeRejects;      // ONE active reject manifest
```

**Persistence:** only the truck fleet survives restarts — JSON in
SharedPreferences key `loads_persisted_trucks_v6`. Active selections,
scan state and tallies are RAM-only. On boot: load persisted fleet, or
`_populateExpandedFleet()` seeds demo trucks (mock); then
**active-selection precedence:** first invoice, else first DIBT, else
first IBT, else first rejects, of the first truck.

**Active-selection semantics — strictly one at a time.** Every setter
mutually-excludes the others:
`setActiveTruck` / `setActiveDocument` / `setActiveIbt` /
`setActiveRejects` each null the other three. This is the "one active
document" model our hub deliberately dropped.

### 2.3 Scan-relevant functions (verbatim signatures)

| Function | Behaviour |
|---|---|
| `checkTyreInDocument(String uid)` | Linear scan of `_activeDocument.slips` for `tyre.uid == uid`. Returns `TyreCheckResult(success, existingEntry, entryInfo{tyre,document,truck}, message)`. Messages: `'No active document selected'` · `'Tyre not found in active document'` · success carries `EntryInfo` |
| `markAsLoaded(String uid)` | Sets `tyre.setAsLoaded(1)` on the matching slip + `notifyListeners()` |
| `markAsUnloaded(String uid)` | Same with `setAsLoaded(0)` |
| `checkIfInIbt(String rcsCode)` | `_activeIbt.lineItems.any((i) => i.rcs_code == rcsCode)` |
| `addToIbt(String rcsCode, Tyre tyre)` | Appends the tyre to the matching line |
| `checkComplete()` | Document: all slips `loaded == 1`; IBT: every line `loaded >= total`; rejects: `checkRejectLoadComplete()` |
| `isDocumentAlreadyAdded(String docNo)` | Cross-TRUCK dedupe (invoices+dibts+ibts, uppercase) — the same-doc-twice refusal |
| `getRejectTyre` / `checkRejectLoaded` / `updateRejectTyre` / `checkRejectLoadComplete` | Rejects-manifest reconciliation (reject flow) |
| `addDocument(String type, dynamic data)` | type ∈ `inv/dibt/ibt`; appends to the active truck and re-selects |
| `addRejectsToTruck(truck, docNo, count)` | Seeds a rejects manifest with N placeholder tyres |
| `removeActiveTruck` / `removeActiveDocument` | Local-only removal (no backend delete exists) |
| `toggleTruckExpanded` / `toggleDocumentExpanded` | Accordion state |

### 2.4 Models (`models/loads_models.dart`)

- `Truck { registration, invoices[], dibts[], ibts[], rejects[], isExpanded }`
- `Document { type('inv'|'dibt'), customerCode, customerName, documentNo, total, slips[], isExpanded }`
- `Ibt { description, documentNo, lineItems[], isExpanded }`
- `IbtLineItem { description, rcs_code, rubber_id, size_id, total, tyres[], loaded }`
- `Tyre { uid, size, make, pattern, serial, slip_number, job, location_id, dump, loaded, reject_accepted, … }` with `setAsLoaded(int)`
- `Rejects` / `RejectLineItem` — v3-first reject-casing manifest
- `TyreCheckResult` / `EntryInfo` / `Found` — reconciliation carriers

## 3. The invoice scan pipeline (screen-level, `load_screen.dart`)

### 3.1 NFC layer

`startScanningNFC()` (initState): `NfcManager.instance.isAvailable()` →
`startSession(onDiscovered:)`. Tag identifier extraction:
`NfcA.identifier ?? NfcB.applicationData ?? NfcF.identifier ?? NfcV.identifier`
→ `toHexString()`. **Length routing:** `uid.length == 8` →
`switchPersonnelWithUid(uid)` (badge); otherwise → `processScannedTyre(uid)`.
NFC unavailable → HUD error `'NFC Unavailable'` / `'NFC is not available
or turned off on this device'`; session errors → `'NFC Session Error'`.

### 3.2 `checkTyre(tagId)` — the invoice decision tree

```
activeTruck == null        → ISSUE  'No Active Truck'
                              'Please select an active truck manifest to continue'
dibtData != null (INV/DIBT active) → checkTyreInDocument(tagId):
  ├─ ALREADY_LOADED  → ISSUE + HUD warning 'Already Loaded: Slip #N'
  │                    + action 'MANAGE' → unloadTyreDialog(...)   ← ALWAYS auto-opens
  ├─ IN_ACTIVE_DOC   → markAsLoaded(uid) + SUCCESS
  │                    'Loaded: Slip #N' / '<make> <size> • SN: <serial>'
  ├─ OUT_OF_DOCUMENT → ISSUE + HUD warning 'Out of Document: Slip #N'
  │                    'Belongs to <reg> • <customer>' + 'SWITCH' action
  │                    → switchActiveDialog (switch active truck+document)
  └─ else            → ISSUE + HUD error 'Tyre Tag Not Found'
                       'UID [<uid>] not present in any open delivery document'
ibtData != null (IBT active) → getAndCheckTyreIbt(tagId)
```

**Unload dialog** (`unloadTyreDialog`): title `'Unload Slip #N?'`, body
`'Are you sure you want to revert tyre (<make> <size>) back to unloaded
status?'`, actions Cancel / **'Unload Tyre'** (red) → `markAsUnloaded(uid)`
+ success HUD `'Tyre Unloaded'` / `'Reverted Slip #N to pending status'`.

**Switch dialog** (`switchActiveDialog`): `'Switch Active Context?'` with
truck/document/tyre details and a **'Switch Document'** confirm that calls
`setActiveTruck(info.truck)` + `setActiveDocument(info.document)` then HUD
`'Switched Active Context'`.

### 3.3 IBT path (`getAndCheckTyreIbt`) — mock-injected in the reconstruction

Live-equivalent flow: lookup slip (getSlipTyreWithUID) → rcs line match
(`checkIfInIbt`) → line has quota → `addToIbt` + load + SUCCESS
`'IBT Retread Loaded: Slip #N'`; no quota → WARNING `'IBT Line Full /
Unmatched'` / `'No available quota for size <size>'`; duplicate →
WARNING `'Duplicate IBT Scan'` / `'Tyre tag has already been recorded in
this transfer'`.

### 3.4 Personnel badge (`switchPersonnelWithUid`)

8-hex uid → `getPersonnelWithUID` (real) → `Personnel{firstName,
lastName, idFactoryPersonnel, uid, isSupervisor}` → `setActivePersonnel`
+ `auth.switchPersonnel` + SUCCESS HUD `'Operator Switched'` /
`'<name> • ID: <id>'`.

### 3.5 Manual paths

- **Slip-number search** (`_searchForSlipNumber`): number typed in the
  app bar → scans ALL trucks' invoices, dibts and IBT line tyres →
  auto-expands + auto-selects the matching truck/document → SUCCESS
  `'Slip #N Located'` / `'Expanded target manifest card'`, else ERROR
  `'Slip #N Not Found'` / `'Number does not match any tyre in the
  current fleet'`.
- **Barcode** (`simple_barcode_scanner`): app-bar action `'Scan Tyre
  Barcode'` → `checkTyre(res)`; the Add-Document dialog also has a
  barcode scan for **ATT INV** (`'Scan ATT Invoice Barcode'`).
- **Hardware Simulator** (`simulation_sheet.dart`): dev-only tag/badge
  simulation feeding the same `checkTyre`/`signPersonnelIn`.

### 3.6 Document entry (`addDocumentDialog`)

Dropdown type: **'ATT INV (Tax Invoice)'** / 'DIBT (Inter-Branch
Transfer)' / 'IBT (Retread Delivery)' / 'REJECTS (Scrap/Reject Casing)'
(default ATT INV) + document number field (hints `INV88210`,
`DIBT558291`, `IBT119512`, `REJECTS #1`) + **barcode scan for ATT INV
only**. Duplicate check: `isDocumentAlreadyAdded` → SnackBar
`'Document "<no>" is already added!'` (red). Success HUD `'Document
Added'` / `'<type>: <no> attached to <reg>'`.

## 4. The REAL backend contract (SDL-verified, not mock)

### 4.1 Queries

| Query | Args | Use |
|---|---|---|
| `getTruckLoad` | `registration: String` | **The whole truck's manifest hierarchy** — invoices+dibts (slips with `idSlip, job, loaded, location_id, make, pattern, serial, size, slip_number, uid`) and ibts (lineItems with tyres). READ-BACK of pre-scanned state per truck exists in v3! |
| `getDeliveryInfo` | `{amsInv, dibt, ibt, inv}` | One document by number (the four-key rule) |
| `getSlipTyreWithUID` | `uid: String` | Slip row incl. `reject_accepted, dump, loaded, previous_reg, scan_time, name, CustomerName, cs_number` |
| `getPersonnelWithUID` / `getFactoryPersonnelWithUID` | `uid: String!` | Badge → operator |
| `getBatchingPrepareDocuments` | — | Staging slips |
| `getDispatchLocations` / `getMovementWorkCell` / `listBatchingLocations` / `getUserPoolPersonnel` / `getAppVersion` | | Support queries |

### 4.2 Mutations — THREE type-specific commits (v3 change!)

| Mutation | Input | Purpose |
|---|---|---|
| `createDispatchDeliveryINV_V2` | `DispatchDeliveryInput` | Invoice/tyre load + the REJECTS commit (document_no `"REJECTS"`) |
| `createDispatchDeliveryDIBT_V2` | same input | DIBT transfer load |
| `createDispatchDeliveryIBT_V2` | same input | IBT retread load |
| `undoDispatchDelivery` | `slip_id: Int` | **The real unload/revert** — NOT `loaded:0`! |
| `updateBatchPrepareTyre` | `{idSlip, location_id, personnel_id}` | Staging status |
| `createDispatchSession` / `updateDispatchSession` / `createDispatchSessionLog` / `createFactoryTyreLog` | | Session + factory log |

**`DispatchDeliveryInput`** (v3 shape): `{document_no: String!, loaded:
Int!, location_id: Int!, personnel_id: Int!, registration: String!,
slip_id: Int!, uid: String}` — note it now carries **`slip_id`**.

**Result** `DispatchDeliveryResult`: `{idDispatch_Delivery_Load: Int!,
successful: Boolean, duplicate_scan: Boolean, previous_reg: String,
scan_time: String, name: String}`.

### 4.3 Rejects flow (v3, verified in report §6.2)

scan → `getSlipTyreWithUID` → **gate `reject_accepted == 1`** →
`createDispatchDeliveryINV_V2{document_no: "REJECTS", loaded: 1}` →
local `updateRejectTyre(tyre)`. **The scanner's rejects gate is `== 1`**
— direct evidence for tracker Q1 (our `isRejectAccepted == 1` matches
the reference; the `== 2` values seen on slip rows are the reject-ACCEPT
state written by the supervisor app, not the despatch gate).

## 5. Error messages — verbatim catalog

**HUD error/warning titles + subtitles:**

| Context | Title | Subtitle |
|---|---|---|
| NFC off | NFC Unavailable | NFC is not available or turned off on this device |
| NFC session | NFC Session Error | (exception text) |
| No truck | No Active Truck | Please select an active truck manifest to continue |
| Duplicate | Already Loaded: Slip #N | \<make\> \<size\> • Tap to manage |
| Wrong doc | Out of Document: Slip #N | Belongs to \<reg\> • \<customer\> |
| Unknown | Tyre Tag Not Found | UID [\<uid\>] not present in any open delivery document |
| IBT full | IBT Line Full / Unmatched | No available quota for size \<size\> |
| IBT dup | Duplicate IBT Scan | Tyre tag has already been recorded in this transfer |
| Search miss | Slip #N Not Found | Number does not match any tyre in the current fleet |
| Reject gate | (reject_accepted != 1 → issue) | — |

**Provider-level messages:** `'No active document selected'` ·
`'Tyre not found in active document'` (checkTyreInDocument).

**Dialogs:** `'Switch Active Context?'` · `'Unload Slip #N?'` ·
`'Are you sure you want to revert tyre … back to unloaded status?'` ·
`'Unload Tyre'` · `'Switch Document'` · SnackBar `'Document "<no>" is
already added!'`.

**Success HUD:** `'Loaded: Slip #N'` (subtitle `\<make\> \<size\> • SN:
\<serial\>`) · `'Document Added'` · `'Truck Added: \<reg\>'` ·
`'Operator Switched'` · `'Slip #N Located'` · `'Tyre Unloaded'` ·
`'Switched Active Context'` · `'IBT Retread Loaded: Slip #N'`.

## 6. Feedback contract

`FeedbackService` (singleton, audioplayers + haptics):
- Success = `sounds/correct.mp3` + `HapticFeedback.mediumImpact()`
- Issue/error = `sounds/issue.mp3` + `HapticFeedback.heavyImpact()`
- Two sounds, two haptics, all verdicts mapped to one of them.

## 7. HUD state machine

`ScanHUDState { ready, success, warning, error }` — one animated card
under the app bar. Colors: ready=slate, success=dark emerald/green
border, warning=dark amber/amber border, error=dark crimson/red border.
**Success auto-resets to `ready` after 4 s**; warning/error persist until
dismissed (× button) or the next scan — the same policy our audit #6
adopted.

## 8. Key contract differences vs our truck hub

| Concern | Original scanner (v3) | Ours |
|---|---|---|
| Document commits | **Three mutations** — INV_V2 / DIBT_V2 / IBT_V2 | One `createDispatchDeliveryINV_V2` for everything |
| Commit input | includes **`slip_id`** | uid only |
| Offload/undo | **`undoDispatchDelivery(slip_id)`** | `loaded: 0` on the same commit |
| Pre-scanned read-back | **`getTruckLoad(registration)`** returns slips with `loaded` | Manifest `loaded` per slip (DIBT/INV only) |
| Active model | ONE active document, mutual exclusion | All staged docs live simultaneously |
| Rejects | document_no `"REJECTS"`, gate `reject_accepted == 1` | SCRAPS mode (separate screen) |
| Personnel | Badge scan per session (8-hex → getPersonnelWithUID) | Configured despatcher (Settings) |
| Doc duplicate refusal | Cross-truck `isDocumentAlreadyAdded` | DB UNIQUE per truck |
| Persistence | Fleet only (`loads_persisted_trucks_v6`) | Full staged-doc cache + cash log |

## 9. Recon caveats

- The reconstructed app's live-data calls are MOCKED by the
  reconstructor (demo fleet, mock slips); flows, state machines,
  strings and the GraphQL SDL are verbatim from blutter/disassembly.
- `getTruckLoad`, the three commit mutations and `undoDispatchDelivery`
  are SDL-verified but their runtime semantics (e.g. does the backend
  actually honour per-type mutations today?) should be live-probed
  before we adopt them.
- The mock backend (`Despatch_3/mock_backend/server.py`) can replay the
  reconstructed app end-to-end for behavioural study.

*Recon complete 2026-11-30. Files: `Despatch_3/RE_Analysis/` (artifacts),
`Despatch_3/REVERSE_ENGINEERING_REPORT_V3{,__EXPANDED}.md` (reports),
`Despatch_3/reconstructed_app/` (source).*
