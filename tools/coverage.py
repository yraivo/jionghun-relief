# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2,<3", "pillow==12.2.0", "rubymarshal==1.2.10"]
# ///
"""Photograph every place the player can stand, then compare two runs.

shoot    flood-fills each map from its real arrival points, places the player so
         every reachable cell falls inside some standard-camera frame, and renders.
         Stores JPEG previews with the original RGB comparison grid embedded.
         Use --png for full-resolution pixel comparisons.
         With --exits it stands the player two steps from every way out instead, and
         builds original / 3D sheets to check by eye that each still reads as a way out.
compare  ranks the shots that changed and builds original / before / after boards.
"""

import argparse
import collections
import functools
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor, wait
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

if __package__:
    from . import game_profiles
    from .export_xp_map import GameData, image_index, read_data
else:
    import game_profiles
    from export_xp_map import GameData, image_index, read_data

ROOT = Path(__file__).resolve().parents[1]
STEPS = ((0, 1, 1, 8), (-1, 0, 2, 4), (1, 0, 4, 2), (0, -1, 8, 1))
# Cells left, right, above and below the player that stay readable in one frame.
WINDOWS = {"interior": (5, 5, 5, 3), "exterior": (7, 7, 7, 3)}
# Cells whose floor should be readable around the player.
NEAR = (3, 3, 3, 2)
FONT = "C:/Windows/Fonts/msyh.ttc"
GRID = (80, 45)
GRID_TAG = b"coverage-rgb-80x45-v1\0"


def transfers(data):
    """Direct transfers (command 201) from map and common events, by target map."""
    found = collections.defaultdict(collections.Counter)

    def scan(commands, source):
        for command in commands:
            fields = command.attributes
            values = fields["@parameters"]
            if fields["@code"] == 201 and values[0] == 0:
                found[values[1]][(values[2], values[3])] += 1 if values[1] == source else 100

    for map_id in data.map_infos:
        for event in data.read_map(map_id)[0]["@events"].values():
            for page in event.attributes["@pages"]:
                scan(page.attributes["@list"], map_id)
    for event in read_data(data.path / "Data/CommonEvents.rxdata"):
        if event is not None:
            scan(event.attributes["@list"], 0)
    return found


def doorways(document):
    """Cells holding a solid, visible event that runs on touch. Those are doors: the
    script walks the player through, so nobody ever rests on the cell."""
    return {(event["x"], event["y"]) for event in document["events"] for page in event["pages"]
            if page["trigger"] == 1 and not page["through"] and (page["character_name"] or page["tile_id"])}


def ways_out(data, map_id):
    """Exit cells of a map, one group per side-by-side run that leads to the same map."""
    targets = {}
    for event in data.read_map(map_id)[0]["@events"].values():
        fields = event.attributes
        for page in fields["@pages"]:
            if page.attributes["@trigger"] > 2:
                continue
            for command in page.attributes["@list"]:
                values = command.attributes["@parameters"]
                if command.attributes["@code"] == 201 and values[0] == 0:
                    targets.setdefault((fields["@x"], fields["@y"]), values[1])
    groups, left = [], set(targets)
    while left:
        group, queue = [], [min(left)]
        left.discard(queue[0])
        while queue:
            x, y = queue.pop()
            group.append((x, y))
            for near in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                if near in left and targets[near] == targets[x, y]:
                    left.discard(near)
                    queue.append(near)
        groups.append((targets[group[0]], sorted(group)))
    return groups


def reach(passage, seeds):
    height, width = len(passage), len(passage[0])
    seen, queue = set(), collections.deque()
    for x, y in seeds:
        if 0 <= x < width and 0 <= y < height and (x, y) not in seen:
            seen.add((x, y))
            queue.append((x, y))
    while queue:
        x, y = queue.popleft()
        for dx, dy, out, back in STEPS:
            u, v = x + dx, y + dy
            if 0 <= u < width and 0 <= v < height and (u, v) not in seen \
                    and not passage[y][x] & out and not passage[v][u] & back:
                seen.add((u, v))
                queue.append((u, v))
    return seen


