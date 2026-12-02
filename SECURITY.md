# Security policy

## Reporting a vulnerability

**Please do not report security problems in public issues, pull requests or discussions.**

Report them privately through GitHub:

1. Open the repository's **Security** tab.
2. Choose **Report a vulnerability** (GitHub private vulnerability reporting / security advisories).
3. Describe the problem, the affected component (phone app, server, control panel, deploy kit), the
   version or commit, and the steps to reproduce. Use test data only: never attach real backups,
   databases, tokens, logs from a real server, or anyone's personal data.

If that button is missing, open a public issue that says only "please contact me about a security
issue" (no details) and a maintainer will reach out.

What to expect: an acknowledgement within 7 days, an assessment and a plan within 30 days, and credit in
the advisory and release notes if you want it. Please give us reasonable time to release a fix before
you disclose details publicly.

## Supported versions

Only the latest release of the phone app and the latest commit of the server on the default branch get
security fixes. Self-hosters should update their server when a security release is announced.

## Scope

In scope:

- The **server** (`server/`): authentication, sessions and device tokens, the `/admin` API (must only be
  reachable from loopback with the admin token), the control API and device pairing, rate limits, upload
  and quota handling, path handling, redaction of diagnostics reports and logs, tunnel and proxy handling.
- The **phone app** (`app/`): the end-to-end encrypted backup (vault), the recovery phrase and PIN +
  object recovery, local storage of tokens, the self-updater (sideload build: checksum and signature
  checks), QR connect.
- The **control panel** (`desktop/`) and the **CLI**: admin token handling, session storage.
- The **deploy kit** (`deploy/`): service hardening, file permissions, update and rollback scripts.

Out of scope:

- Problems that need an attacker who already controls the server machine or an unlocked phone.
- Running the server on the open internet over plain HTTP against the documentation's advice (use a
  tunnel or Tailscale; see `docs/DEPLOY_JETSON.md`).
- Third-party services (Open Food Facts, Google ML Kit, Cloudflare, Tailscale) themselves; report those
  to their owners.
- Denial of service by a user who is already allowed to use the server, beyond the documented quotas.

## What GymBuddy is designed to protect

- **Your data stays yours.** The phone app works fully offline; the server is optional and self-hosted.
- **End-to-end encrypted backup.** Vault items and media are encrypted on the phone before they are sent;
  the server stores bytes it cannot read. Keys come from a 24-word recovery phrase (or PIN + object
  recovery) and never leave the phone in readable form. Threat model: `docs/SECURITY.md`.
- **Readable by the server only on purpose:** account names and password hashes, sync metadata, product
  barcodes/photos the user chooses to share, feedback, food-name corrections, and diagnostics reports,
  which are redacted on the phone and again on the server (no paths, addresses, tokens, barcodes,
  e-mail addresses or user text).
- **Admin access is local only.** The `/admin` API answers only to loopback callers with the admin
  token; requests that came through a proxy or tunnel are refused.
- **No secrets in the repository.** Signing keys, tokens and server data are excluded by `.gitignore`;
  see `docs/REPO_AUDIT.md` and `docs/CONFIGURATION.md`.
