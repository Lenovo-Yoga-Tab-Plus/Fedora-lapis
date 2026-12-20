"""Exercise the Terra build wrapper offline using a throwaway signing key."""
import io
from pathlib import Path
import runpy
import subprocess
import tempfile
from unittest.mock import patch
from urllib.request import urlopen

root = Path(__file__).resolve().parents[1]
module = root / "katsu/modules/ports/lapis"
run = runpy.run_path(str(root / "scripts/with-terra.py"))["run"]
index = "/repodata/repomd.xml"
xml = b"<repomd/>"


def check_build(args):
    if args[0] == "katsu":
        yaml = Path(args[-1])
        assert yaml.is_file() and yaml.parent != module
        repo = (yaml.parent / "repodir/terra.repo").read_text()
        assert "repo_gpgcheck=1" in repo and "gpgcheck=1" in repo
        url = repo.split("baseurl=")[1].splitlines()[0]
    else:
        url = args[-1].split(",")[1]
    assert url.startswith("http://127.0.0.1:")
    for suffix, expected in [("", xml), (".asc", signature)]:
        with urlopen(url + index + suffix, timeout=3) as response:
            assert response.read() == expected
    return subprocess.CompletedProcess(args, 17)


with tempfile.TemporaryDirectory() as tmp:
    gpg = ["gpg", "--batch", "--homedir", tmp, "--passphrase", ""]
    subprocess.run(gpg + ["--quick-gen-key", "Test <test@example.invalid>", "ed25519", "sign", "1d"], check=True)
    key = Path(tmp) / "key.asc"
    key.write_bytes(subprocess.check_output(gpg + ["--armor", "--export"]))
    signature = subprocess.check_output(gpg + ["--armor", "--detach-sign"], input=xml)
    real_run = subprocess.run

    def dispatch(args, **kwargs):
        if args[0] in ("gpg", "gpgv"):
            return real_run(args, **kwargs)
        return check_build(args)

    def fetch(request, timeout):
        assert request.get_header("Cache-control") == "no-cache"
        return io.BytesIO(next(files))

    with patch.dict(run.__globals__, urlopen=fetch), patch("time.sleep"), patch("subprocess.run", dispatch):
        for command in (["dnf", "--repofrompath", "terra,{terra}"],
                        ["katsu", "-o", "disk-image", module / "lapis-gnome.yaml"],
                        ["katsu", "-o", "disk-image", module / "lapis-plasma.yaml"]):
            files = iter([b"stale", signature, xml, signature])
            assert run(key, command) == 17
        files = iter([b"tampered", signature] * 4)
        try:
            run(key, ["dnf", "terra,{terra}"])
        except subprocess.CalledProcessError as exc:
            assert exc.cmd[0] == "gpgv"
        else:
            raise AssertionError("An invalid signature reached DNF")
