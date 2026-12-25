# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0", "numpy==2.5.5"]
# ///
"""Build a Windows x64 patch from an explicit allowlist. Never include a player's cache."""
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile

import game_profiles
import third_party
from run_hd2d import git_provenance

ROOT = game_profiles.WORKSPACE
SOURCE = game_profiles.default_source()
TEMPLATE = ROOT / "local/build/godot.exe"
FX = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319"
SDK = Path(os.environ["ProgramFiles(x86)"]) / "Windows Kits/10/UnionMetadata"
VERSION = "0.1.2"
IGNORE = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", "*.pdb", "*.log", "rdoc")
HASH = "76269a403bb832599edeee4432a5b7a7e88c018eb5c9c798dfd8289359b0ec07"


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    if source.is_dir():
        shutil.copytree(source, target, ignore=IGNORE)
    else:
        shutil.copyfile(source, target)


def compiler(source, target, kind, refs):
    target.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([FX / "csc.exe", "/nologo", "/platform:x64", "/optimize+", "/codepage:65001",
                    f"/target:{kind}", f"/out:{target}", *(f"/r:{ref}" for ref in refs),
                    ROOT / "tools" / source], check=True)


def python_runtime(out):
    if sys.version_info[:2] != (3, 12) or sys.maxsize <= 2**32:
        raise ValueError("Use 64-bit Python 3.12")
    base = Path(sys.base_prefix)
    for name in ("python.exe", "python3.dll", "python312.dll", "vcruntime140.dll",
                 "vcruntime140_1.dll", "LICENSE.txt"):
        copy(base / name, out / name)
    for binfile in (base / "DLLs").iterdir():
        if binfile.suffix in {".dll", ".pyd"} and not binfile.name.startswith(("_test", "_tk", "tk8", "tcl8")):
            copy(binfile, out / "DLLs" / binfile.name)
    with zipfile.ZipFile(out / "python312.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted((base / "Lib").rglob("*.py")):
            rel = path.relative_to(base / "Lib")
            if not set(rel.parts) & {"test", "tests", "site-packages", "tkinter", "turtledemo",
                                     "idlelib", "ensurepip", "venv", "lib2to3", "unittest"}:
                archive.write(path, rel.as_posix())
    site = Path(sys.prefix) / "Lib/site-packages"
    for name in ("PIL", "rubymarshal", "pypinyin", "numpy", "numpy.libs"):
        if name == "numpy":
            shutil.copytree(site / name, out / "packages" / name,
                            ignore=shutil.ignore_patterns("tests", "__pycache__", "*.pyc", "*.pdb"))
        else:
            copy(site / name, out / "packages" / name)
    for pattern in ("pillow-*.dist-info", "rubymarshal-*.dist-info", "pypinyin-*.dist-info", "numpy-*.dist-info", "pillow.libs"):
        for meta in site.glob(pattern):
            for item in meta.iterdir():
                if item.name.lower() in ("licenses", "license", "license.txt", "metadata", "license.md") or item.suffix == ".dll":
                    copy(item, out / "packages" / meta.name / item.name)
    (out / "python312._pth").write_text("python312.zip\nDLLs\npackages\n../tools\n", encoding="ascii")


def runtime(app):
    folder = SOURCE / "Runtime"
    for name in ("mkxp-z.exe", "zlib1.dll", "x64-msvcrt-ruby310.dll", "scripts", "stdlib",
                 "LICENSE.mkxp-z-with-https.txt"):
        copy(folder / name, app / "Runtime" / name)
    config = json.loads((folder / "mkxp.json").read_text(encoding="utf-8-sig"))
    config.pop("gameFolder", None)
    config["windowTitle"] = "囧魂"
    config["midiSoundFont"] = "Runtime/GeneralUser-GS.sf2"
    (app / "Runtime/mkxp.json").write_text(json.dumps(config, ensure_ascii=False, indent=2), encoding="utf-8")
    third_party.install(app)
    for name in ("LICENSE-OFL-1.1.txt", "NotoSansSC-VF.ttf"):
        copy(SOURCE / "Fonts" / name, app / "Fonts" / name)


def build(target):
    if sha256(TEMPLATE.read_bytes()).hexdigest() != HASH:
        raise ValueError("Expected the Windows x64 release template for Godot 4.7.1")
    app = target / "app"
    app.mkdir(parents=True)
    compiler("Launcher.cs", target / "囧魂.exe", "winexe", ["System.Drawing.dll", "System.Windows.Forms.dll"])
    metadata = sorted(SDK.glob("10.*/Windows.winmd"))
    if not metadata:
        raise FileNotFoundError("请先安装 Windows 10 SDK。")
    compiler("Audio.cs", app / "bin/audio.exe", "exe",
             [FX / "System.Runtime.WindowsRuntime.dll", FX / "System.Runtime.dll", metadata[-1]])
    copy(TEMPLATE, app / "godot/囧魂.exe")
    subprocess.run(["godot_console.exe", "--headless", "--path", ROOT / "godot",
                    "--log-file", target.parent / "pck.log", "--script", ROOT / "tools/pack_game.gd",
                    "--", app / "godot/囧魂.pck", target.parent / "classes.cfg"], check=True, timeout=50)
    if not (app / "godot/囧魂.pck").is_file():
        raise RuntimeError("Renderer was not packed")
    for document in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
        copy(ROOT / document, target / document)
    copy(ROOT / "tests/rgss_battle_fixture.rb", app / "tests/rgss_battle_fixture.rb")
    for name in ("bridge", "packs"):
        copy(ROOT / name, app / name)
    for name in ("run_hd2d", "game_profiles", "export_xp_animations", "export_xp_map", "inspect_xp_map",
                 "build_pbr_materials", "player"):
        copy(ROOT / f"tools/{name}.py", app / f"tools/{name}.py")
    runtime(app)
    python_runtime(app / "python")
    (app / "build.json").write_text(json.dumps(git_provenance() | {"version": VERSION}), encoding="utf-8")
    instructions = (ROOT / "README.md").read_text(encoding="utf-8").split("## 开发与复现")[0].strip()
    (target / "README.md").write_text(instructions + "\n", encoding="utf-8")
    (target / "漫游.cmd").write_bytes('@echo off\r\nchcp 65001 >nul\r\nstart "" "%~dp0囧魂.exe" --demo\r\n'.encode("utf-8"))


def package(folder, name):
    archive = ROOT / "out/release" / f"{name}.zip"
    archive.parent.mkdir(parents=True, exist_ok=True)
    partial = archive.with_suffix(".zip.part")
    with zipfile.ZipFile(partial, "x", zipfile.ZIP_DEFLATED, compresslevel=5) as z:
        for path in sorted(folder.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(folder).as_posix()
            if path.suffix.lower() == ".sf2" and rel != "app/Runtime/GeneralUser-GS.sf2":
                raise ValueError("Unexpected MIDI bank: " + rel)
            if rel.startswith(("app/cache/", "app/out/")) or path.suffix.lower() in {
                    ".rxdata", ".rgssad", ".wav", ".ogg", ".wma", ".mid", ".mp3", ".jpg", ".jpeg",
                    ".png", ".pyc", ".log"}:
                raise ValueError("Unexpected player data: " + rel)
            z.write(path, name + "/" + rel)
    partial.rename(archive)
    digest = sha256(archive.read_bytes()).hexdigest()
    archive.with_suffix(".zip.sha256").write_text(digest + "  " + archive.name + "\n", encoding="ascii", newline="\n")
    print(archive, archive.stat().st_size, digest)


if __name__ == "__main__":
    name = sys.argv[1] if len(sys.argv) == 2 else f"jionghun-relief-v{VERSION}-win64"
    if not name.isascii() or not name.replace("-", "").replace("_", "").replace(".", "").isalnum():
        raise ValueError("Supply a new build name without directories")
    target = ROOT / "out/builds" / name
    if target.exists() or (ROOT / "out/release" / (name + ".zip")).exists():
        raise FileExistsError(target)
    build(target)
    package(target, name)
    third_party.companion(name)
