"""Run with python -m unittest discover -s tests -p test_player_audio.py."""
import hashlib
import io
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import wave

from tools import player


def write_wav(path):
    with wave.open(str(path), "wb") as stream:
        stream.setparams((1, 2, 8000, 0, "NONE", ""))
        stream.writeframes(b"\x01\x00" * 20)


class AudioCacheTest(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.app = root / "app"
        self.cache = self.app / "cache"
        self.source = root / "原版"
        (self.app / "Fonts").mkdir(parents=True)
        (self.source / "Audio/BGM").mkdir(parents=True)
        (self.source / "Audio/SE").mkdir()
        (self.source / "Audio/BGM/song.wma").write_bytes(b"song")
        (self.source / "Audio/SE/effect.wma").write_bytes(b"effect")
        (self.source / "Audio/BGM/music.mid").write_bytes(b"midi")
        (self.source / "Game.rgssad").write_bytes(b"archive")
        self.song = self.cache / "Audio/BGM/song.wav"
        self.effect = self.cache / "Audio/SE/effect.wav"
        self.pending = self.cache / ".wma"
        self.log = self.enterContext(redirect_stdout(io.StringIO()))
        self.enterContext(patch.multiple(player, APP=self.app, CACHE=self.cache,
                                       ARCHIVE=hashlib.sha256(b"archive").hexdigest(),
                                       SCRIPTS=hashlib.sha256(b"script").hexdigest()))
        self.extract = self.enterContext(patch.object(player, "extract", side_effect=self.unpack))
        self.enterContext(patch.object(subprocess, "CREATE_NO_WINDOW", 0, create=True))
        self.convert = self.enterContext(patch.object(subprocess, "run"))

    @staticmethod
    def unpack(archive, game):
        (game / "Graphics").mkdir()
        (game / "Data").mkdir()
        (game / "Data/MapInfos.rxdata").touch()
        (game / "Data/Scripts.rxdata").write_bytes(b"script")

    def test_retry_only_failed_input_even_after_original_moves(self):
        def partial(args, **kwargs):
            if args[1].read_bytes() == b"song":
                args[2].write_bytes(b"partial output")
                raise subprocess.CalledProcessError(1, args)
            write_wav(args[2])

        self.convert.side_effect = partial
        player.prepare(self.source)
        self.assertFalse(self.song.exists())
        self.assertTrue(self.effect.is_file())
        self.assertEqual((self.pending / "BGM/song.wma").read_bytes(), b"song")
        self.assertFalse((self.pending / "SE/effect.wma").exists())
        self.source.rename(self.source.with_name("moved"))
        self.convert.side_effect = subprocess.TimeoutExpired("audio", 120)
        player.prepare(self.app)
        self.assertEqual(self.log.getvalue().count("提示 "), 1)
        self.convert.reset_mock()
        self.convert.side_effect = lambda args, **kw: write_wav(args[2])
        player.prepare(self.app)
        player.prepare(self.app)
        self.convert.assert_called_once()
        self.assertEqual(self.convert.call_args.args[0][1].name, "song.wma")
        player.check_wav(self.song)
        self.assertFalse(list(self.pending.rglob("*.wma")))
        self.extract.assert_called_once()

    def test_invalid_output_is_not_published(self):
        self.convert.side_effect = lambda args, **kw: args[2].write_bytes(b"RIFF")
        player.prepare(self.source)
        self.assertFalse(self.song.exists())
        self.assertFalse(self.effect.exists())
        self.assertEqual(len(list(self.pending.rglob("*.wma"))), 2)

    def test_legacy_cache_repairs_only_missing_audio(self):
        self.convert.side_effect = lambda args, **kw: write_wav(args[2])
        player.prepare(self.source)
        self.pending.rename(self.app / "unused")
        self.effect.unlink()
        (self.source / "Audio/BGM/music.mid").write_bytes(b"changed")
        self.convert.reset_mock()
        player.prepare(self.app)  # Cancelled file picker, continue without audio.
        self.convert.assert_not_called()
        player.prepare(self.source)
        self.convert.assert_called_once()
        self.assertEqual(self.convert.call_args.args[0][1].name, "effect.wma")
        self.assertEqual((self.cache / "Audio/BGM/music.mid").read_bytes(), b"midi")
        player.check_wav(self.effect)
        self.extract.assert_called_once()
