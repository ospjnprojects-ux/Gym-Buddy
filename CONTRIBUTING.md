# Contributing to GymBuddy

Thank you for helping. GymBuddy is an open-source project from Panchajanyam: an offline-first gym and food
companion for Android with an optional self-hosted server. This page explains how to get set up, what
we expect in a change, and the privacy rules every contribution must follow.

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Before you start

- Look for an existing issue, or open one (bug report or feature request) so we can agree on the
  approach before you spend time on a large change.
- Security problems: **do not** open a public issue. See [SECURITY.md](SECURITY.md).
- Licence: GymBuddy is released under the [Apache License 2.0](LICENSE). By submitting a contribution you
  agree that it is licensed under the same terms (Apache-2.0, section 5).

## Setting up

Read [docs/TEAM_GUIDE.md](docs/TEAM_GUIDE.md) for the full setup. In short:

| Part | Needs | Commands |
|---|---|---|
| Server (`server/`) | Python 3.11 | `python -m venv server/.venv`, `server/.venv/Scripts/pip install -r server/requirements.txt` (Linux/macOS: `.venv/bin/pip`) |
| Phone app (`app/`) | Flutter stable, Android SDK, Java 17 | `cd app && flutter pub get && flutter analyze` |
| Control panel (`desktop/`) | Flutter stable on Windows | `cd desktop && flutter pub get && flutter analyze` |

On Windows, `scripts\setup.ps1` does all of the above. All settings are environment variables with safe
defaults: see [docs/CONFIGURATION.md](docs/CONFIGURATION.md). Nothing requires a private key, account or
network address to build and test.

**Never run tests against a real server or a real data folder.** Every test suite here starts its own
throw-away server on a spare port with a temporary data folder.

## Tests

| What | Command |
|---|---|
| Server tests | `server/.venv/Scripts/python.exe server/tests/test_<name>.py` (plain scripts; each prints a summary) |
| API conformance (black box) | `server/.venv/Scripts/python.exe tests/conformance/run.py` (or `scripts\run-conformance.ps1`) |
| App static check | `cd app && flutter analyze` (must be clean) |
| App unit, widget and golden tests | `cd app && flutter test` |
| Control panel | `cd desktop && flutter analyze && flutter test` (Windows) |

Golden images are rendered on Windows with real fonts (`FLUTTER_ROOT`). If your change alters a screen,
update the goldens with `flutter test --update-goldens <test file>`, look at the new images, and say in
the pull request which ones changed and why.

Continuous integration (`.github/workflows/ci.yml`) runs the server tests, the conformance suite and
`flutter analyze` for the app and the control panel on every push and pull request.

## Making a change

1. Fork the repository and create a branch from `main`.
2. Keep changes focused: one feature or fix per pull request.
3. Follow the existing style. Dart: `flutter analyze` clean, `flutter_lints`. Python: standard library
   first, small modules, no new dependency without a reason in the pull request.
4. If you change the server API, update `docs/api/SPEC.md` (and `docs/api/openapi.json` with
   `tests/conformance/tools/make_openapi.py`) and add or adjust a conformance test.
5. If you change a database schema, add a migration (never edit an old one) and bump the version.
6. Add tests for new behaviour and for every bug fix.
7. Write user-facing text in plain, short English.
8. Fill in the pull request template.

## Privacy rules (these are hard rules)

GymBuddy handles health, food and location data. In code, tests, docs, screenshots and issues:

- **No real personal data.** No real names, e-mail addresses, phone numbers, workout, food or health
  logs, voice notes, photos, locations, phone serial numbers, home network addresses, tailnet names or
  tokens. Use `example.com` addresses, documentation IP ranges (`192.0.2.x`, `198.51.100.x`,
  `203.0.113.x`) or generic private ones (`192.168.1.x`, `10.0.0.x`), `laptop.tail1234.ts.net`, and
  obviously fake tokens.
- **Never log** request bodies, tokens, barcodes, vault ids, PIN material or tunnel addresses. Diagnostics
  must go through the redaction functions (`app/lib/diagnostics/redact.dart`, `server/reports.py`).
- **The vault stays end-to-end encrypted.** Do not add any server feature that needs to read vault content.
- **No new network calls or SDKs** in the app without discussing them first: they change the app's
  privacy disclosures (`docs/play-store/DATA_SAFETY.md`).
- Never commit anything from a server's data folder, signing keys, `key.properties`, `.env` files or
  APK/AAB builds. `.gitignore` blocks the usual names; double-check `git status` before committing.

## Third-party code and data

If you add a dependency, model, font, icon, sound, data set or quotation, add it to
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) with its source and licence. Only add material whose
licence allows redistribution in an open-source project, and keep any attribution the licence requires.
