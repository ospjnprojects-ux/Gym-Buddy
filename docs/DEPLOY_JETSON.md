# Running the GymBuddy server on an NVIDIA Jetson Nano

Plain step-by-step guide for someone who has not done this before. It works the same on most small
Linux computers (Raspberry Pi 4/5 with 64-bit OS, an old PC with Ubuntu); Jetson-only steps are marked.

**Honest status:** the scripts in `deploy/jetson/` were written and checked by reading them carefully and
with `bash -n` (syntax). They have **not yet been run on a real Jetson**. The first install is the test:
go slowly, read what each step prints, and report anything odd.

What you end up with:

- the GymBuddy server running all the time as a background service, restarting itself if it crashes
  or hangs, starting at boot
- all data on an SSD, a nightly backup (database + vault + media + products), 14 days kept
- logs that can never fill the disk
- one command to update, with automatic rollback if the new version does not come up
- optional secure access from anywhere with Tailscale
- ready to swap the Python server for a future native (Rust) server by changing one line

---

## 0. Which Jetson do you have?

| Board | Software | Notes |
|---|---|---|
| **Jetson Nano Developer Kit 4 GB** (2019) | JetPack **4.6.x** = Ubuntu **18.04** | The main target of this guide. Ubuntu 18.04 is old: it has no Python 3.11, so the installer downloads one (step 6). |
| Jetson Nano 2 GB | JetPack 4.6.x | Works for the server; do **not** turn on label reading (too little RAM). |
| Jetson **Orin** Nano | JetPack 6 = Ubuntu 22.04 | Easier: everything below works, Python is newer, more RAM. |

Check on a running board: `cat /etc/nv_tegra_release` and `lsb_release -a`.

## 1. What you need

- the Jetson, a **5 V / 4 A barrel power supply** (put the jumper on J48 so the barrel jack is used;
  micro-USB power is too weak under load), a fan or good heatsink
- a **microSD card**, 64 GB, "A2" class (holds the operating system)
- a **USB 3 SSD**, 128 GB or more (holds the GymBuddy data; SD cards wear out with database writes)
- an **Ethernet cable** to your router (Wi-Fi works with a USB dongle, cable is more reliable)
- a PC with an SD card reader, and a micro-USB cable (for the first, headless setup)

## 2. Put the operating system on the SD card

1. On your PC, download the **Jetson Nano Developer Kit SD Card Image** (JetPack 4.6.x) from NVIDIA's
   "Jetson Download Center" (developer.nvidia.com; it needs a free NVIDIA account).
2. Download **balenaEtcher**, choose the downloaded image (.zip is fine), choose the SD card, "Flash".
3. Put the SD card in the Jetson (slot under the module). Do not power it yet.

## 3. First start without a screen ("headless")

1. Connect the Ethernet cable. Connect the micro-USB port of the Jetson to your PC.
2. Plug in the barrel power supply. Wait ~1 minute.
3. The Jetson appears to the PC as a serial port:
   - Windows: Device Manager > Ports (COM & LPT) shows a new COM port (e.g. COM5). Open **PuTTY**,
     "Serial", that COM port, speed **115200**, Open. Press Enter.
   - Linux/macOS: `screen /dev/ttyACM0 115200` (macOS: `/dev/cu.usbmodem*`).
4. The first-boot wizard runs in that window: accept the licence, language, keyboard, time zone,
   **create your user and a strong password**, computer name (e.g. `gymbuddy-nano`), and choose the
   **MAXN** power mode. Then log in.
5. Find its network address: `hostname -I` (first number, e.g. 192.168.1.50).
6. In your router, give the Jetson a **fixed address** (called "DHCP reservation" or "static lease")
   so phones always find it at the same address.

From now on use SSH from your PC (Windows 10/11 has it built in; open PowerShell):

```bash
ssh <your-user>@192.168.1.50
```

Recommended right after the first login:

