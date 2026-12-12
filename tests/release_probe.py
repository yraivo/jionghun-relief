"""Check the extracted package in a throwaway profile after the first --verify."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

app = Path(sys.argv[1]).resolve() / "app"
runtime = app / "Runtime"
test = Path(__file__).with_suffix(".rb").resolve()
with TemporaryDirectory(dir=app / "out", prefix="probe-") as folder:
    root = Path(folder)
    (root / "source").mkdir()
    for mode in ("story", "roam"):
        for path in ("Save", "SavePicture"):
            (root / mode / path).mkdir(parents=True)
    for name in ("mkxp-z.exe", "x64-msvcrt-ruby310.dll", "zlib1.dll"):
        shutil.copy2(runtime / name, root / name)
    shutil.copytree(runtime / "stdlib", root / "Runtime/stdlib")
    shutil.copy2(runtime / "GeneralUser-GS.sf2", root / "Runtime")
    (root / "Audio/BGM").mkdir(parents=True)
    shutil.copy2(app / "cache/Audio/BGM/016-Shock01.mid", root / "Audio/BGM")
    shutil.copy2(app / "cache/Game.ini", root)
    config = json.loads((runtime / "mkxp.json").read_text(encoding="utf-8"))
    config.update(gameFolder=root.as_posix(), customScript=test.as_posix(), preloadScript=[])
    (root / "mkxp.json").write_text(json.dumps(config), encoding="utf-8")
    (root / "alsoft.ini").write_text("[wave]\nfile = probe.wav\n", encoding="ascii")
    env = os.environ | {
        "SDL_VIDEO_WINDOW_POS": "-3400,-1600", "SDL_WINDOW_ACTIVATE_WHEN_SHOWN": "0",
        "SDL_WINDOW_ACTIVATE_WHEN_RAISED": "0", "SDL_AUDIODRIVER": "dummy",
        "PROBE_BRIDGE": (app / "bridge").as_posix(), "PROBE_STORY": (root / "story").as_posix(),
        "RMHD2D_ROAM_SAVE_DIR": (root / "roam/Save").as_posix(),
        "RMHD2D_ROAM_PICTURE_DIR": (root / "roam/SavePicture").as_posix(),
        "APPDATA": str(root), "LOCALAPPDATA": str(root), "MKXPZ_WINDOWS_CONSOLE": "0",
    }
    for mode in ("unstick", "free_roam", "noclip", "demo", "reopen"):
        if mode not in ("demo", "reopen"):
            for key in ("Save/Save1.rxdata", "Save/Battle_Auto_Save.rxdata", "SavePicture/Save1.png"):
                (root / "roam" / key).unlink(missing_ok=True)
        env["PROBE_MODE"] = mode
        env["ALSOFT_DRIVERS"] = "wave" if mode == "unstick" else "null"
        if mode == "demo":
            env["RMHD2D_START_WARP"] = "3:7,20"
        else:
            env.pop("RMHD2D_START_WARP", None)
        result = root / "result.txt"
        result.unlink(missing_ok=True)
        proc = subprocess.run([str(root / "mkxp-z.exe")], cwd=root, env=env, capture_output=True,
                              creationflags=subprocess.CREATE_NO_WINDOW, timeout=30)
        if not result.exists() or result.read_text(encoding="utf-8") != "pass" or proc.returncode:
            raise RuntimeError((mode, result.read_bytes() if result.exists() else None, proc.stderr[-900:]))
        for sub, expected in (("story", b"story"), ("roam", b"roam")):
            for key in ("Save/Save1.rxdata", "Save/Battle_Auto_Save.rxdata", "SavePicture/Save1.png"):
                assert (root / sub / key).read_bytes() == expected
        print("OK", mode, flush=True)
    audio = (root / "probe.wav").read_bytes()
    if len(audio) < 65536 or len(set(audio[4096:])) < 32:
        raise RuntimeError("No MIDI audio")
    print("MIDI rendered via the bundled sound bank, WAV bytes:", len(audio))
