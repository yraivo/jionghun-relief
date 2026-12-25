# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0"]
# ///
"""Run mkxp-z and Godot against a private working copy of an RGSS game."""

import argparse
import ctypes
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from ctypes import wintypes
from pathlib import Path
from tempfile import TemporaryDirectory

if __package__:
    from . import game_profiles
    from .export_xp_animations import export_animations
    from .export_xp_map import GameData, checked_output
else:
    import game_profiles
    from export_xp_animations import export_animations
    from export_xp_map import GameData, checked_output

WORKSPACE = Path(__file__).resolve().parents[1]
RUNTIME = WORKSPACE / "out" / "runtime"
GAME = game_profiles.PROFILES[game_profiles.DEFAULT_GAME].game_dir
RUNTIME_BINARIES = ("mkxp-z.exe", "x64-msvcrt-ruby310.dll", "zlib1.dll")
RUNTIME_TREES = ("Audio", "Data", "Fonts", "Graphics", "VideoTools")
MENU_MILESTONES = (
    "menu_01_main.png", "menu_02_item.png", "menu_03_equip.png", "menu_04_status.png",
    "menu_05_task.png", "menu_06_save.png", "dialogue_no_flash_portrait.png", "turbo_175x_badge.png",
)
MILESTONES = (
    "step3_01_classic_fallback.png",
    "step3_02_map002_live_fuki.png",
    "step3_03_map003_live_transfer_7_20.png",
    "step3_04_map003_f3_classic_toggle.png",
    "step3b_item_toast.png",
    "step3b_hd_menu_backdrop.png",
    "map_004_forest_south.png",
)
BATTLE_MILESTONES = (
    "battle_01_rtab_command.png",
    "battle_02_target_enemy_hp.png",
    "battle_03_skill_drawer.png",
    "battle_04_action_damage_vfx.png",
    "battle_05_victory_result.png",
)
WARP_MILESTONES = ("warp_01_direct_map014.png", "warp_02_f6_panel.png")


def git_provenance():
    build = WORKSPACE / "build.json"
    if build.is_file():
        return json.loads(build.read_text(encoding="utf-8"))
    head = subprocess.run(["git", "-C", str(WORKSPACE), "rev-parse", "HEAD"],
                          capture_output=True, text=True, check=False)
    dirty = subprocess.run(["git", "-C", str(WORKSPACE), "status", "--porcelain"],
                           capture_output=True, text=True, check=False)
    clean = dirty.returncode == 0 and not dirty.stdout.strip()
    return {
        "git_head": head.stdout.strip() if head.returncode == 0 else "",
        "git_clean": clean,
        "git_dirty": not clean,
    }


def output_path(path):
    """Refuse redirected output directories and existing linked destination files."""
    current = WORKSPACE
    for part in path.relative_to(WORKSPACE).parts:
        current /= part
        if current.is_symlink() or current.resolve() != current:
            raise ValueError(f"Output path is redirected: {current}")
    if path.is_file() and path.stat().st_nlink != 1:
        raise ValueError(f"Output file has multiple hard links: {path}")
    return path


def write_json(path, value):
    path = output_path(path)
    stage = output_path(path.with_suffix(".tmp"))
    stage.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    stage.replace(path)


def snapshot(root):
    """Record the inventory, modification and creation times, and every file's bytes."""
    if not root.is_dir():
        raise FileNotFoundError(root)
    entries = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            info = path.lstat()
            key = path.relative_to(root).as_posix()
            times = [info.st_mtime_ns, getattr(info, "st_birthtime_ns", info.st_ctime_ns)]
            if path.is_symlink():
                entries[key] = ["link", *times, os.readlink(path)]
            elif path.is_file():
                with path.open("rb") as stream:
                    digest = hashlib.file_digest(stream, "sha256").hexdigest()
                entries[key] = ["file", *times, info.st_size, digest]
            else:
                entries[key] = ["directory", *times]
    return dict(sorted(entries.items()))


