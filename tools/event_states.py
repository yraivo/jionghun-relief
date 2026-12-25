# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10"]
# ///
"""Audit XP event pages without starting RGSS, reading saves or interpreting commands.

uv run tools/event_states.py --scan --out out/event-plan
uv run tools/event_states.py --maps 147 148 185 --out out/events
uv run tools/event_states.py --maps 147 --event 14 --page 3 --cell 6 24 --out out/door

The plan is a set of condition witnesses, not a walkthrough. Switches start off
and variables at zero. A self switch belongs to exactly one map event. Runtime
movement, script effects, pictures, panorama and screen tones aren't simulated.
"""

import argparse
from functools import lru_cache
import json
import os
from pathlib import Path
import re
import subprocess

from PIL import Image, ImageChops, ImageDraw, ImageFont

if __package__:
    from . import game_profiles, export_xp_map as xp
else:
    import game_profiles
    import export_xp_map as xp


ROOT = Path(__file__).resolve().parents[1]
DEVICE = re.compile("door|switch|gate|bridge|chest|门|扉|传送|机关|开关|桥|升降|电梯|障碍|宝箱|闸", re.I)
APPEARANCE = ("tile_id", "character_name", "character_hue", "direction", "pattern",
              "opacity", "blend_type", "always_on_top")
EMPTY = dict(tile_id=0, character_name="", character_hue=0, direction=2, pattern=0,
             opacity=255, blend_type=0, always_on_top=False, through=True, page_index=None)


def requirements(eid, conditions):
    result = {}
    for key in ("switch1", "switch2"):
        if conditions[key + "_valid"]:
            result[f"S{conditions[key + '_id']}"] = 1
    if conditions["self_switch_valid"]:
        result[f"E{eid}.{conditions['self_switch_ch']}"] = 1
    if conditions["variable_valid"]:
        result[f"V{conditions['variable_id']}"] = conditions["variable_value"]
    return result


def select(event, values):
    for page in reversed(event["pages"]):
        if all(values.get(k, 0) >= v for k, v in page["requires"].items()):
            return page
    return EMPTY


def signature(page):
    graphic = tuple(page[k] for k in APPEARANCE) if page["character_name"] or page["tile_id"] else ()
    return graphic, page["through"], page.get("trigger"), page.get("transfers"), page.get("interact_hint")


def inspect_map(data, mid):
    fields, _ = data.read_map(mid)
    raw = fields["@events"]
    events = xp.describe_events(raw, data.encoding, data.reward_events)
    for event in events:
        eid = event["id"]
        for page, source in zip(event["pages"], raw[eid].attributes["@pages"]):
            page["requires"] = requirements(eid, page["conditions"])
            page["transfers"] = [cmd.attributes["@parameters"][:4] for cmd in source.attributes["@list"]
                                 if cmd.attributes["@code"] == 201]
    return events


def importance(event, before, after):
    pages = (before, after)
    if any(DEVICE.search(event["name"] + p["character_name"]) for p in pages):
        return 9, "机关/门"
    if any(p.get("transfers") for p in pages):
        return 8, "传送"
    if any(p["tile_id"] for p in pages):
        return 7, "图块"
    if any(p.get("interact_hint") == "mechanism" for p in pages):
        return 6, "交互"
    if any(p.get("loot_hint") for p in pages):
        return 5, "拾取"
    if before["through"] != after["through"]:
        return 4, "穿透"
    return 2, "外观/触发"


def alternatives(events):
    # XP tests pages backwards. Resolve the whole map for each minimal witness,
    # including a point below each threshold for variables that may go negative.
    candidates = {}
    for event in events:
        for p in event["pages"]:
            need = p["requires"]
            if need:
                candidates[tuple(sorted(need.items()))] = need
            for k, v in need.items():
                if k.startswith("V") and v <= 0:
                    candidates[((k, v - 1),)] = {k: v - 1}
    options = []
    baseline = {e["id"]: select(e, {}) for e in events}
    for values in candidates.values():
        changes = []
        for e in events:
            eid = e["id"]
            a, b = baseline[eid], select(e, values)
            if signature(a) == signature(b):
                continue
            score, kind = importance(e, a, b)
            changes.append(dict(event=eid, cell=[e["x"], e["y"]], name=e["name"],
                                visible_change=signature(a)[0] != signature(b)[0],
                                pose=[b["direction"], b["pattern"], b["opacity"], b["character_hue"]],
                                old=a["page_index"], new=b["page_index"], kind=kind, score=score,
                                art=[p["character_name"] or p["tile_id"] for p in (a, b)],
                                through=[a["through"], b["through"]],
                                transfers=[p.get("transfers", []) for p in (a, b)]))
        if changes:
            options.append(dict(values=values, changes=changes))
    return options


