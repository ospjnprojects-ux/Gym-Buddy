# Account and data deletion

Google Play rule (Data safety > "Delete account URL"): an app that lets people create an account
must (1) offer account deletion **inside the app** and (2) give a **web page** where people can ask
for deletion without reinstalling the app. Play Console asks for that page's URL.

## What exists (0.17.0 working tree, not yet in a published build)

| Situation | How data is deleted | Status |
|---|---|---|
| "Use without a server" (phone-only profile, Play build) | No account exists anywhere. Settings > Privacy and backup > **"Delete all data on this phone"** (type DELETE): Android clears the app's data (same as Settings > Apps > Gym Buddy > Storage > Clear storage) and closes the app. Uninstalling also works | Built; widget-tested; the Android "clear data" call is NOT yet tried on a phone |
| Account on a GymBuddy server: the account and everything tied to it | Settings > Privacy and backup > **"Delete my account"** (type DELETE + password): `POST /api/me/delete-account`, then the phone is erased as above | Built; server conformance + unit tests pass; widget-tested; not yet tried on a phone |
| Account on a GymBuddy server: only the synced data | Settings > Privacy > "Delete my synced data from the server" (`POST /api/me/purge`); the account stays | Works (older feature) |
| Server owner deletes someone's account | `gymbuddy users delete <name>` (CLI), `POST /admin/users/{uid}/delete`, `/control/users/{uid}/delete` (level FULL) | Built; tested. No button in the Windows control panel yet |
| Encrypted backup only | The server route `DELETE /api/vault` exists; "Delete my account" deletes the backup too. A separate "Delete my backup" button is still missing | Gap (minor, not a Play requirement) |

## What "Delete my account" deletes (server side, `server/account.py`)

Immediate and final: there is **no grace period** (the password and the typed word DELETE are the
safety net). One database transaction with SQLite `secure_delete` on, then the files.

| Deleted | Kept (and why) |
|---|---|
| The account row (username, password hash, contribution counters), every login token and device row | Shared product database (products, photos, label reading results): it never records who contributed what, so nothing can be traced to the account |
| Synced workouts, sessions/routines, notes, gyms/locations, day marks, machines, exercises, food diary, feedback | Label-reading corrections: stored without user or device by design |
| Feedback voice notes and any other media files (`media/<user>/`) | Ingredient / dish reference data (owner's reference data, not personal) |
| The encrypted backup (items, media files `vault/<user>/`, PIN recovery package) | Logs: they never contain user ids, usernames, bodies or passwords |
| Problem reports sent from the account's devices (reports from devices signed out long ago carry no link to anyone and expire after 90 days) | The MCP call log on the server PC (`mcp_log.jsonl`) may name a username in a tool-argument summary; the owner can delete that file |
| Food name check answers | |
| The username inside a used invite (the invite stays "used") | |
| The same rows inside every database backup (`backups/gymbuddy-*.db`) and the one-time migration copies (`gymbuddy.db.bak-vNN`) | Migration copies older than accounts (`.bak-v02`) hold rows that cannot be attributed; the owner can delete them |

Safety rules:
- The phone route only ever deletes the caller's own account (the account comes from the login token;
  another user's password does not work). Rate limit: 5 tries per account per 15 minutes (also from
  the server PC) plus 20 calls per address per hour.
- Phone accounts have no admin role: the server owner's power comes from the admin token on the server
  PC and from control-panel operators, which are separate and never deleted here. So deleting accounts
  can never lock the owner out. One related rule: after the **last** account is deleted, the "first
  account is always allowed" registration bypass does not come back (settings `accounts_existed`), so a
  stranger cannot become the first account of an emptied server.
- An audit line "account deleted by the account holder / server owner: N rows, M files, K backups
  cleaned" goes to the server log, without any name or id.
- Files that cannot be removed right away (Windows: a file still open) are listed in
  `pending_deletes.json` and removed after the next deletion or server start.
- A repeat of the call answers 401 (the login token went with the account). The app then offers
  "Erase this phone anyway".

## Web page

Ready to publish: `docs/play-store/web/delete-account.html` (self-contained, no scripts) and
`docs/play-store/web/privacy.html` (built from PRIVACY_POLICY.md). Replace the [PLACEHOLDERS]
(contact email, developer name, URLs, date), publish both (for example GitHub Pages), then paste the
URLs into Play Console > App content > Data safety > "Delete account URL" and > Privacy policy.

The page explains: phone-only users have no account; in-app deletion steps; deletion without the
app (ask the server's operator, or run `gymbuddy users delete <name>` on your own server, or email
the contact for a developer-run server); what is deleted and kept; that Gym Buddy is open source and
self-hosted, so the data lives on the user's own server.
