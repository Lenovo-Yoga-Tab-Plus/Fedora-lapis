"""Keep a verified Terra metadata pair together for one DNF or Katsu run."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import quote, urlsplit
from urllib.request import Request, urlopen

BASE = "https://repos.fyralabs.com/terra45"
INDEX = "/repodata/repomd.xml"


def snapshot(directory, key):
    ring = directory / "terra.gpg"
    subprocess.run(["gpg", "--batch", "--dearmor", "-o", ring, key], check=True)
    for attempt in range(4):
        try:
            for name in ("repomd.xml", "repomd.xml.asc"):
                request = Request(f"{BASE}/repodata/{name}", headers={"Cache-Control": "no-cache"})
                with urlopen(request, timeout=30) as response:
                    (directory / name).write_bytes(response.read(1024 * 1024))
            subprocess.run(["gpgv", "--keyring", ring, directory / "repomd.xml.asc",
                            directory / "repomd.xml"], check=True)
            return {INDEX + suffix: (directory / ("repomd.xml" + suffix)).read_bytes()
                    for suffix in ("", ".asc")}
        except (OSError, subprocess.CalledProcessError) as exc:
            if attempt == 3:
                raise
            print(f"Refreshing both Terra metadata files after {exc}", file=sys.stderr)
            time.sleep(5 * 2**attempt)


class TerraHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        raw_path = urlsplit(self.path).path
        if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in raw_path):
            self.send_error(400)
            return
        data = self.server.snapshot.get(raw_path)
        if data is None:
            # DNF follows HTTPS for checksum-named metadata and signed RPMs.
            safe_path = quote(raw_path.lstrip("/"), safe="/-_.~+:@%").replace("\r", "").replace("\n", "")
            self.send_response(302)
            self.send_header("Location", f"{BASE}/{safe_path}")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    do_HEAD = do_GET


def run(key, command):
    with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), TerraHandler) as server:
        directory = Path(tmp)
        server.snapshot = snapshot(directory, key)
        url = f"http://127.0.0.1:{server.server_port}"
        if command[0] == "katsu":
            yaml = Path(command[-1])
            module = shutil.copytree(yaml.parent, directory / "lapis")
            repo = module / "repodir/terra.repo"
            original = repo.read_text()
            source = "baseurl=https://repos.fyralabs.com/terra$releasever"
            if source not in original:
                raise ValueError("Unexpected Terra base URL")
            repo.write_text(original.replace(source, "baseurl=" + url))
            command[-1] = str(module / yaml.name)
        else:
            command = [arg.replace("{terra}", url) for arg in command]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            return subprocess.run(command).returncode
        finally:
            server.shutdown()


if __name__ == "__main__":
    sys.exit(run(sys.argv[1], sys.argv[2:]))
