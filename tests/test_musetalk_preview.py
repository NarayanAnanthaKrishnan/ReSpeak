"""CPU coverage for the preview boundary using synthetic color and audio."""

import hashlib
import os
import runpy
import subprocess
import tempfile
import unittest
import wave
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import urlsplit
from unittest.mock import patch


ENVIRONMENT = Path(__file__).resolve().parents[1] / "environments/musetalk"
PREVIEW = runpy.run_path(str(ENVIRONMENT / "preview.py"))
TRACKING = runpy.run_path(str(ENVIRONMENT / "tracked_inference.py"))


class MuseTalkLockTests(unittest.TestCase):
    def test_asset_manifest_contains_pinned_sources_and_checkpoints(self):
        targets = set()
        for line in (ENVIRONMENT / "assets.lock").read_text(encoding="ascii").splitlines():
            if not line or line.startswith("#"):
                continue
            sha256, size, destination, url = line.split()
            self.assertRegex(sha256, r"^[0-9a-f]{64}$")
            self.assertGreater(int(size), 0)
            self.assertNotIn(destination, targets)
            self.assertEqual(urlsplit(url).scheme, "https")
            targets.add(destination)
        self.assertTrue({
            "src/scripts/inference.py",
            "src/musetalk/utils/face_detection/detection/sfd/s3fd.pth",
            "models/musetalkV15/unet.pth",
            "models/musetalkV15/musetalk.json",
            "models/sd-vae/diffusion_pytorch_model.safetensors",
            "models/whisper/model.safetensors",
            "models/whisper/preprocessor_config.json",
            "models/dwpose/dw-ll_ucoco_384.pth",
            "models/face-parse-bisent/79999_iter.pth",
            "models/face-parse-bisent/resnet18-5c106cde.pth",
        }.issubset(targets))

    def test_tracking_preserves_frame_correspondence(self):
        frames = [SimpleNamespace(shape=(720, 1280, 3))] * 3
        normal = (100, 100, 250, 240)
        spike = (125, 125, 280, 270)
        smooth = TRACKING["stabilize_boxes"]
        self.assertEqual(smooth([normal, spike, normal], frames), [normal] * 3)
        with self.assertRaisesRegex(ValueError, "missing or invalid"):
            smooth([normal, (0, 0, 0, 0), normal], frames)
        with self.assertRaisesRegex(ValueError, "one detection"):
            smooth([normal], frames)


