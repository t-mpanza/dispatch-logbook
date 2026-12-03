# External Services Recon — Dispatch Diary

> Deep recon of every outside service the Dispatch Diary apps (Flutter,
> Capacitor/web, Cloudflare) communicate with, and how Sage fits in.
> Commissioned 2026-11-13. All findings verified against source on disk;
> endpoint citations are file paths in this repo unless stated.

## Executive summary

1. **Sage: there is NO direct app→Sage communication.** Every "Sage"
   reference in the whole ecosystem is a set of fields on the AppSync
   backend (`sage_location_id`, `sage_location_code`,
   `sage_idLocation`) plus one mutation (`updateTyre`) that the OLD
   Windows CAB terminal used to push a tyre's Sage location id. The
   Dispatch Diary app reads/writes **none** of these fields today. The
   actual Sage ERP link (if live) is inside the AppSync resolvers / the
   factory database — not reachable or observable from any app code, no
   endpoint, no ODBC, no keys anywhere in the repos.
2. The app's real outside-services surface: **AppSync + Cognito (AWS),
   Supabase (Postgres/Auth/Storage/Realtime/Edge Functions), GitHub
   (OTA + report trigger), Gmail SMTP (email reports), WhatsApp
   (deep-link only), Cloudflare Workers (web hosting)**.
3. One redundancy found: the daily email report has TWO independent
   transports (GitHub Action + Supabase pg_cron → Edge Function), both
   targeting the same recipient. One security issue found: a committed
   Supabase `service_role` key in `create_user.mjs`.

---

## 1. Sage — full evidence trail

### 1.1 Backend schema (live SDL, introspected 2026-09-26)

| Type | Sage fields |
|---|---|
| `Tyre` | `sage_location_id` |
| `DispatchQueryFull` | `sage_location_code`, `sage_idLocation` |
| `DispatchQueryFullStation` | `sage_location_code`, `sage_idLocation` |
| `Dispatch_Slip` | `sage_location_code` |
| `UpdateTyre` (input) | `sage_location_id` (+ `idTyre`, `location_id`, `future_location_id`, `make_id`, `serial`, `size_id`, `dot`, `tyre_uid`, `customer_lookup_id`, `personnel_id`, `parameter`, `parameter_from`, `parameter_to`, `iLives`) |

### 1.2 The one Sage write — the old CAB Windows terminal

Recovered verbatim from the CAB binary (`../Dispatch (CAB)/Dispatch/
GRAPHQL_OPERATIONS_FULL.txt`):

```graphql
mutation MyMutation($idTyre: Int!, $location_id: Int, $sage_location_id: Int) {
  updateTyre(updateTyre: {idTyre: $idTyre, location_id: $location_id, sage_location_id: $sage_location_id}) {
    idTyre
    location_id
    sage_location_id
  }
}
```

This syncs a tyre's `sage_location_id` (the Sage ERP location code the
factory stores per tyre) through AppSync. The Diary's sibling apps
(dispatch-app v3, the reference APKs) contain **no Sage references**
(searched: `\bsage\b`, `sage_`, ERP, ODBC, Xero — nothing).

### 1.3 Conclusion

- Sage data flows **factory DB ↔ AppSync resolvers**, never app ↔ Sage.
- The Diary app exposes none of the Sage fields in its lookups (its
  `getSlipTyreWithUID` selection does not request them).
- To give the Diary Sage visibility, the path is: add the fields to the
  existing queries and/or port the CAB `updateTyre` mutation — both
  proven valid against the live schema.

---

## 2. Outside-services inventory (the app's real surface)

### 2.1 AWS AppSync — factory data
- Endpoint: `https://w2jsgqhlgngcfn3d27xvl2r6iq.appsync-api.eu-central-1.amazonaws.com/graphql`
- Auth: `Authorization: Bearer <id_token>` (Cognito User Pools mode).
- Used by: `dispatch_api.dart`, `ibt_scan_api.dart`, `dump_api.dart`,
  `appsync_manifest_service.dart` (IBT manifests), `appsync_manifest_service` auth link.
- All GraphQL documents are SDL-validated (tests + `live_schema_introspection_test.dart`).

### 2.2 AWS Cognito — identity
- Direct SRP: `https://cognito-idp.eu-central-1.amazonaws.com`
  (`aws_auto_login_service.dart`) — silent auto-login with obfuscated
  (XOR 0x5A + base64) internal service-account credentials; own token
  keys `auto_aws_*` in secure storage.
