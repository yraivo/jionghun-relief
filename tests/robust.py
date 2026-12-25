# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0"]
# ///
"""Run fault probes with disposable profiles and synthetic game data. uv run tests/robust.py"""
from collections import Counter
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools import game_profiles, run_hd2d as runner


def ruby_probe(root):
    # Only the standalone VM and Ruby standard library are needed.
    runtime = ROOT / "local/robust-runtime"
    if not runtime.is_dir():
        runtime = game_profiles.PROFILES[game_profiles.DEFAULT_GAME].runtime
    for binary in ("mkxp-z.exe", "x64-msvcrt-ruby310.dll", "zlib1.dll"):
        shutil.copyfile(runtime / binary, root / binary)
    for profile in ("source", "story", "roam"):
        for kind in ("Save", "SavePicture"):
            (root / profile / kind).mkdir(parents=True)
    (root / "Game.ini").write_text("[Game]\nTitle=Probe\nScripts=Data\\Scripts.rxdata\n")
    config = dict(rgssVersion=1, gameFolder=root.as_posix(), preloadScript=[],
                  customScript=Path(__file__).with_suffix(".rb").resolve().as_posix())
    (root / "mkxp.json").write_text(json.dumps(config))
    env = dict(SDL_VIDEO_WINDOW_POS="-3400,-1600", SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0",
               SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_AUDIODRIVER="dummy", ALSOFT_DRIVERS="null",
               APPDATA=str(root), LOCALAPPDATA=str(root), MKXPZ_WINDOWS_CONSOLE="0",
               PROBE_STDLIB=(runtime / "stdlib").as_posix(), PROBE_BRIDGE=(ROOT / "bridge").as_posix(),
               RMHD2D_SAVE_DIR=(root / "story/Save").as_posix(),
               RMHD2D_SAVE_PICTURE_DIR=(root / "story/SavePicture").as_posix(),
               RMHD2D_ROAM_SAVE_DIR=(root / "roam/Save").as_posix(),
               RMHD2D_ROAM_PICTURE_DIR=(root / "roam/SavePicture").as_posix())
    launch = runner.RuntimeProcesses.launch
    attempts = Counter()

    def start(processes, command, **kwargs):
        if command[0] == "mock-renderer":
            return Mock(poll=lambda: None, returncode=None)
        if command[0] == str(root / "mkxp-z.exe") and crash:
            command = [sys.executable, "-c", "raise SystemExit(19)"]
        kwargs["env"].update(env)
        return launch(processes, command, **kwargs)

    def export(data, exports, map_id):
        attempts[map_id] += 1
        if (map_id == 1 and attempts[1] <= 3) or (map_id == 2 and attempts[2] == 1):
            raise OSError("injected export failure")
        time.sleep(0.25)
        (exports / f"ready-{map_id}").touch()

    # Keep the real request loop and worker. The VM drives its own TCP client.
    data = SimpleNamespace(map_infos={1, 2})
    locked = root / "story/Save/locked.rxdata"
    locked.write_bytes(b"old")
    with (locked.open("rb"),  # Windows permits writing, but denies replacement.
          patch.object(runner, "RUNTIME", root), patch.object(runner.RuntimeProcesses, "launch", start),
          patch.object(runner, "prepare_maps", return_value=(data, set(), None)),
          patch.object(runner, "stage_runtime"), patch.object(runner, "export_animations"),
          patch.object(runner, "export_map", export)):
        crash = False
        runner.run_session(root / "source", "mock-renderer", False, 30, root, root, {})
        crash = True
        with patch.object(runner, "read_port", return_value=1234):
            try:
                runner.run_session(root / "source", "mock-renderer", False, 30, root, root, {})
            except RuntimeError as error:
                assert "意外退出" in str(error) and "19" in str(error), error
                print("OK", error)
            else:
                raise AssertionError("silent game crash")
    result = root / "result.txt"
    message = result.read_text(encoding="utf-8") if result.exists() else (root / "mkxp.log").read_bytes()[-1000:]
    if message != "pass" or attempts != {1: 4, 2: 2}:
        raise RuntimeError((message, attempts))
    print("OK Ruby saves and map exports", attempts, flush=True)


if __name__ == "__main__":
    (ROOT / "out").mkdir(exist_ok=True)
    with TemporaryDirectory(dir=ROOT / "out", prefix="robust-") as folder:
        ruby_probe(Path(folder))
        proc = subprocess.run(["godot_console.exe", "--headless", "--path", str(ROOT / "godot"),
                               "--script", str(Path(__file__).with_suffix(".gd").resolve()), "--", folder],
                              env=os.environ | {"APPDATA": folder, "LOCALAPPDATA": folder},
                              capture_output=True, timeout=45, creationflags=subprocess.CREATE_NO_WINDOW)
        print((proc.stdout + proc.stderr).decode(errors="replace"))
        if proc.returncode or b"ERROR:" in proc.stdout + proc.stderr or b"OK Godot fault probes" not in proc.stdout:
            raise SystemExit(1)
