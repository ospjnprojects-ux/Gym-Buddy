# cloudflared (not stored in git)

`cloudflared.exe` (about 53 MB) is a third-party program from Cloudflare. It is not kept in git
(too big, and it is not our code). The server's "Public" tab, `gymbuddy tunnel start` and
`start-tunnel.cmd` look for it here: `tools\cloudflared\cloudflared.exe`
(or wherever the environment variable `GYMBUDDY_CLOUDFLARED` points).

To get it on Windows:

1. Open https://github.com/cloudflare/cloudflared/releases (Cloudflare's official page).
2. Download `cloudflared-windows-amd64.exe` from the newest release.
3. Rename it to `cloudflared.exe` and put it in this folder.
4. Check: `tools\cloudflared\cloudflared.exe --version` prints a version.
   (The owner's laptop had version 2026.10.4 when the repo was set up.)

On Linux (Jetson) install Cloudflare's own package instead, or use Tailscale; see `docs/DEPLOY_JETSON.md`.