def check_snapshots(before, after):
    for name, entries in before.items():
        current = after[name]
        changed = sorted(key for key in entries.keys() | current.keys() if entries.get(key) != current.get(key))
        if changed:
            raise RuntimeError(f"{name}: {len(changed)} entries changed: {', '.join(changed[:8])}")


@contextmanager
def exclusive_runtime(directory=RUNTIME):
    import msvcrt

    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "run.lock"
    if path.resolve() != path or (path.exists() and path.stat().st_nlink > 1):
        raise ValueError("启动锁文件异常。")
    with path.open("a+b") as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise RuntimeError("囧魂已经在运行，请先退出上一次启动的游戏。") from error
        try:
            yield
        finally:
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)


def link_cache_tree(source, dest, cleanup):
    # Only prepared private cache trees in the installed player are eligible.
    # Never point the working game at a developer's original game directory.
    if cleanup is not None and source.resolve() == source:
        import _winapi
        try:
            _winapi.CreateJunction(str(source), str(dest))
        except OSError:
            if dest.exists():
                raise
        else:
            cleanup.callback(os.rmdir, dest)
            return
    shutil.copytree(source, dest)


def stage_runtime(game, stage, *, verify_battle=False, runtime_source=None, scripts_path=None, cleanup=None):
    # Both the SDL executable directory and gameFolder stay under out/.
    runtime_source = runtime_source or game / "Runtime"
    if any(folder.resolve().is_relative_to(game.resolve()) for folder in (stage, RUNTIME)):
        raise ValueError("The runtime must be staged outside the source game.")
    packaged = (game == WORKSPACE / "cache" and runtime_source == WORKSPACE / "Runtime"
                and (game / ".ready").is_file())
    if not packaged:
        cleanup = None
    trees = {folder.name.casefold(): folder for folder in game.iterdir() if folder.is_dir()}
    for directory in RUNTIME_TREES:
        source = trees.get(directory.casefold())
        if source is not None:
            link_cache_tree(source, stage / source.name, cleanup)
    ini = (game / "Game.ini").read_bytes()
    if scripts_path is not None:
        # Game.ini may have a legacy-encoded title. Replace only the ASCII setting.
        newline = b"\r\n" if b"\r\n" in ini else b"\n"
        setting = b"Scripts=" + scripts_path.encode("ascii")
        ini, replaced = re.subn(rb"(?im)^[ \t]*Scripts[ \t]*=[^\r\n]*", lambda _: setting, ini, count=1)
        if not replaced:
            ini = ini.rstrip(b"\r\n") + newline + setting + newline
    (stage / "Game.ini").write_bytes(ini)
    runtime = stage / "Runtime"
    runtime.mkdir()
    for directory in ("scripts", "stdlib"):
        link_cache_tree(runtime_source / directory, runtime / directory, cleanup)
    soundfont = "GeneralUser-GS.sf2" if packaged else "GMGSx.sf2"
    if packaged:
        try:
            os.link(runtime_source / soundfont, runtime / soundfont)
        except OSError:
            shutil.copyfile(runtime_source / soundfont, runtime / soundfont)
    else:
        shutil.copyfile(runtime_source / soundfont, runtime / soundfont)
    for name in RUNTIME_BINARIES:
        source = runtime_source / name
        destination = output_path(RUNTIME / name)
        if not destination.is_file() or source.stat().st_size != destination.stat().st_size or (
            source.stat().st_mtime_ns != destination.stat().st_mtime_ns
        ):
            temporary = output_path(destination.with_suffix(".copy"))
            shutil.copy2(source, temporary)
            temporary.replace(destination)
    config = json.loads((runtime_source / "mkxp.json").read_text(encoding="utf-8-sig"))
    config["windowTitle"] = "囧魂"
    if (stage / "Fonts" / "NotoSansSC-VF.ttf").is_file():
        # mkxp-z searches bundled font families even on a Windows installation
        # with Chinese fonts. Map the requested families only in our private mkxp-z configuration.
        aliases = {"黑体", "宋体", "新細明體", "標楷體", "Arial", "SimHei", "SimSun"}
        existing = config.get("fontSub", [])
        if isinstance(existing, str):
            existing = [existing]
        replaced = {name.casefold() for name in aliases}
        config["fontSub"] = [entry for entry in existing if entry.partition(">")[0].casefold() not in replaced]
        config["fontSub"] += [f"{name}>Noto Sans SC" for name in sorted(aliases)]
    previous = config.get("preloadScript", [])
    if isinstance(previous, str):
        previous = [previous]
    config["preloadScript"] = [*previous, *((WORKSPACE / "bridge" / name).as_posix()
                                           for name in ("win32_compat.rb", "rgss_bridge.rb"))]
    if verify_battle:
        config["preloadScript"].append((WORKSPACE / "tests" / "rgss_battle_fixture.rb").as_posix())
    config["gameFolder"] = stage.as_posix()
    write_json(RUNTIME / "mkxp.json", config)