def local_cells(passage, cell, allowed, window):
    """Cells inside the frame that are also a short walk away, so each room gets its own shot."""
    left, right, up, down = window
    limit = max(left, right) + max(up, down)
    seen, queue = {cell: 0}, collections.deque([cell])
    while queue:
        x, y = queue.popleft()
        if seen[x, y] == limit:
            continue
        for dx, dy, out, back in STEPS:
            u, v = x + dx, y + dy
            if (u, v) in allowed and (u, v) not in seen and -left <= u - cell[0] <= right \
                    and -up <= v - cell[1] <= down and not passage[y][x] & out and not passage[v][u] & back:
                seen[u, v] = seen[x, y] + 1
                queue.append((u, v))
    return set(seen)


def cover(passage, cells, arrivals, window):
    left = set(cells)
    chosen = []
    for cell in arrivals:
        if cell in left:
            chosen.append((cell, "arrival"))
            left -= local_cells(passage, cell, cells, window)
    views = {}

    def view(cell):
        if cell not in views:
            views[cell] = local_cells(passage, cell, cells, window)
        return views[cell]

    for anchor in sorted(cells, key=lambda c: (c[1], c[0])):
        if anchor not in left:
            continue
        # Someone must see this cell. Of a spread of nearby standing places, take the one that sees most.
        near = sorted(view(anchor), key=lambda c: (-c[1], -c[0]))
        near = [c for c in near[::max(1, len(near) // 12)] if anchor in view(c)] or [anchor]
        best = max(near, key=lambda c: (len(view(c) & left), c[1], c[0]))
        chosen.append((best, "walk"))
        left -= view(best)
        left.discard(anchor)
    return chosen


def plan_map(job):
    path, arrivals, kind = job
    document = json.loads(path.read_text(encoding="utf-8"))
    passage = document["cells"]["passage_mask"]
    arrivals = [c for c in arrivals if 0 <= c[0] < document["width"] and 0 <= c[1] < document["height"]]
    cells = reach(passage, arrivals)
    picks = cover(passage, cells, arrivals, WINDOWS[kind])
    # Floor the original already draws under a canopy or eave is not expected to be readable.
    cover_layer = np.asarray(Image.open(path.with_name("overlay_f0.png")).convert("RGBA"))[:, :, 3] > 127
    height, width = len(passage), len(passage[0])
    covered = cover_layer.reshape(height, 32, width, 32).mean(axis=(1, 3)) > 0.35
    return len(cells), [(cell, why, sorted(c for c in local_cells(passage, cell, cells, NEAR) if not covered[c[1], c[0]]))
                        for cell, why in picks]


def standing_place(passage, cells, group, closed):
    """Two steps from an exit where the ground allows it, so the player does not cover it."""
    for walkable in (True, False):
        for x, y in sorted(group, key=lambda c: abs(c[0] - group[len(group) // 2][0]) + abs(c[1] - group[len(group) // 2][1])):
            for dx, dy, out, back in STEPS:
                near, far = (x + dx, y + dy), (x + 2 * dx, y + 2 * dy)
                if near not in cells or near in closed or (walkable and (passage[y][x] & out or passage[near[1]][near[0]] & back)):
                    continue
                blocked = far not in cells or far in closed or passage[near[1]][near[0]] & out or passage[far[1]][far[0]] & back
                return near if blocked else far
    return None


def plan_exits(profile, wanted):
    data = GameData(profile.game_dir, profile.encoding)
    doors = transfers(data)
    shots, stats, skipped = [], {}, []
    for entry in json.loads((profile.export_dir / "maps_index.json").read_text(encoding="utf-8"))["maps"]:
        map_id = entry["map_id"]
        if entry["classic_only"] or (wanted and map_id not in wanted):
            continue
        document = json.loads((profile.export_dir / f"map_{map_id:03d}/map.json").read_text(encoding="utf-8"))
        passage = document["cells"]["passage_mask"]
        cells = reach(passage, doors[map_id])
        groups = ways_out(data, map_id)
        closed = doorways(document).union(*(group for _, group in groups))
        found = 0
        for target, group in groups:
            cell = standing_place(passage, cells, group, closed)
            if cell is None:
                skipped.append(f"{map_id:03d} {group[0]} to {target:03d}")
                continue
            shots.append({"file": f"m{map_id:03d}_exit{found:02d}_{cell[0]}_{cell[1]}.png", "map_id": map_id, "cell": list(cell),
                          "why": "exit", "near": [], "exit": group, "to": target, "name": entry["name"],
                          "tileset": entry["tileset_id"], "sheet": entry["tileset_name"]})
            found += 1
        if found:
            stats[str(map_id)] = {"reachable": len(cells), "shots": found}
    print(f"{len(skipped)} exits have no reachable ground beside them: {'; '.join(skipped)}", flush=True)
    return shots, stats


def plan(profile, wanted):
    """The plan depends only on the original game, so before and after runs share it."""
    cache = profile.export_dir / "coverage_plan.json"
    key = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    if cache.is_file() and (saved := json.loads(cache.read_text(encoding="utf-8")))["key"] == key:
        shots, stats = saved["shots"], saved["maps"]
    else:
        data = GameData(profile.game_dir, profile.encoding)
        index = json.loads((profile.export_dir / "maps_index.json").read_text(encoding="utf-8"))["maps"]
        doors = transfers(data)
        entries = [entry for entry in index if not entry["classic_only"]]
        jobs = [(profile.export_dir / f"map_{entry['map_id']:03d}/map.json",
                 [c for c, _ in sorted(doors[entry["map_id"]].items(), key=lambda item: -item[1])],
                 "exterior" if re.match("★?外", entry["tileset_name"]) else "interior") for entry in entries]
        shots, stats = [], {}
        with ProcessPoolExecutor(min(8, os.cpu_count() or 1)) as pool:
            for entry, (reachable, picks) in zip(entries, pool.map(plan_map, jobs)):
                map_id = entry["map_id"]
                stats[str(map_id)] = {"reachable": reachable, "shots": len(picks)}
                shots += [{"file": f"m{map_id:03d}_{n:02d}_{cell[0]}_{cell[1]}.png", "map_id": map_id,
                           "cell": list(cell), "why": why, "near": near, "name": entry["name"], "tileset": entry["tileset_id"],
                           "sheet": entry["tileset_name"]} for n, (cell, why, near) in enumerate(picks)]
        cache.write_text(json.dumps({"key": key, "shots": shots, "maps": stats}, ensure_ascii=False), encoding="utf-8")
    if wanted:
        shots = [shot for shot in shots if shot["map_id"] in wanted]
        stats = {k: v for k, v in stats.items() if int(k) in wanted}
    return shots, stats


def compact(path):
    # Keep the original block means byte-for-byte in a JPEG comment. Neither
    # ranking nor the engine's player/floor measurements see JPEG artifacts.
    with Image.open(path) as source:
        rgb = source.convert("RGB")
    grid = rgb.resize(GRID, Image.BOX).tobytes()
    rgb.save(path.with_suffix(".jpg"), quality=94, subsampling=0, comment=GRID_TAG + grid)
    path.unlink()


def compact_during_render(folder, shots, done):
    # The renderer encodes PNGs asynchronously. Do not read a file until its
    # IEND chunk arrives, and surface any remaining errors once Godot exits.
    pending = {folder / s["file"] for s in shots}
    while pending:
        final = done in wait([done], timeout=0.15).done
        for path in folder.glob("m*.png"):
            if path not in pending:
                continue
            if not final:
                try:
                    with path.open("rb") as stream:
                        stream.seek(-8, os.SEEK_END)
                        if stream.read(4) != b"IEND":
                            continue
                except OSError:
                    continue
            compact(path)
            pending.remove(path)
        if final:
            break  # missing shots are reported by shoot()


def render(args, profile, shots, out):
    """Render the shots with several Godot processes. Pictures land in partN folders."""
    # Keep one map inside one process, and balance by shot count.
    groups = collections.defaultdict(list)
    for shot in shots:
        groups[shot["map_id"]].append(shot)
    loads = [[] for _ in range(args.workers)]
    for group in sorted(groups.values(), key=len, reverse=True):
        min(loads, key=lambda load: len(load) + 4 * len({s["map_id"] for s in load})).extend(group)

    def run(number):
        folder = out / f"part{number}"
        folder.mkdir()
        job = [{"map_id": s["map_id"], "state": args.state, "cell": s["cell"], "file": s["file"],
                "near": s["near"], "settle_frames": 6, "measure_player": True} for s in loads[number]]
        if not job:
            return 0
        (out / f"job{number}.json").write_text(json.dumps({"captures": job}), encoding="utf-8")
        with open(out / f"part{number}.log", "w", encoding="utf-8") as log:
            return subprocess.run([args.godot, "--disable-vsync", "--path", str(ROOT / "godot"), "--script",
                                   "res://hd2d_oblique_capture.gd", "--", "--game-dir", str(profile.game_dir),
                                   "--export-dir", str(profile.export_dir), "--pack-dir", str(profile.pack_dir),
                                   "--capture-dir", str(folder), "--job", str(out / f"job{number}.json")],
                                  stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout).returncode

    with ThreadPoolExecutor(args.workers) as pool, ThreadPoolExecutor(args.workers) as encoders:
        jobs = [pool.submit(run, i) for i in range(args.workers)]
        if not args.png:
            saves = [encoders.submit(compact_during_render, out / f"part{i}", loads[i], job)
                     for i, job in enumerate(jobs)]
            for save in saves:
                save.result()
        return [job.result() for job in jobs]


def shoot(args):
    profile = game_profiles.resolve(args)
    out = args.out.resolve()
    if out.exists():
        # An interrupted run has its jobs but no results yet.
        if not (out / "shots.json").is_file() and not (out / "job0.json").is_file():
            raise SystemExit(f"{out} exists and is not a coverage run")
        shutil.rmtree(out)
    out.mkdir(parents=True)
    started = time.monotonic()
    shots, stats = (plan_exits if args.exits else plan)(profile, set(args.maps or ()))
    print(f"{len(shots)} shots on {len(stats)} maps, planned in {time.monotonic() - started:.0f}s", flush=True)
    codes = render(args, profile, shots, out)
    pixels = {}
    for number in range(args.workers):
        folder = out / f"part{number}"
        if (folder / "player.json").is_file():
            pixels.update(json.loads((folder / "player.json").read_text(encoding="utf-8")))
        for image in folder.glob("m*.png" if args.png else "m*.jpg"):
            image.replace(out / image.name)
    ratios = [p["pixels"] / max(p["height"], 1) ** 2 for p in pixels.values()]
    full = float(np.percentile(ratios, 90)) if ratios else 1.0
    doors = {int(k): doorways(json.loads((profile.export_dir / f"map_{int(k):03d}/map.json").read_text(encoding="utf-8")))
             for k in stats}
    for shot in shots:
        # The plan keeps these places so that older runs stay comparable, but nobody stops there.
        shot["passing"] = tuple(shot["cell"]) in doors[shot["map_id"]]
        p = pixels.get(shot["file"])
        if not args.png:
            shot["file"] = Path(shot["file"]).with_suffix(".jpg").name
        shot["floor"] = p.get("floor") if p else None
        shot["box"] = p["box"] if p else None
        shot["player"] = None if p is None else round(min(1.0, p["pixels"] / max(p["height"], 1) ** 2 / full), 3)
    missing = [s["file"] for s in shots if not (out / s["file"]).is_file()]
    errors = sum(line.count("ERROR") for n in range(args.workers) if (out / f"part{n}.log").is_file()
                 for line in (out / f"part{n}.log").read_text(encoding="utf-8", errors="replace").splitlines())
    (out / "shots.json").write_text(json.dumps({"shots": shots, "maps": stats}, ensure_ascii=False), encoding="utf-8")
    hidden = [s for s in shots if s["player"] is not None and s["player"] < 0.35 and not s["passing"]]
    buried = [s for s in shots if s["floor"] is not None and s["floor"] < 0.5 and not s["passing"]]
    if args.exits:
        exit_sheets(profile, [s for s in shots if s["file"] not in missing], out)
    print(f"rendered {len(shots) - len(missing)}/{len(shots)} in {time.monotonic() - started:.0f}s, exit codes {codes}, "
          f"engine errors {errors}, player mostly hidden in {len(hidden)} shots on {len({s['map_id'] for s in hidden})} maps, "
          f"path mostly hidden in {len(buried)} on {len({s['map_id'] for s in buried})}")
    return 1 if missing or any(codes) else 0


@functools.cache
def character_art(game_dir):
    return image_index(game_dir, Path("Graphics/Characters"))


@functools.lru_cache(maxsize=4)
def original_map(profile, map_id):
    """The whole original map with doors, people and props drawn where the game first shows them."""
    folder = profile.export_dir / f"map_{map_id:03d}"
    image = Image.open(folder / "composite_f0.png").convert("RGBA")
    base = Image.new("RGBA", image.size, (0, 0, 0, 255))
    base.alpha_composite(image)
    events = json.loads((folder / "map.json").read_text(encoding="utf-8"))["events"]
    for event in sorted(events, key=lambda e: e["y"]):
        page = event["pages"][event["default_page_index"] - 1] if event["default_page_index"] else None
        art = character_art(profile.game_dir).get(page["character_name"].casefold()) if page else None
        if not art or not page["opacity"]:
            continue
        sheet = Image.open(profile.game_dir / art).convert("RGBA")
        width, height = sheet.width // 4, sheet.height // 4
        column, row = page["pattern"] * width, (page["direction"] - 2) // 2 * height
        figure = sheet.crop((column, row, column + width, row + height))
        layer = Image.new("RGBA", base.size)
        layer.paste(figure, (event["x"] * 32 + 16 - width // 2, event["y"] * 32 + 32 - height))
        base.alpha_composite(layer)
    base.alpha_composite(Image.open(folder / "overlay_f0.png").convert("RGBA"))
    return base.convert("RGB")


def original(profile, shot, size, view=(640, 480)):
    base = original_map(profile, shot["map_id"]).copy()
    draw = ImageDraw.Draw(base)
    x, y = shot["cell"]
    if "exit" in shot:
        draw.rectangle([x * 32 + 8, y * 32 + 8, x * 32 + 23, y * 32 + 23], outline=(0, 200, 255), width=3)
    for u, v in shot.get("exit", [(x, y)]):
        draw.rectangle([u * 32, v * 32, u * 32 + 31, v * 32 + 31], outline=(255, 0, 0), width=3)
    left = max(0, min(x * 32 + 16 - view[0] // 2, base.width - view[0]))
    top = max(0, min(y * 32 + 16 - view[1] // 2, base.height - view[1]))
    return base.crop((left, top, left + view[0], top + view[1])).resize(size, Image.LANCZOS)


def exit_sheets(profile, shots, out, columns=4, rows=6):
    """Original with the exit boxed in red beside the same place in 3D."""
    font = ImageFont.truetype(FONT, 13)
    for page in range(0, len(shots), columns * rows):
        sheet = Image.new("RGB", (472 * columns, 170 * rows), (20, 20, 20))
        draw = ImageDraw.Draw(sheet)
        for number, shot in enumerate(shots[page:page + columns * rows]):
            left, top = number % columns * 472, number // columns * 170
            draw.text((left + 3, top), f"{shot['map_id']:03d} {shot['name']} {tuple(shot['exit'][0])} → {shot['to']:03d}",
                      font=font, fill=(255, 225, 80))
            sheet.paste(original(profile, shot, (200, 150), (480, 360)), (left, top + 18))
            # Indoor cameras stop at the walls, so the player is not always in the middle.
            x, y, width, height = shot["box"] or (640, 360, 0, 0)
            x, y = max(0, min(x + width // 2 - 360, 560)), max(0, min(y + height // 2 - 200, 315))
            frame = Image.open(out / shot["file"]).convert("RGB").crop((x, y, x + 720, y + 405))
            sheet.paste(frame.resize((267, 150), Image.LANCZOS), (left + 202, top + 18))
        sheet.save(out / f"exits_{page // (columns * rows):02d}.jpg", quality=88)


def board(profile, rows, runs, path):
    """Rows of original art followed by one frame per run."""
    font = ImageFont.truetype(FONT, 17)
    sheet = Image.new("RGB", (400 + 533 * len(runs), 326 * len(rows)), (20, 20, 20))
    draw = ImageDraw.Draw(sheet)
    for number, (shot, note) in enumerate(rows):
        top = number * 326
        draw.text((4, top + 1), f"{shot['map_id']:03d} {shot['name']} {tuple(shot['cell'])}  ts{shot['tileset']} "
                  f"{shot['sheet']}  {note}", font=font, fill=(255, 225, 80))
        sheet.paste(original(profile, shot, (400, 300)), (0, top + 25))
        for column, (run, manifest) in enumerate(runs):
            frame = run / manifest[Path(shot["file"]).stem]["file"]
            if frame.is_file():
                sheet.paste(Image.open(frame).convert("RGB").resize((533, 300), Image.LANCZOS),
                            (400 + 533 * column, top + 25))
    sheet.save(path, quality=88)


def block_means(path):
    with Image.open(path) as image:
        data = image.info.get("comment", b"")
        if data.startswith(GRID_TAG) and len(data) == len(GRID_TAG) + GRID[0] * GRID[1] * 3:
            return np.frombuffer(data, dtype=np.uint8, offset=len(GRID_TAG)).reshape(GRID[1], GRID[0], 3).astype(np.float32)
        return np.asarray(image.convert("RGB").resize(GRID, Image.BOX), dtype=np.float32)


def difference(pair):
    # Wind, water and sparkles move between runs. Block means over 16 px ignore them.
    a, b = map(block_means, pair)
    return float((np.abs(a - b).max(axis=2) > 14).mean())


def compare(args):
    profile = game_profiles.resolve(args)
    before, after, out = args.before.resolve(), args.after.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    old = {Path(s["file"]).stem: s for s in json.loads((before / "shots.json").read_text(encoding="utf-8"))["shots"]}
    new = {Path(s["file"]).stem: s for s in json.loads((after / "shots.json").read_text(encoding="utf-8"))["shots"]}
    pairs = {f: (before / old[f]["file"], after / new[f]["file"]) for f in old if f in new}
    names = [f for f, pair in pairs.items() if all(p.is_file() for p in pair)]
    with ThreadPoolExecutor(8) as pool:
        scores = dict(zip(names, pool.map(difference, [pairs[f] for f in names])))
    changed = sorted((f for f in names if scores[f] > 0.01), key=lambda f: -scores[f])
    drops, buried = ([new[f]["file"] for f in names if (new[f].get(k) or 0) < (old[f].get(k) or 0) - 0.25]
                     for k in ("player", "floor"))
    report = {"compared": len(names), "changed": len(changed),
              "changed_maps": sorted({new[f]["map_id"] for f in changed}),
              "player_more_hidden": drops, "path_more_hidden": buried, "scores": {new[f]["file"]: round(scores[f], 4) for f in changed}}
    (out / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
    rows = [(new[f], f"变化 {scores[f]:.0%}  主角可见 {old[f]['player']}→{new[f]['player']}"
             f"  地面可见 {old[f].get('floor')}→{new[f].get('floor')}") for f in changed]
    for page in range(0, min(len(rows), args.limit), 4):
        board(profile, rows[page:page + 4], [(before, old), (after, new)], out / f"board_{page // 4:03d}.jpg")
    print(f"{len(names)} compared, {len(changed)} changed on {len(report['changed_maps'])} maps, "
          f"player more hidden in {len(drops)}, path more hidden in {len(buried)}. Boards in {out}")
    return 0


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("shoot")
    game_profiles.add_game_arguments(one)
    one.add_argument("--out", type=Path, required=True, help="Folder under out/, replaced if it is an earlier run")
    one.add_argument("--maps", nargs="+", type=int)
    one.add_argument("--exits", action="store_true", help="Photograph the ways out instead of every standing place")
    one.add_argument("--state", choices=["day", "dusk", "night"], default="day")
    one.add_argument("--workers", type=int, default=3)
    one.add_argument("--png", action="store_true", help="Keep lossless frames for pixel-level inspection")
    one.add_argument("--timeout", type=float, default=900)
    one.add_argument("--godot", default="godot_console.exe")
    two = commands.add_parser("compare")
    game_profiles.add_game_arguments(two)
    two.add_argument("before", type=Path)
    two.add_argument("after", type=Path)
    two.add_argument("--out", type=Path, required=True)
    two.add_argument("--limit", type=int, default=200, help="Most shots to put on boards")
    args = parser.parse_args()
    return shoot(args) if args.command == "shoot" else compare(args)


if __name__ == "__main__":
    raise SystemExit(main())
