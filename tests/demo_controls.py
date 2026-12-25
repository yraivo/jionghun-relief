# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0"]
# ///
"""Exercise the real launcher, map controls and classic menu in a private session."""
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools import run_hd2d as runner

launch = runner.RuntimeProcesses.launch


def windowless(self, command, **kwargs):
    if "godot" in Path(command[0]).name.lower():
        command = [command[0], "--script", (ROOT / "tests" / script).as_posix(), *command[1:]]
    return launch(self, command, **kwargs)


if __name__ == "__main__":
    os.environ.update(SDL_VIDEO_WINDOW_POS="-3400,-1600", SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0",
                      SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_AUDIODRIVER="dummy", ALSOFT_DRIVERS="null")
    for key in ("APPDATA", "LOCALAPPDATA"):
        directory = ROOT / "out" / "review" / key
        directory.mkdir(parents=True, exist_ok=True)
        os.environ[key] = str(directory)
    portal = "--portal-timing" in sys.argv or "--portal-cold" in sys.argv
    resume = "--resume" in sys.argv
    if resume and portal:
        raise SystemExit("Run --resume separately from portal timing.")
    cold = "--portal-cold" in sys.argv
    os.environ["JIONGHUN_COLD_TEST"] = "1" if cold else "0"
    sys.argv = [arg for arg in sys.argv if arg not in ("--portal-timing", "--portal-cold", "--resume")]
    runner.RuntimeProcesses.launch = windowless
    if resume:
        script, folder = "resume.gd", "resume"
    elif portal:
        script, folder = "portal_timing.gd", "portal-cold" if cold else "portal"
    else:
        script, folder = "demo_controls.gd", "demo"
    sys.argv = [sys.argv[0], "--warp", "3:12,1" if portal else "3:7,20", "--verify-smoke", "out/renders/" + folder,
                "--timeout", "85", *sys.argv[1:]]
    raise SystemExit(runner.main())
