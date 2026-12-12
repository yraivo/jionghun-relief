# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2,<3", "pillow==12.2.0", "rubymarshal==1.2.10"]
# ///
"""Build aligned tangent normals and AO/roughness/emission sheets from read-only XP art."""

import argparse
import json
import os
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image

if __package__:
    from . import game_profiles
    from .export_xp_map import GameData, as_text, read_rule_tables, sample_rules
else:
    import game_profiles
    from export_xp_map import GameData, as_text, read_rule_tables, sample_rules

ROOT = Path(__file__).resolve().parents[1]
FLAT_NORMAL = (128, 128, 255)
DEFAULT_ORM = (255, 224, 0)
LUMA = (0.213, 0.715, 0.072)


def index_rules(document):
    tiles = {}
    for rule in document.get("tiles", []):
        for coord in rule.get("coords", []):
            tiles[tuple(coord)] = rule
        for x, y, width, height in rule.get("rects", []):
            for row in range(y, y + height):
                for column in range(x, x + width):
                    tiles[column, row] = rule
        for alias in rule.get("aliases", []):
            original = tuple(alias["as"])
            if original in tiles:
                tiles[tuple(alias["coord"])] = tiles[original]
    return tiles


def material_profile(pixels, rule, label):
    name = str(rule.get("name", "")).casefold()
    material = f"{rule.get('material', '')} {name}".casefold()
    category = rule.get("class", "ground")
    projection = rule.get("projection", "")
    red, green, blue = np.median(pixels, axis=0)
    cold = blue > red + 0.075 and green > red + 0.045
    lush = green > red + 0.045 and green > blue + 0.045
    if category in ("baked_shadow", "water") or projection == "void":
        return 0.88, 0.0
    if projection == "roof_slope" or any(term in material for term in ("屋瓦", "屋顶", "瓦片", "roof")):
        return 0.69, 1.38
    if any(term in material for term in ("冰壁", "冰柱", "冰面", "ice", "金属", "metal", "湿石", "wet stone")):
        return 0.35, 1.24
    if any(term in material for term in ("玻璃", "glass")):
        return 0.38, 0.75
    if any(term in material for term in ("草", "泥", "布", "地毯", "雪地", "grass", "dirt", "carpet", "cloth")):
        return 0.92, 0.57
    if any(term in material for term in ("木", "wood", "plank")):
        return 0.76, 1.0
    if cold and any(term in label for term in ("冰", "创界山", "ice")):
        return 0.40, 1.12
    if projection == "building_wall" or category == "wall" or any(term in material for term in ("石", "砖", "stone", "brick")):
        return 0.73, 1.22
    if lush or category in ("billboard", "canopy"):
        return 0.91, 0.68
    return (0.80, 1.12) if category == "ground" else (0.85, 0.92)


def neighbors(values):
    padded = np.pad(values, 1, mode="edge")
    return padded[1:-1, :-2], padded[1:-1, 2:], padded[:-2, 1:-1], padded[2:, 1:-1]


def smoothstep(low, high, value):
    amount = np.clip((value - low) / (high - low), 0, 1)
    return amount * amount * (3 - 2 * amount)


def build_block(block, rule, label="", micro=None):
    normal = np.empty((*block.shape[:2], 3), dtype=np.uint8)
    orm = np.empty_like(normal)
    normal[:] = FLAT_NORMAL
    orm[:] = DEFAULT_ORM
    visible = block[..., 3] >= 128
    if not visible.any():
        return normal, orm

    rgb = block[..., :3].astype(np.float32) / 255.0
    colors = rgb[visible]
    roughness, relief = material_profile(colors, rule, label)
    if not relief:
        return normal, orm
    luminance = rgb @ LUMA
    red, green, blue = np.moveaxis(rgb, -1, 0)
    height = luminance + 0.14 * (red - blue)
    center = float(np.median(height[visible]))
    height -= center
    # Near-contour pixels sit one chamfer below the opaque interior.
    rim = visible & ~np.logical_and.reduce(neighbors(visible))
    height = np.where(visible, height - 0.12 * rim, -0.30)
    height = height * 0.64 + sum(neighbors(height)) * 0.09
    if micro is not None:
        height += micro * 0.032 * visible
    west, east, north, south = neighbors(height)
    roof = rule.get("projection") == "roof_slope"
    dx = (west - east) * relief * (0.92 if roof else 1.16)
    dy = (north - south) * relief * (1.69 if roof else 1.16)
    tangent = np.stack((dx, dy, np.ones_like(dx)), axis=-1)
    tangent /= np.linalg.norm(tangent, axis=-1, keepdims=True)
    normal[visible] = np.rint((tangent[visible] * 0.5 + 0.5) * 255).astype(np.uint8)

    cavity = np.maximum(0.0, (west + east + north + south) * 0.25 - height)
    ao = 1.0 - np.clip(cavity * 0.55, 0, 0.14)
    rough = np.clip(roughness - (luminance - np.median(luminance[visible])) * 0.12, 0.28, 0.95)
    emission = np.zeros_like(height)
    if rule.get("light") in ("window", "lamp"):
        warmth = np.minimum(red - blue, (green - blue) * 1.6)
        emission = smoothstep(0.075, 0.31, warmth) * smoothstep(0.36, 0.73, luminance)
        if rule["light"] == "window" and "玻璃" in str(rule.get("name", "")):
            chroma = rgb.max(axis=-1) - rgb.min(axis=-1)
            glass = smoothstep(0.19, 0.43, chroma) * smoothstep(0.38, 0.70, luminance)
            emission = np.maximum(emission, glass * 0.65)
        rough = rough * (1.0 - emission) + 0.36 * emission
    packed = np.stack((ao, rough, emission), axis=-1)
    orm[visible] = np.rint(packed[visible] * 255).astype(np.uint8)
    return normal, orm


