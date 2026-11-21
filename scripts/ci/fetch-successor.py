r"""Fetches the successor's setup for the bridge release (launcher/successor.json "enabled": true) into the release's assets folder, and checks it against the pins.

  python fetch-successor.py --into <folder> [--config launcher/successor.json] [--from <folder>]

Prints the file name when there is a successor (nothing when successor.json is off, so the workflow can tell). The file is kept only when its size and SHA-256 are the pinned ones
(the same pins the hook in launcher/successor.ps1 checks on the player's PC); a download of another size or hash is deleted and the script fails. --from takes the file from a
folder instead of the web (a local rehearsal of the release). The addresses are https://github.com/<owner>/<repo>/releases/download/<tag>/<asset> only (cilib.read_successor).
"""
import argparse
import pathlib
import sys
import time
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import cilib  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("--into", required=True)
ap.add_argument("--config", default=str(pathlib.Path(__file__).resolve().parents[2] / "launcher" / "successor.json"))
ap.add_argument("--from", dest="source", default="")
a = ap.parse_args()

try:
    config = cilib.read_successor(a.config)
except ValueError as e:
    sys.exit(f"fetch-successor: {e}")
if config is None:
    sys.exit(0)

into = pathlib.Path(a.into)
into.mkdir(parents=True, exist_ok=True)
target = into / config["asset"]
part = target.with_name(target.name + ".part")


def exact(path):
    return path.is_file() and path.stat().st_size == config["size"] and cilib.sha256_file(path) == config["sha256"]


if exact(target):
    print(config["asset"])
    sys.exit(0)

last = "no address worked"
if a.source:
    src = pathlib.Path(a.source) / config["asset"]
    if not src.is_file():
        sys.exit(f"fetch-successor: {src} is not there")
    part.write_bytes(src.read_bytes())
    if not exact(part):
        part.unlink(missing_ok=True)
        sys.exit(f"fetch-successor: {src} is not the pinned file ({config['sha256']}, {config['size']} bytes)")
    part.replace(target)
    print(config["asset"])
    sys.exit(0)

for url in config["urls"]:
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(url, timeout=60) as response, open(part, "wb") as out:
                while True:
                    chunk = response.read(1 << 20)
                    if not chunk:
                        break
                    out.write(chunk)
                    if out.tell() > config["size"]:
                        raise ValueError("more bytes than the pinned size")
            if not exact(part):
                part.unlink(missing_ok=True)
                sys.exit(f"fetch-successor: {url} is not the pinned file ({config['sha256']}, {config['size']} bytes): refused")
            part.replace(target)
            print(config["asset"])
            sys.exit(0)
        except (OSError, ValueError) as e:
            part.unlink(missing_ok=True)
            last = f"{url}: {e}"
            if attempt < 3:
                time.sleep(2 * attempt)
sys.exit(f"fetch-successor: could not download the successor's setup ({last})")
