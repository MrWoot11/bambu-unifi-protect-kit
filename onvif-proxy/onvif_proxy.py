"""ONVIF fix-up proxy in front of go2rtc.

go2rtc's ONVIF server reports every profile as 1920x1080, 30 fps, 8 Mbps. UniFi Protect
copies that into its High/Medium/Low channels, so the low-res substream looks like 1080p.
This proxy passes everything through to go2rtc unchanged (Host header kept, so the RTSP and
snapshot URLs go2rtc builds stay the same) and only rewrites ONVIF answers so that:
  - profiles ending in SUB_SUFFIX get their own encoder config token (vec_sub) with the
    real substream size, fps and bitrate;
  - the main profile can optionally report its real size (MAIN_WIDTH / MAIN_HEIGHT).

Env: UPSTREAM (host:port), SUB_WIDTH, SUB_HEIGHT, SUB_FPS, SUB_KBPS, SUB_GOV,
     MAIN_WIDTH, MAIN_HEIGHT (optional), UPSTREAM_AUTH (optional), LISTEN_PORT (default 80).
Also: Protect sends a garbled Basic login when fetching a third-party camera's snapshot URL,
so with UPSTREAM_AUTH set the proxy logs in to go2rtc itself for /api/frame.jpeg only.
"""
import base64
import http.client
import os
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UPSTREAM = os.environ["UPSTREAM"]
SUFFIX = os.environ.get("SUB_SUFFIX", "_sub")
# SUB_* are optional. Without SUB_WIDTH/SUB_HEIGHT, *_sub profiles are passed through as go2rtc
# reports them. (A separately re-encoded low-res substream made Protect drop and reopen its Low
# connection every ~10 s, so the kit no longer uses one.)
SUB = dict(w=os.environ.get("SUB_WIDTH"), h=os.environ.get("SUB_HEIGHT"), fps=os.environ.get("SUB_FPS", "15"),
           kbps=os.environ.get("SUB_KBPS", "600"), gov=os.environ.get("SUB_GOV", "30"))
SUB_ON = bool(SUB["w"] and SUB["h"])
MAIN_W, MAIN_H = os.environ.get("MAIN_WIDTH"), os.environ.get("MAIN_HEIGHT")
SUB_TOKEN = "vec_sub"
# UPSTREAM_AUTH=user:pass -> /api/frame.jpeg is answered without a login (RTSP :554 is open anyway).
_ua = os.environ.get("UPSTREAM_AUTH")
SNAPSHOT_AUTH = "Basic " + base64.b64encode(_ua.encode()).decode() if _ua else None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-connection"}


def set_encoder(xml, w, h, fps=None, kbps=None, gov=None):
    xml = re.sub(r"<tt:Width>\d+</tt:Width>", f"<tt:Width>{w}</tt:Width>", xml)
    xml = re.sub(r"<tt:Height>\d+</tt:Height>", f"<tt:Height>{h}</tt:Height>", xml)
    if fps:
        xml = re.sub(r"<tt:FrameRateLimit>\d+</tt:FrameRateLimit>", f"<tt:FrameRateLimit>{fps}</tt:FrameRateLimit>", xml)
    if kbps:
        xml = re.sub(r"<tt:BitrateLimit>\d+</tt:BitrateLimit>", f"<tt:BitrateLimit>{kbps}</tt:BitrateLimit>", xml)
    if gov:
        xml = re.sub(r"<tt:GovLength>\d+</tt:GovLength>", f"<tt:GovLength>{gov}</tt:GovLength>", xml)
    return xml


def sub_encoder(xml):
    xml = xml.replace('token="vec"', f'token="{SUB_TOKEN}"').replace("<tt:Name>VEC</tt:Name>", "<tt:Name>VEC_SUB</tt:Name>")
    return set_encoder(xml, SUB["w"], SUB["h"], SUB["fps"], SUB["kbps"], SUB["gov"])


def main_encoder(xml):
    return set_encoder(xml, MAIN_W, MAIN_H) if MAIN_W and MAIN_H else xml


ENC = re.compile(r"<tt:VideoEncoderConfiguration\b.*?</tt:VideoEncoderConfiguration>", re.S)


