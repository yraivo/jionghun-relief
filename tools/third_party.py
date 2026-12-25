"""Collect pinned upstream notices and a separate source companion. No network at play time."""
from hashlib import sha256
import json
from pathlib import Path
import shutil
import tarfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "local/build/rc1"
LOCK = Path(__file__).with_name("dependencies.json")
INPUTS = json.loads(LOCK.read_text(encoding="utf-8"))
RUNTIME = {
    "mkxp-z.exe": "0dc72dbd8c0ec3e3877e3a6dd5c2520a870ae30c2adf8529624efc10d6fa6b64",
    "x64-msvcrt-ruby310.dll": "6f88d652630cff7a3c59fd7cc1347c215c6e46daa16f62e26a3545462d55fb32",
    "zlib1.dll": "93e9243a44c29200eeacaf9658efe2558581770e4b11ca4b500e18e424a6e3b5",
}


def check(path, digest):
    with path.open("rb") as stream:
        if sha256_digest(stream) != digest:
            raise ValueError(f"SHA-256 mismatch: {path}")


def sha256_digest(stream):
    digest = sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def sources(fetch=False):
    for name, entry in INPUTS.items():
        path = CACHE / entry["file"]
        if fetch and not path.is_file():
            CACHE.mkdir(parents=True, exist_ok=True)
            part = path.with_suffix(path.suffix + ".part")
            with urllib.request.urlopen(entry["url"], timeout=120) as response, part.open("wb") as stream:
                shutil.copyfileobj(response, stream)
            check(part, entry["sha256"])
            part.replace(path)
        check(path, entry["sha256"])
        yield name, path, entry


def read_member(path, name):
    if path.suffix == ".zip":
        with zipfile.ZipFile(path) as archive:
            return archive.read(archive.namelist()[0].split("/")[0] + "/" + name)
    with tarfile.open(path) as archive:
        member = archive.getmember(archive.getnames()[0].split("/")[0] + "/" + name)
        if not member.isfile():
            raise ValueError(name)
        return archive.extractfile(member).read()


def install(app):
    licenses = app / "licenses"
    licenses.mkdir()
    runtime = app / "Runtime"
    for file, expected in RUNTIME.items():
        check(runtime / file, expected)
    entries = ["Binary SHA-256", *(f"{digest}  {file}" for file, digest in RUNTIME.items())]
    shutil.copyfile(LOCK, licenses / LOCK.name)
    for name, archive, entry in sources():
        entries.extend(("", name, entry["url"], entry["sha256"] + "  " + archive.name))
        for member in entry["licenses"]:
            label = name + "-" + member.replace("/", "-")
            (licenses / label).write_bytes(read_member(archive, member))
        if name == "GeneralUser-GS":
            bank = runtime / "GeneralUser-GS.sf2"
            bank.write_bytes(read_member(archive, bank.name))
            check(bank, "9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe")
        if name == "mkxp-z":
            for script in (runtime / "scripts").rglob("*.rb"):
                original = read_member(archive, script.relative_to(runtime).as_posix())
                if original.replace(b"\r\n", b"\n") != script.read_bytes().replace(b"\r\n", b"\n"):
                    raise ValueError("Unexpected runtime script: " + script.name)
    (runtime / "SOURCES.txt").write_text("\n".join(entries) + "\n", encoding="utf-8")


def companion(name):
    dest = ROOT / "out/sources" / (name + "-runtime-sources.zip")
    dest.parent.mkdir(exist_ok=True, parents=True)
    with zipfile.ZipFile(dest, "x", compression=zipfile.ZIP_STORED) as bundle:
        bundle.write(LOCK, LOCK.name)
        bundle.write(ROOT / "THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.md")
        for component, archive, _ in sources():
            if component != "GeneralUser-GS":
                bundle.write(archive, archive.name)
    with dest.open("rb") as stream:
        digest = sha256_digest(stream)
    dest.with_suffix(".zip.sha256").write_text(digest + "  " + dest.name + "\n", encoding="ascii", newline="\n")


if __name__ == "__main__":
    for name, path, _ in sources(fetch=True):
        print("Verified", name)