class IoCounters(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint64) for name in (
        "read_ops", "write_ops", "other_ops", "read_bytes", "write_bytes", "other_bytes",
    )]


class JobLimits(ctypes.Structure):
    _fields_ = [
        ("process_time", ctypes.c_int64), ("job_time", ctypes.c_int64), ("flags", wintypes.DWORD),
        ("minimum", ctypes.c_size_t), ("maximum", ctypes.c_size_t), ("processes", wintypes.DWORD),
        ("affinity", ctypes.c_size_t), ("priority", wintypes.DWORD), ("scheduling", wintypes.DWORD),
    ]


class ExtendedJobLimits(ctypes.Structure):
    _fields_ = [("basic", JobLimits), ("io", IoCounters), ("process_memory", ctypes.c_size_t),
                ("job_memory", ctypes.c_size_t), ("peak_process", ctypes.c_size_t),
                ("peak_job", ctypes.c_size_t)]


class JobProcesses(ctypes.Structure):
    _fields_ = [("assigned", wintypes.DWORD), ("count", wintypes.DWORD), ("pids", ctypes.c_size_t * 16)]


class RuntimeProcesses:
    """Use a kill-on-close job so the Godot console wrapper's child is also reaped."""

    def __enter__(self):
        self.kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        self.kernel.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
        self.kernel.CreateJobObjectW.restype = wintypes.HANDLE
        self.kernel.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
        self.kernel.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        self.kernel.QueryInformationJobObject.argtypes = [
            wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p,
        ]
        self.kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        self.resume = ctypes.WinDLL("ntdll").NtResumeProcess
        self.resume.argtypes = [wintypes.HANDLE]
        self.resume.restype = ctypes.c_long
        self.job = self.kernel.CreateJobObjectW(None, None)
        if not self.job:
            raise ctypes.WinError(ctypes.get_last_error())
        limits = ExtendedJobLimits()
        limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not self.kernel.SetInformationJobObject(self.job, 9, ctypes.byref(limits), ctypes.sizeof(limits)):
            error = ctypes.WinError(ctypes.get_last_error())
            self.kernel.CloseHandle(self.job)
            raise error
        self.children = []
        return self

    def launch(self, command, *, cwd, log, env=None):
        with output_path(log).open("wb") as output:
            # Attach before the first instruction so a console wrapper cannot start an untracked child.
            process = subprocess.Popen(command, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=output,
                                       stderr=subprocess.STDOUT, creationflags=0x4 | subprocess.CREATE_NO_WINDOW)
        self.children.append(process)
        if not self.kernel.AssignProcessToJobObject(self.job, int(process._handle)):
            process.kill()
            raise ctypes.WinError(ctypes.get_last_error())
        result = self.resume(int(process._handle))
        if result:
            raise RuntimeError(f"Could not resume {command[0]} (NTSTATUS {result & 0xffffffff:08x})")
        return process

    def __exit__(self, *_):
        try:
            processes = JobProcesses()
            if self.kernel.QueryInformationJobObject(self.job, 3, ctypes.byref(processes), ctypes.sizeof(processes), None):
                pids = set(processes.pids[:processes.count])
                visit_windows(pids, close_window)
                expires = time.monotonic() + 1.5
                while time.monotonic() < expires and any(process.poll() is None for process in self.children):
                    time.sleep(0.05)
        finally:
            self.kernel.CloseHandle(self.job)
        for process in self.children:
            process.wait(timeout=10)


