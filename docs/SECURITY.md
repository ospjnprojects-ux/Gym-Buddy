# GymBuddy security: encrypted backup (0.13.0) and PIN + object recovery (0.13.1)

This is the threat model and the data formats of the encrypted backup ("vault"). It is the contract (ADDENDUM Z) written as a reference. The server half is implemented in `server/vault.py`; the phone half (`lib/vault/`) is built separately and must match the formats below.

## In one paragraph

The phone makes a secret key, encrypts every item itself, and sends only scrambled bytes. The server stores those bytes and cannot read them: it never receives the key, the 24 recovery words, or any plaintext, and it has no endpoint that could. Someone who steals the server's disk, its database, its backups, its logs, or who listens on the public Funnel URL learns how many items a user has, how big they are and when they arrived, and nothing about what they contain.

## Who and what we defend against

| Threat | Result |
|---|---|
| Stolen server disk, database file, backup copy, or log files | Ciphertext only. No keys, no plaintext, no item meaning. |
| Someone tapping the public Funnel URL (network eavesdropper, curious tunnel operator) | Sees the same ciphertext the server sees, plus TLS metadata. Cannot decrypt. |
| A curious or hacked server (malicious code on the server host) | Can delete or withhold data, can serve old blobs. Cannot read, and cannot forge or swap items without detection (see AAD below). |
| A tool or AI agent connected through the MCP server | `vault_stats` returns numbers only. Nothing in MCP can select a blob, item id or media id. |
| A stolen but still-signed-in phone | Out of scope here (separate app-lock work). "Sign out this phone" revokes that phone's server access at once; it does not wipe the phone. |
| User loses the phone AND has no PIN+object AND no 24 words | The data is gone. The server cannot recover it, by design. |
| Compromised phone OS or malware with root | Out of scope. |

## What the server can and cannot see

Can see (accepted leaks):
- That a user has N items, their sizes (ciphertext length), and the time each arrived (`received_at`, `last_upload_at`).
- Media file count and sizes, and when they arrived.
- Which devices (name the phone chose, created and last seen times) are signed in.
- Account name, IP addresses of requests (rate limiting only; not stored with vault data), request timing.

Cannot see:
- Any content: workouts, weights, notes, food, photos, voice, reminders, settings.
- What kind (category) an item is. Item ids are opaque HMAC outputs; the server cannot link an id to a category, and tombstones (deletes) look like any other item.
- The key, the recovery words, the key-check plaintext, or anything derived from them.
- Whether an item is newer than another in the user's own sense. The server only keeps the latest blob per id and a server-assigned `seq`; the phone resolves last-write-wins from the timestamps inside the ciphertext.

Things that stay readable on purpose, outside the vault: feedback messages (the user sends them to the server owner), the shared anonymous product database, and old plaintext rows already synced before 0.13.0 (these stay until the user chooses "Delete my old readable data from the server", with a confirm; never automatic).

## Cryptography (phone side; the server never runs any of it)

- Master key MK: 32 random bytes from the OS CSPRNG, generated on the phone when backup is turned on. Never sent, never logged. Stored on the phone wrapped by a non-exportable Android Keystore key.
- Recovery phrase: 24 BIP-39 English words encoding MK (256-bit entropy plus 8-bit checksum). Shown once on a screenshot-blocked screen, confirmed with a 3-word quiz.
- Sub-keys by HKDF-SHA256 from MK with distinct labels: record key, media key, id-MAC key, key-check key. MK is never used directly.
- Items: AES-256-GCM, random 96-bit nonce per item. Envelope `{v:1, n, ct}`. AAD = `userId | itemId | version`, so a ciphertext cannot be moved to another record or another user without failing authentication. The plaintext JSON inside carries `{type, id, updated_at, deleted, data}`.
- Server-visible item id = `HMAC-SHA256(idKey, type|id)`, encoded; stable and opaque.
- Media: chunked AES-GCM (64 KiB chunks, nonce = random file prefix + chunk counter, AAD includes chunk index and a final-chunk flag, so truncation and reordering are detected), streamed, resumable.
- Key check: an encrypted known constant stored as an ordinary item under a fixed opaque id, so a new phone can verify the typed words before downloading everything.
- Audited primitives only, no home-made crypto, constant-time comparisons, known-answer tests.

