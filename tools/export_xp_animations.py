# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow==12.2.0", "rubymarshal==1.2.10"]
# ///
"""Export RGSS1 animation metadata without copying any source asset."""

import argparse
import json
import struct
from pathlib import Path

if __package__:
    from .export_xp_map import checked_output
    from .inspect_xp_map import as_text, read_data, table_data
else:
    from export_xp_map import checked_output
    from inspect_xp_map import as_text, read_data, table_data


def export_animations(game, folder):
    destination = checked_output(folder, game) / "animations.json"
    source = game / "Data" / "Animations.rxdata"
    if destination.is_file() and destination.stat().st_mtime_ns >= max(
        source.stat().st_mtime_ns, Path(__file__).stat().st_mtime_ns,
    ):
        return destination
    result = {}
    for entry in read_data(source):
        if entry is None:
            continue
        data = entry.attributes
        frames = []
        for frame in data["@frames"][:data["@frame_max"]]:
            cells = frame.attributes
            (width, columns, depth), values = table_data(cells["@cell_data"], allow_empty=True)
            if width and (columns, depth) != (8, 1):
                raise ValueError(f"Invalid cell table in animation {data['@id']}")
            # Keep the cell slot because RGSS draws slots in order.
            frames.append([
                [slot, *(values[slot + width * axis] for axis in range(8))]
                for slot in range(min(cells["@cell_max"], width)) if values[slot] >= 0
            ])
        timings = []
        for timing in data["@timings"]:
            event = timing.attributes
            timings.append([
                event["@frame"], event["@condition"], event["@flash_scope"],
                event["@flash_duration"], list(struct.unpack("<4d", event["@flash_color"]._dump())),
            ])
        result[str(data["@id"])] = {
            "sheet": as_text(data["@animation_name"], "utf-8"), "hue": data["@animation_hue"],
            "position": data["@position"], "frames": frames, "timings": timings,
        }
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(".tmp")
    if destination.is_symlink() or temporary.is_symlink() or (
        temporary.exists() and temporary.stat().st_nlink != 1
    ):
        raise ValueError(f"Redirected animation output: {destination}")
    temporary.write_text(json.dumps(result, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    temporary.replace(destination)
    return destination


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    print(export_animations(args.game.resolve(), args.output.resolve()))