def visit_windows(pids, action):
    user32 = ctypes.WinDLL("user32")
    callback_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    user32.EnumWindows.argtypes = [callback_type, wintypes.LPARAM]
    user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]

    @callback_type
    def visit(window, _):
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(window, ctypes.byref(owner))
        if owner.value in pids:
            action(user32, window)
        return True

    user32.EnumWindows(visit, 0)


def set_mkxp_window_visible(user32, window, visible):
    user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
    name = ctypes.create_unicode_buffer(128)
    user32.GetClassNameW(window, name, len(name))
    if name.value == "SDL_app":
        user32.ShowWindow(window, 5 if visible else 0)  # SW_SHOW / SW_HIDE


def wait_for_classic(process):
    visit_windows({process.pid}, lambda user32, window: set_mkxp_window_visible(user32, window, True))
    print("已切换至经典窗口。", flush=True)
    if process.wait():
        raise RuntimeError(f"mkxp-z exited with status {process.returncode}. See logs in {RUNTIME}.")


def close_window(user32, window):
    user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
    user32.PostMessageW(window, 0x0010, 0, 0)  # WM_CLOSE


def read_port(process, ready, bridge_errors):
    expires = time.monotonic() + 20
    while time.monotonic() < expires and process.poll() is None:
        if ready.is_file():
            value = ready.read_text(encoding="ascii").strip()
            if value.isdecimal() and 0 < int(value) < 65536:
                return int(value)
        time.sleep(0.05)
        if bridge_errors.is_file():
            break
    details = bridge_errors.read_text(encoding="utf-8", errors="replace") if bridge_errors.is_file() else ""
    if details:
        print(details, file=sys.stderr)
    raise RuntimeError("经典引擎启动失败，请查看 app/out/runtime/mkxp.log。")


def resolve_warp(target, maps):
    target = target.strip()
    numbered = re.fullmatch(r"([0-9]+)(?::([0-9]+),([0-9]+))?", target)
    if numbered:
        map_id = int(numbered[1])
        if any(entry["map_id"] == map_id for entry in maps):
            return str(map_id) if numbered[2] is None else f"{map_id}:{int(numbered[2])},{int(numbered[3])}"
    elif target:
        query = target.casefold()
        matches = [entry for entry in maps if query in entry["name"].casefold()]
        exact = [entry for entry in matches if query == entry["name"].casefold()]
        if matches:
            return str((exact or matches)[0]["map_id"])
    raise ValueError(f"No map matches --warp {target!r}. Use a map ID, a name, or ID:x,y.")


def prepare_maps(game, folder, prefetch, *, classic_maps=(), warp=None):
    data = GameData(game, "utf-8")
    folder.mkdir(parents=True, exist_ok=True)
    catalog = data.export_maps_index(folder, classic_maps)
    start_warp = resolve_warp(warp, catalog) if warp is not None else None
    requested = set(prefetch) & data.map_infos.keys()
    warp_id = int(start_warp.split(":")[0]) if start_warp is not None else None
    if warp_id is not None:
        if ":" in start_warp:
            fields, _ = data.read_map(warp_id)
            x, y = map(int, start_warp.split(":")[1].split(","))
            if x >= fields["@width"] or y >= fields["@height"]:
                raise ValueError(f"Warp coordinates ({x}, {y}) are outside map {warp_id:03d}.")
        export_map(data, folder, warp_id)
    if data.player_start:
        requested.add(data.player_start["map_id"])
    for map_id in sorted(requested - {warp_id}):
        export_map(data, folder, map_id)
    if not (folder / "player.json").is_file():
        data.export_player(folder)
    if warp_id is not None:
        requested.add(warp_id)
    return data, requested, start_warp