```bash
sudo apt update && sudo apt full-upgrade -y        # takes a while
sudo systemctl set-default multi-user.target        # no desktop: frees ~0.5-1 GB of RAM
sudo timedatectl set-timezone Asia/Kolkata          # your time zone (backups run at 03:30 local time)
sudo nvpmodel -m 0                                  # Jetson: full power mode
sudo reboot
```

Optional but good: log in with an SSH key instead of a password (on the PC: `ssh-keygen`, then
`type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh <user>@<ip> "cat >> ~/.ssh/authorized_keys"`), then set
`PasswordAuthentication no` in `/etc/ssh/sshd_config` and `sudo systemctl restart ssh`.

## 4. The SSD (where the data lives)

Plug the SSD into a **blue USB 3 port**. Then:

```bash
lsblk -o NAME,SIZE,MODEL,MOUNTPOINT        # find the SSD, e.g. sda (NOT mmcblk0, that is the SD card)
```

**This erases the SSD.** Replace `sda` if yours is different:

```bash
sudo parted /dev/sda --script mklabel gpt mkpart gymbuddy ext4 0% 100%
sudo mkfs.ext4 -L gymbuddy /dev/sda1
sudo mkdir -p /var/lib/gymbuddy
echo "LABEL=gymbuddy /var/lib/gymbuddy ext4 defaults,noatime,nofail 0 2" | sudo tee -a /etc/fstab
sudo mount -a
df -h /var/lib/gymbuddy                     # should show the SSD size
```

Why this layout: the data is on the SSD; the nightly backups go to `/var/backups/gymbuddy`, which is on
the SD card, so a dead SSD does not take the backups with it (and the other way round). For real safety
also copy backups off the box (step 9).

## 5. Memory: swap and zram

JetPack already compresses part of RAM ("zram"). Check: `swapon --show`. Add a swap file on the SSD as a
safety net (never on the SD card):

```bash
sudo fallocate -l 4G /var/lib/gymbuddy/swapfile
sudo chmod 600 /var/lib/gymbuddy/swapfile
sudo mkswap /var/lib/gymbuddy/swapfile
echo "/var/lib/gymbuddy/swapfile none swap sw,pri=-2,nofail 0 0" | sudo tee -a /etc/fstab
sudo swapon -a && swapon --show
```

### RAM budget on a 4 GB Nano (estimates; the GPU shares this RAM)

| What | RAM | Notes |
|---|---|---|
| Ubuntu without desktop + system services | 350-500 MB | with the desktop: +0.5-1 GB |
| GymBuddy server (Python) | ~100-200 MB | estimate for FastAPI + uvicorn on ARM; measured 18 MB working set on the Windows laptop, Linux counts differently |
| Tailscale | 30-60 MB | |
| Docker daemon (only with option B) | 60-100 MB | |
| Label reading, only while a job runs (optional) | +0.5-1.5 GB | measured on the laptop: OCR ~0.5-1 GB, u2net cut-out peak ~1.0 GB |
| **Total, normal** | **~0.6-0.8 GB** | plenty of room |
| **Total, during a label job** | **~1.7-2.3 GB** | fits; the service is capped at 2 GB (`MemoryMax` in the unit) |

The native (Rust) server, when it exists, should need tens of MB instead of hundreds.

## 6. Install GymBuddy

```bash
sudo apt install -y git
git clone https://github.com/ospjnprojects-ux/Gym-Buddy.git ~/Gym-Buddy
cd ~/Gym-Buddy
sudo bash deploy/jetson/install.sh
```

What it does (safe to run again; it never touches existing data):

1. installs a few system tools (curl, git, rsync, sqlite3)
2. creates a locked system account `gymbuddy` (no password, no login) that runs the server
3. creates the folders: `/opt/gymbuddy` (code), `/var/lib/gymbuddy/data` (data), `/var/backups/gymbuddy`
4. copies the settings template to `/etc/gymbuddy/gymbuddy.env` (only the first time)
5. downloads Python 3.11 with **uv** (a well-known Python installer by Astral) into `/opt/gymbuddy/python`,
   because Ubuntu 18.04 does not have it