- Hosted UI: `https://cabsystem.auth.eu-central-1.amazoncognito.com/oauth2/authorize`
  (`aws_login_webview_screen.dart`, `aws_auth_dialog.dart`) — WebView flow.

### 2.3 Supabase — the app's own backend
- Project: `https://glxxawxuwusxwjvezugo.supabase.co` ("DispatchApp").
- **PostgREST tables**: `entries` (batch upsert, chunk 50, `onConflict: id`),
  `entry_attachments` (metadata), `error_logs` (DiagnosticsService),
  `scan_logs` (ScanLogService — scanner diagnostics, added 2026-11-08).
- **Auth**: email+password as operational master
  (`kiddow@dispatch.local`), auto-sign-in in `SupabaseService.getUserId()`.
  Web app uses the same email+password sign-in (`src/routes/auth.tsx`).
- **Storage**: `attachments` bucket (public) — media uploads from both apps.
- **Realtime**: channel `dispatch_live_sync`, broadcast event
  `entry_changed` → every connected device `pullAndMerge()`s.
- **Edge Function**: `send-daily-report` (Node, nodemailer →
  `smtp.gmail.com:587`) — triggered by `pg_cron` + `pg_net` HTTP POST
  at 04:00 UTC weekdays (migration
  `20261006192000_schedule_daily_report.sql`).

### 2.4 GitHub — updates & report trigger
- OTA updates (`update_service.dart`): polls
  `https://api.github.com/repos/t-mpanza/dispatch-logbook/releases`,
  semver-compared, downloads the APK asset, installs. The WEB app also
  polls the same releases endpoint (`src/routes/__root.tsx`,
  `src/routes/index.tsx`).
- In-app report trigger (`report_service.dart`): GitHub REST
  `POST /repos/t-mpanza/dispatch-logbook/actions/workflows/daily-report.yml/dispatches`
  with a user-pasted PAT stored in secure storage.
- GitHub Actions `daily-report.yml`: scheduled 04:00 UTC weekdays —
  Python script (`smtplib`) sends the same daily report email.

### 2.5 Gmail SMTP — the email transport
- Both report transports authenticate to `smtp.gmail.com:587` with a
  sender address + app password (secrets: GitHub `REPORT_SENDER_*`,
  Supabase function secrets).
- Recipient: `Giz-MarieDP@att-tyres.co.za` (ATT Tyres).

### 2.6 WhatsApp — no API, deep links only
- Flutter: `whatsapp://send?text=…` via url_launcher, fallback to the
  system share sheet (`whatsapp_export_service.dart`).
- Web: `https://api.whatsapp.com/send?text=…`
  (`src/lib/export-whatsapp.ts`).

### 2.7 Cloudflare Workers — web hosting
- `wrangler.jsonc` (name `tanstack-start-app`) + `src/server.ts`
  (TanStack Start server entry). The web app fetches only Supabase.

### 2.8 Capacitor — web→Android wrapper
- `com.dispatch.diary`, `CapacitorUpdater` (autoUpdate: false),
  SplashScreen/Keyboard/StatusBar plugins. No remote plugins beyond the
  app's own Supabase/GitHub calls.

### 2.9 Explicitly local (not outside services)
- Printing (PDF generation + spooler), NFC (tag reads), notifications
  (local scheduler), SQLite (local DB), audio/haptics.

---

## 3. Credentials & security notes

| Item | Location | Risk |
|---|---|---|
| Supabase `service_role` JWT in plaintext | `create_user.mjs` (committed!) | **HIGH — rotate the key; scrub from history** |
| Master Supabase account (email+password) | `supabase_constants.dart` + web `.env`-adjacent | Internal app, accepted |
| AWS service-account SRP creds (XOR-obfuscated) | `aws_auto_login_service.dart` | Internal builds only (documented) |
| GitHub PAT (report trigger) | user-pasted → secure storage | User-controlled |
| Gmail app password | GitHub Actions + Supabase secrets | Standard |
| Legacy Cognito anon-style client id | app configs | Public-config by design |

---

## 4. Redundancy finding

The daily email report runs on **two independent rails**:
1. GitHub Actions schedule + in-app trigger (Python smtplib).
2. Supabase pg_cron → `send-daily-report` Edge Function (nodemailer).

Both send to the same recipient at the same time. Consolidation target:
keep ONE rail (the Edge Function — it has no external repo dependency)
and let the GitHub Action only handle the in-app "Send now" trigger, or
vice-versa. Confirm with the owner which rail is canonical before
removing either.