def export_map(data, folder, map_id):
    destination = output_path(folder / f"map_{map_id:03d}" / "map.json")
    source = data.path / "Data"
    inputs = (source / f"Map{map_id:03d}.rxdata", source / "Tilesets.rxdata", source / "MapInfos.rxdata",
              Path(__file__).with_name("export_xp_map.py"))
    if not destination.is_file() or destination.stat().st_mtime_ns < max(path.stat().st_mtime_ns for path in inputs):
        start = time.perf_counter()
        data.export_map(map_id, folder, metadata_only=True)
        print(f"Exported map {map_id:03d} grid in {1000 * (time.perf_counter() - start):.1f} ms", flush=True)


def read_map_requests(path, offset):
    if not path.is_file():
        return {}, offset
    with path.open("rb") as stream:
        stream.seek(offset)
        maps = {}
        for line in stream:
            if not line.endswith(b"\n"):
                break
            offset = stream.tell()
            if line.strip().isdigit():
                # The end of each complete line identifies this visit, even
                # when it joins an export that started as a nearby-map hint.
                maps[int(line)] = offset
        return maps, offset


def launch(profile, godot, verify, timeout, verify_menu=False, verify_battle=False, warp=None, verify_warp=False,
           use_video_scripts=False, verify_smoke=None, user_data=None):
    output_path(RUNTIME)
    game = profile.game_dir.resolve()
    if not (game / "Data/MapInfos.rxdata").is_file() or not (game / "Graphics").is_dir():
        raise ValueError("需要展开的《囧魂》副本，包含 Data/MapInfos.rxdata 和 Graphics。请检查 local/game_dir.txt 或 --game-dir。")
    if not (profile.runtime / "mkxp.json").is_file():
        raise ValueError("游戏副本缺少 Runtime/mkxp.json，请检查 mkxp-z 运行环境。")
    default_dir = game_profiles.PROFILES[profile.game_id].game_dir.resolve()
    export_name = profile.game_id if game == default_dir else (
        f"{profile.game_id}-xp-" + hashlib.sha256(os.fsencode(game)).hexdigest()[:12]
    )
    exports = checked_output(output_path(WORKSPACE / "out" / export_name), game)
    renders = output_path(WORKSPACE / "out" / "renders")
    if verify_battle:
        renders = output_path(renders / "hd_battle")
    if verify_warp:
        renders = output_path(renders / "warp_verify")
    if verify_smoke is not None:
        candidate = Path(os.path.abspath(verify_smoke))
        if not candidate.is_relative_to(renders):
            raise ValueError("The live smoke capture directory must be under out/renders.")
        renders = output_path(candidate)
    if any(path.is_relative_to(source) or source.is_relative_to(path)
           for path in (RUNTIME, exports, renders)
           for source in (game, *(root.resolve() for root in game_profiles.all_sources()))):
        raise ValueError("Game input and workspace output paths must be disjoint.")
    if verify_menu:
        renders = output_path(renders / "hd_menu")
    pack = json.loads((profile.pack_dir / "pack.json").read_text(encoding="utf-8"))
    with exclusive_runtime():
        before = None
        source_report = next((name for name, active in (
            ("smoke", verify_smoke is not None), ("warp", verify_warp), ("battle", verify_battle), ("menu", verify_menu)
        ) if active), "step3")
        if verify or verify_battle or verify_warp or verify_smoke is not None:
            roots = [game, *(root.resolve() for root in profile.read_only if root.is_dir())]
            if verify_menu or verify_battle or verify_warp or verify_smoke is not None:
                roots += [root.resolve() for root in game_profiles.all_sources() if root.is_dir()]
            roots = list(dict.fromkeys(roots))
            before = {root.name: snapshot(root) for root in roots}
            write_json(RUNTIME / f"{source_report}_sources_before.json", before)
            for name, entries in before.items():
                print(f"{name}: {sum(entry[0] == 'file' for entry in entries.values())} files recorded", flush=True)
        try:
            report = run_session(game, godot, verify, timeout, exports, renders, pack,
                                 verify_menu=verify_menu, verify_battle=verify_battle, warp=warp, verify_warp=verify_warp,
                                 pack_dir=profile.pack_dir, runtime_source=profile.runtime, game_id=profile.game_id,
                                 scripts_path=None if use_video_scripts else profile.scripts_path,
                                 verify_smoke=verify_smoke is not None, user_data=user_data)
        finally:
            if before is not None:
                after = {root.name: snapshot(root) for root in roots}
                write_json(RUNTIME / f"{source_report}_sources_after.json", after)
                check_snapshots(before, after)
                print("Original directories match their inventories, timestamps and SHA-256 hashes.", flush=True)
        if report is not None:
            report.update(git_provenance())
            report["scripts_path"] = (None if use_video_scripts else profile.scripts_path) or "Game.ini"
            report["source_files_verified"] = {
                name: sum(entry[0] == "file" for entry in entries.values()) for name, entries in before.items()
            }
            write_json(renders / f"{source_report}_verification.json", report)