6. builds the first release in `/opt/gymbuddy/releases/<date>-local` with its own virtual environment,
   test-imports it, and points `/opt/gymbuddy/current` at it
7. installs and starts the services: `gymbuddy` (the server), `gymbuddy-backup.timer` (03:30 nightly),
   `gymbuddy-health.timer` (every 2 minutes), and caps the system log at 200 MB
8. waits until the server answers and prints the addresses to use

The settings file (`sudo nano /etc/gymbuddy/gymbuddy.env`) has comments for every line. After a change:
`sudo systemctl restart gymbuddy`.

### Python 3.11 on Ubuntu 18.04: the options

| Option | How | When |
|---|---|---|
| **A. uv (default)** | nothing to do, `install.sh` does it | Recommended. Prebuilt Python for ARM64; works on 18.04's older system libraries. |
| B. Docker | `sudo bash deploy/jetson/install.sh --runtime docker` | If you prefer containers (JetPack includes Docker). Image: Python 3.11 on Debian 11, see `deploy/jetson/docker/Dockerfile`. Updates are manual (rebuild image), see that file. |
| C. Your own Python | `sudo bash deploy/jetson/install.sh --python /usr/bin/python3.11` | If you installed 3.11 yourself (pyenv, or a newer OS). The "deadsnakes" package source no longer reliably offers new Python for 18.04; check before relying on it. pyenv builds from source: ~30-60 min on a Nano, needs `build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev libsqlite3-dev libffi-dev liblzma-dev`. |

### Do the Python packages exist for the Jetson?