def choose(options, args):
    # Greedy local coverage. Avoid a map-wide switch crowding out a different
    # puzzle, or spending the entire budget on identical distant pickups.
    chosen, seen, motifs = [], set(), set()
    for _ in range(args.limit):
        best, choice = 0, None
        for opt in options:
            remaining = [c for c in opt["changes"] if (c["event"], c["new"]) not in seen]
            for c in remaining:
                if args.event is not None and c["event"] != args.event:
                    continue
                if args.page is not None and c["new"] != args.page:
                    continue
                x, y = c["cell"]
                near = [d for d in remaining if abs(d["cell"][0]-x) <= 4 and abs(d["cell"][1]-y) <= 3]
                motif = (c["kind"], *c["art"], *c["pose"])
                score = c["score"] + min(4, len(near) - 1) + 5*c["visible_change"] - 4*(motif in motifs)
                if score > best:
                    best, choice = score, (opt, c, near, motif)
        if not choice:
            break
        opt, focus, near, motif = choice
        chosen.append(dict(values=opt["values"], focus=focus, nearby=[c["event"] for c in near]))
        motifs.add(motif)
        seen.update((c["event"], c["new"]) for c in near)
    return chosen


def viewpoint(doc, events, choice):
    x, y = choice["focus"]["cell"]
    occupied = set()
    for e in events:
        for p in (select(e, {}), select(e, choice["values"])):
            if not p["through"] and (p["character_name"] or p["tile_id"]):
                occupied.add((e["x"], e["y"]))
    masks = doc["cells"]["passage_mask"]
    places = [(i, j) for j in range(max(0, y-3), min(y+5, doc["height"]))
              for i in range(max(0, x-4), min(x+5, doc["width"]))
              if masks[j][i] & 15 != 15 and (i, j) not in occupied and (i, j) != (x, y)]

    def cost(cell):
        i, j = cell
        overhead = doc["cells"]["occlusion_priority"][j][i] > 0
        empty = not any(layer[j][i] for layer in doc["cells"]["tile_ids"])
        steps = max(abs(i-x), abs(j-y))
        wall = any(masks[round(y+(j-y)*t/steps)][round(x+(i-x)*t/steps)] & 15 == 15
                   for t in range(1, steps))
        return (i-x)**2 + (j-y-2)**2 + 12*overhead + 20*empty + 12*wall

    return min(places, key=cost, default=(x, y))


def actor(page, cell):
    return {**{k: page[k] for k in (*APPEARANCE, "through")}, "grid_x": cell[0], "grid_y": cell[1],
            "jump_height": 0, "transparent": False}


def snapshot(events, values, cell, hero):
    states = []
    for e in events:
        page = select(e, values)
        states.append(dict(actor(page, (e["x"], e["y"])), id=e["id"], page_index=page["page_index"]))
    return dict(fps=40, events_full=True, events=states, player=actor({**EMPTY, **hero, "direction": 8}, cell))


# Reuse the normal live world builder, actors, room cuts, light and camera.
# The unconnected client selects live rendering. Never poll it or launch a game.
DRIVER = """extends "res://hd2d_oblique_capture.gd"

class Replay extends MapCapture:
    func capture_all() -> void:
        set_process(false)
        set_process_input(false)
        bridge = BridgeClient.new(0)
        composite_events = pack.get("composite_events", [])
        canvas_background.hide()
        classic_preview.hide()
        battle_ui.show_native(false)
        configure_screen({})
        var review := []
        for task: Dictionary in audit_job["captures"]:
            time_state = Daylight.STATES.find(task.state)
            if not probe.safe_file(task.file) or (map_id != task.map_id and not load_map(int(task.map_id))):
                fail("Cannot stage " + task.file)
                return
            if room_partition != null:
                room_partition.reset()
            live_actors.apply(task.snapshot, true)
            follow_offset = live_follow_position()
            daylight.set_state(time_state, true)
            daylight.update_event_lights(live_actors.events)
            daylight.advance(0.0)
            place_camera()
            live_actors.advance(0.0)
            world.update_glints(loot_glints_enabled, live_actors.events)
            update_room_visibility()
            for id in task.nearby:
                var actor = live_actors.events[int(id)]
                var state: Dictionary = actor.state
                if state.opacity == 0 or (state.tile_id == 0 and state.character_name == ""):
                    continue
                if not actor.figure.is_visible_in_tree() or actor.figure.transparency >= 0.999:
                    review.append({"file": task.file, "event": id, "page": state.page_index,
                        "cutout": world.cutout.has(actor.base_cell), "missing": actor.figure.texture == null})
            if not await save_frame(task.file, 6):
                return
        if not probe.write_json("review.json", review):
            fail("Cannot save review")
            return
        get_tree().quit()

func run() -> void:
    root.set_flag(Window.FLAG_NO_FOCUS, true)
    var args := OS.get_cmdline_user_args()
    for i in range(0, args.size(), 2):
        options[args[i]] = args[i+1]
    output_dir = options["--capture-dir"]
    var base := ProjectSettings.globalize_path("res://").simplify_path().trim_suffix("/").get_base_dir()
    if not output_dir.begins_with(base.path_join("out/")) or Main.linked_output(base, output_dir):
        abort("Invalid output")
        return
    var replay := Replay.new()
    replay.probe = self
    replay.audit_job = XP.read_json(options["--job"])
    root.add_child(replay)
"""


