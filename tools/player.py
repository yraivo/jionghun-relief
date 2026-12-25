"""Offline Windows player entrypoint. The original game stays outside the package."""
from array import array
from contextlib import nullcontext
from dataclasses import replace
import hashlib
import os
from pathlib import Path, PureWindowsPath
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import traceback
import wave

APP = Path(__file__).resolve().parents[1]
CACHE = APP / "cache"
ARCHIVE = "1cd17def930e199d27b7c513aa7f9b5e4c3f8888a7813cb9013f868e6a28e0b6"
SCRIPTS = "2f5263ded093d1bfbc1525474ec23c3e84dfe86ce733da3e95ac2646d66c8360"


def move_folder(source, target):
    """Rename a folder. A virus scanner holding any file inside makes Windows refuse for a while."""
    deadline = time.monotonic() + 60
    while True:
        try:
            return source.rename(target)
        except PermissionError:
            if target.exists() or time.monotonic() > deadline:
                raise
            time.sleep(0.2)


def extract(archive, root):
    # This release is paired with one specific original archive and its tilesets.
    if archive.stat().st_size != 73386283:
        raise ValueError("原版文件大小不匹配，请重新选择《囧魂》的 Game.rgssad。")
    data = archive.read_bytes()
    if hashlib.sha256(data).hexdigest() != ARCHIVE or data[:8] != b"RGSSAD\x00\x01":
        raise ValueError("暂不支持这份 Game.rgssad，未改动原版文件。")
    offset, key = 8, 0xDEADCAFE
    while offset < len(data):
        length = struct.unpack_from("<I", data, offset)[0] ^ key
        key = (key * 7 + 3) & 0xffffffff
        offset += 4
        name = bytearray(data[offset:offset + length])
        for i in range(length):
            name[i] ^= key & 255
            key = (key * 7 + 3) & 0xffffffff
        try:
            filename = name.decode("utf-8")
        except UnicodeDecodeError:
            filename = name.decode("gbk")
        relative = PureWindowsPath(filename)
        if relative.anchor or ".." in relative.parts or relative.parts[0] not in ("Data", "Graphics"):
            raise ValueError("原版资源路径异常。")
        offset += length
        size = struct.unpack_from("<I", data, offset)[0] ^ key
        offset += 4
        key = (key * 7 + 3) & 0xffffffff
        payload = array("I")
        payload.frombytes(data[offset:offset + size] + bytes((-size) % 4))
        state = key
        for i in range(len(payload)):
            payload[i] ^= state
            state = (state * 7 + 3) & 0xffffffff
        offset += size
        target = root / relative
        target.parent.mkdir(exist_ok=True, parents=True)
        target.write_bytes(memoryview(payload).cast("B")[:size])


def copy_audio(source, game, *, repair=False):
    # Keep WMA inputs outside mkxp-z's Audio tree until a complete WAV exists.
    # The empty queue also distinguishes this cache from a v0.1.0 installation.
    if not (source / "Audio").is_dir():
        raise ValueError("请在含有 Audio 文件夹的原版《囧魂》目录中选择 Game.rgssad。")
    (game / "Audio").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=game, prefix="audio-") as folder:
        queue = Path(folder) / "pending"
        queue.mkdir()
        for audio in (source / "Audio").rglob("*"):
            if not audio.is_file():
                continue
            ext = audio.suffix.lower()
            relative = audio.relative_to(source / "Audio")
            if ext == ".wma":
                dest = queue / relative
            elif not repair and ext in (".ogg", ".mp3", ".wav", ".mid"):
                dest = game / "Audio" / relative
            else:
                continue
            dest.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(audio, dest)
        move_folder(queue, game / ".wma")


def check_wav(path):
    with wave.open(str(path), "rb") as stream:
        frames = stream.getnframes()
        if frames:
            stream.setpos(frames - 1)
            if len(stream.readframes(1)) == stream.getsampwidth() * stream.getnchannels():
                return
    raise wave.Error("WAV 文件不完整")


