"""Exercise the editor installer's curl retries with a local, interrupted download."""
import hashlib
import json
import os
import re
import subprocess
import tarfile
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Download(BaseHTTPRequestHandler):
    def do_GET(self):
        requested = self.headers.get("Range")
        requests.append(requested)
        resume = requested and mode == "resume"
        self.send_response(206 if resume else 200)
        if resume:
            self.send_header("Content-Range", f"bytes {half}-{len(data)-1}/{len(data)}")
        self.send_header("Content-Length", str(len(data) - half if resume else len(data)))
        self.end_headers()
        if mode == "corrupt":
            self.wfile.write(b"x" * len(data))
        elif len(requests) == 1:
            self.wfile.write(data[:half])  # Close early, forcing curl to retry.
        else:
            self.wfile.write(data[half:] if resume else data)


with tempfile.TemporaryDirectory() as directory, HTTPServer(("127.0.0.1", 0), Download) as server:
    work = Path(directory)
    binary = work / "code-server"
    binary.write_text("#!/bin/sh\necho 1.2.3\n")
    binary.chmod(0o755)
    with tarfile.open(work / "release.tar.gz", "w:gz") as archive:
        archive.add(binary, arcname="release/bin/code-server")
    data = (work / "release.tar.gz").read_bytes()
    half = len(data) // 2
    script = Path("scripts/install-editor.sh").read_text()
    script = script.replace("/opt/", f"{work}/").replace("/usr/local/bin/code-server", f"{work}/link")
    arch = subprocess.check_output(["dpkg", "--print-architecture"], text=True).strip()
    report = work / "build-versions.json"
    report.write_text(json.dumps({"platform": f"linux/{arch}", "optional": {
        "code-server": {"version": "1.2.3", "sha256": hashlib.sha256(data).hexdigest()}}}))
    script = script.replace("/usr/local/share/devstation/build-versions.json", str(report))
    script = re.sub(r"^url=.*", f"url=http://127.0.0.1:{server.server_port}/", script, flags=re.M)
    script = script.replace("sleep 2", ":")
    binary.unlink()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    for mode in ("resume", "ignore-range", "corrupt"):
        requests = []
        root = work / "code-server"
        root.mkdir(exist_ok=True)
        (root / ".agent-devstation-version").write_text("0.1.0")
        result = subprocess.run(["bash", "-c", script], env={**os.environ, "NO_PROXY": "127.0.0.1"},
                                capture_output=True, text=True)
        assert not (work / ".agent-devstation-code-server-staging").exists()
        if mode == "corrupt":
            assert result.returncode != 0 and len(requests) == 6, result.stderr
            assert (root / ".agent-devstation-version").read_text() == "0.1.0"
        else:
            assert result.returncode == 0, result.stderr
            assert requests == [None, f"bytes={half}-"] + ([None] if mode == "ignore-range" else [])
            assert (work / "link").resolve() == root / "bin/code-server"
            assert (root / ".agent-devstation-version").read_text().strip() == "1.2.3"
        print(f"Editor download test passed: {mode}")
    server.shutdown()
