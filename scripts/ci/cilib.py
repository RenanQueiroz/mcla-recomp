r"""Small helpers the release scripts share (imported; run nothing)."""
import hashlib
import json
import pathlib
import re
import sys


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def sorted_patches(patches):
    """The patches of an SDK's manifest ({"name", "sha256"}), by name, ordinally (by code point:
    the same as scripts/make_pc.ps1's StringComparer.Ordinal for the ASCII names of patches/)."""
    return sorted(patches, key=lambda p: p["name"])


def patches_digest(patches):
    """The SHA-256 (64 hex digits) of the lines "<name> <sha256 of the patch>\\n" of the patches,
    sorted by name. The same patches give the same digest on any PC; the first 12 digits are in the
    names of the SDK bundle and of its source archive, all 64 are in release.json."""
    lines = "".join(f"{p['name']} {p['sha256']}\n" for p in sorted_patches(patches))
    return hashlib.sha256(lines.encode("ascii")).hexdigest()


def stem(sdk_commit, digest):
    """`<SDK commit, 8 digits>-<patches digest, 12 digits>`, as the bundle and the source archive are named."""
    return f"{sdk_commit[:8]}-{digest[:12]}"


def read_installer_header(path):
    """Reads the header of MCLA-Setup.exe's payload from the file (launcher/installer/Payload.cs):
    the installer program, then "MCLAPK1" + NUL, an int32 meta length and the meta ("key=value" lines),
    the Brotli stream of the launcher's files, and at the very end "MCLAPAY1" and the payload's length
    (int64). Returns the meta as a dict of strings; raises ValueError if the file is not that."""
    path = pathlib.Path(path)
    size = path.stat().st_size
    with path.open("rb") as f:
        if f.read(2) != b"MZ":
            raise ValueError(f"{path.name} is not a Windows program")
        f.seek(-16, 2)
        footer = f.read(16)
        if footer[:8] != b"MCLAPAY1":
            raise ValueError(f"{path.name} has no payload (no MCLAPAY1 footer)")
        payload_length = int.from_bytes(footer[8:], "little")
        start = size - 16 - payload_length
        if payload_length < 1_000_000 or start < 100_000:
            raise ValueError(f"{path.name}: the payload length is not believable")
        f.seek(start)
        head = f.read(12)
        if head[:7] != b"MCLAPK1" or head[7:8] != b"\x00":
            raise ValueError(f"{path.name}: the payload has the wrong header")
        meta_length = int.from_bytes(head[8:], "little")
        if not 0 <= meta_length <= 1 << 16:
            raise ValueError(f"{path.name}: the payload header's length is not believable")
        meta_text = f.read(meta_length).decode("utf-8")
    return dict(line.split("=", 1) for line in meta_text.splitlines() if "=" in line)


def check_installer_header(path, tag=None, commit=None, version=None, zip_files=None):
    """read_installer_header plus the checks of a release: every key is in the file itself (not
    supplied by the installer's own defaults), the launcher program is MclaLauncher.exe, and the tag,
    commit, version and the number of files are what is expected (when given). Returns the meta."""
    meta = read_installer_header(path)
    missing = [k for k in ("version", "tag", "commit", "exe", "files", "bytes") if k not in meta]
    if missing:
        raise ValueError(f"the payload header lacks {', '.join(missing)}: it says {meta}")
    for key, want in (("tag", tag), ("commit", commit), ("version", version), ("exe", "MclaLauncher.exe")):
        if want is not None and meta[key] != want:
            raise ValueError(f"the payload says {key}={meta[key]!r}, not {want!r}")
    if not meta["files"].isdigit() or int(meta["files"]) < 100 or not meta["bytes"].isdigit():
        raise ValueError("the payload header does not give the launcher's files")
    if zip_files is not None and int(meta["files"]) != zip_files:
        raise ValueError(f"the launcher zip has {zip_files} files, the installer's payload {meta['files']}")
    return meta


def import_sibling(name):
    """Imports a script of this folder as a module (python -I does not put the folder on the path)."""
    here = str(pathlib.Path(__file__).resolve().parent)
    if here not in sys.path:
        sys.path.insert(0, here)
    return __import__(name)


# --- the bridge release: the hand-over to LARecomp (launcher/successor.json, launcher/successor.ps1) -------------------------------------------------------------------------