def inherited_slots(game_id, game, verification):
    """Expose pre-profile manual slots read-only to their original game only."""
    if verification or game_id != game_profiles.DEFAULT_GAME or game.resolve() != GAME.resolve():
        return {}
    slots = {}
    for path in output_path(RUNTIME / "save").glob("Save*.rxdata"):
        if re.fullmatch(r"Save[0-9]+\.rxdata", path.name, re.I) and path.is_file():
            slots[path.name.lower()] = output_path(path).as_posix()
    return slots


def run_session(game, godot, verify, timeout, exports, renders, pack, *, verify_menu=False, verify_battle=False,
                warp=None, verify_warp=False, pack_dir=None, runtime_source=None, game_id=game_profiles.DEFAULT_GAME,
                scripts_path=None, verify_smoke=False, user_data=None):
    classic_maps = pack.get("classic_only_maps", [])
    data, requested, start_warp = prepare_maps(
        game, exports, [*pack.get("maps", []), *classic_maps], classic_maps=classic_maps, warp=warp,
    )
    if verify_warp and start_warp.split(":")[0] != "14":
        raise ValueError("--verify-warp requires --warp 14.")
    export_animations(game, exports)
    verification = next((name for name, active in (
        ("smoke", verify_smoke), ("warp", verify_warp), ("battle", verify_battle),
        ("menu", verify_menu), ("opening", verify)
    ) if active), None)
    if user_data is not None and not verification:
        save, save_picture, roam, roam_picture = (
            user_data / mode / name for mode in ("story", "roam") for name in ("Save", "SavePicture")
        )
    else:
        parts = (f"verify-{verification}", game_id) if verification else (game_id,)
        save, save_picture, roam, roam_picture = (
            output_path(RUNTIME.joinpath(name, *parts))
            for name in ("save", "save_picture", "roam", "roam_picture")
        )
    for directory in (save, save_picture, roam, roam_picture):
        if directory.resolve() != directory:
            raise ValueError("存档路径异常，请检查存档目录是否被重定向。")
        directory.mkdir(parents=True, exist_ok=True)
    cg_save = save / "cg" / "cg1.rxdata"
    cg_before = output_path(cg_save).stat().st_mtime_ns if verify and cg_save.is_file() else None
    if verification:
        renders.mkdir(parents=True, exist_ok=True)
        names = (*BATTLE_MILESTONES, "battle_verification.json") if verify_battle else (
            (*MENU_MILESTONES, "menu_verification.json") if verify_menu else (*MILESTONES, "step3_verification.json")
        )
        if verify_warp:
            names = (*WARP_MILESTONES, "warp_verification.json")
        if verify_smoke:
            names = ("live_map.png", "smoke_verification.json")
        for name in names:
            output_path(renders / name).unlink(missing_ok=True)
    with (TemporaryDirectory(prefix="game-", dir=RUNTIME) as directory,
          ExitStack() as cleanup, ThreadPoolExecutor(max_workers=1) as worker):
        stage = output_path(Path(directory))
        stage_runtime(game, stage, verify_battle=verify_battle, runtime_source=runtime_source,
                      scripts_path=scripts_path, cleanup=cleanup)
        ready = stage / "bridge_port.txt"
        map_requests = stage / "bridge_maps.txt"
        bridge_errors = output_path(RUNTIME / "bridge-error.log")
        bridge_errors.unlink(missing_ok=True)
        env = os.environ | {
            "RMHD2D_PORT_FILE": ready.as_posix(),
            "RMHD2D_MAP_REQUESTS": map_requests.as_posix(),
            "RMHD2D_ERROR_LOG": bridge_errors.as_posix(),
            "RMHD2D_CLASSIC_MAPS": ",".join(map(str, classic_maps)),
            "RMHD2D_GAME_SOURCE": game.as_posix(),
            "RMHD2D_SAVE_DIR": save.as_posix(),
            "RMHD2D_INHERITED_SLOTS": json.dumps({} if user_data else inherited_slots(game_id, game, verification)),
            "RMHD2D_ROAM_SAVE_DIR": roam.as_posix(),
            "RMHD2D_ROAM_PICTURE_DIR": roam_picture.as_posix(),
            "RMHD2D_SAVE_PICTURE_DIR": save_picture.as_posix(),
            "RMHD2D_CAPABILITIES": json.dumps(pack.get("capabilities", {})),
            "RMHD2D_DIALOGUE": json.dumps(pack.get("dialogue", {}), ensure_ascii=False),
            "MKXPZ_WINDOWS_CONSOLE": "0",
            "RMHD2D_VERIFY_MENU": str(int(verify_menu)),
        }
        env.pop("RMHD2D_STRICT_VERIFY", None)
        if verification:
            env["RMHD2D_STRICT_VERIFY"] = "1"
        env.pop("RMHD2D_START_WARP", None)
        if start_warp is not None:
            env["RMHD2D_START_WARP"] = start_warp
        with RuntimeProcesses() as processes:
            mkxp = processes.launch([str(RUNTIME / "mkxp-z.exe")], cwd=RUNTIME, env=env, log=RUNTIME / "mkxp.log")
            try:
                port = read_port(mkxp, ready, bridge_errors)
            except RuntimeError:
                if verification or mkxp.poll() is not None:
                    raise
                wait_for_classic(mkxp)
                return None
            visit_windows({mkxp.pid}, lambda user32, window: set_mkxp_window_visible(user32, window, False))
            command = [godot]
            if verification:
                command += ["--audio-driver", "Dummy", "--position", "-3400,-1600"]
            if not Path(godot).with_suffix(".pck").is_file():
                command += ["--path", str(WORKSPACE / "godot"), "--log-file", str(RUNTIME / "godot-engine.log")]
            command += ["--", "--bridge-port", str(port), "--game-dir", str(game), "--export-dir", str(exports),
                        "--pack-dir", str(pack_dir or game_profiles.PROFILES[game_profiles.DEFAULT_GAME].pack_dir)]
            if start_warp is not None:
                command.append("--start-warp")
            if verify:
                command.extend(("--verify-menu" if verify_menu else "--verify-opening", "--capture-dir", str(renders)))
            elif verify_battle:
                command.extend(("--verify-battle", "--capture-dir", str(renders)))
            elif verify_warp:
                command.extend(("--verify-warp", "--capture-dir", str(renders)))
            elif verify_smoke:
                command.extend(("--verify-smoke", start_warp.split(":")[0], "--capture-dir", str(renders)))
            renderer = processes.launch(command, cwd=WORKSPACE, log=RUNTIME / "godot.log")
            print(f"mkxp-z and Godot connected through 127.0.0.1:{port}. Logs in {RUNTIME}", flush=True)
            deadline = time.monotonic() + timeout if verification else float("inf")
            offset = 0
            pending = {}
            request_ends = {}
            while mkxp.poll() is None and renderer.poll() is None:
                if verification and bridge_errors.is_file():
                    raise RuntimeError(f"RGSS bridge raised an error. See {bridge_errors}.")
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Verification timed out. See {RUNTIME / 'godot.log'}.")
                maps, offset = read_map_requests(map_requests, offset)
                request_ends.update(maps)
                for map_id in set(maps) - requested:
                    if map_id in data.map_infos:
                        pending[map_id] = worker.submit(export_map, data, exports, map_id)
                        requested.add(map_id)
                    else:
                        Path(f"{map_requests}.{request_ends[map_id]}.failed").touch()
                for map_id, future in list(pending.items()):
                    if future.done():
                        try:
                            future.result()
                        except Exception as error:
                            print(f"Map {map_id:03d} export failed: {error}", file=sys.stderr)
                            requested.discard(map_id)
                            Path(f"{map_requests}.{request_ends[map_id]}.failed").touch()
                        del pending[map_id]
                time.sleep(0.012)
            if not verification and renderer.returncode and mkxp.poll() is None:
                wait_for_classic(mkxp)
                return None
            for name, process in (("mkxp-z", mkxp), ("Godot", renderer)):
                if process.returncode:
                    raise RuntimeError(f"{name} 意外退出，错误码 {process.returncode}。请查看 app/out/runtime 下的日志。")
            if verification and bridge_errors.is_file():
                raise RuntimeError(f"RGSS bridge raised an error. See {bridge_errors}.")
    if verify_smoke:
        return verify_artifacts(renders, ("live_map.png",), "smoke_verification.json")
    if verify_battle:
        return verify_artifacts(renders, BATTLE_MILESTONES, "battle_verification.json")
    if verify_warp:
        return verify_artifacts(renders, WARP_MILESTONES, "warp_verification.json")
    if verify:
        milestones = MENU_MILESTONES if verify_menu else MILESTONES
        report_name = "menu_verification.json" if verify_menu else "step3_verification.json"
        report = verify_artifacts(renders, milestones, report_name)
        if not cg_save.is_file() or cg_save.stat().st_mtime_ns == cg_before:
            raise RuntimeError("The Map 003 opening event did not write its CG unlock into the save overlay.")
        report["save_overlay_write"] = cg_save.relative_to(WORKSPACE).as_posix()
        return report
    return None


