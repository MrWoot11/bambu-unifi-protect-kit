"""Bambu printer status -> text files for the go2rtc video overlay.

Keeps an MQTT connection to each printer (LAN, port 8883, user bblp + access code),
merges the partial status reports, and writes a one-line status to
/status/<name>.txt. go2rtc's ffmpeg drawtext filter re-reads that file every frame,
so the status is burned into the video UniFi Protect records.
"""
import json
import os
import ssl
import threading
import time

import paho.mqtt.client as mqtt

CONFIG = os.environ.get("PRINTERS_CONFIG", "/config/printers.json")
OUT_DIR = os.environ.get("STATUS_DIR", "/status")
PUSHALL_EVERY = 300   # ask for a full status report every 5 minutes
STALE_AFTER = 900     # no report for 15 minutes -> OFFLINE


def fmt_minutes(m):
    try:
        m = int(m)
    except (TypeError, ValueError):
        return ""
    return f"{m // 60}h {m % 60:02d}m left" if m >= 60 else f"{m}m left"


def status_line(s, connected, last_seen):
    if not connected or time.time() - last_seen > STALE_AFTER:
        return "OFFLINE"
    state = s.get("gcode_state", "")
    pct = s.get("mc_percent")
    layer, total = s.get("layer_num"), s.get("total_layer_num")
    progress = []
    if pct is not None:
        progress.append(f"{pct}%")
    if layer is not None and total:
        progress.append(f"Layer {layer}/{total}")
    left = fmt_minutes(s.get("mc_remaining_time"))
    if left:
        progress.append(left)
    detail = "   ".join(progress)
    if state == "RUNNING":
        return f"PRINTING   {detail}".rstrip()
    if state == "PAUSE":
        return f"PAUSED   {detail}".rstrip()
    if state in ("PREPARE", "SLICING", "INIT"):
        return "PREPARING"
    if state == "FINISH":
        return "IDLE   (last print finished)"
    if state == "FAILED":
        return "IDLE   (last print failed)"
    return "IDLE"


class Printer:
    def __init__(self, name, ip, access_code, serial):
        self.name, self.ip, self.serial = name, ip, serial
        self.state = {}
        self.connected = False
        self.last_seen = 0.0
        self.last_written = None
        self.lock = threading.Lock()
        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id=f"protect-overlay-{name}")
        self.client.username_pw_set("bblp", access_code)
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE   # printers use a self-signed certificate
        self.client.tls_set_context(ctx)
        self.client.on_connect = self.on_connect
        self.client.on_disconnect = self.on_disconnect
        self.client.on_message = self.on_message
        self.client.reconnect_delay_set(5, 60)

    def start(self):
        self.write()
        self.client.connect_async(self.ip, 8883, keepalive=60)
        self.client.loop_start()

    def pushall(self):
        self.client.publish(f"device/{self.serial}/request",
                            json.dumps({"pushing": {"sequence_id": "0", "command": "pushall"}}))

    def on_connect(self, client, userdata, flags, rc, props=None):
        if rc != 0:
            print(f"[{self.name}] connect failed: {rc}", flush=True)
            return
        print(f"[{self.name}] connected", flush=True)
        self.connected = True
        client.subscribe(f"device/{self.serial}/report")
        self.pushall()

    def on_disconnect(self, client, userdata, flags, rc, props=None):
        print(f"[{self.name}] disconnected: {rc}", flush=True)
        self.connected = False
        self.write()

    def on_message(self, client, userdata, msg):
        try:
            data = json.loads(msg.payload).get("print", {})
        except ValueError:
            return
        with self.lock:
            self.state.update(data)
            self.last_seen = time.time()
        self.write()

    def write(self):
        with self.lock:
            line = status_line(self.state, self.connected, self.last_seen)
        if line == self.last_written:
            return
        path = os.path.join(OUT_DIR, f"{self.name}.txt")
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="ascii", errors="replace") as f:
            f.write(line)
        os.replace(tmp, path)   # atomic, so ffmpeg never reads a half-written file
        if line.split()[0] != (self.last_written or "").split(" ")[0]:
            print(f"[{self.name}] {line}", flush=True)
        self.last_written = line


def main():
    with open(CONFIG, encoding="utf-8") as f:
        printers = [Printer(**p) for p in json.load(f)]
    os.makedirs(OUT_DIR, exist_ok=True)
    for p in printers:
        p.start()
    tick = 0
    while True:
        time.sleep(30)
        tick += 30
        for p in printers:
            p.write()   # flips to OFFLINE if reports stop
            if p.connected and tick % PUSHALL_EVERY == 0:
                p.pushall()


if __name__ == "__main__":
    main()
