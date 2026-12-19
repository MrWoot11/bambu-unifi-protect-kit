# Instructions for Claude: Bambu printers → UniFi Protect cameras

You are setting up this kit on the user's machine. Goal: each Bambu Lab printer's camera
appears in **UniFi Protect** as its own ONVIF camera, with a status line burned into the
video (`PRINTING 45%  Layer 120/300  1h 10m left` / `IDLE` / `PAUSED` / `OFFLINE`).
No Home Assistant. Everything below was proven on a real install. Follow it, and don't
re-learn the pitfalls listed at the end.

## How it works
```
printer ──RTSPS :322──► go2rtc (ffmpeg adds status text) ──────── RTSP :554 ──────► Protect
                           ▲  └─ onvif-proxy (fixes sizes + snapshot login) ─ ONVIF/HTTP :80 ─┘
printer ──MQTT  :8883─► bambu-status (writes /status/<name>.txt)
```
- `alexxit/go2rtc` has a built-in ONVIF server. Protect treats **one IP = one camera**, so
  every printer gets its own go2rtc container on its **own IP**.
- go2rtc does not answer ONVIF auto-discovery, so cameras are adopted in Protect **by IP**.
- `status/bambu_status.py` keeps an MQTT connection to each printer (user `bblp`, password =
  LAN access code, TLS, self-signed) and writes a one-line status file per printer that
  ffmpeg's `drawtext` re-reads every frame.

## Files
| Path | Purpose |
|---|---|
| `templates/go2rtc.template.yaml` | one per printer → `go2rtc-<name>.yaml` |
| `templates/docker-compose.windows.template.yml` | Windows + Docker Desktop → `docker-compose.yml` |
| `templates/docker-compose.linux-macvlan.template.yml` | Linux host → `docker-compose.yml` |
| `status/` | status service (Dockerfile, script); create `status/printers.json` from the example |
| `onvif-proxy/` | small proxy on port 80 in front of each go2rtc. It fixes the stream sizes go2rtc reports and logs in for Protect's snapshots. Without it, tiles in the iPhone app grid stay grey. |
| `scripts/setup-network.ps1` | **admin**: secondary IPs + firewall (Windows) |
| `scripts/setup-docker-autostart.ps1` | **admin**: start Docker Desktop at boot without login (Windows) |
| `scripts/watchdog.ps1` + `scripts/setup-watchdog.ps1` | **admin** (setup only): every 5 min, restarts missing/stopped containers and repairs corrupted local images (Windows) |
| `scripts/get-printer-serial.ps1` | reads printer serials (needed for MQTT) |
| `scripts/test-camera.ps1` | end-to-end check of one camera as Protect sees it |

Write the filled-in files (`go2rtc-*.yaml`, `docker-compose.yml`, `status/printers.json`)
in the kit's root/status folder. They contain access codes: never put them back into a
shared copy of the kit.

## Steps

1. **Pick the mode.** Check the OS and `docker info --format "{{.OSType}}"`.
   - Windows + Docker Desktop in **linux** mode → Windows template (ports bound per IP).
   - Linux host → macvlan template (gives each container its own MAC too).
   - Docker missing, or Windows containers mode → ask the user before installing or switching.

2. **Ask the user** for:
   - each printer's **IP**, **model/name**, and **LAN access code** (printer screen → Settings);
   - one **unused LAN IP per printer**, on the same network/VLAN as Protect and outside DHCP;
   - an **ONVIF username/password** for Protect;
   - (Windows) which NIC to put the IPs on. Suggest a plain physical NIC on the LAN, not a
     Hyper-V virtual switch or a storage NIC. Show them the NIC list.

3. **Printer checks.**
   - Port 322 must be open: `Test-NetConnection <ip> -Port 322`. If closed, the user must turn on
     **LAN Only Liveview** on the printer (on recent firmware it is separate from full LAN-only
     mode). Retest after.
   - Serials: `scripts\get-printer-serial.ps1 <ip> <ip>`.
   - **Confirm which printer is which.** Read each printer's state over MQTT (or a snapshot) and
     ask the user which one is printing. In the original install the user swapped the IPs, and
     nothing showed it until the overlay said PRINTING on the idle printer.