## What the server stores and enforces

Tables (SQLite): `vault_items(user_id, item_id, seq, size, received_at, blob)` with one row per `(user_id, item_id)`; `vault_meta(user_id, last_seq, last_upload_at)`; `vault_media(user_id, id, bytes, created_at)`; `devices(id, user_id, name, created_at, last_seen_at, revoked_at)`. Media files: `<data>/vault/<user_id>/<id>` (partial uploads as `.<id>.part`).

- Upsert: the newest upload of an id replaces the old blob and gets a new, higher per-user `seq`.
- `seq` is per user and never goes backwards, even after a purge.
- Limits: 100 items per request, 1 MiB per item (decoded), 24 MiB request body for items, 256 MiB per media file, 65 MiB per media request, per-user quota 2 GiB (items plus media, env `GYMBUDDY_VAULT_QUOTA`), per-IP and per-user rate limits.
- Ids are validated as `[A-Za-z0-9_-]{8,128}` before touching a path (no traversal).
- Logging: item and media ids never appear in log lines (`/api/vault/media/*` is what the access log and the control logs show); the server never logs blobs or request bodies.
- Device sessions: every login creates a device row. `DELETE /api/devices/{id}` (user) or `POST /admin/devices/{id}/revoke` (owner) makes that device's token answer `401` with `error: "device_revoked"`. Password reset or disabling an account ends all sessions.
- Admin endpoints are loopback only, behind the admin token, and refuse proxy headers (unchanged rule). They return counts and bytes only.
- The server exposes no endpoint that takes or returns the master key, the 24 words, a PIN or an object. The only recovery routes are the guard routes described in the next section; a test lists the route table to keep it that way.

## How to verify it yourself

1. Run `server\.venv\Scripts\python.exe server\tests\test_vault.py`. It encrypts a known marker string with a random key, uploads it as an item and as media, then asserts the marker appears nowhere: not in the database file, not in the vault folder, not in any HTTP response, not in the in-process log buffer, and not in the access log or `/admin/logs` of a real server started on port 8022. A positive control proves the scanner finds a planted marker.
2. Open `gymbuddy.db` in any SQLite viewer and look at `vault_items.blob`: random-looking bytes.
3. In the app, "Prove it is scrambled" shows one item readable on the phone next to the bytes the server received.
4. The Data activity screen lists every send (time, counts, bytes, address, result). With backup off, no request to `/api/vault` happens (covered by a phone test).

## Operating rules

- Back up the phrase on paper. If both the phone and the words are lost, nothing can restore the data, including the server owner.
- Do not expose `/admin` through a tunnel; do not put keys, tokens or the admin token in the repo or in chat.
- Old plaintext rows and feedback are not covered by this encryption; see above.

## PIN + object recovery (0.13.1, ADDENDUM Z2)

Default recovery for a lost phone: the user remembers a 6-digit PIN and one OBJECT (picture + word) shown at setup, and practises both. The 24 words stay as an optional "maximum security" extra.

### Design

- Phone: `secret = PIN + "|" + object`; `Argon2id(secret, salt, params)` gives 64 bytes, split by HKDF into `authToken` (label `recovery/auth`) and `wrapPart` (`recovery/wrap`). `wrapKey = HKDF(wrapPart || S, "recovery/final")`; `blob = AES-256-GCM(wrapKey, MK)`, AAD = `userId|version|params`.
- Server (`vault_recovery`, one row per user) stores: `scrypt(authToken)` (never the token), the public `salt` and `params`, a random 32-byte secret `S`, the opaque `blob`, `SHA-256(proof)`, `version`, the failure counter and `locked_until`. `S` is released only after the correct `authToken`.
- `proof = HKDF(MK, "recovery/proof")` is held by phones that have the key. Replacing or deleting an existing package requires it (constant-time compare), so a stolen login token cannot overwrite or delete the package.
- `S` is chosen by the phone and sent in `PUT` (needed to wrap before upload). If omitted, the server generates one and returns it, and the phone must then re-wrap and replace using the proof.
- Online guessing is throttled by an escalating lockout: 5 wrong tries lock 1 min, 7 lock 10 min, 9 lock 1 h, 12 lock 24 h, 20 lock permanently until the owner unlocks from the server PC (`POST /admin/vault/{user}/recovery/unlock`, loopback + admin token). Tries in between are free. A correct token during a lock is refused too. A success resets the counter. Guesses are serialised under the server lock so the counter cannot be raced.
- Wrong PIN and wrong object give the identical answer (the server cannot tell them apart anyway; both are inside one Argon2 input).
- The server never logs tokens, proofs, blobs or `S`; error bodies never echo submitted values; request bodies are never logged. Admin stats expose only `exists` and `locked`. MCP tools cannot read any of it.

