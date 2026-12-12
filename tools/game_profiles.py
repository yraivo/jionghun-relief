"""Where each game's read-only inputs live on this machine, keyed by pack game_id.

Every tool takes ``--game <id>`` (default ``jionghun``) and an optional ``--game-dir``
override. Derived locations follow one convention:

- rules: ``packs/<id>/``
- exports, renders and caches: ``out/<id>/`` in the current worktree
- generated PBR maps: ``out/<id>/pbr/`` in this checkout
"""

import argparse
from dataclasses import dataclass, replace
import os
from pathlib import Path

WORKSPACE = Path(__file__).resolve().parents[1]
GAME_ROOT = WORKSPACE / "input"
SHARED_OUT = WORKSPACE / "out"
DEFAULT_GAME = "jionghun"


@dataclass(frozen=True)
class GameProfile:
    game_id: str
    game_dir: Path
    # Other source directories that runs must prove unchanged (original installs, sibling copies).
    read_only: tuple[Path, ...] = ()
    # mkxp-z build to stage (mkxp-z.exe, Ruby DLL, stdlib, scripts, mkxp.json). Defaults to <game_dir>/Runtime.
    runtime_dir: Path | None = None
    encoding: str = "utf-8"
    # Override only the private runtime's Game.ini. The source INI remains untouched.
    scripts_path: str | None = None

    @property
    def pack_dir(self) -> Path:
        return WORKSPACE / "packs" / self.game_id

    @property
    def export_dir(self) -> Path:
        return WORKSPACE / "out" / self.game_id

    @property
    def runtime(self) -> Path:
        return self.runtime_dir or self.game_dir / "Runtime"

    def shared(self, kind: str) -> Path:
        return SHARED_OUT / self.game_id / kind

    def local(self, kind: str) -> Path:
        return self.export_dir / kind

    @property
    def sources(self) -> tuple[Path, ...]:
        return (self.game_dir, *self.read_only)


def default_source():
    directory = os.environ.get("JIONGHUN_DIR")
    config = WORKSPACE / "local" / "game_dir.txt"
    if not directory and config.is_file():
        directory = config.read_text(encoding="utf-8-sig").strip()
    return Path(directory).expanduser().resolve() if directory else GAME_ROOT / "jionghun"


PROFILES = {"jionghun": GameProfile("jionghun", default_source())}


def add_game_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--game", choices=sorted(PROFILES), default=DEFAULT_GAME,
                        help="Game profile: selects packs/<id>, out/<id> and the source directory")
    parser.add_argument("--game-dir", type=Path, help="Override the profile's source directory")


def resolve(args: argparse.Namespace) -> GameProfile:
    profile = PROFILES[args.game]
    if args.game_dir is not None:
        profile = replace(profile, game_dir=args.game_dir.resolve())
    # Older local capture setups put their unmodified script archive here.
    if (profile.game_dir / "Data" / "Scripts.rxdata.original").is_file():
        profile = replace(profile, scripts_path="Data/Scripts.rxdata.original")
    return profile


def all_sources() -> list[Path]:
    """Every registered source directory, for read-only snapshots."""
    return list(dict.fromkeys(path for profile in PROFILES.values() for path in profile.sources))