def fix_profile(m):
    block = m.group(0)
    is_sub = SUB_ON and re.search(r'token="[^"]*' + re.escape(SUFFIX) + '"', block.split(">", 1)[0])
    return ENC.sub(lambda e: sub_encoder(e.group(0)) if is_sub else main_encoder(e.group(0)), block)


def rewrite(req, resp):
    # GetProfiles / GetProfile
    resp = re.sub(r"<trt:Profiles?\b.*?</trt:Profiles?>", fix_profile, resp, flags=re.S)
    # GetVideoEncoderConfigurations: main fixed, plus an extra vec_sub entry
    if "GetVideoEncoderConfigurationsResponse" in resp:
        m = re.search(r"<tt:VideoEncoderConfigurations\b.*?</tt:VideoEncoderConfigurations>", resp, re.S)
        if m:
            main = main_encoder(m.group(0))
            resp = resp.replace(m.group(0), main + (sub_encoder(m.group(0)) if SUB_ON else ""))
    # GetVideoEncoderConfiguration (request was mapped vec_sub -> vec)
    if "GetVideoEncoderConfigurationResponse" in resp:
        if SUB_ON and SUB_TOKEN in req:
            resp = ENC.sub(lambda e: sub_encoder(e.group(0)), resp)
        else:
            resp = ENC.sub(lambda e: main_encoder(e.group(0)), resp)
    # GetVideoEncoderConfigurationOptions for a profile or config
    if "GetVideoEncoderConfigurationOptionsResponse" in resp:
        if SUB_ON and (SUFFIX + "<" in req or SUB_TOKEN in req):
            resp = re.sub(r"<tt:ResolutionsAvailable>.*?</tt:ResolutionsAvailable>",
                          f"<tt:ResolutionsAvailable><tt:Width>{SUB['w']}</tt:Width><tt:Height>{SUB['h']}</tt:Height></tt:ResolutionsAvailable>", resp, flags=re.S)
        elif MAIN_W and MAIN_H:
            resp = re.sub(r"<tt:ResolutionsAvailable>.*?</tt:ResolutionsAvailable>",
                          f"<tt:ResolutionsAvailable><tt:Width>{MAIN_W}</tt:Width><tt:Height>{MAIN_H}</tt:Height></tt:ResolutionsAvailable>", resp, flags=re.S)
    return resp


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if self.path.startswith("/onvif/") or os.environ.get("LOG_ALL"):
            print("%s %s" % (self.address_string(), fmt % args), flush=True)

    def _proxy(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        onvif = self.path.startswith("/onvif/")
        req_text = body.decode("utf-8", "replace") if (onvif and body) else ""
        if SUB_ON and onvif and body and SUB_TOKEN in req_text:
            body = req_text.replace(f">{SUB_TOKEN}<", ">vec<").encode()
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP and k.lower() != "content-length"}
        if SNAPSHOT_AUTH and self.command in ("GET", "HEAD") and self.path.split("?", 1)[0] == "/api/frame.jpeg":
            # Protect sends a garbled Basic header for third-party snapshot URLs, so go2rtc
            # answers 401 and Protect's tiles stay grey. Log in for it on this path only.
            headers = {k: v for k, v in headers.items() if k.lower() != "authorization"}
            headers["Authorization"] = SNAPSHOT_AUTH
        if body is not None:
            headers["Content-Length"] = str(len(body))
        conn = http.client.HTTPConnection(UPSTREAM, timeout=30)
        try:
            conn.request(self.command, self.path, body=body, headers=headers)
            r = conn.getresponse()
            data = r.read()
        except Exception as e:  # upstream down
            self.send_error(502, str(e))
            return
        finally:
            conn.close()
        if onvif and r.status == 200:
            data = rewrite(req_text, data.decode("utf-8", "replace")).encode()
        self.send_response(r.status, r.reason)
        for k, v in r.getheaders():
            if k.lower() not in HOP and k.lower() != "content-length":
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = _proxy


if __name__ == "__main__":
    port = int(os.environ.get("LISTEN_PORT", "80"))
    print(f"onvif-proxy :{port} -> {UPSTREAM}  sub={SUB}  main={MAIN_W}x{MAIN_H}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
