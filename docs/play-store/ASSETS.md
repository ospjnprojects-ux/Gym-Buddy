# Store graphics

Play Console > Grow users > Store presence > Main store listing > Graphics.

| Asset | Required | Size / format | Status | File |
|---|---|---|---|---|
| App icon | Yes | 512 x 512 px, 32-bit PNG, max 1 MB, full square (Play rounds it) | **Ready** | `assets/icon-512.png` |
| Feature graphic | Yes | 1024 x 500 px, JPG or 24-bit PNG (no transparency), max 15 MB | **Ready** | `assets/feature-graphic-1024x500.png` |
| Phone screenshots | Yes, 2 to 8 | JPG or 24-bit PNG, each side 320 to 3840 px, long side at most 2x the short side; for promotion at least 4 at 1080 px or more | **Missing** | - |
| 7-inch / 10-inch tablet screenshots | Only if the app is offered for tablets | same rules | Skip (phone app) | - |
| Promo video | No | YouTube URL | Skip | - |

Both ready graphics come from the app's own launcher icon (`app/assets/icon/`) and are made by
`assets/make_graphics.py` (Python + Pillow): `python docs/play-store/assets/make_graphics.py`.

## Screenshots: how to take them

No phone was connected over adb on 2026-12-02, so none were taken. Also, the project rule is
that agents do not take screenshots of the owner's phone. The owner or the team takes them:

1. Install the play build on a phone (internal testing track, or `bundletool` from the .aab).
2. Tap "Use without a server", add a little sample data (a session with 3 exercises, a workout,
   two food entries).
3. Take screenshots (power + volume down). Suggested 6, in this order:
   1. Today: a session running set by set
   2. Progress: streak and the week
   3. Food: diary of the day with calories and protein
   4. Label/barcode scan result
   5. Reminders / home-screen widgets
   6. Settings > Privacy ("What can leave this phone")
4. Play refuses screenshots whose long side is more than twice the short side. The Samsung
   screen is 1080 x 2340 (ratio 2.17), so crop each one to 1080 x 2160 (cut the status bar and
   a little of the bottom) or place it on a 1080 x 1920 canvas.
5. Use only sample data; no real names, places or the server address.