def retry_audio(game):
    queue = game / ".wma"
    if not queue.is_dir():
        return 0
    if queue.resolve() != queue:
        raise ValueError("音频缓存路径被重定向，请检查补丁目录。")
    failed = 0
    for audio in queue.rglob("*.wma"):
        if not audio.is_file():
            continue
        dest = game / "Audio" / audio.relative_to(queue).with_suffix(".wav")
        if audio.resolve() != audio or dest.resolve() != dest:
            raise ValueError("音频缓存路径被重定向，请检查补丁目录。")
        try:
            if dest.is_file():
                try:
                    check_wav(dest)
                except (wave.Error, EOFError):
                    pass
                else:
                    audio.unlink()
                    continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=game, prefix="wav-") as folder:
                wav = Path(folder) / "converted.wav"
                subprocess.run([APP / "bin/audio.exe", audio, wav], check=True,
                               timeout=120, creationflags=subprocess.CREATE_NO_WINDOW)
                check_wav(wav)
                wav.replace(dest)
            audio.unlink()
        except (OSError, subprocess.SubprocessError, wave.Error, EOFError) as error:
            print(f"音频转换失败，保留至下次启动重试：{audio.name} {error}", flush=True)
            failed += 1
    return failed


def prepare(source):
    imported = False
    if CACHE.exists():
        if CACHE.is_symlink() or CACHE.resolve() != CACHE or not (CACHE / ".ready").is_file():
            raise ValueError("缓存不完整。请关闭补丁，将 app/cache 改名备份，再重新选择原版。")
    else:
        if not (source / "Audio").is_dir():
            raise ValueError("请在含有 Audio 文件夹的原版《囧魂》目录中选择 Game.rgssad。")
        print("进度 正在核对原版并准备游戏资源", flush=True)
        with tempfile.TemporaryDirectory(dir=APP, prefix="prepare-") as folder:
            game = Path(folder) / "game"
            game.mkdir()
            extract(source / "Game.rgssad", game)
            print("进度 正在准备音频", flush=True)
            copy_audio(source, game)
            shutil.copytree(APP / "Fonts", game / "Fonts")
            (game / "Game.ini").write_text("[Game]\nLibrary=RGSS102J.dll\nScripts=Data\\Scripts.rxdata\n"
                                           "Title=囧魂\nRTP1=\nRTP2=\nRTP3=\n", encoding="utf-8")
            (game / ".ready").write_text(ARCHIVE, encoding="ascii")
            move_folder(game, CACHE)
            imported = True
    if (not (CACHE / "Data/Scripts.rxdata").is_file()
            or not (CACHE / "Data/MapInfos.rxdata").is_file()
            or any(not (CACHE / d).is_dir() for d in ("Audio", "Graphics", "Fonts"))
            or (CACHE / ".ready").read_text(encoding="ascii") != ARCHIVE
            or hashlib.sha256((CACHE / "Data/Scripts.rxdata").read_bytes()).hexdigest() != SCRIPTS):
        raise ValueError("脚本与原版不符，请移走 app/cache 后重新启动。")
    if not (CACHE / ".wma").exists() and source != APP:
        # A v0.1.0 cache could have discarded failed inputs. Import only WMA.
        if hashlib.sha256((source / "Game.rgssad").read_bytes()).hexdigest() != ARCHIVE:
            raise ValueError("请选择原版《囧魂》的 Game.rgssad 来补齐音频。")
        copy_audio(source, CACHE, repair=True)
        imported = True
    failed = retry_audio(CACHE)
    if failed and imported:
        print("提示 部分音频暂时无法播放，游戏可继续。请检查 Windows 媒体功能，下次启动会自动重试。", flush=True)


