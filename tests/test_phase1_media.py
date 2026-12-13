"""Optional CPU checks using a synthetic color pattern and tone."""

import hashlib
import os
import runpy
import subprocess
import tempfile
import unittest
from pathlib import Path


MEDIA = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts" / "prepare-phase1-media.py"))


@unittest.skipUnless(os.environ.get("RESPEAK_TEST_FFMPEG_BIN"), "Set RESPEAK_TEST_FFMPEG_BIN to test media.")
class PhaseOneMediaTests(unittest.TestCase):
    def setUp(self):
        binary_dir = Path(os.environ["RESPEAK_TEST_FFMPEG_BIN"]).resolve()
        self.ffmpeg = str(binary_dir / "ffmpeg.exe")
        self.ffprobe = str(binary_dir / "ffprobe.exe")
        workspace = self.enterContext(tempfile.TemporaryDirectory())
        self.directory = Path(workspace)

    def encode(self, *args):
        subprocess.run([self.ffmpeg, "-nostdin", "-v", "error", *args],
                       check=True, capture_output=True, timeout=20)

    def test_prepares_rotated_recording_without_changing_source(self):
        fixture = self.directory / "synthetic.mp4"
        source = self.directory / "synthetic-rotated.mp4"
        destination = self.directory / "prepared"
        self.encode("-f", "lavfi", "-i", "testsrc2=s=160x90:r=30:d=5",
                    "-f", "lavfi", "-i", "sine=d=5", "-c:v", "libx264", "-c:a", "aac", str(fixture))
        self.encode("-display_rotation:v:0", "90", "-i", str(fixture), "-map", "0", "-c", "copy", str(source))
        original = hashlib.sha256(source.read_bytes()).digest()

        report = MEDIA["prepare"](source, destination, self.ffmpeg, self.ffprobe)

        self.assertEqual(report["source_display_rotation_degrees"], 90)
        self.assertEqual(report["source_display_aspect_ratio"], "9/16")
        self.assertEqual((report["normalized_width"], report["normalized_height"]), (90, 160))
        self.assertEqual(report["normalized_fps"], 25)
        self.assertEqual(report["normalized_seconds"], 5)
        self.assertEqual(hashlib.sha256(source.read_bytes()).digest(), original)
        self.assertEqual(sorted(path.name for path in destination.iterdir()), ["reference.wav", "source-25fps.mp4"])
        with self.assertRaisesRegex(MEDIA["MediaError"], "already exists"):
            MEDIA["prepare"](source, destination, self.ffmpeg, self.ffprobe)

    def test_rejects_missing_audio_without_writing_outputs(self):
        source = self.directory / "synthetic-no-audio.mp4"
        destination = self.directory / "prepared"
        self.encode("-f", "lavfi", "-i", "testsrc2=s=160x90:r=30:d=5", "-c:v", "libx264", str(source))

        with self.assertRaisesRegex(MEDIA["MediaError"], "no a:0 stream"):
            MEDIA["prepare"](source, destination, self.ffmpeg, self.ffprobe)
        self.assertFalse(destination.exists())