### What an attacker gets, honestly

| Attacker | Result |
|---|---|
| Steals only the blob (e.g. an old export) | Useless without `S`. |
| Steals the server disk (database) | Gets `S`, the salt, the params, the blob and `scrypt(authToken)`. Can guess offline: about 10^6 PINs times 703 objects = about 2^29.4 candidates, each costing one slow Argon2id (about 1-2 s on a phone, faster on a GPU rig). Feasible for a determined attacker with a lot of computing time. The optional 24 words (a full 256-bit key) remove this risk. |
| Has a stolen login token, guesses online | Rate-limited by the ladder; 20 wrong tries lock the package until the owner unlocks it. |
| Has a stolen login token, wants to destroy recovery | Cannot replace or delete it (needs the proof). But they CAN burn the 20 tries and lock the owner out of recovery until the owner uses the admin unlock or a phone that holds the key replaces the package. This denial of service is accepted and recoverable. |
| Malicious server operator | Sees `S` and can run the same offline guessing as a disk thief; can also withhold or serve old packages. The same limit applies. |
| Phone thief with an unlocked phone | Out of scope (app lock); "Sign out this phone" revokes server access. |

Limits to say plainly: the strength is 6 digits plus one of 703 objects (about 29.4 bits in all), protected by a slow hash and a server secret. It is a convenience tradeoff, not a high-entropy secret. If the user forgets the PIN or the object and has no phone that holds the key and no 24 words, the data is lost; the server cannot help.

### Server API (all Bearer; same rate limits as the vault)

- `PUT /api/vault/recovery` body `{salt, params, authToken, blob, proof, secret?, new_proof?}` (all binary values base64). Creates (needs `proof`) or replaces (`proof` must match the stored one; `new_proof` optionally rotates it). Replace resets the counter and any lock. Response `{version}` (plus `secret` if the server generated it). Errors: 400 `bad_body|bad_params|bad_secret|bad_proof|proof_required`, 403 `bad_proof`.
- `POST /api/vault/recovery/unlock` body `{authToken}` returns `{salt, params, blob, secret, version}`; `401 {error:"wrong_pin", fails, retry_after, permanent}`; `429 {error:"locked", retry_after, permanent, fails}`; `404 {error:"no_recovery"}`. For a permanent lock `retry_after` is `null` and `permanent` is `true`.
- `GET /api/vault/recovery/status` returns `{exists, version, salt, params, locked_until, fails, retry_after, permanent}`. `salt` (base64) and `params` (object) are the public Argon2 inputs a new phone needs before it can compute the authToken; they are present only when a package exists. Status never returns the authToken, the blob, S or the proof. With no package: `{exists:false, version:0, locked_until:null, fails:0, retry_after:0, permanent:false}`.
- `DELETE /api/vault/recovery` body `{proof}` returns `{ok:true}`. Purging the vault (`DELETE /api/vault`) does not delete the package.

### How to verify

`server\.venv\Scripts\python.exe server	ests	est_recovery.py` checks the ladder with a patched clock, permanent lock and admin unlock, proof-gated replace and delete, no oracle, no secret in responses, logs (including a real uvicorn on port 8023) or the database (the authToken and proof appear only as hashes; `S` is stored in clear by design), migration of a 0.13.0 database, and the route table.