4. **Network (Windows). Confirm with the user first**, because it switches a DHCP NIC to static.
   Your session is usually not elevated (`Set-NetIPInterface` → "Access is denied"). Have the
   user run in an **admin** PowerShell:
   `scripts\setup-network.ps1 -Nic '<NIC>' -CameraIps <ip1>,<ip2>`
   Then verify the IPs and the `go2rtc-bambu-cameras` firewall rule. Tell them to add a
   DHCP reservation for the NIC's own address.
   (Linux/macvlan: no host changes; set `parent`, subnet and gateway in the compose file.)

5. **Configs.** For each printer, copy `templates/go2rtc.template.yaml` → `go2rtc-<name>.yaml`
   and fill in NAME, PRINTER_IP, ACCESS_CODE, ONVIF_USER, ONVIF_PASS. Fill `status/printers.json`
   (`name` must equal the stream NAME). Build `docker-compose.yml` from the matching template,
   with one `bambu-<name>` + `onvif-<name>` pair per printer. Fill in the onvif-<name> settings:
   UPSTREAM_AUTH = ONVIF user:pass, and MAIN_WIDTH/MAIN_HEIGHT = the real stream size. Get
   it after the first start, then fix it and `up -d` again:
   `docker exec bambu-<name> ffprobe -v error -rtsp_transport tcp -select_streams v -show_entries stream=width,height -of csv=p=0 rtsp://127.0.0.1:554/<name>`
   Don't add a separate low-res `_sub` stream (see pitfalls). On macvlan, set go2rtc `api: listen: ":1984"`. Confirm before pulling images (`alexxit/go2rtc`,
   `python:3.12-alpine`), then run `docker compose up -d --build`.

6. **Verify each camera:** `scripts\test-camera.ps1 -Ip <camIP> -Stream <name> -Container bambu-<name> -User .. -Pass ..`
   Expect: web UI 200, ONVIF Model `go2rtc` + a profile named after the stream, a real
   snapshot (look at it), **30 slices in 30 frames**, and the same producer id after 20 s.
   `docker logs bambu-status` should show each printer `connected` and its state.

7. **Boot start (Windows/Docker Desktop).** Docker Desktop only starts at login by default.
   Ask the user to run `scripts\setup-docker-autostart.ps1` as admin. It prompts for their
   Windows password; they type it, never you. Test with `docker desktop stop`, then
   `Start-ScheduledTask 'Docker Desktop at boot'`. Warn first: this stops *all* their containers
   for ~1 minute. With the user's OK, then turn off Docker Desktop's own sign-in start
   (`AutoStart:false` in `%APPDATA%\Docker\settings-store.json`, after a backup, and remove the
   `Docker Desktop` value under `HKCU:\Software\Microsoft\Windows\CurrentVersion\Run`).

8. **Watchdog (Windows).** Ask the user to run `scripts\setup-watchdog.ps1` as admin (it prompts
   for their Windows password; they type it). It registers *Bambu cameras watchdog*, which runs
   `scripts\watchdog.ps1` every 5 minutes: starts Docker Desktop if the engine is down, runs
   `docker compose up -d` if a kit container is missing/stopped/unhealthy, and rebuilds the
   local images if Docker reports them corrupted (at most once per 6 h). Log: `watchdog.log` in
   the kit folder. Test: `docker rm -f onvif-<name>`, run `scripts\watchdog.ps1` once by hand,
   and the container should be back with a `PROBLEM: onvif-<name> missing` line in the log.

9. **Protect adoption (tell the user):** Protect → Settings → System → enable
   *Discover Third-Party Cameras*. Then on the UniFi Devices page click the **?** icon →
   *try advanced adoption* → camera IP, port 80, ONVIF username/password. One per camera.
   The wording differs between Protect versions.

