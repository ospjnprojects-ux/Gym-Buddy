# Repository audit before the first GitHub push (2026-12-02)

Scope: everything in the GymBuddy folder and the whole local git history (129 commits on `master`,
branch `wip/0.13.1-recovery-ui`), checked before pushing to
`https://github.com/ospjnprojects-ux/Gym-Buddy.git`. This file lists **paths and kinds only**, never
secret values.

## 0. Headline

1. **Do not push the existing history.** Earlier commits contain the owner's real data (database backups,
   encrypted vault files, voice-note/photo media, product photos, a server log with home-network
   addresses, and a real Tailscale machine name in an old doc). Removing files now does not remove them
   from history. Push **one fresh commit** with today's cleaned tree (procedure in section 6).
2. **The GitHub repo is PUBLIC** (checked anonymously: visibility "public", empty, default branch `main`).
   Anything pushed is readable by anyone. Making it private is the owner's call (recommended until the
   items in section 3 are cleaned).
3. **No passwords, API keys, private keys or signing keystores were found** in the current files or in any
   commit of the history (pattern search for common key formats, `storePassword`, private-key blocks,
   the live admin token compared without printing it: 0 hits).

## 1. Never in git (now ignored; already-tracked ones untracked with `git rm --cached`, files kept on disk)

| Category | Paths | State before | Now |
|---|---|---|---|
| Live database + copies | `server/data/gymbuddy.db`, `server/data/gymbuddy.db.bak-v02..v08, v13` (tracked!), `bak-v17`, `server/data/backups/*.db` | 8 backups **tracked**, others ignored | all ignored, tracked ones untracked |
| Encrypted vault (user backup blobs) | `server/data/vault/<user>/...` | 5 files **tracked**, ~12 new untracked (one 80 MB) | ignored + untracked |
| Media (voice notes / photos) | `server/data/media/<user>/...` | 11 files **tracked** | ignored + untracked |
| Product photos | `server/data/products/<barcode>/*.jpg` | 6 files **tracked** | ignored + untracked |
| Logs | `server/data/server.out.log` (7.6 MB, **tracked**, contains LAN addresses), `server/data/logs/*.jsonl` | tracked / untracked | ignored + untracked |
| Server state | `server/data/settings.json`, `version.json`, `release_history.json` (tracked), `server.pid`, `admin_token` | partly tracked | ignored + untracked |
| Secrets | `server/data/admin_token` (secret), `server/data/pairing-qr.png` (pairing QR carries a token; was NOT ignored) | ignored / not ignored | ignored |
| Published APK | `server/data/apk/gymbuddy.apk` (115 MB, over GitHub's 100 MB limit) | ignored | ignored |
| Signing | `*.jks`, `*.keystore`, `key.properties`, `local.properties`, Play service-account JSON | none present in repo or history; the sideload build uses the laptop's Android debug key (outside the repo) | ignored at root as well |
| Env / tunnel secrets | `.env*`, `*.env` (except `*.env.example`), `.cloudflared/`, `cloudflared-*.json`, `tailscale-authkey*` | none present | ignored |
| Build output | `app/build/` (~6 GB), `desktop/build/`, `.dart_tool/`, `.gradle/`, `.kotlin/`, `*.apk`, `*.aab`, `*.pdb` (`desktop/windows/flutter/ephemeral/flutter_windows.dll.pdb` 240 MB) | ignored (except `.kotlin/`, `*.pdb` at root) | ignored |
| Virtual envs | `server/.venv/`, `tools/label_bench/.venv/` | ignored | ignored |
| Test junk | `app/test/failures/` (golden failure PNGs; 76 tracked + ~190 new) | **tracked** | ignored + untracked |
| Big third-party binary | `tools/cloudflared/cloudflared.exe` (52.8 MB; GitHub warns above 50 MB) | **tracked** | ignored + untracked; download note in `tools/cloudflared/README.md` |
| ML models | `tools/label_bench/models/**/u2net.onnx` (168 MB), `isnet-general-use.onnx` (170 MB) | ignored | ignored (`*.onnx` at root too); how to get them: `docs/DEPLOY_JETSON.md` section 13 (sha256 recorded). Git LFS not needed. |
| Benchmark photos/outputs | `tools/label_bench/photos/`, `raw/`, `out/` | ignored | ignored |

111 index entries were untracked in total (`git diff --cached --stat` shows them as deletions; the files
are still on disk). Files over 50 MB that remain in the to-be-pushed tree: **none** (largest: a 0.93 MB
golden PNG).

## 2. Git history (why a fresh first commit)

Ever committed (still inside old commits even after untracking):

- `server/data/gymbuddy.db.bak-v02..v08, v13` - database snapshots with the owner's personal workout and
  account data (password hashes included)
- `server/data/vault/<user>/*` (encrypted, but still the owner's data), `server/data/media/<user>/*` (11 files),
  `server/data/products/*` (6 photos), `server/data/server.out.log`, `settings.json`, `version.json`,
  `release_history.json`
- 188 distinct `app/test/failures/*` images (junk, size only)
- `tools/cloudflared/cloudflared.exe` (53 MB) - bloats every clone
- an old `docs/STATUS.md` (commits `808beb8`, `eb7e791`, removed in `4d6c6af`) containing the owner's real
  Tailscale machine name
- Local pack size today: ~236 MB (`git count-objects -vH`), mostly the above

Not found anywhere in history: keystores, `key.properties`, `.env` files, the live admin token, API keys.

## 3. Personal details still in tracked files (owner decision; NOT changed by this audit)

These files are in other agents' areas or are project records, so they were left alone. With a public
repo, the owner should decide whether to scrub them before the first push:

| File | What | Suggestion |
|---|---|---|
| `docs/HANDOFF.md` | owner's e-mail address, Windows user name, phone model and **adb serial number**, a home LAN address, notes about the owner's habits | remove those lines or keep this file out of the public repo |
| `docs/OPEN_FOOD_FACTS.md` | owner's e-mail as an example User-Agent contact | replace with a project contact address |
| `app/test/diag_redact_test.dart` | owner's e-mail and a home LAN address used as redaction test input | replace with fake values (`someone@example.com`, `192.168.1.23`) |
| `server/tests/test_reports.py` | home LAN address, a Tailscale tailnet id fragment and a phone model as redaction test input | same; confirm whether the tailnet id is real |
| `app/test/diag_*_test.dart`, `server/tests/test_v101.py` | phone model / Windows user name in test strings | low risk, optional |
| many tests and `docs/CONTRACT.md` | private 192.168.x.x addresses | harmless (not reachable from the internet) |
| `tools/label_bench/truth.json`, `results.json` | barcodes and label text of products the owner bought | low risk (public packaging); keep or drop as the owner prefers |
| `CLAUDE.md`, `docs/TEAM_PLAYBOOK.md`, `docs/CONTRACT.md` | internal AI-assisted workflow notes | not secret; owner's choice |

## 4. What this audit changed

- Root `.gitignore` rewritten (data, secrets, builds, test junk, big binaries, models, IDE files).
- `git rm --cached` for the 111 tracked entries listed in section 1 (nothing deleted from disk).
- New: `.gitattributes` (LF endings for Linux deploy files), `.dockerignore`, `README.md`,
  `docs/TEAM_GUIDE.md`, `docs/DEPLOY_JETSON.md`, `docs/REPO_AUDIT.md`, `tools/cloudflared/README.md`,
  `deploy/jetson/**`.
- `git remote add origin https://github.com/ospjnprojects-ux/Gym-Buddy.git` (the `gitsync` remote is kept).
- Nothing committed, nothing pushed.

## 5. Proposed first commit

- **~1,125 files, ~35 MB raw, ~27 MB compressed** (zlib estimate; the real push will be close to this).
  Measured 2026-12-02 with `git ls-files -co --exclude-standard` (tracked + new, minus ignored), so it
  includes the other agents' current work in `app/`, `docs/play-store/`, `docs/api/`, `tests/conformance/`.
- Biggest parts: `app/test` 23.9 MB (409 files, golden PNGs), `desktop/test` 3.6 MB, `app/lib` 3.0 MB,
  `app/assets` 0.8 MB, `server/tests` 0.5 MB, `docs/food` 0.4 MB, `docs/api` 0.3 MB.
- Not pushed: branch `wip/0.13.1-recovery-ui` and all old history.

## 6. Push procedure for the project manager (after review)

Run from the GymBuddy folder. This makes ONE parentless commit with exactly the reviewed tree and pushes it
as `main`, without touching the working folder (other agents' files stay as they are):

```powershell
git status                                   # review; nothing under server/data, no keystores
git add -A
git update-index --chmod=+x deploy/jetson/install.sh deploy/jetson/update.sh deploy/jetson/backup.sh deploy/jetson/healthcheck.sh deploy/jetson/gymbuddy-cli.sh
git commit -m "Release prep: untrack private data, add README, team guide, Jetson deploy kit"
# The public commit must NOT carry a personal name/e-mail: set a neutral identity for this one commit
# (for example the organisation's GitHub "noreply" address or a company address).
$env:GIT_AUTHOR_NAME = "Panchajanyam"; $env:GIT_AUTHOR_EMAIL = "<org noreply or company address>"
$env:GIT_COMMITTER_NAME = $env:GIT_AUTHOR_NAME; $env:GIT_COMMITTER_EMAIL = $env:GIT_AUTHOR_EMAIL
$c = git commit-tree "HEAD^{tree}" -m "GymBuddy: initial public import"
git cat-file -p $c                           # check the author/committer lines before pushing
git ls-tree -r --name-only $c | Select-String -Pattern '^server/data/|test/failures/|\.jks$|\.keystore$|key\.properties|\.db$|(^|/)\.env$|\.onnx$|\.apk$|\.aab$'   # must print NOTHING
git ls-tree -r -l $c | Sort-Object { [long](-split $_)[3] } | Select-Object -Last 5    # biggest files, all small
git push origin "${c}:refs/heads/main"       # Git Credential Manager opens a GitHub sign-in the first time
```

Afterwards, to work on the public history locally: `git fetch origin` then `git switch -c main origin/main`
(the files are identical, so nothing on disk changes). `master` keeps the full private history on the
GitSync drive only. Never `git push origin master` and never `git push --all origin`.

Credentials: no `gh` CLI on this laptop; Git uses **Git Credential Manager** (system config), which will
ask to sign in to a GitHub account with **write access** to `ospjnprojects-ux/Gym-Buddy` on the first push.

## 7. Open-source scrub (2026-12-02, after the owner decided the repo is public)

The items in section 3 were cleaned (kinds only listed here):

- `docs/HANDOFF.md` rewritten as a generic contributor status page. The owner's original working notes were
  moved to `private/HANDOFF.owner-notes.md`, which is git-ignored (`private/`, `*.private.md`).
- E-mail address, Windows user name / profile paths, home LAN address, a tailnet-style name, a real phone
  model, a real account/vault id, replaced with fake values in: `docs/OPEN_FOOD_FACTS.md`,
  `docs/play-store/SIGNING.md` (paths now `%USERPROFILE%\...`), `app/test/diag_redact_test.dart`,
  `app/test/diag_ui_test.dart`, `app/test/diag_golden_test.dart` (+ 4 regenerated goldens),
  `server/tests/test_reports.py`, `server/tests/test_v101.py`, `tests/conformance/test_09_reports.py`.
- New community files: `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `THIRD_PARTY_NOTICES.md`,
  `docs/CONFIGURATION.md`, `.github/` (issue and PR templates, CI workflow), `tools/label_bench/requirements.txt`.
- `LICENSE` (Apache-2.0) and `NOTICE` added after the owner chose the licence.
- A full re-sweep was done on a fresh, separate copy of the to-be-pushed files (see the release report).
