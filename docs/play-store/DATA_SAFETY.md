# Play Console: Data safety form answers

Where: Play Console > your app > Policy and programs > App content > Data safety.
Based on the code of 0.17.0 (play flavor) as checked on 2026-12-02. Re-check when features change.

## How these answers were decided

Google counts data as **collected** when it leaves the phone to the developer or to a
third party, including through libraries (SDKs) in the app. Not counted: data that stays on the
phone, data that is **end-to-end encrypted** so nobody but the user can read it, and data sent to
a party because the user deliberately chose to.

Gym Buddy on Google Play:
- works without any server ("Use without a server"), and the developer runs **no** server for
  Play users;
- can optionally sync with a GymBuddy server the user connects to (usually their own computer).
  We answer **conservatively**, as if that server counted as collection, because the developer
  also operates a server and may invite people to it. If the team decides the app will never be
  pointed at a developer-run server, the "optional server" rows can be removed; keep the ML Kit
  rows either way;
- includes Google ML Kit (text recognition, barcode scanning via mobile_scanner, subject
  segmentation via Play services), which sends Google anonymous diagnostics (see Google's
  "ML Kit Android data disclosure").

## Section 1: Data collection and security

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types? | **Yes** |
| Is all of the user data collected by your app encrypted in transit? | **No** (sync to a home server on the same Wi-Fi uses plain HTTP inside the user's network; Anywhere addresses use HTTPS; ML Kit uses HTTPS; Open Food Facts uses HTTPS) |
| Do you provide a way for users to request that their data is deleted? | **Yes**: in-app Settings > Privacy and backup > "Delete my account" (server account: deletes the account and all data tied to it on the server, then erases the phone) or "Delete all data on this phone" (phone-only profile); "Delete my synced data from the server" for synced data only; plus the web page `web/delete-account.html` (see ACCOUNT_DELETION.md) |
| Account creation (App content > Data safety > "Delete account URL") | The published URL of `web/delete-account.html` |

## Section 2: Data types

For every row: **Shared = No** (nothing is passed to third parties; ML Kit sends to Google as the
SDK provider, which Google counts as collection, not sharing). "Optional" = the user can use the
app without it.

| Category > Type | Collected | Optional? | Processed ephemerally? | Purposes | Why |
|---|---|---|---|---|---|
| Personal info > User IDs | Yes | Optional | No | Account management, App functionality | Username on the user's GymBuddy server (only when they create an account there) |
| Location > Approximate location | Yes | Optional | No | App functionality | Saved gyms' positions when the Gyms sync switch is on (off by default) |
| Location > Precise location | Yes | Optional | No | App functionality | Same as above (gym positions are precise). Travel time (off by default, user's own key) sends position to the provider the user picked: that is user-initiated sharing with a provider they chose |
| Health and fitness > Fitness info | Yes | Optional | No | App functionality | Workouts and sets, day marks, when the Workouts sync switch is on (off by default) |
| Health and fitness > Health info | Yes | Optional | No | App functionality | Food diary / calories when the Food diary sync switch is on (off by default) |
| Messages > Other in-app messages | Yes | Optional | No | App functionality | Feedback messages the user sends on purpose |
| Audio > Voice or sound recordings | Yes | Optional | No | App functionality | Voice notes attached to Feedback the user sends |
| Photos and videos > Photos | Yes | Optional | No | App functionality | Product label photos, only with "Share products with my server" on (off by default) |
| App activity > Other user-generated content | Yes | Optional | No | App functionality | Notes, sessions, exercises, machines, check-in text (each behind its own sync switch, off by default); food name check answers |
| App info and performance > Crash logs | Yes | Optional | No | Analytics (diagnostics) | Problem reports, only with consent (default "Ask each time"); ML Kit error codes |
| App info and performance > Diagnostics | Yes | **Required** (ML Kit) | No | Analytics | ML Kit performance metrics, sent by Google's library when label/barcode reading is used |
| Device or other IDs | Yes | **Required** (ML Kit) | No | Analytics | ML Kit per-installation id (not tied to the user) |

Not collected: name, email address (the optional Open Food Facts contact email goes only to Open
Food Facts in a user-initiated request), phone number, address, financial info, contacts,
calendar, SMS/call logs, web history, installed apps, advertising id, files and docs.

Encrypted backup (vault) content is end-to-end encrypted on the phone (PIN + object), the server
cannot read it: **not declared** (end-to-end encryption exemption).

## Section 3: Security practices shown on the store page

- Data is encrypted in transit: **No** (see above; do not claim it).
- Users can request data deletion: **Yes** (in the app and on the web page; deletion is immediate, no
  grace period; anonymous shared product data is kept because it is not linked to the user).
- Independent security review: **No**.
- Committed to the Play Families policy: **No** (not a children's app).

## Re-check before each release

- Any new network call or SDK? (`app/lib`: search for `http.`, `Uri.parse('https`; `app/android/app/build.gradle.kts` dependencies.)
- Any new sync category in `app/lib/sync_permissions.dart`?
- Problem report fields in `app/lib/diagnostics/diag_report.dart`.