@unittest.skipUnless(os.environ.get("RESPEAK_TEST_FFMPEG_BIN"), "Set RESPEAK_TEST_FFMPEG_BIN to test media.")
class MuseTalkPreviewTests(unittest.TestCase):
    def setUp(self):
        self.binary_dir = Path(os.environ["RESPEAK_TEST_FFMPEG_BIN"]).resolve()
        self.enterContext(patch.dict(os.environ, PATH=str(self.binary_dir) + os.pathsep + os.environ["PATH"]))
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def encode(self, *args):
        subprocess.run(
            [str(self.binary_dir / "ffmpeg.exe"), "-nostdin", "-v", "error", *map(str, args)],
            check=True, capture_output=True, timeout=60,
        )

    def test_trim_label_mux_and_decode(self):
        root = self.root
        source, audio, trim, preview = (root / name for name in (
            "synthetic.mp4", "synthetic.wav", "synthetic-trim.mp4", "synthetic-preview.mp4",
        ))

        self.encode("-f", "lavfi", "-i", "color=white:s=1280x720:r=25:d=5",
               "-vf", "drawtext=font=DejaVu Sans:text=SYNTHETIC:x=900:y=620",
               "-c:v", "libx264", "-pix_fmt", "yuv420p", source)
        self.encode("-f", "lavfi", "-i", "sine=r=24000:d=3.76", "-af", "volume=-22dB", "-c:a", "pcm_s16le", audio)
        self.assertLess(PREVIEW["audio_levels"](audio, "wav")[0], -40)

        with self.assertRaisesRegex(ValueError, "one output frame"):
            PREVIEW["publish"](source, audio, preview)
        self.assertFalse(preview.exists())
        PREVIEW["trim"](source, audio, trim)
        report = PREVIEW["publish"](trim, audio, preview)
        self.assertEqual(report["video_frames"], 94)
        self.assertEqual(report["video_seconds"], 3.76)
        self.assertAlmostEqual(report["audio_seconds"], 3.76, places=2)
        self.assertGreater(report["audio_rms_dbfs"], -25)
        self.assertLess(report["audio_peak_dbfs"], -1)
        self.assertEqual(PREVIEW["verify"](preview), report)
        for time in ("0", "3.6"):
            region = PREVIEW["media_tool"](
                "ffmpeg", "-v", "error", "-ss", time, "-i", preview,
                "-vf", "crop=24:8:20:18,format=gray", "-frames:v", "1", "-f", "rawvideo", "-",
            )
            self.assertLess(sum(region) / len(region), 100)

        long_audio = root / "synthetic-long.wav"
        self.encode("-f", "lavfi", "-i", "sine=r=24000:d=9.68", long_audio)
        with self.assertRaisesRegex(ValueError, "longer than"):
            PREVIEW["check_inputs"](source, long_audio)
        silent_audio = root / "synthetic-silence.wav"
        self.encode("-f", "lavfi", "-i", "anullsrc=r=24000:cl=mono:d=3.76", "-c:a", "pcm_s16le", silent_audio)
        with self.assertRaisesRegex(ValueError, "silent"):
            PREVIEW["check_inputs"](source, silent_audio)

    def test_prepare_new_pairs_without_losing_audio_or_aspect_ratio(self):
        root = self.root
        source, rotated, dialogue = (root / name for name in (
            "synthetic landscape.mp4", "synthetic portrait.mov", "synthetic dialogue.m4a",
        ))
        self.encode("-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=5.4",
                    "-vf", "drawtext=font=DejaVu Sans:text=SYNTHETIC:x=10:y=10",
                    "-c:v", "libx264", source)
        self.encode("-display_rotation:v:0", "90", "-i", source, "-c", "copy", rotated)
        self.encode("-f", "lavfi", "-i", "sine=r=48000:d=2.5135", "-af", "volume=-22dB",
                    "-c:a", "aac", dialogue)
        originals = {path: hashlib.sha256(path.read_bytes()).digest() for path in (rotated, dialogue)}
        job = root / "prepared"
        job.mkdir()
        report = PREVIEW["prepare_job"](rotated, dialogue, job)
        self.assertEqual((report["width"], report["height"], report["fps"]), (180, 320, 25))
        self.assertGreater(report["audio_rms_dbfs"], -25)
        self.assertEqual({path: hashlib.sha256(path.read_bytes()).digest() for path in originals}, originals)
        self.assertEqual({path.name for path in job.iterdir()}, {"source-25fps.mp4", "dialogue.wav", "job.json"})
        PREVIEW["check_job"](job)

        video, audio = job / "source-25fps.mp4", job / "dialogue.wav"
        conditioning, trim, preview = (root / name for name in ("conditioning.wav", "trim.mp4", "preview.mp4"))
        PREVIEW["conditioning_audio"](audio, conditioning, normalize=True)
        with wave.open(str(conditioning), "rb") as wav:
            self.assertGreater(wav.getnframes(), report["audio_samples"])
            self.assertLessEqual(wav.getnframes() - report["audio_samples"], 961)
        PREVIEW["trim"](video, audio, trim)
        metrics = PREVIEW["publish"](trim, audio, preview)
        self.assertEqual(metrics["video_frames"], report["preview_frames"])
        self.assertGreaterEqual(metrics["audio_seconds"], report["audio_seconds"])
        self.assertLess(metrics["audio_seconds"] - report["audio_seconds"], 0.001)
        self.assertGreaterEqual(metrics["video_seconds"], metrics["audio_seconds"])
        self.assertLess(metrics["video_seconds"] - metrics["audio_seconds"], 0.04)
        self.assertEqual(PREVIEW["verify"](preview, audio), metrics)

        odd_wav = root / "synthetic-fractional.wav"
        odd_preview = root / "synthetic-fractional-preview.mp4"
        # 60,001 samples is one sample past 2.5 s and not on a movie-clock tick.
        self.encode("-f", "lavfi", "-i", "sine=r=24000", "-af", "atrim=end_sample=60001",
                    "-c:a", "pcm_s16le", odd_wav)
        odd_trim = root / "synthetic-fractional-trim.mp4"
        PREVIEW["trim"](video, odd_wav, odd_trim)
        odd_report = PREVIEW["publish"](odd_trim, odd_wav, odd_preview)
        self.assertEqual(odd_report["video_frames"], 63)
        self.assertEqual(odd_report["audio_seconds"], 2.501)
        self.assertEqual(PREVIEW["verify"](odd_preview, odd_wav), odd_report)

        audio.write_bytes(b"synthetic tampered input")
        with self.assertRaisesRegex(ValueError, "changed"):
            PREVIEW["check_job"](job)

        for extension, codec in ((".wav", "pcm_s16le"), (".mp3", "libmp3lame")):
            with self.subTest(extension=extension):
                audio = root / f"synthetic{extension}"
                self.encode("-f", "lavfi", "-i", "sine=r=44100:d=2.6", "-c:a", codec, audio)
                prepared = root / f"prepared-{codec}"
                prepared.mkdir()
                PREVIEW["prepare_job"](source, audio, prepared)
                PREVIEW["check_job"](prepared)

    def test_prepare_rejects_corrupt_media_and_long_dialogue(self):
        video, audio, corrupt = (self.root / name for name in ("synthetic.mp4", "synthetic.wav", "corrupt.mov"))
        self.encode("-f", "lavfi", "-i", "testsrc2=s=320x180:r=25:d=5", "-c:v", "libx264", video)
        self.encode("-f", "lavfi", "-i", "sine=r=24000:d=5.3", "-c:a", "pcm_s16le", audio)
        corrupt.write_text("synthetic corrupt video", encoding="ascii")
        job = self.root / "job"
        job.mkdir()
        with self.assertRaises(subprocess.CalledProcessError):
            PREVIEW["prepare_job"](corrupt, audio, job)
        with self.assertRaisesRegex(ValueError, "longer than"):
            PREVIEW["prepare_job"](video, audio, job)
        audio.write_text("synthetic corrupt audio", encoding="ascii")
        with self.assertRaises(subprocess.CalledProcessError):
            PREVIEW["prepare_job"](video, audio, job)
        self.assertFalse(list(job.iterdir()))
