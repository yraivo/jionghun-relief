# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10", "pypinyin==0.55.0"]
# ///
"""Export unpacked RPG Maker XP tilemaps and their RGSS1 metadata."""

import argparse
import json
import re
import struct
import sys
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass, field
from functools import lru_cache
from math import lcm
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image
from rubymarshal.classes import RubyString

if __package__:
    from . import game_profiles
    from .inspect_xp_map import as_text, read_data, table_data
else:
    import game_profiles
    from inspect_xp_map import as_text, read_data, table_data


TILE_SIZE = 32
TILESET_COLUMNS = 8
AUTOTILE_SHAPES = 48
TILESET_START = 384
OUT_ROOT = Path(__file__).resolve().parents[1] / "out"
IMAGE_SUFFIXES = {".png", ".bmp", ".jpg", ".jpeg"}
RULE_TABLES = {"passage": "passages", "priority": "priorities", "terrain_tag": "terrain_tags"}
CONDITION_FLAGS = ("switch1_valid", "switch2_valid", "variable_valid", "self_switch_valid")

# RGSS1 quadrant indices (one-based, six columns), in TL, TR, BL, BR order.
# https://github.com/mkxp-z/mkxp-z/blob/826929eeb3ebc4b887c011604919217a790770f4/src/display/autotiles.cpp
AUTOTILE_PARTS = (
    (27, 28, 33, 34),
    (5, 28, 33, 34),
    (27, 6, 33, 34),
    (5, 6, 33, 34),
    (27, 28, 33, 12),
    (5, 28, 33, 12),
    (27, 6, 33, 12),
    (5, 6, 33, 12),
    (27, 28, 11, 34),
    (5, 28, 11, 34),
    (27, 6, 11, 34),
    (5, 6, 11, 34),
    (27, 28, 11, 12),
    (5, 28, 11, 12),
    (27, 6, 11, 12),
    (5, 6, 11, 12),
    (25, 26, 31, 32),
    (25, 6, 31, 32),
    (25, 26, 31, 12),
    (25, 6, 31, 12),
    (15, 16, 21, 22),
    (15, 16, 21, 12),
    (15, 16, 11, 22),
    (15, 16, 11, 12),
    (29, 30, 35, 36),
    (29, 30, 11, 36),
    (5, 30, 35, 36),
    (5, 30, 11, 36),
    (39, 40, 45, 46),
    (5, 40, 45, 46),
    (39, 6, 45, 46),
    (5, 6, 45, 46),
    (25, 30, 31, 36),
    (15, 16, 45, 46),
    (13, 14, 19, 20),
    (13, 14, 19, 12),
    (17, 18, 23, 24),
    (17, 18, 11, 24),
    (41, 42, 47, 48),
    (5, 42, 47, 48),
    (37, 38, 43, 44),
    (37, 6, 43, 44),
    (13, 18, 19, 24),
    (13, 14, 43, 44),
    (37, 42, 43, 48),
    (17, 18, 47, 48),
    (13, 18, 43, 48),
    (1, 2, 7, 8),
)


@dataclass(frozen=True)
class Texture:
    name: str
    path: Path | None = None
    image: Image.Image | None = None
    format: str | None = None
    issue: tuple[str, str] | None = None

    def metadata(self):
        return {
            "image_name": self.name,
            "image_path": self.path.as_posix() if self.path is not None else None,
            "image_width": self.image.width if self.image is not None else None,
            "image_height": self.image.height if self.image is not None else None,
            "image_format": self.format,
        }


@dataclass
class TileGraphic:
    metadata: dict
    image: Image.Image | None
    issues: list[tuple[str, str]]
    frames: dict[int, Image.Image] = field(default_factory=dict, init=False)

    def pixels(self, phase):
        frame = phase % self.metadata["animation_frames"]
        if frame not in self.frames:
            if self.metadata["source"] == "autotile":
                pixels = assemble_autotile(self.image, self.metadata["shape"], frame)
            else:
                x = self.metadata["col"] * TILE_SIZE
                y = self.metadata["row"] * TILE_SIZE
                pixels = self.image.crop((x, y, x + TILE_SIZE, y + TILE_SIZE))
            self.frames[frame] = pixels
        return self.frames[frame]