def build_sheet(image, block_size, rules, label, micro=None, fallback=None):
    pixels = np.asarray(image.convert("RGBA"))
    normal = np.empty((*pixels.shape[:2], 3), dtype=np.uint8)
    orm = np.empty_like(normal)
    for y in range(0, image.height, block_size):
        for x in range(0, image.width, block_size):
            area = np.s_[y:y + block_size, x:x + block_size]
            coord = (x // block_size, y // block_size)
            rule = rules.get(coord)
            if rule is None:
                rule = fallback(coord) if fallback is not None else {}
            detail = micro[area] if micro is not None else None
            normal[area], orm[area] = build_block(pixels[area], rule, label, detail)
    return Image.fromarray(normal), Image.fromarray(orm)


def init_worker(game, encoding):
    global source
    source = GameData(game, encoding)


def build_tileset(job):
    rule_file, output, sync, micro_path = job
    rule = json.loads(rule_file.read_text(encoding="utf-8"))
    identifier = rule["tileset_id"]
    fields = source.tilesets[identifier].attributes
    label = rule.get("name", "").casefold()
    sheet = source.texture("tileset", as_text(fields["@tileset_name"], source.encoding))
    if sheet.image is None:
        raise ValueError(f"Tileset {identifier:03d}: {sheet.issue}")
    tables = read_rule_tables(fields)

    def fallback(coord):
        flags, _ = sample_rules(tables, 384 + coord[1] * 8 + coord[0])
        priority, passage = flags["priority"], flags["passage"] & 15
        for record in rule.get("fallback", []):
            any_bits, all_bits = record.get("passage_any", 0), record.get("passage_all", 0)
            if priority >= record.get("priority_min", 0) and (not any_bits or passage & any_bits) and passage & all_bits == all_bits:
                return record
        return {"class": ("panel" if passage else "billboard") if priority else ("prop" if passage else "ground")}

    detail = None
    if micro_path:
        with Image.open(micro_path) as texture:
            sample = np.asarray(texture.convert("L").resize((128, 128)), dtype=np.float32) / 255.0
        sample = (sample - np.mean(sample)) * 2.0
        detail = np.tile(sample, ((sheet.image.height + 127) // 128, (sheet.image.width + 127) // 128))

    def save(stem, pair):
        for channel, image in zip(("normal", "orm"), pair):
            filename = f"{stem}_{channel}.png"
            write_png(image, output / filename)
            if sync.resolve() != output.resolve():
                write_png(image, sync / filename)

    save(f"tileset_{identifier:03d}", build_sheet(sheet.image, 32, index_rules(rule), label, detail, fallback))
    slots = {entry["slot"]: entry for entry in rule.get("autotiles", [])}
    names = fields["@autotile_names"]
    count = 0
    for slot in range(1, 8):
        name = as_text(names[slot - 1] or "", source.encoding) if slot <= len(names) else ""
        if not name:
            continue
        auto = source.texture("autotile", name)
        if auto.image is None:
            raise ValueError(f"Tileset {identifier:03d} autotile slot {slot}: {auto.issue}")
        block_size = 32 if auto.image.height == 32 else 16
        record = slots.get(slot, {"name": name})
        save(f"autotile_{identifier:03d}_slot{slot}", build_sheet(auto.image, block_size, {}, label,
                                                                  fallback=lambda _: record))
        count += 1
    return identifier, count


def write_png(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, suffix=".png", delete=False) as temp:
        staging = Path(temp.name)
    try:
        image.save(staging, compress_level=3)
        staging.replace(path)
    finally:
        staging.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    game_profiles.add_game_arguments(parser)
    parser.add_argument("--rules", type=Path, help="Tileset rules (default: packs/<game>/tilesets)")
    parser.add_argument("--out", type=Path, help="Shared PBR cache (default: main checkout out/<game>/pbr)")
    parser.add_argument("--sync", type=Path, help="Worktree copy (default: out/<game>/pbr)")
    parser.add_argument("--encoding", help="Source string encoding (default: the profile's)")
    parser.add_argument("--workers", type=int, choices=range(1, 17), default=min(8, os.cpu_count() or 1))
    parser.add_argument("--tilesets", nargs="+", type=int, help="Build only these tileset IDs")
    args = parser.parse_args()
    profile = game_profiles.resolve(args)
    game = profile.game_dir.resolve()
    args.rules = args.rules or profile.pack_dir / "tilesets"
    args.out = args.out or profile.shared("pbr")
    args.sync = args.sync or profile.local("pbr")
    args.encoding = args.encoding or profile.encoding
    for folder in (args.out, args.sync):
        target = folder.resolve()
        if target.is_relative_to(game) or any(target.is_relative_to(src) for src in game_profiles.all_sources()):
            parser.error("PBR output cannot target a read-only game folder")
        folder.mkdir(parents=True, exist_ok=True)
    rules = sorted(args.rules.glob("tileset_*.json"))
    if args.tilesets:
        rules = [path for path in rules if int(path.stem.rsplit("_", 1)[1]) in args.tilesets]
    if not rules:
        parser.error("No matching tileset rules found")
    jobs = [(path, args.out, args.sync, None) for path in rules]
    with ProcessPoolExecutor(max_workers=min(args.workers, len(jobs)), initializer=init_worker,
                             initargs=(game, args.encoding)) as workers:
        results = list(workers.map(build_tileset, jobs))
    print(f"Built {len(results)} tilesets and {sum(count for _, count in results)} autotile sheets in {args.out}")


if __name__ == "__main__":
    main()