SUCCESSOR_URL = re.compile(r"https://github\.com/[A-Za-z0-9][A-Za-z0-9._-]{0,38}/[A-Za-z0-9._-]{1,100}/releases/download/[A-Za-z0-9][A-Za-z0-9._-]{0,62}/[A-Za-z0-9][A-Za-z0-9._-]{0,100}")
SUCCESSOR_MAX_BYTES = 300 * 1024 * 1024


def read_successor(path):
    """The checked contents of launcher/successor.json, or None when the file is absent or says "enabled": false. Raises ValueError with a plain message when it is not usable.
    The same rules as launcher/successor.ps1's Read-SuccessorConfig (the hook that runs on the player's PC)."""
    p = pathlib.Path(path)
    if not p.is_file():
        return None
    data = json.loads(p.read_text(encoding="utf-8-sig"))
    if data.get("format") != 1:
        raise ValueError(f"successor.json has format {data.get('format')}, not 1")
    if not data.get("enabled"):
        return None
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}", str(data.get("name", ""))):
        raise ValueError("successor.json: the name is not plain")
    setup = data.get("setup") or {}
    asset = str(setup.get("asset", ""))
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,100}\.exe", asset):
        raise ValueError("successor.json: setup.asset is not a plain exe file name")
    sha = str(setup.get("sha256", "")).lower()
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        raise ValueError("successor.json: setup.sha256 is not 64 hex digits")
    size = setup.get("size")
    if not isinstance(size, int) or size <= 0 or size > SUCCESSOR_MAX_BYTES:
        raise ValueError("successor.json: setup.size is not the size of a program")
    urls = setup.get("urls") or []
    if not urls:
        raise ValueError("successor.json: setup.urls is empty")
    for url in urls:
        if not SUCCESSOR_URL.fullmatch(url):
            raise ValueError(f"successor.json: {url} is not an https://github.com/<owner>/<repo>/releases/download/<tag>/<asset> address")
        if not url.endswith("/" + asset):
            raise ValueError(f"successor.json: {url} does not name {asset}")
    return {"name": data["name"], "page": str(data.get("page", "")), "asset": asset, "sha256": sha, "size": size, "urls": list(urls), "tag": str(setup.get("tag", ""))}


def successor_entries(config, setup_file, fork_installer, fork_repository, fork_tag):
    """What release.json says about the bridge: ("installer", "successor"). The old fork launchers read "installer" to update themselves (SelfUpdate.HandOver: download that asset,
    check its SHA-256 and size, run it with --update --wait-pid <pid> --dir <folder>); in the bridge release it is LARecomp's setup, which understands those arguments. The fork's own
    MCLA-Setup.exe stays in the release as "forkInstaller". The file must be exactly the pinned one."""
    f = pathlib.Path(setup_file)
    if f.name != config["asset"]:
        raise ValueError(f"the successor's setup is named {f.name}, successor.json says {config['asset']}")
    size = f.stat().st_size
    sha = sha256_file(f)
    if size != config["size"] or sha != config["sha256"]:
        raise ValueError(f"{f.name} is {sha} ({size} bytes), not the pinned {config['sha256']} ({config['size']} bytes)")
    installer = {
        "asset": f.name,
        "sha256": sha,
        "size": size,
        "version": config["tag"],
        "successor": True,
        "usage": (f"In the bridge release this is {config['name']}'s setup, not MCLA-Setup.exe. A fork launcher that updates itself downloads it, checks its SHA-256 and runs it with: "
                  "--update --wait-pid <the launcher's process id> --dir <the launcher's folder>, or --import-pointer <install.json>. It then brings the save, the achievements and the language "
                  "over and leaves this version installed (it is only read)."),
        "unsigned": True,
    }
    successor = {
        "name": config["name"],
        "page": config["page"],
        "tag": config["tag"],
        "setup": {"asset": f.name, "sha256": sha, "size": size, "urls": config["urls"] + [f"https://github.com/{fork_repository}/releases/download/{fork_tag}/{f.name}"]},
        "carries": ["the saved game", "the achievements (merged, the earlier unlock time wins)", "the game's language"],
        "keeps": "this version stays installed and works until it is removed from the new launcher's page",
    }
    return installer, successor
