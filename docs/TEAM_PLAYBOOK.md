# Team Playbook: how we use Claude subagents on GymBuddy

Written so you (or a future Claude session on any laptop) can reuse the pattern. The main session acts as **project manager + reviewer**; subagents do the building.

## The pattern in one line
Write a shared contract first, split work by folder so agents never touch the same files, run them in parallel, then review and integrate yourself.

## Who gets what, and why
| Role | Model | Typical tasks | Why this model |
|---|---|---|---|
| Orchestrator / PM / reviewer | Sonnet (main session) | Writes the contract, splits work, reviews diffs, runs the end-to-end build and test, commits, reports | Cheap enough to stay in the loop all session; sees all context |
| App engineer | **Opus** | Flutter UI + local DB + sync + anything with tricky state, gestures, migrations, platform integration (GPS, installer, NFC) | Hardest code, hardest to verify without a device; a wrong design costs a 5-minute build to discover |
| Backend engineer | **Sonnet** | FastAPI endpoints, SQLite schema and migrations, auth, API tests | Well-specified by the contract, self-testable with HTTP calls, so a mid-tier model is enough |
| Tooling / docs | **Haiku** | PowerShell scripts, .gitignore, SETUP/CLAUDE docs, first-pass research | Mechanical, low-risk. **Always review its output** (see lessons) |

Rule of thumb: pick the cheapest model that can verify its own work. Use Opus where the cost of a wrong guess is high or the code can't be tested without a phone.

## Workflow for every feature
1. **Contract first.** Append a versioned addendum to `docs/CONTRACT.md` (data shapes, endpoints, UX rules, version number). This is the single source of truth all agents code against.
2. **Split by folder.** App agent owns `app/`, backend agent owns `server/`, tooling agent owns `scripts/` and docs. Tell each agent which folders it must NOT touch.
3. **Launch in parallel** in one message. Research tasks can run alongside builds.
4. **Demand verification in the prompt**: `flutter analyze` clean, `flutter test`, a debug build; for the server, tests against a temp DB on a different port.
5. **Short reports.** Ask for a final report under 100-150 words (files, results, deviations). This saves tokens.
6. **PM review.** Read the important code, run the real integration (setup, publish-apk, run server, hit endpoints), then commit.
7. **Human step last.** Only ask the user to touch the phone once everything verified on the laptop.

## Prompt template for a subagent
```
You are the <role> for GymBuddy v<version>. Read docs/CONTRACT.md (the 'vX ADDENDUM' is the source of truth).
Scope: ONLY <folder>. Do not touch <other folders>.
Build: <the feature, by reference to the contract>.
Verify: <exact commands>. Test data must not touch real data (use a temp DB / other port).
Process rule: never kill processes by image name; only stop PIDs you started. Do not run git.
Final report under N words: files, verification, contract deviations, what needs a real device.
```

## Lessons learned (real incidents on this project)
- **Sonnet's test cleanup ran `taskkill /IM python.exe`**, which also killed the user's running server and any other Python. Now every prompt has the "no kill by name" rule.
- **Haiku's scripts used `Join-Path a b c`**, which fails on Windows PowerShell 5.1. Also: `clean.ps1` only cleaned the repo root, and `run-server.ps1` could print a different IP than the QR code. The PM caught all of these by reading the code. Haiku is fine for boilerplate, but never ship its scripts unreviewed.
- **Haiku's research had unsourced numbers** (missing-data %, offline subset size, hour estimates) and blurred v2/v3 search. Spot-check key facts against the official docs before relying on them.
- **First Flutter build takes ~20 minutes** (NDK + build tools download). Later release builds ~5 minutes. Plan agent timeouts for that.
- **Release APKs are signed with a per-laptop debug key.** Two laptops produce APKs that cannot update each other. Create one shared release keystore before building on a second laptop (open TODO).
- Gestures (swipe-to-delete) were not discoverable. Always pair a gesture with a visible control.

## Token-saving habits
- Contract + short reports instead of long chat between agents.
- Agents write code to files; the PM reads only the key files (api, main, scripts), not everything.
- Keep this playbook and `CLAUDE.md` current so a fresh session can start from them rather than re-deriving context.
- Don't spawn an agent for a one-file fix; do it in the main session.
