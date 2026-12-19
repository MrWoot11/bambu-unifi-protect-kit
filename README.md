# Bambu Lab printers → UniFi Protect

Shows each Bambu Lab printer's built-in camera as a camera in **UniFi Protect**, with the
printer's live status burned into the picture:

`PRINTING   45%   Layer 120/300   1h 10m left`  ·  `PAUSED`  ·  `IDLE (last print finished)`  ·  `OFFLINE`

No Home Assistant or cloud. It runs in Docker on an always-on machine on the same network
(tested on Windows Server 2022 with Docker Desktop; Linux works too).

## ⬇️ Download

**[Download the kit (zip)](https://github.com/MrWoot11/bambu-unifi-protect-kit/releases/latest/download/bambu-unifi-protect-kit.zip)**: latest release. Older versions are on the
[Releases page](https://github.com/MrWoot11/bambu-unifi-protect-kit/releases).

## What you need
- One or more Bambu printers with **LAN Only Liveview** turned on, plus their IP and LAN access code
- UniFi Protect (third-party camera adoption)
- An always-on Windows or Linux machine with Docker (Docker Desktop on Windows, Linux-container mode)
- One unused IP address on your LAN per printer (outside DHCP)
- Admin rights on that machine (for the network, boot-start and watchdog scripts)

## Setting it up with Claude
1. Unzip this folder on the machine that will run it.
2. Open the folder in **Claude Code** (desktop app or terminal).
3. Say: **"Read CLAUDE.md and set this up."**

Claude asks for your printer details and IPs, checks the printers, and writes the configs.
It also starts the containers and verifies each camera end to end. On Windows it stops
three times for you to run a script as administrator: one for the network, one to make
Docker start at boot, and one for a watchdog that brings the cameras back by itself if a
container or Docker crashes. Then it tells you how to adopt the cameras in Protect.

## Setting it up by hand
Everything Claude follows is in `CLAUDE.md`, step by step, so you can follow it yourself too.

## Good to know
- About 0.6 CPU core per camera, to re-encode the video with the status text. Without the
  overlay it uses almost no CPU (see the comment in `templates/go2rtc.template.yaml`).
- The status line is in the video only. Protect doesn't get motion events or searchable
  status from these cameras.
- The files Claude fills in (`go2rtc-*.yaml`, `docker-compose.yml`, `status/printers.json`)
  contain your printer access codes. Don't share them.
- On Windows, `scripts/watchdog.ps1` checks the cameras every 5 minutes. It restarts
  anything missing and rebuilds Docker images that got corrupted (seen after an unclean
  shutdown). What it did is in `watchdog.log`.
