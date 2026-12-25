# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0"]
# ///
"""Warp the real game through every 3D map and photograph the live view.

uv run tests/live_tour.py [map ids...]      Pictures and tour.json land in out/renders/tour.
Set LIVE_TOUR_MINIMIZE=1 to minimize during transfers and restore for the final smoke check.
"""
import json
import os
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools import game_profiles, run_hd2d as runner

launch = runner.RuntimeProcesses.launch
REPORT = ROOT / "out/renders/tour/tour.json"


class TourMonitor:
    """Check progress from the launcher's poll loop even when Godot stops pumping frames."""
    def __init__(self, process):
        self.process = process
        self.deadline = time.monotonic() + 90
        self.size = 0
        self.next_check = 0

    @property
    def returncode(self):
        return self.process.returncode

    def poll(self):
        code = self.process.poll()
        now = time.monotonic()
        if code is None and now >= self.next_check:
            self.next_check = now + 1
            size = REPORT.stat().st_size if REPORT.is_file() else 0
            if size > self.size:
                self.size = size
                self.deadline = now + 45  # allow one missed 25 s landing plus capture
            if now >= self.deadline:
                raise RuntimeError(f"Tour stopped making progress. See {REPORT} and {runner.RUNTIME / 'godot.log'}")
        return code


def windowless(self, command, **kwargs):
    if "godot" in Path(command[0]).name.lower():
        runner.output_path(REPORT).unlink(missing_ok=True)
        command = [command[0], "--script", (ROOT / "tests/live_tour.gd").as_posix(), *command[1:]]
        return TourMonitor(launch(self, command, **kwargs))
    return launch(self, command, **kwargs)


if __name__ == "__main__":
    ids = [int(value) for value in sys.argv[1:]]
    if not ids:
        index = game_profiles.PROFILES[game_profiles.DEFAULT_GAME].export_dir / "maps_index.json"
        ids = [m["map_id"] for m in json.loads(index.read_text(encoding="utf-8"))["maps"] if not m["classic_only"]]
    os.environ.update(SDL_VIDEO_WINDOW_POS="-3400,-1600", SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0",
                      SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_AUDIODRIVER="dummy", ALSOFT_DRIVERS="null",
                      LIVE_TOUR_MAPS=json.dumps(ids))
    for key in ("APPDATA", "LOCALAPPDATA"):
        directory = ROOT / "out/review" / key
        directory.mkdir(parents=True, exist_ok=True)
        os.environ[key] = str(directory)
    runner.RuntimeProcesses.launch = windowless
    sys.argv = [sys.argv[0], "--warp", "3:7,20", "--verify-smoke", "out/renders/tour", "--timeout", str(60 + 15 * len(ids))]
    code = runner.main()
    rows = json.loads(REPORT.read_text(encoding="utf-8")) if REPORT.is_file() else []
    lost = [row for row in rows if not row["landed"] or not row["still_landed"]]
    print(f"{len(rows)}/{len(ids)} maps visited, {len(lost)} did not stay in 3D: "
          + ", ".join(f"{row['map_id']} ({row['reason'] or row['scene']})" for row in lost))
    raise SystemExit(code or len(rows) != len(ids))
