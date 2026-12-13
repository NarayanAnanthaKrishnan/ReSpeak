"""Prepare the owner's local Phase One recording without modifying the original."""

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
import wave
from fractions import Fraction
from pathlib import Path


PRIVATE = Path(__file__).resolve().parents[1] / "private"
VIDEO_FPS = 25
REFERENCE_RATE = 24000


class MediaError(Exception):
    pass


def run(tool, args, operation, timeout=120):
    try:
        return subprocess.run(
            [tool, *args], check=True, capture_output=True, timeout=timeout
        ).stdout
    except (OSError, subprocess.SubprocessError) as error:
        raise MediaError(f"{operation} failed ({type(error).__name__}).") from None


def probe(ffprobe, path, selector):
    output = run(ffprobe, [
        "-v", "error", "-protocol_whitelist", "file", "-f", "mov",
        "-select_streams", selector,
        "-show_entries", "format=duration:stream=codec_name,width,height,"
        "sample_aspect_ratio,avg_frame_rate,duration,sample_rate,channels:"
        "stream_side_data=rotation",
        "-of", "json", str(path),
    ], "MP4 probe", timeout=15)
    data = json.loads(output)
    if not data.get("streams"):
        raise MediaError(f"The MP4 has no {selector} stream.")
    return data["streams"][0], Fraction(data["format"]["duration"])


def rotation(video):
    return next((side["rotation"] for side in video.get("side_data_list", [])
                 if "rotation" in side), 0) % 360


def display_aspect(video):
    pixel_aspect = video.get("sample_aspect_ratio", "N/A")
    sar = Fraction(pixel_aspect.replace(":", "/")) if pixel_aspect != "N/A" else 1
    aspect = Fraction(video["width"], video["height"]) * (sar or 1)
    return 1 / aspect if rotation(video) in (90, 270) else aspect


def prepare(source, destination, ffmpeg, ffprobe):
    if not source.is_file():
        raise MediaError("Place the recording at private/phase1-source.mp4.")
    if destination.exists():
        raise MediaError("private/phase1-prepared already exists. Preserve or move it before retrying.")

    video, duration = probe(ffprobe, source, "V:0")
    audio, _ = probe(ffprobe, source, "a:0")
    if not 5 <= duration <= 15:
        raise MediaError("The source must be 5 to 15 seconds for this pilot.")
    if rotation(video) not in (0, 90, 180, 270):
        raise MediaError("The source display rotation must be a multiple of 90 degrees.")
    common = ["-nostdin", "-hide_banner", "-v", "error", "-xerror",
              "-abort_on", "empty_output_stream", "-protocol_whitelist", "file"]
    source_args = [*common, "-f", "mov", "-i", str(source), "-map_metadata", "-1",
                   "-map_metadata:s", "-1", "-map_chapters", "-1"]

    with tempfile.TemporaryDirectory(dir=destination.parent) as staging:
        prepared = Path(staging) / "prepared"
        prepared.mkdir()
        reference = prepared / "reference.wav"
        normalized = prepared / "source-25fps.mp4"
        run(ffmpeg, [*source_args, "-map", "0:a:0", "-ac", "1", "-ar", str(REFERENCE_RATE),
                     "-c:a", "pcm_s16le", str(reference)], "Reference WAV extraction")
        run(ffmpeg, [*source_args, "-map", "0:V:0", "-vf", f"fps={VIDEO_FPS}",
                     "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                     str(normalized)], "25 fps video encoding")

        with wave.open(str(reference), "rb") as wav:
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, REFERENCE_RATE):
                raise MediaError("Reference WAV format validation failed.")
            reference_duration = Fraction(wav.getnframes(), wav.getframerate())
        normalized_video, _ = probe(ffprobe, normalized, "V:0")
        normalized_duration = Fraction(normalized_video["duration"])
        if (Fraction(normalized_video["avg_frame_rate"]) != VIDEO_FPS
                or rotation(normalized_video) != 0
                or display_aspect(normalized_video) != display_aspect(video)):
            raise MediaError("Normalized video frame rate, orientation, or aspect ratio validation failed.")
        for path, track in [(reference, "0:a:0"), (normalized, "0:V:0")]:
            run(ffmpeg, [*common, "-i", str(path), "-map", track, "-f", "null", "-"],
                "Prepared media decode")
        prepared.rename(destination)

    return {
        "source_seconds": float(duration),
        "source_width": video["width"],
        "source_height": video["height"],
        "source_display_rotation_degrees": rotation(video),
        "source_display_aspect_ratio": str(display_aspect(video)),
        "source_average_fps": video["avg_frame_rate"],
        "source_video_codec": video["codec_name"],
        "source_audio_codec": audio["codec_name"],
        "source_audio_channels": audio["channels"],
        "reference_seconds": float(reference_duration),
        "normalized_seconds": float(normalized_duration),
        "normalized_width": normalized_video["width"],
        "normalized_height": normalized_video["height"],
        "normalized_fps": VIDEO_FPS,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ffmpeg-bin", type=Path, help="Directory containing the approved Windows tools.")
    args = parser.parse_args()
    names = ("ffmpeg.exe", "ffprobe.exe")
    tools = [str((args.ffmpeg_bin / name).resolve()) if args.ffmpeg_bin else shutil.which(name)
             for name in names]
    if not all(tool and Path(tool).is_file() for tool in tools):
        parser.error("FFmpeg and FFprobe are required. Supply their directory with --ffmpeg-bin.")
    try:
        report = prepare(PRIVATE / "phase1-source.mp4", PRIVATE / "phase1-prepared", *tools)
    except MediaError as error:
        parser.exit(1, f"{error}\n")
    except (ValueError, KeyError, ZeroDivisionError, OSError, EOFError, wave.Error):
        parser.exit(1, "Could not validate or save the prepared media.\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    sys.exit(main())