Checked on 2026-12-02 with pip's resolver for **ARM64 Linux (aarch64), CPython 3.11, glibc 2.27**
(Ubuntu 18.04's system library version), wheels only:

| Package | Ready-made ARM64 package? | Notes |
|---|---|---|
| fastapi, starlette, uvicorn, pydantic, qrcode, mcp | yes | pure Python, or ARM64 builds (pydantic-core, httptools, uvloop, websockets, watchfiles, pyyaml, rpds-py) |
| pillow | yes | 13.0.0 (manylinux_2_27) |
| numpy | yes | 2.4.6 (manylinux_2_27) |
| psutil | yes | |
| onnxruntime | yes, **up to 1.28.0** | newer versions need glibc 2.28: on 18.04 install `onnxruntime<=1.28.0` (the laptop uses 1.31.1). CPU only: NVIDIA's GPU builds for JetPack 4 are for Python 3.6, not 3.11. |
| rapidocr | yes | pure Python, needs onnxruntime + opencv-python-headless (has ARM64 builds) |
| rembg | yes | pulls numba/llvmlite, scipy, scikit-image (all have ARM64 builds) |

The **server itself only needs the first rows** (see `server/requirements.txt`). onnxruntime, rapidocr and
rembg are only for the optional label reading (end of this guide).
On Ubuntu 20.04+ / Orin, every package works at its newest version.

## 7. Check that it works

```bash
systemctl status gymbuddy                     # "active (running)"
curl http://127.0.0.1:8000/api/health         # {"ok":true,"server":"gymbuddy",...}
journalctl -u gymbuddy -n 50 --no-pager       # the last 50 log lines
systemctl list-timers 'gymbuddy*'             # next backup and health check
sudo systemctl start gymbuddy-backup && journalctl -u gymbuddy-backup -n 20 --no-pager   # a test backup
sudo ls /var/backups/gymbuddy                 # a folder named like 20261202-221500
sudo gymbuddy stats                           # the normal GymBuddy CLI (logs, errors, stats, review, ...)
```

From a phone or PC on the same Wi-Fi: open `http://<jetson-address>:8000` in a browser: the GymBuddy page
appears. In the app, set the server address to `http://<jetson-address>:8000`.

Note: the Windows control panel (desktop app) manages only a server on the **same** computer (its admin
connection is allowed from 127.0.0.1 only, on purpose). For the Jetson use SSH and `sudo gymbuddy ...`.

Firewall (recommended): allow SSH and GymBuddy only from your home network:

```bash
sudo apt install -y ufw
sudo ufw allow OpenSSH
sudo ufw allow from 192.168.0.0/16 to any port 8000 proto tcp   # adjust to your network
sudo ufw enable
```

## 8. Reach it from anywhere: Tailscale

Tailscale makes a private network between your own devices; nothing is opened to the internet.

```bash
curl -fsSL https://tailscale.com/install.sh | sh      # official installer (supports 18.04 on ARM64)
sudo tailscale up                                     # prints a link: open it, sign in, approve the device
tailscale status
sudo tailscale serve --bg 8000                        # https://<name>.<tailnet>.ts.net -> the server
tailscale serve status                                # shows the https address
```

(Old Tailscale versions use a different form: `sudo tailscale serve https / http://127.0.0.1:8000`.)

On the phone: install the Tailscale app, sign in with the **same** account, then use the
`https://<name>.<tailnet>.ts.net` address in GymBuddy. The server sees these requests as "coming
through a tunnel" and applies its stricter remote rules (that is by design).

Only Tailscale, no Wi-Fi access? Set `GYMBUDDY_BIND=127.0.0.1` in `/etc/gymbuddy/gymbuddy.env`, restart.

**Public internet (Tailscale Funnel)**: `sudo tailscale funnel --bg 8000` makes it reachable by anyone who
knows the address. The owner decided against Funnel earlier; do not turn it on without asking them.
A Cloudflare named tunnel with the owner's own domain is the other planned option (not set up here).

Keep these addresses (the `.ts.net` name, any tunnel address) out of git, issues and chats.

## 9. Backups

- Nightly at 03:30 (`gymbuddy-backup.timer`), by hand: `sudo systemctl start gymbuddy-backup`.
- Each snapshot: `/var/backups/gymbuddy/<date-time>/gymbuddy.db` (a consistent copy made with
  `sqlite3 .backup`, integrity-checked) plus `files/` (vault, media, products, settings, admin token).
  Unchanged big files are hard links, so 14 snapshots do not cost 14x the space.
- Keeps `BACKUP_KEEP` (14) snapshots. The server additionally keeps its own 7 daily database copies in
  `/var/lib/gymbuddy/data/backups`.
- Every update also copies the database first, into `/var/backups/gymbuddy/pre-update/`.

**Off the box** (strongly recommended; set ONE in `/etc/gymbuddy/gymbuddy.env`):

- `BACKUP_RSYNC_TARGET=backup@nas.local:/backups/gymbuddy` - another computer/NAS over SSH. First give root
  an SSH key: `sudo ssh-keygen -t ed25519` and add `/root/.ssh/id_ed25519.pub` to the target's
  `authorized_keys`; test with `sudo ssh backup@nas.local`.
- `BACKUP_RCLONE_REMOTE=gdrive-crypt:gymbuddy` - a cloud drive via rclone (`sudo apt install rclone`, then
  `sudo rclone config`). Use an rclone **crypt** remote: the database holds personal health data in
  readable form; only the vault folder is end-to-end encrypted.

### Restore from a backup

```bash
sudo systemctl stop gymbuddy
sudo mv /var/lib/gymbuddy/data /var/lib/gymbuddy/data.broken-$(date +%F)      # keep, do not delete
SNAP=/var/backups/gymbuddy/latest                                              # or a dated folder
sudo mkdir /var/lib/gymbuddy/data
sudo cp -a $SNAP/files/. /var/lib/gymbuddy/data/
sudo cp $SNAP/gymbuddy.db /var/lib/gymbuddy/data/gymbuddy.db
sudo chown -R gymbuddy:gymbuddy /var/lib/gymbuddy/data
sudo systemctl start gymbuddy && curl http://127.0.0.1:8000/api/health
```

## 10. Updating

```bash
sudo /opt/gymbuddy/deploy/update.sh              # newest code from the GitHub repo (branch in UPDATE_REF)
sudo /opt/gymbuddy/deploy/update.sh --list       # releases on the box, * = running
sudo /opt/gymbuddy/deploy/update.sh --rollback   # back to the previous release
sudo /opt/gymbuddy/deploy/update.sh --ref v0.18.0   # a specific tag/branch/commit
```

The update builds the new version next to the running one, test-imports it, copies the database, switches,
restarts, and waits up to 90 s for the health check. If the new version does not come up it switches back
automatically; if even the old one fails then, it also restores the database copied just before the
update (the failed database is kept, never deleted).

If a new version changes the systemd files in `deploy/jetson/systemd/`, re-run
`sudo bash deploy/jetson/install.sh` from an updated clone (safe; keeps settings and data).

The app download for sideloaded phones: `scripts\publish-apk.ps1` on Windows writes into the laptop's data
folder. To serve a new APK from the Jetson, copy three files and restart nothing:

```bash
scp server\data\apk\gymbuddy.apk server\data\version.json server\data\release_history.json <user>@<jetson>:/tmp/
# then on the Jetson:
sudo install -o gymbuddy -g gymbuddy -m 640 /tmp/gymbuddy.apk /var/lib/gymbuddy/data/apk/gymbuddy.apk
sudo install -o gymbuddy -g gymbuddy -m 640 /tmp/version.json /tmp/release_history.json /var/lib/gymbuddy/data/
rm /tmp/gymbuddy.apk /tmp/version.json /tmp/release_history.json
```

## 11. Moving the owner's real data from the laptop (owner decision, do it once, carefully)

Only when the owner says so. The owner stops the laptop server first (server app or `gymbuddy stop`).
Copy the whole `server\data` folder (it contains the admin token, database, vault, media, products, apk):

```bash
# on the Jetson
sudo systemctl stop gymbuddy
# on the laptop (PowerShell), from the GymBuddy folder:
scp -r server\data <user>@<jetson>:/tmp/gymbuddy-data
# on the Jetson
sudo rsync -a /tmp/gymbuddy-data/ /var/lib/gymbuddy/data/
sudo rm -f /var/lib/gymbuddy/data/server.pid
sudo chown -R gymbuddy:gymbuddy /var/lib/gymbuddy/data && sudo chmod -R o-rwx /var/lib/gymbuddy/data
sudo rm -rf /tmp/gymbuddy-data
sudo systemctl start gymbuddy && curl http://127.0.0.1:8000/api/health
```

Then point the phone app at the Jetson's address. Do not run both servers on the same data afterwards.

## 12. Switching to the native (Rust) server later

The unit file is built so that only **one line** changes. In `/etc/systemd/system/gymbuddy.service`:

```ini
#ExecStart=/opt/gymbuddy/current/venv/bin/python -m uvicorn main:app --host ${GYMBUDDY_BIND} --port ${GYMBUDDY_PORT}
ExecStart=/opt/gymbuddy/bin/gymbuddy-server
```

Steps: back up (`sudo systemctl start gymbuddy-backup`), copy the binary
(`cargo build --release --target aarch64-unknown-linux-musl` -> `/opt/gymbuddy/bin/gymbuddy-server`,
`sudo chmod 755`), change the line, `sudo systemctl daemon-reload && sudo systemctl restart gymbuddy`,
check `/api/health`. Going back = put the line back. Same user, port, data folder and settings file.
`deploy/jetson/gymbuddy-rust.service.example` is the complete unit with tighter memory limits and the
contract the binary must honour. Before switching for real, the Rust server must pass
`tests/conformance/` (see `docs/api/CONFORMANCE.md`).

## 13. Optional: label reading (OCR of nutrition labels, product cut-outs)

Heavy (0.5-1.5 GB RAM per job, slow on a Nano: expect roughly 10x the laptop's 1-4 s per photo; not
measured). Skip on a 2 GB Nano. **Not tested on Linux yet.**

```bash
sudo UV_PYTHON_INSTALL_DIR=/opt/gymbuddy/python /opt/gymbuddy/uv/uv venv --python 3.11 /opt/gymbuddy/label-venv
sudo UV_CACHE_DIR=/opt/gymbuddy/.uv-cache /opt/gymbuddy/uv/uv pip install --python /opt/gymbuddy/label-venv/bin/python \
    rapidocr "onnxruntime<=1.28.0" rembg opencv-python-headless scipy numpy pillow psutil
```

Models are never downloaded by the server. Copy them from a development machine where RapidOCR and rembg
have already fetched them (or from those projects' GitHub releases):

- OCR: `PP-OCRv6_det_small.onnx` and `PP-OCRv6_rec_small.onnx` from the development machine's
  `tools\label_bench\.venv\Lib\site-packages\rapidocr\models\` into
  `/opt/gymbuddy/label-venv/lib/python3.11/site-packages/rapidocr/models/`
- Cut-out: `u2net.onnx` (168 MB) from `tools\label_bench\models\models\u2net\` into
  `/var/lib/gymbuddy/models/models/u2net/u2net.onnx` (owner `gymbuddy`). It is the public model from the
  rembg project's GitHub releases; sha256 on the laptop:
  `8d10d2f3bb75ae3b6d527c77944fc5e7dcd94b29809d47a739a7a728a912b491`

Then, with the server stopped, add to `/var/lib/gymbuddy/data/settings.json` (keep the keys already there):
`"labels": {"python": "/opt/gymbuddy/label-venv/bin/python", "model_home": "/var/lib/gymbuddy/models"}`.

## 14. Troubleshooting

| Problem | Look at / do |
|---|---|
| Service will not start | `journalctl -u gymbuddy -n 100 --no-pager`; `systemctl status gymbuddy` |
| "Start request repeated too quickly" | it crashed 5 times in 10 min; fix the cause, then `sudo systemctl reset-failed gymbuddy && sudo systemctl start gymbuddy` |
| Health check restarts it | `journalctl -u gymbuddy-health -n 50` |
| Data folder not mounted | `df -h /var/lib/gymbuddy`; the service refuses to start without it (on purpose) |
| Out of memory | `free -h`, `sudo tegrastats` (Jetson), `systemctl status gymbuddy` (memory line) |
| Phone cannot connect on Wi-Fi | same network? `curl http://<ip>:8000/api/health` from a PC; firewall (`sudo ufw status`); `GYMBUDDY_BIND` must be `0.0.0.0` |
| Disk full | `df -h`; `sudo du -sh /var/backups/gymbuddy/*`; lower `BACKUP_KEEP` |
| Update failed | it rolled back by itself; read its output; `sudo /opt/gymbuddy/deploy/update.sh --list` |

## 15. Files in `deploy/jetson/`

| File | Installed to | Purpose |
|---|---|---|
| `install.sh` | (run from the repo) | one-time / repeatable setup |
| `gymbuddy.env.example` | `/etc/gymbuddy/gymbuddy.env` | settings, no secrets |
| `systemd/gymbuddy.service` | `/etc/systemd/system/` | the server service (restart on failure, memory cap, hardening) |
| `systemd/gymbuddy-backup.{service,timer}` | `/etc/systemd/system/` | nightly backup |
| `systemd/gymbuddy-health.{service,timer}` | `/etc/systemd/system/` | health check / watchdog every 2 min |
| `systemd/journald-gymbuddy.conf` | `/etc/systemd/journald.conf.d/gymbuddy.conf` | log size cap (200 MB, 30 days) |
| `backup.sh`, `healthcheck.sh`, `update.sh`, `gymbuddy-cli.sh` | `/opt/gymbuddy/deploy/` | the scripts above; `gymbuddy-cli.sh` is the `gymbuddy` command |
| `gymbuddy-rust.service.example` | (manual) | unit for the future Rust server |
| `docker/Dockerfile`, `docker/gymbuddy-docker.service.example` | (option B) | container variant |
