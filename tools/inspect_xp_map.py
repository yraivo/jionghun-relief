# /// script
# requires-python = ">=3.10"
# dependencies = ["rubymarshal==1.2.10"]
# ///
"""Inspect unpacked RPG Maker XP maps and their local tileset images."""

import argparse
import json
import struct
import sys
from pathlib import Path

from rubymarshal.reader import load


def read_data(path):
    with path.open("rb") as stream:
        return load(stream)


def table_data(table, *, allow_empty=False):
    if table.ruby_class_name != "Table":
        raise ValueError("Expected an RGSS Table")
    payload = table._dump()
    # RGSS Table stores five little-endian integers followed by signed 16-bit cells.
    _, width, height, depth, count = struct.unpack_from("<5i", payload)
    min_size = 0 if allow_empty else 1
    if min(width, height, depth) < min_size or width * height * depth != count:
        raise ValueError("Invalid RGSS Table dimensions")
    if len(payload) != 20 + count * 2:
        raise ValueError("RGSS Table length does not match its header")
    return (width, height, depth), struct.unpack_from(f"<{count}h", payload, 20)


def as_text(value, encoding):
    return value.decode(encoding) if isinstance(value, bytes) else str(value)


def image_names(folder):
    names = set()
    for path in folder.rglob("*"):
        if path.is_file() and path.suffix.lower() in {".png", ".bmp", ".jpg", ".jpeg"}:
            relative = path.relative_to(folder)
            names.add(relative.as_posix().casefold())
            names.add(relative.with_suffix("").as_posix().casefold())
    return names


def image_reference(value, encoding, names):
    name = as_text(value, encoding)
    return {"name": name, "in_game_folder": name.replace("\\", "/").casefold() in names}


def inspect_map(map_id, game, map_infos, tilesets, images, encoding):
    if map_id not in map_infos:
        raise ValueError(f"Map {map_id} is absent from MapInfos.rxdata")
    fields = read_data(game / "Data" / f"Map{map_id:03d}.rxdata").attributes
    (width, height, layers), cells = table_data(fields["@data"])
    if (width, height) != (fields["@width"], fields["@height"]):
        raise ValueError(f"Map {map_id} dimensions disagree with its tile grid")
    tileset_id = fields["@tileset_id"]
    if not 0 < tileset_id < len(tilesets) or tilesets[tileset_id] is None:
        raise ValueError(f"Map {map_id} references missing tileset {tileset_id}")
    tileset = tilesets[tileset_id].attributes

    # XP reserves IDs 48..383 for seven autotile slots with 48 variants each.
    used_slots = sorted({tile // 48 for tile in cells if 48 <= tile < 384})
    autotiles = []
    for slot in used_slots:
        reference = image_reference(
            tileset["@autotile_names"][slot - 1], encoding, images["Autotiles"]
        )
        autotiles.append({"slot": slot, **reference})

    rules = {}
    min_tile_id, max_tile_id = min(cells), max(cells)
    for field in ("passages", "priorities", "terrain_tags"):
        _, values = table_data(tileset[f"@{field}"])
        rules[field] = 0 <= min_tile_id and max_tile_id < len(values)

    return {
        "map_id": map_id,
        "name": as_text(map_infos[map_id].attributes["@name"], encoding),
        "width": width,
        "height": height,
        "layers": layers,
        "events": len(fields["@events"]),
        "tileset_id": tileset_id,
        "tileset": image_reference(tileset["@tileset_name"], encoding, images["Tilesets"]),
        "used_autotiles": autotiles,
        "rules_cover_tile_ids": rules,
        "autoplay_bgm": fields["@autoplay_bgm"],
        "bgm": as_text(fields["@bgm"].attributes["@name"], encoding),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path, help="Game folder containing Data/*.rxdata")
    parser.add_argument("map_ids", nargs="+", type=int, metavar="MAP_ID")
    parser.add_argument("--encoding", default="utf-8", help="Encoding of untagged Ruby strings")
    args = parser.parse_args()
    try:
        data = args.game / "Data"
        map_infos = read_data(data / "MapInfos.rxdata")
        tilesets = read_data(data / "Tilesets.rxdata")
        images = {
            kind: image_names(args.game / "Graphics" / kind)
            for kind in ("Tilesets", "Autotiles")
        }
        reports = [
            inspect_map(map_id, args.game, map_infos, tilesets, images, args.encoding)
            for map_id in args.map_ids
        ]
    except (OSError, ValueError, LookupError, EOFError, struct.error) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    sys.stdout.reconfigure(encoding="utf-8")
    print(json.dumps(reports, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
