r"""Checks of the bridge release's files: cilib.read_successor, cilib.successor_entries and fetch-successor.py, on scratch folders (run by check-successor.ps1; run nothing else).

  python -I scripts/ci/test_successor.py
"""
import hashlib
import json
import pathlib
import subprocess
import sys
import tempfile

here = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(here))
import cilib  # noqa: E402

failed = 0


def check(what, ok, why=""):
    global failed
    if ok:
        print(f"PASS {what}")
    else:
        print(f"FAIL {what} - {why}")
        failed += 1


def raises(fn, part):
    try:
        fn()
    except ValueError as e:
        return part in str(e)
    return False


with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp)
    setup = root / "LARecompLauncher.exe"
    setup.write_bytes(b"MZ" + bytes(range(256)) * 40)
    sha = hashlib.sha256(setup.read_bytes()).hexdigest()
    size = setup.stat().st_size
    url = "https://github.com/someone/larecomp/releases/download/v0.1.0/LARecompLauncher.exe"

    def config(**over):
        data = {"format": 1, "enabled": True, "name": "LARecomp", "page": "https://github.com/someone/larecomp/releases/tag/v0.1.0",
                "setup": {"asset": "LARecompLauncher.exe", "tag": "v0.1.0", "sha256": sha, "size": size, "urls": [url]}}
        for key, value in over.items():
            if key.startswith("setup_"):
                data["setup"][key[6:]] = value
            else:
                data[key] = value
        path = root / "successor.json"
        path.write_text(json.dumps(data), encoding="utf-8")
        return path

    # --- read_successor
    check("absent file: no successor", cilib.read_successor(root / "nothing.json") is None)
    check("enabled false: no successor", cilib.read_successor(config(enabled=False)) is None)
    good = cilib.read_successor(config())
    check("a valid file reads", good is not None and good["asset"] == "LARecompLauncher.exe" and good["sha256"] == sha and good["size"] == size)
    check("a wrong format is refused", raises(lambda: cilib.read_successor(config(format=2)), "format"))
    check("a name with odd characters is refused", raises(lambda: cilib.read_successor(config(name="<b>x</b>")), "name"))
    check("an asset with a path is refused", raises(lambda: cilib.read_successor(config(setup_asset="..\\evil.exe")), "asset"))
    check("an asset that is not an exe is refused", raises(lambda: cilib.read_successor(config(setup_asset="setup.zip")), "asset"))
    check("a short hash is refused", raises(lambda: cilib.read_successor(config(setup_sha256="abc")), "sha256"))
    check("size 0 is refused", raises(lambda: cilib.read_successor(config(setup_size=0)), "size"))
    check("a size over 300 MB is refused", raises(lambda: cilib.read_successor(config(setup_size=400 * 1024 * 1024)), "size"))
    check("no addresses is refused", raises(lambda: cilib.read_successor(config(setup_urls=[])), "urls"))
    check("http is refused", raises(lambda: cilib.read_successor(config(setup_urls=[url.replace("https", "http")])), "address"))
    check("another host is refused", raises(lambda: cilib.read_successor(config(setup_urls=[url.replace("github.com", "example.com")])), "address"))
    check("another path is refused", raises(lambda: cilib.read_successor(config(setup_urls=["https://github.com/someone/larecomp/raw/main/LARecompLauncher.exe"])), "address"))
    check("an address naming another file is refused", raises(lambda: cilib.read_successor(config(setup_urls=[url.replace("LARecompLauncher.exe", "Other.exe")])), "does not name"))

    # --- successor_entries
    installer, successor = cilib.successor_entries(cilib.read_successor(config()), setup, {"asset": "MCLA-Setup.exe", "sha256": "1" * 64, "size": 100}, "RenanQueiroz/mcla-recomp", "v0.4.0")
    check("the installer entry remains the fork setup", installer["asset"] == "MCLA-Setup.exe")
    check("the successor entry pins the setup", successor["setup"]["asset"] == "LARecompLauncher.exe" and successor["setup"]["sha256"] == sha and successor["setup"]["size"] == size)
    check("it has the fields the older launchers read (asset, sha256, size)", all(k in installer for k in ("asset", "sha256", "size")))
    check("the successor block lists the fork's own release as the last address", successor["setup"]["urls"][-1] == "https://github.com/RenanQueiroz/mcla-recomp/releases/download/v0.4.0/LARecompLauncher.exe"
          and successor["setup"]["urls"][0] == url)
    check("it says what comes over", len(successor["carries"]) == 3 and "language" in " ".join(successor["carries"]))
    other = root / "other" / "LARecompLauncher.exe"
    other.parent.mkdir()
    other.write_bytes(b"MZ-not-the-pinned-file")
    check("another file of the same name is refused", raises(lambda: cilib.successor_entries(cilib.read_successor(config()), other, {}, "x/y", "v1"), "not the pinned"))
    renamed = root / "Renamed.exe"
    renamed.write_bytes(setup.read_bytes())
    check("a file named otherwise is refused", raises(lambda: cilib.successor_entries(cilib.read_successor(config()), renamed, {}, "x/y", "v1"), "named"))

    # --- fetch-successor.py --from
    def fetch(source, config_path, into):
        return subprocess.run([sys.executable, "-I", str(here / "fetch-successor.py"), "--into", str(into), "--config", str(config_path), "--from", str(source)],
                              capture_output=True, text=True)

    web = root / "web"
    web.mkdir()
    (web / "LARecompLauncher.exe").write_bytes(setup.read_bytes())
    out = root / "assets"
    done = fetch(web, config(), out)
    check("fetch-successor takes the pinned file and prints its name", done.returncode == 0 and done.stdout.strip() == "LARecompLauncher.exe" and (out / "LARecompLauncher.exe").is_file(), done.stderr)
    bad = root / "assets-bad"
    (web / "LARecompLauncher.exe").write_bytes(b"MZ-another")
    refused = fetch(web, config(), bad)
    check("fetch-successor refuses another file and leaves nothing", refused.returncode != 0 and not list(bad.glob("*")), refused.stdout + refused.stderr)
    off = fetch(web, config(enabled=False), root / "assets-off")
    check("with the hand-over off it prints nothing and succeeds", off.returncode == 0 and off.stdout.strip() == "")

print()
print("test_successor: all passed" if failed == 0 else f"test_successor: {failed} failed")
if __name__ == "__main__":
    sys.exit(0 if failed == 0 else 1)
if __name__ != "__main__":
    import unittest

    class SuccessorChecks(unittest.TestCase):
        def test_successor_checks(self):
            self.assertEqual(failed, 0, f"{failed} successor checks failed")