def ensure_materials(profile, runner):
    """Check the local cache before importing NumPy. Publish the stamp last."""
    out = runner.output_path(profile.local("pbr"))
    stamp = runner.output_path(out / "materials.sha256")
    rules = sorted((profile.pack_dir / "tilesets").glob("tileset_*.json"))
    inputs = hashlib.sha256(ARCHIVE.encode("ascii"))
    for path in [APP / "tools/build_pbr_materials.py", APP / "tools/export_xp_map.py", *rules]:
        inputs.update(path.read_bytes())

    def signature(folder):
        images = sorted(folder.glob("*.png"))
        normals = {p.name.removesuffix("_normal.png") for p in images if p.name.endswith("_normal.png")}
        if len(images) != 552 or len(normals) != 276 or any(not (folder / (n + "_orm.png")).is_file() for n in normals):
            return None
        digest = inputs.copy()
        for path in images:
            digest.update(path.name.encode())
            digest.update(hashlib.sha256(runner.output_path(path).read_bytes()).digest())
        return digest.hexdigest()

    print("进度 正在检查本地材质", flush=True)
    cached = signature(out) if stamp.is_file() else None
    if cached and stamp.read_bytes() == cached.encode("ascii"):
        print("Materials ready (cached).", flush=True)
        return

    os.environ["OPENBLAS_NUM_THREADS"] = "1"
    import build_pbr_materials as pbr
    from concurrent.futures import ProcessPoolExecutor

    out.mkdir(parents=True, exist_ok=True)
    print("正在从本机图集生成材质…", flush=True)
    with tempfile.TemporaryDirectory(prefix="pbr-", dir=out.parent) as folder:
        stage = Path(folder)
        jobs = [(rule, stage, stage, None) for rule in rules]
        with ProcessPoolExecutor(max_workers=min(4, os.cpu_count() or 1), initializer=pbr.init_worker,
                                 initargs=(profile.game_dir, profile.encoding)) as pool:
            for index, _ in enumerate(pool.map(pbr.build_tileset, jobs), 1):
                print(f"进度 生成材质 {index}/{len(rules)}", flush=True)
        result = signature(stage)
        if not result:
            raise ValueError("生成的材质不完整，请检查本机原版资源。")
        for texture in stage.glob("*.png"):
            texture.replace(runner.output_path(out / texture.name))
        pending = stage / "stamp"
        pending.write_text(result, encoding="ascii")
        pending.replace(stamp)


def main():
    os.chdir(APP)
    source = Path(sys.argv[1]).resolve()
    mode = sys.argv[2]
    os.environ["JIONGHUN_DIR"] = str(CACHE)
    import game_profiles
    import run_hd2d
    profile = replace(game_profiles.PROFILES["jionghun"], runtime_dir=APP / "Runtime")
    with run_hd2d.exclusive_runtime():
        prepare(source)
        ensure_materials(profile, run_hd2d)
    verify = mode.startswith("verify")
    if verify:
        os.environ.update(SDL_VIDEO_WINDOW_POS="-3400,-1600", SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0",
                          SDL_WINDOW_ACTIVATE_WHEN_RAISED="0", SDL_AUDIODRIVER="dummy", ALSOFT_DRIVERS="null")
    print("进度 正在启动囧魂", flush=True)
    user_data = None if verify else Path(os.environ["APPDATA"]).resolve() / "JionghunRelief"
    if user_data and user_data.resolve() != user_data:
        raise ValueError("补丁存档根目录被重定向，请检查 %APPDATA% 下的 JionghunRelief。")
    # Different installations use the same player saves. Tests never access them.
    with run_hd2d.exclusive_runtime(user_data) if user_data else nullcontext():
        run_hd2d.launch(profile, str(APP / "godot/囧魂.exe"), mode in ("verify-opening", "verify-menu"),
                        240, verify_menu=mode == "verify-menu", verify_battle=mode == "verify-battle",
                        warp={"demo": "3:7,20", "verify": "3:7,20", "verify-warp": "14"}.get(mode),
                        verify_warp=mode == "verify-warp", user_data=user_data,
                        verify_smoke=APP / "out/renders/release" if mode == "verify" else None)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        traceback.print_exc()
        if isinstance(error, PermissionError):
            message = "无法写入，请检查补丁目录与存档目录的权限。"
        elif isinstance(error, FileNotFoundError):
            message = "缺少文件，请检查原版和发行包是否完整。"
        elif any("\u4e00" <= c <= "\u9fff" for c in str(error)):
            message = str(error)
        else:
            message = "启动失败，请检查解压是否完整，并查看日志。"
        print(message, file=sys.stderr)
        sys.exit(1)