def render(profile, out, tasks, godot):
    job = out / "snapshots.json"
    job.write_text(json.dumps({"captures": tasks}, ensure_ascii=False), encoding="utf8")
    driver = out / "replay.gd"
    driver.write_text(DRIVER, encoding="utf8")
    with (out / "godot.log").open("w", encoding="utf8") as log:
        subprocess.run([godot, "--position", "-3400,-1600", "--disable-vsync", "--path", ROOT / "godot",
                        "--script", driver, "--", "--game-dir", profile.game_dir.as_posix(),
                        "--export-dir", profile.export_dir.as_posix(), "--pack-dir", profile.pack_dir.as_posix(),
                        "--capture-dir", out.as_posix(), "--job", job.as_posix()],
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1200,
                       env=dict(os.environ, SDL_VIDEO_WINDOW_POS="-3400,-1600",
                                SDL_WINDOW_ACTIVATE_WHEN_SHOWN="0", SDL_WINDOW_ACTIVATE_WHEN_RAISED="0"))
    if "ERROR:" in (out / "godot.log").read_text("utf8", errors="replace"):
        raise RuntimeError(f"See {out / 'godot.log'}")


@lru_cache(maxsize=32)
def sheet(path):
    with Image.open(path) as img:
        return img.convert("RGBA")