## Pitfalls already solved (don't re-learn)
| Symptom | Cause / fix |
|---|---|
| Protect shows vertical smearing below the top band (overlay looks fine) | x264 `-tune zerolatency` turns on sliced threads (~7 slices/frame) and Protect only renders the first. Keep `-x264-params sliced-threads=0:slices=1`. Check with the slice count in `test-camera.ps1`. |
| Picture freezes or smears every 20–30 s; go2rtc logs `i/o timeout`; producer id keeps changing | `exec:` ffmpeg publishing back with `-f rtsp {output}` stalls after ~0.5 s. Pipe instead: `-f mpegts -` (already in the template). |
| ONVIF with curl basic auth returns 401 `NotAuthorized` | Normal: go2rtc ONVIF wants WS-Security digest (what Protect sends). Use `test-camera.ps1`. |
| `New-NetIPAddress` fails on the NIC | NIC is on DHCP, or the session isn't elevated. `setup-network.ps1` handles both when run as admin. |
| Port 322 closed | LAN Only Liveview is off on the printer. |
| Two cameras share one MAC (Windows mode) | Worked fine in Protect: both adopted as separate cameras. If a Protect version merges them, use the Linux/macvlan template in a Hyper-V VM with `Set-VMNetworkAdapter -MacAddressSpoofing On`. |
| Camera plays when opened, but its tile is grey in the **iPhone app's** grid (on the camera page: a play button) | The grid draws third-party cameras from snapshots. Protect sends a **garbled Basic login** when fetching a third-party snapshot URL, go2rtc answers 401, and Protect's `/proxy/protect/api/cameras/<id>/snapshot` returns 500. Fixed by `onvif-proxy` with `UPSTREAM_AUTH` (logs in itself, for `/api/frame.jpeg` only). Check: that Protect endpoint should return 200 image/jpeg. Tried first with no effect: audio track, faster keyframes, a low-res substream. After the fix, the iPhone grid shows a **still** that refreshes, not live video; tapping plays live. The web Live View plays them live. Protect's "Stream Compatibility Mode" = Improved didn't change the app. Nothing found on the bridge side to make the app grid live. |
| Web view keeps reloading the stream every few seconds | A separately re-encoded low-res `_sub` profile (640 wide, 15 fps): Protect used it as its Low channel but dropped and reopened that connection about every 10 s. Watch the consumer ids in go2rtc `/api/streams`: Protect's (UA `Media Server (www.ui.com)`) should keep the same id. Fix: one profile only, the main stream. If a camera was already adopted with a `_sub` profile, serve the main stream under that name (`<name>_sub: rtsp://127.0.0.1:554/<name>`) rather than re-adopting. |
| ONVIF reports 1920×1080 / 8 Mbps for any stream | go2rtc reports every profile like that. `onvif-proxy` reports the real size (MAIN_WIDTH/MAIN_HEIGHT). Protect reads profiles only at adoption. |
| A camera container is gone (not even in `docker ps -a`), its `onvif-<name>` returns 502 `[Errno -3]`, every container shows the same short uptime, Docker Desktop shows an error dialog | Docker engine restarts caused by **corrupted local images** after an unclean shutdown. Docker Desktop's VM log (`%LOCALAPPDATA%\Docker\log\vm\init.log*`) shows `invalid desc sha256:… invalid character '\x00'` for `onvif-proxy:local` / `bambu-status:local`, and a rebuild fails with `wrong diff id calculated on extraction` (the `python:3.12-alpine` base is damaged too). Fix: `compose down`, `docker image rm -f` the two local images **and** `python:3.12-alpine`, `docker builder prune -af`, `docker pull python:3.12-alpine`, `compose build --no-cache`, `up -d`. `scripts\watchdog.ps1` does this by itself. |
| Overlay status looks wrong for the printer | Printer IPs/names swapped. Verify with the user (step 3). |

## Facts worth knowing
- Each printer exposes only `/streaming/live/1` (about 1080p30; `/live/2` returns 404). Upscaling adds nothing.
- The re-encode costs about 0.6–0.7 CPU core per camera (libx264 veryfast). Without the overlay, use the
  plain `rtspx://` line in the template (no re-encode).
- Protect gets no motion events from these cameras. An AI Key alone does nothing for ONVIF cameras
  (it needs an AI Port). The overlay is visual only: it can't be searched in the Protect timeline.
- Ring cameras can't use this method well: there's no local stream, only cloud live view.