@dataclass(frozen=True)
class Placement:
    x: int
    y: int
    layer: int
    graphic: TileGraphic

    def draw_order(self):
        priority = self.graphic.metadata["priority"]
        depth = TILE_SIZE * (self.y + priority + 1) if priority else 0
        return depth, self.x, self.y, self.layer


def image_index(game, folder):
    files = [
        path.relative_to(game / folder)
        for path in sorted((game / folder).rglob("*"))
        if path.suffix.lower() in IMAGE_SUFFIXES and path.is_file()
    ]
    index = {path.as_posix().casefold(): folder / path for path in files}
    for path in files:
        index.setdefault(path.with_suffix("").as_posix().casefold(), folder / path)
    return index


def read_texture(game, index, name, kind):
    if not name:
        issue = "empty_autotile_slot" if kind == "autotile" else "empty_tileset_name"
        return Texture(name, issue=(issue, "Image name is empty"))
    path = index.get(name.replace("\\", "/").casefold())
    if path is None:
        return Texture(name, issue=(f"missing_{kind}_file", f"Image {name!r} is absent"))
    try:
        with Image.open(game / path) as source:
            return Texture(name, path, source.convert("RGBA"), source.format)
    except (OSError, ValueError, Image.DecompressionBombError) as error:
        issue = f"unreadable_{kind}_file", f"Could not read {path.as_posix()} ({error})"
        return Texture(name, path, issue=issue)


def autotile_frame_width(image):
    return TILE_SIZE if image.height == TILE_SIZE else 3 * TILE_SIZE