def original(data, doc, characters, task):
    """Recompose phase zero from the original tiles and the same snapshot, in XP depth order."""
    cx, cy = task["cell"]
    left = max(0, min(cx-10, doc["width"]-20))
    top = max(0, min(cy-7, doc["height"]-15))
    actors = task["snapshot"]["events"] + [task["snapshot"]["player"]]
    ids = {t["tile_id"] for t in doc["used_tiles"]} | {a["tile_id"] for a in actors if a["tile_id"]}
    tiles = data.tileset_graphics(doc["tileset"]["id"], ids)[3]
    stack = []
    for layer in doc["cells"]["tile_ids"]:
        for y in range(top, min(top+15, doc["height"])):
            for x in range(left, min(left+20, doc["width"])):
                tile = tiles.get(layer[y][x])
                if tile and tile.metadata["drawable"]:
                    priority = tile.metadata["priority"]
                    z = (y+1+priority)*32 if priority else 0
                    stack.append((z, tile.pixels(0), x*32, (y+1)*32, 255, 0, 0))
    for a in actors:
        x, y = a["grid_x"], a["grid_y"]
        z = (y+1)*32
        if a["tile_id"]:
            tile = tiles[a["tile_id"]]
            fig = tile.pixels(0)
            z += tile.metadata["priority"] * 32
        elif a["character_name"]:
            art = sheet(data.path / characters[a["character_name"].replace("\\", "/").casefold()])
            w, h = art.width//4, art.height//4
            u, v = a["pattern"]*w, (a["direction"]//2-1)*h
            fig = art.crop((u, v, u+w, v+h))
            if h > 32:
                z += 31
        else:
            continue
        stack.append((100000 if a["always_on_top"] else z, fig, x*32+16-fig.width//2,
                      (y+1)*32, a["opacity"], a["blend_type"], a["character_hue"]))
    base = Image.new("RGB", (640, 480))
    for _, fig, x, y, opacity, mode, hue in sorted(stack, key=lambda t: t[0]):
        dest = (x-left*32, y-top*32-fig.height)
        mask = fig.getchannel("A").point(lambda value: value*opacity/255)
        if hue:
            h, s, v = fig.convert("HSV").split()
            h = h.point(lambda i: (i + round(hue*255/360)) % 256)
            fig = Image.merge("HSV", (h, s, v)).convert("RGB")
        if mode:
            bg = base.crop((*dest, dest[0]+fig.width, dest[1]+fig.height))
            op = ImageChops.add if mode == 1 else ImageChops.subtract
            fig = op(bg, Image.composite(fig.convert("RGB"), Image.new("RGB", fig.size), mask))
            mask = None
        base.paste(fig, dest, mask)
    return base


def boards(data, docs, tasks, out):
    chars = xp.image_index(data.path, Path("Graphics/Characters"))
    font = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc", 18)
    for start in range(0, len(tasks), 4):
        batch = tasks[start:start+4]
        board = Image.new("RGB", (1122, 394*len(batch)), "#15191e")
        draw = ImageDraw.Draw(board)
        for row, task in enumerate(batch):
            y = row*394
            doc = docs[task["map_id"]]
            frame = original(data, doc, chars, task)
            frame.save(out / task["file"].replace(".png", "_xp.png"))
            board.paste(frame.resize((480, 360), Image.Resampling.LANCZOS), (0, y+32))
            with Image.open(out / task["file"]) as shot:
                if all(low == high for low, high in shot.getextrema()):
                    raise RuntimeError(f"Blank capture: {task['file']}")
                board.paste(shot.resize((640, 360), Image.Resampling.LANCZOS), (482, y+32))
            draw.text((6, y+3), task["title"], font=font, fill="#ffdb87")
        board.save(out / f"board_{start//4:03}.jpg", quality=93)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    game_profiles.add_game_arguments(parser)
    parser.add_argument("--out", required=True, type=Path, help="New directory under out/")
    parser.add_argument("--scan", action="store_true", help="Only write the plan for all or selected maps")
    parser.add_argument("--maps", type=int, nargs="+")
    parser.add_argument("--event", type=int)
    parser.add_argument("--page", type=int)
    parser.add_argument("--cell", type=int, nargs=2)
    parser.add_argument("--limit", type=int, default=3, help="Maximum pairs per map")
    parser.add_argument("--state", choices=("day", "dusk", "night"), default="day")
    parser.add_argument("--godot", default="godot_console")
    args = parser.parse_args()
    if not args.scan and not args.maps:
        parser.error("Select --maps for rendering or use --scan to inventory all maps")
    profile = game_profiles.resolve(args)
    out = xp.checked_output(args.out, profile.game_dir)
    out.mkdir(parents=True, exist_ok=False)
    data = xp.GameData(profile.game_dir, profile.encoding)
    index = json.loads((profile.export_dir / "maps_index.json").read_text("utf8"))["maps"]
    hero = json.loads((profile.export_dir / "player.json").read_text("utf8"))
    plan, tasks, docs = [], [], {}
    for entry in index:
        mid = entry["map_id"]
        if args.maps and mid not in args.maps:
            continue
        events = inspect_map(data, mid)
        options = alternatives(events)
        picks = choose(options, args)
        plan.append(dict(map_id=mid, name=entry["name"], classic=entry["classic_only"],
                         events=len(events), options=options, picks=picks))
        if args.scan or entry["classic_only"] or not picks:
            continue
        path = profile.export_dir / f"map_{mid:03}/map.json"
        doc = docs[mid] = json.loads(path.read_text("utf8"))
        for n, choice in enumerate(picks):
            cell = args.cell or viewpoint(doc, events, choice)
            focus = choice["focus"]
            for i, values in enumerate(({}, choice["values"])):
                page = focus["new"] if i else focus["old"]
                label = " ".join(f"{key}={v}" for key, v in values.items()) or "初始"
                title = (f"{mid:03} {entry['name']}   E{focus['event']} {focus['cell']}  {focus['kind']}  "
                         f"页 {page or '无'}   {focus['art'][i] or '空'}   {label}   站位 {tuple(cell)}")
                tasks.append(dict(map_id=mid, cell=cell, title=title, state=args.state, nearby=choice["nearby"],
                                  file=f"m{mid:03}_{n:02}_{i}.png", snapshot=snapshot(events, values, cell, hero)))
    (out / "plan.json").write_text(json.dumps(plan, ensure_ascii=False, indent=2), encoding="utf8")
    changes = {(m["map_id"], c["event"]) for m in plan for opt in m["options"] for c in opt["changes"]}
    print(f"{len(changes)} changing events on {len({m for m,e in changes})}/{len(plan)} maps, "
          f"{len(tasks)} frames", flush=True)
    if not args.scan:
        if not tasks:
            parser.error("No matching 3D states. Check plan.json")
        render(profile, out, tasks, args.godot)
        boards(data, docs, tasks, out)
        hidden = json.loads((out / "review.json").read_text("utf8"))
        print(f"{len(hidden)} hidden event sprites to inspect in review.json (room cuts can be intentional)")


if __name__ == "__main__":
    main()
