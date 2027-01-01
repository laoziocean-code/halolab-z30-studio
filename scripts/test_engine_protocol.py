#!/usr/bin/env python3
"""M2a protocol smoke tests against the real portrait engine (persistent subprocess).

Aligned with docs/portrait/PORTRAIT_ENGINE_PROTOCOL.md V1.0:
- preview / fullRes rgbaTile pixels arrive as binary frame payload (RGBA8)
- error codes are UPPER_SNAKE_CASE
- shutdown RPC exits the process with code 0
"""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXE = os.environ.get(
    "HALOLAB_ENGINE_EXE",
    r"D:\devtools\target_portrait\release\halolab-portrait-engine.exe",
)
MODELS = os.environ.get("HALOLAB_PORTRAIT_MODELS", r"E:\HaloLabModels\portrait")
PORTRAIT = os.environ.get(
    "HALOLAB_TEST_IMAGE",
    str(ROOT / "app" / "assets" / "presets" / "samples" / "sample_02_portrait.jpg"),
)
CACHE = os.environ.get("HALOLAB_TEST_CACHE", r"E:\HaloLabModels\test_out\smoke_cache")

PASS, FAIL = 0, 0


class Engine:
    def __init__(self, extra_args=()):
        self.events = []
        self.proc = subprocess.Popen(
            [EXE, *extra_args],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

    def send(self, obj, payload=b""):
        header = json.dumps(obj).encode()
        self.proc.stdin.write(struct.pack("<II", len(header), len(payload)))
        self.proc.stdin.write(header)
        self.proc.stdin.write(payload)
        self.proc.stdin.flush()
        while True:
            hl_raw = self._read(8)
            hlen, plen = struct.unpack("<II", hl_raw)
            hdr_raw = self._read(hlen)
            pay = self._read(plen) if plen else b""
            hdr = json.loads(hdr_raw)
            if hdr.get("type") == "event":
                self.events.append(hdr)
                continue
            return hdr, pay

    def call(self, method, params=None, job_id=None, req_id="req-1"):
        h = {"protocol": "1.0.0", "type": "request", "requestId": req_id, "method": method, "params": params or {}}
        if job_id:
            h["jobId"] = job_id
        return self.send(h)

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.proc.stdout.read(n - len(buf))
            if not chunk:
                err = self.proc.stderr.read().decode("utf-8", "replace")[-2000:]
                raise RuntimeError(f"engine closed stdout; stderr tail: {err}")
            buf += chunk
        return buf

    def close(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=5)
        except Exception:
            self.proc.kill()


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  PASS {name}")
    else:
        FAIL += 1
        print(f"  FAIL {name} {detail}")


def main():
    os.makedirs(CACHE, exist_ok=True)
    print(f"engine: {EXE}")
    eng = Engine()

    r, _ = eng.call("initialize", {
        "modelsDir": MODELS,
        "cacheDir": CACHE,
        "preferredDevice": "auto",
        "engineMode": "real",
    }, req_id="r1")
    check("init", r.get("ok") is True and r["result"]["isMock"] is False, json.dumps(r)[:300])
    print(f"    initialize: {json.dumps(r.get('result', {}))[:240]}")

    r, _ = eng.call("getCapabilities", {}, req_id="r2")
    check("caps", r.get("ok") is True)
    caps = r.get("result", {})
    print(f"    device={caps.get('activeDevice')} birefnetMaxEdge={caps.get('birefnetMaxEdge')}")

    r, _ = eng.call("verifyModels", {"modelsDir": MODELS}, req_id="r3")
    check("verify", r.get("ok") is True, json.dumps(r)[:400])
    if r.get("ok"):
        for m in r["result"]["models"]:
            print(f"    model {m['id']}: {m['status']} sha={m.get('actualSha256', '')[:12]}")

    r, _ = eng.call("importImage", {"path": PORTRAIT}, req_id="r4")
    check("import", r.get("ok") is True, json.dumps(r)[:300])

    r, _ = eng.call("createEditSession", {
        "sessionId": "m2a", "sourcePath": PORTRAIT,
        "initialState": {"revision": 0, "params": {}},
    }, req_id="r5")
    check("session", r.get("ok") is True, json.dumps(r)[:300])

    r, _ = eng.call("applyAdjustment", {
        "sessionId": "m2a", "revision": 1,
        "params": {"skin": {"smooth": 0.4, "evenTone": 0.3}, "eyes": {"amount": 0.2}},
    }, req_id="r6")
    check("adjust", r.get("ok") is True, json.dumps(r)[:300])

    r, pay = eng.call("generatePreview", {"sessionId": "m2a", "revision": 1, "maxEdge": 512}, job_id="job-p1", req_id="r7")
    check("preview", r.get("ok") is True, json.dumps(r)[:300])
    if r.get("ok"):
        result = r["result"]
        expected = 4 * int(result["width"]) * int(result["height"])
        check("preview-rgba-payload", len(pay) == expected, f"len={len(pay)} expected={expected}")
        print(f"    preview {result['width']}x{result['height']} device={result.get('activeDevice')}")

    r, _ = eng.call("exportImage", {
        "sessionId": "m2a", "outputPath": PORTRAIT, "format": "jpeg",
    }, job_id="job-guard", req_id="r8a")
    check("overwrite-guard", not r.get("ok") and r.get("error", {}).get("code") == "OUTPUT_OVERWRITES_SOURCE", json.dumps(r)[:300])

    out_jpg = os.path.join(CACHE, "m2a-export.jpg")
    out_tif = os.path.join(CACHE, "m2a-export16.tif")
    r, _ = eng.call("exportImage", {
        "sessionId": "m2a", "outputPath": out_jpg, "format": "jpeg", "quality": 92,
    }, job_id="job-ej", req_id="r8b")
    check("export-jpeg", r.get("ok") is True and r["result"].get("bytes", 0) > 10000, json.dumps(r)[:300])
    r, _ = eng.call("exportImage", {
        "sessionId": "m2a", "outputPath": out_tif, "format": "tiff16", "tiffCompression": "deflate",
    }, job_id="job-et", req_id="r8c")
    check("export-tiff16", r.get("ok") is True and r["result"].get("bitDepth") == 16, json.dumps(r)[:300])

    r, _ = eng.call("detectFaces", {"sessionId": "m2a"}, req_id="r9")
    check("detect", r.get("ok") is True, json.dumps(r)[:300])
    if r.get("ok"):
        print(f"    faces: {r['result'].get('count')}")

    r, _ = eng.call("shutdown", {}, req_id="r10")
    check("shutdown-resp", r.get("ok") is True)
    try:
        rc = eng.proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        rc = None
        eng.proc.kill()
    check("shutdown-exit-0", rc == 0, f"returncode={rc}")

    print(f"\n{PASS} passed, {FAIL} failed")
    sys.exit(1 if FAIL else 0)


if __name__ == "__main__":
    main()