def assemble_autotile(image, shape, frame):
    frame_width = autotile_frame_width(image)
    left = frame * frame_width
    if frame_width == TILE_SIZE:
        return image.crop((left, 0, left + TILE_SIZE, TILE_SIZE))

    size = TILE_SIZE // 2
    tile = Image.new("RGBA", (TILE_SIZE, TILE_SIZE))
    for quadrant, part in enumerate(AUTOTILE_PARTS[shape]):
        row, col = divmod(part - 1, 6)
        x, y = left + col * size, row * size
        # Pillow pads a short sheet with transparency, like the cleared mkxp-z atlas.
        piece = image.crop((x, y, x + size, y + size))
        tile.paste(piece, (quadrant % 2 * size, quadrant // 2 * size))
    return tile


def read_rule_tables(tileset):
    rules = {}
    for key, name in RULE_TABLES.items():
        table = tileset.get("@" + name)
        if table is None:
            rules[key] = ()
        else:
            (length, _, _), values = table_data(table, allow_empty=True)
            rules[key] = values[:length]
    return rules


def sample_rules(tables, tile_id):
    values = {}
    issues = []
    for key, table in tables.items():
        if 0 <= tile_id < len(table):
            values[key] = table[tile_id]
        else:
            values[key] = 0
            issues.append((
                "rule_table_out_of_bounds",
                f"{RULE_TABLES[key]}[{tile_id}] is outside table length {len(table)} (default 0)",
            ))
    return values, issues


def describe_tile(tile_id, rules, tileset_texture, autotiles):
    issues = []
    frame_count = 1
    if tile_id < TILESET_START:
        slot, shape = divmod(tile_id, AUTOTILE_SHAPES)
        texture = autotiles[slot]
        image = texture.image
        source = {"source": "autotile", "slot": slot, "shape": shape, **texture.metadata()}
        if texture.issue:
            kind, detail = texture.issue
            issues.append((kind, f"{detail} for autotile slot {slot}"))
        if image is not None:
            frame_width = autotile_frame_width(image)
            source["frame_width"] = frame_width
            if image.width < frame_width:
                issues.append((
                    "invalid_autotile_dimensions",
                    f"Autotile slot {slot} needs {frame_width} pixels per frame and is {image.width} pixels wide",
                ))
                image = None
            else:
                frame_count = image.width // frame_width
    else:
        row, col = divmod(tile_id - TILESET_START, TILESET_COLUMNS)
        source = {"source": "tileset", "col": col, "row": row}
        image = tileset_texture.image
        if tileset_texture.issue:
            issues.append(tileset_texture.issue)
        if image is not None and ((row + 1) * TILE_SIZE > image.height
                                  or (col + 1) * TILE_SIZE > image.width):
            issues.append((
                "tileset_tile_out_of_bounds",
                f"Tile ({col}, {row}) outside {image.width}x{image.height} image",
            ))
            image = None

    priority = rules["priority"]
    if priority == 0:
        z_order = {"kind": "ground", "z_px": 0}
    elif 1 <= priority <= 5:
        z_order = {"kind": "row", "offset_from_tile_bottom_px": priority * TILE_SIZE}
    else:
        z_order = None
        issues.append(("invalid_priority", f"Priority {priority} outside 0..5"))

    metadata = {
        "tile_id": tile_id,
        **source,
        "animation_frames": frame_count,
        **rules,
        "z_order": z_order,
        "drawable": image is not None and z_order is not None,
    }
    return TileGraphic(metadata, image, issues)


def combined_passage(tile_ids, rules):
    # Game_Map checks the upper layers first and stops at the first priority-0
    # tile for movement. Bush and counter flags are checked on all three layers.
    flags = directions = 0
    found_ground = False
    for tile_id in reversed(tile_ids):
        values, _ = rules[tile_id]
        passage = values["passage"]
        flags |= passage & 0xC0
        if not found_ground:
            directions |= passage & 0x0F
            found_ground = values["priority"] == 0
    return flags | directions


def analyse_cells(width, height, grid, rules, tiles, collect_placements=True):
    layers = [[], [], []]
    passages = []
    occlusion = []
    anomalies = []
    for y in range(height):
        passage_row = []
        occlusion_row = []
        for x in range(width):
            tile_ids = [layer[y][x] for layer in grid]
            passage_row.append(combined_passage(tile_ids, rules))
            priority = 0
            for z, tile_id in enumerate(tile_ids):
                _, rule_issues = rules[tile_id]
                graphic = tiles.get(tile_id)
                issues = rule_issues if graphic is None else rule_issues + graphic.issues
                for kind, detail in issues:
                    anomalies.append({
                        "x": x, "y": y, "z": z, "tile_id": tile_id, "kind": kind, "detail": detail,
                    })
                if graphic is not None and graphic.image is not None:
                    if collect_placements:
                        layers[z].append(Placement(x, y, z, graphic))
                    if graphic.metadata["drawable"]:
                        priority = max(priority, graphic.metadata["priority"])
            occlusion_row.append(priority)
        passages.append(passage_row)
        occlusion.append(occlusion_row)
    cells = {"tile_ids": grid, "passage_mask": passages, "occlusion_priority": occlusion}
    return cells, layers, anomalies


def object_fields(attributes, fields, encoding, prefix=""):
    values = {}
    for key in fields:
        value = attributes[f"@{prefix}{key}"]
        values[key] = as_text(value, encoding) if isinstance(value, (bytes, RubyString)) else value
    return values


def grants_loot(commands):
    for command in commands:
        fields = command.attributes
        code = fields.get("@code")
        if code not in (125, 126, 127, 128):
            continue
        parameters = fields.get("@parameters", ())
        offset = int(code != 125)
        if len(parameters) < offset + 3:
            continue
        operation, operand_type, operand = parameters[offset:offset + 3]
        if operation == 0 and operand_type in (0, 1) and isinstance(operand, int) and operand > 0:
            return True
    return False


CARD_UNLOCK = re.compile(
    r"\$(?:cg|cards?)\w*(?:\s*\[[^\]\n]+\])*\s*(?:<<|\+=|=(?!=|~|>))(?!\s*(?:false|nil|0)\b)"
    r"|\b(?:unlock|gain|add|collect)_(?:cg|card)\s*\("
    r"|\bFile\.open\s*\(\s*[\"'](?:save/)?cg/[^\n\"']+[\"']\s*,\s*[\"'](?:w|a)b?[\"']",
    re.IGNORECASE,
)
LOOT_OBJECT = re.compile(r"宝箱|寶箱|宝櫃|寶櫃|chest", re.IGNORECASE)
SEARCHABLE = re.compile(r"木桶|水桶|罐子?|书架|書架|书柜|書櫃|抽屉|抽屜|隐[藏秘](?:格|拾取|物品)|"
                        r"隱[藏秘](?:格|拾取|物品)|barrel|jar|bookshelf|bookcase|drawer|hidden[ _-]?(?:item|pickup)", re.I)
SEARCH_SCRIPT = re.compile(r"\b(?:search|loot|collect|gain_item|open_chest|pickup)(?:_\w+)?[(!\s]", re.I)
EMPTY_DESCRIPTION = re.compile(r"空[的了箱桶罐]|已[被经經]?(?:取走|领[取过]|搜[过過])|"
                               r"nothing (?:left|inside)|already (?:empty|collected)|\bis empty\b", re.I)
DEVICE = re.compile(r"机关|機關|拉杆|拉桿|扳手|开关|開關|密码锁|密碼鎖|lever|switch|keypad", re.IGNORECASE)
SIGN = re.compile(r"碑文|石碑|墓碑|告示|布告|路牌|标牌|標牌|指示牌|留言板|signpost|noticeboard|inscription", re.IGNORECASE)


def command_text(commands, codes, encoding):
    return "\n".join(
        as_text(c.attributes["@parameters"][0], encoding)
        for c in commands if c.attributes["@code"] in codes and c.attributes.get("@parameters")
    )


def common_calls(commands):
    return {c.attributes["@parameters"][0] for c in commands
            if c.attributes["@code"] == 117 and c.attributes.get("@parameters")}


def reward_common_events(records, encoding):
    # A common event can call another common event (including itself).
    calls = {}
    rewards = set()
    for record in filter(None, records):
        fields = record.attributes
        key, commands = fields["@id"], fields["@list"]
        calls[key] = common_calls(commands)
        if (grants_loot(commands) or CARD_UNLOCK.search(command_text(commands, {355, 655}, encoding))
                or LOOT_OBJECT.fullmatch(as_text(fields["@name"], encoding))):
            rewards.add(key)
    while new := {key for key, callees in calls.items() if key not in rewards and callees & rewards}:
        rewards.update(new)
    return rewards


def interaction_kind(fields, name, graphic, encoding, rewards):
    commands = fields.get("@list", ())
    # Autorun and parallel pages are scenery or cutscenes, never player interactions.
    if fields["@trigger"] not in (0, 1, 2):
        return None
    codes = {c.attributes["@code"] for c in commands} - {0, 108, 408}
    if not codes:
        return None
    if codes & {314, 352}:
        return "recovery"
    script = command_text(commands, {355, 655}, encoding)
    if grants_loot(commands) or common_calls(commands) & rewards or CARD_UNLOCK.search(script):
        return "loot"
    label = name + " " + graphic["character_name"]
    dialogue = command_text(commands, {101, 401}, encoding)
    if dialogue and (SIGN.search(label) or (not graphic["character_name"] and SIGN.search(dialogue))):
        return "mechanism"
    control_changes = codes & {121, 122, 123}
    if 103 in codes or (DEVICE.search(label) and (control_changes or 102 in codes)):
        return "mechanism"
    if 201 in codes:
        return None
    if LOOT_OBJECT.search(label) or SEARCHABLE.search(label):
        if EMPTY_DESCRIPTION.search(dialogue):
            return None
        if control_changes or SEARCH_SCRIPT.search(script) or (LOOT_OBJECT.search(label) and codes & {207, 209}):
            return "loot"
        return None
    if control_changes and not dialogue:
        return "mechanism"
    if control_changes and codes & {102, 207, 209} and not graphic["character_name"]:
        return "mechanism"
    return None


def describe_events(events, encoding, rewards=frozenset()):
    reports = []
    for event in sorted(events.values(), key=lambda event: event.attributes["@id"]):
        attributes = event.attributes
        pages = []
        default_page = None
        name = as_text(attributes["@name"], encoding)
        for index, page in enumerate(attributes["@pages"], start=1):
            fields = page.attributes
            condition = fields["@condition"].attributes
            conditions = object_fields(condition, (key[1:] for key in sorted(condition)), encoding)
            if not any(conditions.get(key) for key in CONDITION_FLAGS):
                default_page = index
            graphic = object_fields(fields["@graphic"].attributes, (
                "tile_id", "character_name", "character_hue", "direction", "pattern", "opacity",
                "blend_type",
            ), encoding)
            hint = interaction_kind(fields, name, graphic, encoding, rewards)
            pages.append({
                "page_index": index,
                "conditions": conditions,
                **graphic,
                "interact_hint": hint,
                "loot_hint": hint == "loot",
                **object_fields(fields, ("move_type", "through", "always_on_top", "trigger"), encoding),
            })
        reports.append({
            **object_fields(attributes, ("id", "name", "x", "y"), encoding),
            "page_count": len(pages),
            "default_page_index": default_page,
            "pages": pages,
        })
    return reports


def default_event_page(event):
    index = event["default_page_index"]
    return event["pages"][index - 1] if index is not None else None


def describe_audio(fields, encoding):
    return {
        **object_fields(fields, ("autoplay_bgm", "autoplay_bgs"), encoding),
        **{
            key: object_fields(fields["@" + key].attributes, ("name", "volume", "pitch"), encoding)
            for key in ("bgm", "bgs")
        },
    }


def render_frame(size, placements, phase=0):
    image = Image.new("RGBA", size)
    for placement in placements:
        pixels = placement.graphic.pixels(phase)
        image.alpha_composite(pixels, (placement.x * TILE_SIZE, placement.y * TILE_SIZE))
    return image


def replace_exports(replacements, stage):
    previous = stage / "previous"
    previous.mkdir()
    with ExitStack() as rollback:
        for source, target in replacements:
            if target.is_file() or target.is_symlink():
                backup = target.replace(previous / target.name)
                rollback.callback(backup.replace, target)
            elif target.exists():
                raise IsADirectoryError(target)
            else:
                rollback.callback(target.unlink, missing_ok=True)
            if source is not None:
                source.replace(target)
        rollback.pop_all()


@contextmanager
def map_publication(destination):
    lock = destination.with_name(f".{destination.name}.lock")
    lock.mkdir()
    try:
        destination.mkdir(exist_ok=True)
        yield
    finally:
        lock.rmdir()


def publish_map(stage, destination, frame_count):
    # Keep the previous export recoverable while publishing, and only touch
    # files owned by the exporter. A concurrent export can still finish staging.
    with map_publication(destination):
        replacements = [(image, destination / image.name) for image in stage.glob("*.png")]
        for path in destination.glob("composite_f*.png"):
            match = re.fullmatch(r"composite_f(\d+)\.png", path.name)
            if match and int(match[1]) >= frame_count and (path.is_file() or path.is_symlink()):
                replacements.append((None, path))
        replacements.append((stage / "map.json", destination / "map.json"))
        replace_exports(replacements, stage)


def write_map(destination, metadata, layers, ordered, frame_count):
    size = metadata["width"] * TILE_SIZE, metadata["height"] * TILE_SIZE
    ground = [placement for placement in ordered if placement.graphic.metadata["priority"] == 0]
    overlay = [placement for placement in ordered if placement.graphic.metadata["priority"] > 0]
    with TemporaryDirectory(prefix=f".{destination.name}-", dir=destination.parent) as temporary:
        stage = Path(temporary)
        for number, layer in enumerate(layers):
            render_frame(size, layer).save(stage / f"layer_{number}.png")
        render_frame(size, ground).save(stage / "ground_f0.png")
        render_frame(size, overlay).save(stage / "overlay_f0.png")
        for phase in range(frame_count):
            render_frame(size, ordered, phase).save(stage / f"composite_f{phase}.png")
        (stage / "map.json").write_text(
            json.dumps(metadata, ensure_ascii=False, indent=2) + "\n", encoding="utf-8",
        )

        publish_map(stage, destination, frame_count)


def write_map_metadata(destination, metadata):
    with TemporaryDirectory(prefix=f".{destination.name}-", dir=destination.parent) as temporary:
        staged = Path(temporary) / "map.json"
        staged.write_text(json.dumps(metadata, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
        with map_publication(destination):
            staged.replace(destination / staged.name)


MAP_TILESET_MEMBER = re.compile(rb":\x10@tileset_idi")


def map_tileset_id(path):
    # RMXP writes this field as a named Marshal symbol followed by a fixnum.
    # Fall back to full decoding for alternate layouts and ambiguous matches.
    payload = path.read_bytes()
    matches = list(MAP_TILESET_MEMBER.finditer(payload))
    if len(matches) == 1 and matches[0].end() < len(payload):
        offset = matches[0].end()
        tag = payload[offset]
        if 5 < tag < 128:
            return tag - 5
        if 1 <= tag <= 4 and offset + tag < len(payload):
            return int.from_bytes(payload[offset + 1:offset + 1 + tag], "little")
    return read_data(path).attributes["@tileset_id"]


class GameData:
    def __init__(self, game, encoding):
        self.path = game.resolve()
        self.encoding = encoding
        data = self.path / "Data"
        self.map_infos = read_data(data / "MapInfos.rxdata")
        self.tilesets = read_data(data / "Tilesets.rxdata")
        common_path = data / "CommonEvents.rxdata"
        self.reward_events = reward_common_events(read_data(common_path), encoding) if common_path.is_file() else set()
        self.tileset_images = image_index(self.path, Path("Graphics/Tilesets"))
        self.autotile_images = image_index(self.path, Path("Graphics/Autotiles"))
        try:
            self.system = read_data(data / "System.rxdata").attributes
        except FileNotFoundError:
            self.system = {}
            self.player_start = None
        else:
            self.player_start = {
                "map_id": self.system["@start_map_id"],
                "x": self.system["@start_x"],
                "y": self.system["@start_y"],
            }

    def export_maps_index(self, out, classic_maps=()):
        try:
            from pypinyin import Style, lazy_pinyin
        except ImportError:
            lazy_pinyin = None  # Catalog callers can use the base exporter dependencies.
        out = checked_output(out, self.path)
        out.mkdir(parents=True, exist_ok=True)
        classic_maps = set(classic_maps)
        maps = []
        for map_id, info in sorted(self.map_infos.items()):
            fields = info.attributes
            name = as_text(fields["@name"], self.encoding)
            tileset_id = map_tileset_id(self.path / "Data" / f"Map{map_id:03d}.rxdata")
            tileset = self.tilesets[tileset_id].attributes
            entry = {
                "map_id": map_id,
                "name": name,
                "parent_id": fields.get("@parent_id", 0),
                "order": fields.get("@order", 0),
                "tileset_id": tileset_id,
                "tileset_name": as_text(tileset["@name"], self.encoding),
                "classic_only": map_id in classic_maps,
            }
            if lazy_pinyin is not None:
                entry["initials"] = "".join(lazy_pinyin(name, style=Style.FIRST_LETTER)).lower()
            maps.append(entry)
        with TemporaryDirectory(prefix=".maps-index-", dir=out) as temporary:
            staged = Path(temporary) / "maps_index.json"
            staged.write_text(json.dumps({"maps": maps}, ensure_ascii=False) + "\n", encoding="utf-8")
            staged.replace(out / staged.name)
        return maps

    def read_map(self, map_id):
        if map_id not in self.map_infos:
            raise ValueError(f"Map {map_id} is absent from MapInfos.rxdata")
        fields = read_data(self.path / "Data" / f"Map{map_id:03d}.rxdata").attributes
        (width, height, depth), flat = table_data(fields["@data"])
        if (width, height, depth) != (fields["@width"], fields["@height"], 3):
            raise ValueError(f"Map {map_id} dimensions disagree with its three-layer tile grid")
        layer_size = width * height
        grid = [
            [flat[start:start + width] for start in range(z * layer_size, (z + 1) * layer_size, width)]
            for z in range(depth)
        ]
        return fields, grid

    @lru_cache(maxsize=12)
    def texture(self, kind, name):
        index = self.tileset_images if kind == "tileset" else self.autotile_images
        return read_texture(self.path, index, name, kind)

    def tileset_graphics(self, tileset_id, tile_ids):
        if not 0 < tileset_id < len(self.tilesets) or self.tilesets[tileset_id] is None:
            raise ValueError(f"Missing tileset {tileset_id}")
        tileset = self.tilesets[tileset_id].attributes
        texture = self.texture("tileset", as_text(tileset["@tileset_name"], self.encoding))
        slots = sorted({tile_id // AUTOTILE_SHAPES for tile_id in tile_ids
                        if AUTOTILE_SHAPES <= tile_id < TILESET_START})
        names = tileset["@autotile_names"]
        autotiles = {
            slot: self.texture("autotile", as_text(names[slot - 1] or "", self.encoding) if slot <= len(names) else "")
            for slot in slots
        }
        tables = read_rule_tables(tileset)
        rules = {tile_id: sample_rules(tables, tile_id) for tile_id in tile_ids}
        tiles = {
            tile_id: describe_tile(tile_id, rules[tile_id][0], texture, autotiles)
            for tile_id in tile_ids if tile_id >= AUTOTILE_SHAPES
        }
        return tileset, texture, rules, tiles

    def export_player(self, out):
        party = self.system.get("@party_members", [])
        actors_path = self.path / "Data" / "Actors.rxdata"
        if not party or not actors_path.is_file():
            return
        actors = read_data(actors_path)
        actor_id = party[0]
        if not 0 < actor_id < len(actors) or actors[actor_id] is None:
            raise ValueError(f"The starting party references missing actor {actor_id}")
        actor = actors[actor_id].attributes
        name = as_text(actor["@character_name"], self.encoding)
        images = image_index(self.path, Path("Graphics/Characters"))
        path = images.get(name.replace("\\", "/").casefold())
        document = {
            "actor_id": actor_id,
            "character_name": name,
            "character_hue": actor["@character_hue"],
            "image_path": path.as_posix() if path is not None else None,
        }
        destination = checked_output(out / "player.json", self.path)
        with TemporaryDirectory(prefix=".player-", dir=destination.parent) as temporary:
            staged = Path(temporary) / destination.name
            staged.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            staged.replace(destination)

    def export_map(self, map_id, out, all_frames=False, *, metadata_only=False):
        destination = checked_output(out / f"map_{map_id:03d}", self.path)
        fields, grid = self.read_map(map_id)
        width, height = fields["@width"], fields["@height"]
        tileset_id = fields["@tileset_id"]
        tile_ids = sorted({tile_id for layer in grid for row in layer for tile_id in row})
        tileset, texture, rules, tiles = self.tileset_graphics(tileset_id, tile_ids)
        cells, layers, anomalies = analyse_cells(width, height, grid, rules, tiles, not metadata_only)
        animation_frames = lcm(*(tile.metadata["animation_frames"] for tile in tiles.values()
                                 if tile.metadata["drawable"]))
        frame_count = 0 if metadata_only else (animation_frames if all_frames else 1)

        panorama = object_fields(tileset, ("name", "hue"), self.encoding, prefix="panorama_")
        metadata = {
            "map_id": map_id,
            "panorama_name": panorama["name"],
            "panorama_hue": panorama["hue"],
            "name": as_text(self.map_infos[map_id].attributes["@name"], self.encoding),
            "width": width,
            "height": height,
            "tile_size": TILE_SIZE,
            "animation_frames": animation_frames,
            "exported_animation_frames": frame_count,
            "player_start": self.player_start,
            "tileset": {
                "id": tileset_id,
                "name": as_text(tileset["@name"], self.encoding),
                **texture.metadata(),
                "panorama": panorama,
                "fog": object_fields(tileset, (
                    "name", "hue", "opacity", "blend_type", "zoom", "sx", "sy",
                ), self.encoding, prefix="fog_"),
                "battleback_name": as_text(tileset["@battleback_name"], self.encoding),
            },
            "audio": describe_audio(fields, self.encoding),
            "used_tiles": [tile.metadata for tile in tiles.values()],
            "cells": cells,
            "events": describe_events(fields["@events"], self.encoding, self.reward_events),
            "anomalies": anomalies,
        }
        if metadata_only:
            write_map_metadata(destination, metadata)
        else:
            ordered = sorted(
                (placement for layer in layers for placement in layer if placement.graphic.metadata["drawable"]),
                key=Placement.draw_order,
            )
            write_map(destination, metadata, layers, ordered, frame_count)
        return destination, metadata


def checked_output(path, game):
    path = path.resolve()
    if not path.is_relative_to(OUT_ROOT) or path.is_relative_to(game):
        raise ValueError(f"Output must be inside {OUT_ROOT} and outside the game folder")
    return path


def default_export(game: Path) -> Path:
    """out/<game_id> for a registered game folder, else out/xp-<folder name>; never another game's folder."""
    game = game.resolve()
    for profile in game_profiles.PROFILES.values():
        if profile.game_dir.resolve() == game:
            return OUT_ROOT / profile.game_id
    return OUT_ROOT / f"xp-{game.name}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path, help="Game folder containing Data/*.rxdata")
    parser.add_argument("map_ids", nargs="+", type=int, metavar="MAP_ID")
    parser.add_argument("--out", type=Path, help="Output directory under out/ (default: out/<game_id>)")
    parser.add_argument("--encoding", default="utf-8", help="Encoding of untagged Ruby strings")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--all-frames", action="store_true", help="Export every composite animation phase")
    mode.add_argument("--metadata-only", action="store_true", help="Export just the grid, rules and events for Jionghun Relief")
    args = parser.parse_args()
    try:
        game = args.game.resolve()
        out = checked_output(args.out or default_export(game), game)
        data = GameData(game, args.encoding)
        out.mkdir(parents=True, exist_ok=True)
        sys.stdout.reconfigure(encoding="utf-8")
        pack = OUT_ROOT.parent / "packs" / out.name / "pack.json"
        classic_maps = json.loads(pack.read_text(encoding="utf-8")).get("classic_only_maps", []) if pack.is_file() else []
        data.export_maps_index(out, classic_maps)
        for map_id in args.map_ids:
            destination, metadata = data.export_map(map_id, out, args.all_frames, metadata_only=args.metadata_only)
            print(f"{destination}  {metadata['exported_animation_frames']} frame(s), "
                  f"{len(metadata['anomalies'])} anomaly record(s)")
        data.export_player(out)
    except (OSError, ValueError, LookupError, EOFError, struct.error) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