def verify_artifacts(renders, milestones=MILESTONES, report_name="step3_verification.json"):
    from PIL import Image

    report = renders / report_name
    result = json.loads(report.read_text(encoding="utf-8")) if report.is_file() else {}
    if not result.get("passed"):
        raise RuntimeError(f"Godot exited without passing verification. See {RUNTIME / 'godot.log'}.")
    for name in milestones:
        with Image.open(renders / name) as image:
            if image.size != (1280, 720):
                raise RuntimeError(f"{name} has an unexpected size: {image.size}")
            image.verify()
    print(f"Live verification passed. Report: {report}", flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    game_profiles.add_game_arguments(parser)
    parser.add_argument("--godot", default="godot_console.exe")
    verification = parser.add_mutually_exclusive_group()
    verification.add_argument("--verify-opening", action="store_true")
    verification.add_argument("--verify-menu", action="store_true")
    verification.add_argument("--verify-battle", action="store_true")
    verification.add_argument("--verify-warp", action="store_true")
    verification.add_argument("--verify-smoke", type=Path, metavar="CAPTURE_DIR",
                              help="Verify the rendered live warp map and capture it under out/renders")
    parser.add_argument("--warp", metavar="TARGET", help="Start on a map by ID, ID:x,y, or name")
    parser.add_argument("--use-video-scripts", action="store_true", help="Use the scripts selected by the source Game.ini")
    parser.add_argument("--timeout", type=float, default=240, help="Verification timeout in seconds")
    args = parser.parse_args()
    if args.warp is not None and (args.verify_opening or args.verify_menu or args.verify_battle):
        parser.error("--warp cannot be combined with opening, menu, or battle verification")
    if args.verify_warp and args.warp is None:
        args.warp = "14"
    if args.verify_smoke is not None and args.warp is None:
        parser.error("--verify-smoke requires --warp")
    godot = shutil.which(args.godot)
    if os.name != "nt" or not godot:
        parser.exit(1, "This launcher requires Windows and godot_console.exe on PATH.\n")
    sys.stdout.reconfigure(encoding="utf-8")
    try:
        launch(game_profiles.resolve(args), godot, args.verify_opening or args.verify_menu,
               args.timeout, verify_menu=args.verify_menu, verify_battle=args.verify_battle,
               warp=args.warp, verify_warp=args.verify_warp, use_video_scripts=args.use_video_scripts,
               verify_smoke=args.verify_smoke)
    except KeyboardInterrupt:
        return 130
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
