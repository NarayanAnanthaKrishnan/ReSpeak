"""Validate, trim, label, and verify the private MuseTalk feasibility preview."""

import argparse
from array import array
import hashlib
import json
import math
import stat
import subprocess
import sys
import tempfile
import wave
from fractions import Fraction
from pathlib import Path


FPS = 25
AUDIO_RATE = 24000
SAMPLES_PER_FRAME = AUDIO_RATE // FPS
SAMPLES_PER_MILLISECOND = AUDIO_RATE // 1000
MAX_SECONDS = 15
VIDEO_LIMIT = 256 * 1024 * 1024
AUDIO_LIMIT = 32 * 1024 * 1024
VIDEO_NAME = "source-25fps.mp4"
AUDIO_NAME = "dialogue.wav"
AUDIO_CONTAINERS = {".wav": "wav", ".mp3": "mp3", ".m4a": "mov"}
SCALE_FILTER = (
    "scale=w='min(iw*sar,if(gte(dar,1),1280,720))':h='min(ih,if(gte(dar,1),720,1280))':"
    "force_original_aspect_ratio=decrease:force_divisible_by=2:reset_sar=1"
)
TARGET_RMS_DBFS = -22
PEAK_LIMIT_DBFS = -4
MIN_PREVIEW_RMS_DBFS = -30
LABEL_FILTER = (
    "drawtext=font=DejaVu Sans:text=AI-edited:fontsize='max(8,min(28,w/14))':"
    "fontcolor=white:box=1:boxcolor=black@0.85:boxborderw=10:x=24:y=24"
)


class PreviewError(ValueError):
    """A validation error whose message can be shown without exposing media paths."""


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def require_regular_file(path, limit):
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode)
            or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
            or not 0 < info.st_size <= limit):
        raise PreviewError("Use a nonempty local media file within the supported size limits.")


def media_tool(tool, *args):
    return subprocess.run(
        [tool, *map(str, args)], check=True, capture_output=True, timeout=120,
    ).stdout


def tracks(path):
    result = media_tool(
        "ffprobe", "-v", "error", "-protocol_whitelist", "file", "-f", "mov",
        "-show_entries", "stream=codec_type,codec_name,width,height,avg_frame_rate,duration,"
        "duration_ts,time_base,start_time,nb_frames,sample_aspect_ratio:"
        "stream_disposition=attached_pic:stream_side_data=rotation",
        "-of", "json", path,
    )
    return json.loads(result)["streams"]


def decode(path, *mapping, container="mov"):
    media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", container, "-i", path, *mapping, "-f", "null", "-",
    )


def wav_samples(path):
    with wave.open(str(path), "rb") as wav:
        count = wav.getnframes()
        if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, AUDIO_RATE):
            raise PreviewError("Expected mono 24 kHz 16-bit PCM audio.")
        if not 0 < count <= MAX_SECONDS * AUDIO_RATE:
            raise PreviewError("The dialogue must be nonempty and at most 15 seconds.")
        if len(wav.readframes(count)) != count * 2:
            raise PreviewError("The WAV is truncated.")
    return count


def stream_duration(track):
    return int(track["duration_ts"]) * Fraction(track["time_base"])


def frame_count(samples):
    return (samples + SAMPLES_PER_FRAME - 1) // SAMPLES_PER_FRAME


def audio_levels(path, container, expected_samples=None):
    if expected_samples is None:
        expected_samples = (wav_samples(path) if container == "wav"
                            else round(stream_duration(tracks(path)[1]) * AUDIO_RATE))
    samples = array("h", media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", container, "-i", path, "-map", "0:a:0",
        "-ac", 1, "-ar", AUDIO_RATE, "-f", "s16le", "-",
    ))
    if sys.byteorder == "big":
        samples.byteswap()
    # Some FFmpeg builds expose the final AAC frame's encoder padding.
    padding = 1024 if container == "mov" else 0
    if not expected_samples <= len(samples) <= expected_samples + padding:
        raise PreviewError("Unexpected decoded audio sample count.")
    samples = samples[:expected_samples]
    peak = max(map(abs, samples))
    if peak == 0:
        raise PreviewError("The audio track is silent.")
    rms = math.sqrt(sum(sample * sample for sample in samples) / len(samples))
    return 20 * math.log10(rms / 32768), 20 * math.log10(peak / 32768)


def gain_for_wav(path):
    rms, peak = audio_levels(path, "wav")
    gain = min(TARGET_RMS_DBFS - rms, PEAK_LIMIT_DBFS - peak, 30)
    if rms + gain < MIN_PREVIEW_RMS_DBFS:
        raise PreviewError("The source cannot reach the preview level with safe gain.")
    return f"volume={gain:.4f}dB"


def prepare_audio(source, destination):
    media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", "wav", "-i", source, "-map", "0:a:0", "-af", gain_for_wav(source),
        "-c:a", "pcm_s16le", destination,
    )


def conditioning_audio(source, destination, *, normalize):
    count = wav_samples(source)
    frame_aligned = frame_count(count) * SAMPLES_PER_FRAME
    # MuseTalk floors (resampled_samples / 16000) * 25 in floating point.
    if math.floor((frame_aligned * 2 // 3) / 16000 * FPS) < frame_count(count):
        frame_aligned += 2
    filters = []
    if normalize:
        filters.append(gain_for_wav(source))
    if frame_aligned > count:
        filters.append(f"apad=whole_len={frame_aligned}")
    if not filters:
        destination.symlink_to(source.resolve())
        return
    media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", "wav", "-i", source, "-map", "0:a:0", "-af", ",".join(filters),
        "-c:a", "pcm_s16le", destination,
    )


def video_format(video):
    width, height = video["width"], video["height"]
    return (
        video["codec_type"] == "video"
        and video["codec_name"] == "h264"
        and 0 < max(width, height) <= 1280 and 0 < min(width, height) <= 720
        and width % 2 == 0 and height % 2 == 0
        and video.get("sample_aspect_ratio", "1:1") in ("1:1", "N/A")
        and not any(item.get("rotation", 0) for item in video.get("side_data_list", []))
        and Fraction(video["avg_frame_rate"]) == FPS
    )


def check_inputs(video_path, audio_path):
    (video,) = tracks(video_path)
    frames = frame_count(wav_samples(audio_path))
    if frames < 2:
        raise PreviewError("MuseTalk needs dialogue spanning at least two video frames.")
    if not video_format(video) or not 5 <= stream_duration(video) <= MAX_SECONDS:
        raise PreviewError("Expected a silent 5- to 15-second normalized video at 25 fps.")
    if frames > int(video["nb_frames"]) or Fraction(frames, FPS) > stream_duration(video):
        raise PreviewError("The dialogue is longer than the available footage.")
    decode(video_path, "-map", "0:v:0")
    gain_for_wav(audio_path)
    return frames


def trim(video_path, audio_path, destination):
    frames = check_inputs(video_path, audio_path)
    media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", "mov", "-i", video_path, "-map", "0:v:0", "-frames:v", frames,
        "-c:v", "libx264", "-preset", "fast", "-crf", 18, "-pix_fmt", "yuv420p", destination,
    )
    (video,) = tracks(destination)
    if not video_format(video) or int(video["nb_frames"]) != frames:
        raise PreviewError("The source trim did not produce the expected frames at 25 fps.")


def verify(path, audio_path=None):
    video, audio = tracks(path)
    duration = stream_duration(audio)
    samples = (wav_samples(audio_path) if audio_path else round(duration * AUDIO_RATE))
    frames = frame_count(samples)
    if (
        not 0 < samples <= MAX_SECONDS * AUDIO_RATE
        or not video_format(video) or int(video["nb_frames"]) != frames
        or stream_duration(video) != Fraction(frames, FPS)
        or audio["codec_type"] != "audio" or audio["codec_name"] != "aac"
        or not 0 <= duration - Fraction(samples, AUDIO_RATE) < Fraction(1, 1000)
        or any(Fraction(track["start_time"]) != 0 for track in (video, audio))
    ):
        raise PreviewError("The preview tracks have unexpected codecs, format, or durations.")
    decode(path, "-map", "0:v:0", "-map", "0:a:0")
    rms, peak = audio_levels(path, "mov", round(duration * AUDIO_RATE))
    if rms < MIN_PREVIEW_RMS_DBFS or peak > -1:
        raise PreviewError("The decoded preview audio fails the playback level check.")
    return {
        "video_frames": frames, "fps": FPS, "width": video["width"], "height": video["height"],
        "video_seconds": float(stream_duration(video)),
        "audio_seconds": float(duration),
        "audio_rms_dbfs": round(rms, 2),
        "audio_peak_dbfs": round(peak, 2),
        "both_tracks_decode": True,
        "preview_sha256": sha256(path),
        "preview_bytes": path.stat().st_size,
    }


def publish(raw_path, audio_path, destination, *, preserve_video=False):
    raw_video = next(track for track in tracks(raw_path) if track["codec_type"] == "video")
    samples = wav_samples(audio_path)
    if not video_format(raw_video) or int(raw_video["nb_frames"]) != frame_count(samples):
        raise PreviewError("MuseTalk did not produce one output frame for each input frame.")
    video_encoding = ("-c:v", "copy") if preserve_video else (
        "-vf", LABEL_FILTER, "-c:v", "libx264", "-crf", 18, "-pix_fmt", "yuv420p",
    )
    # VM FFmpeg 4.4 uses a millisecond MP4 movie clock. Round the audio end up
    # with silence so its edit list cannot round away the final speech samples.
    playback_samples = samples + (-samples % SAMPLES_PER_MILLISECOND)
    media_tool(
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
        "-f", "mov", "-i", raw_path, "-protocol_whitelist", "file", "-f", "wav", "-i", audio_path,
        "-map", "0:v:0", "-map", "1:a:0", *video_encoding,
        "-af", f"{gain_for_wav(audio_path)},apad=whole_len={playback_samples}",
        "-c:a", "aac", "-b:a", "128k", "-disposition:a:0", "default",
        "-map_metadata", "-1", "-movflags", "+faststart", destination,
    )
    return verify(destination, audio_path)


def prepare_job(video, audio, job):
    if video.suffix.lower() not in (".mp4", ".mov") or audio.suffix.lower() not in AUDIO_CONTAINERS:
        raise PreviewError("Use MP4 or MOV video and WAV, MP3, or M4A audio.")
    require_regular_file(video, VIDEO_LIMIT)
    require_regular_file(audio, AUDIO_LIMIT)
    source_video = next((track for track in tracks(video) if track["codec_type"] == "video"
                         and not track.get("disposition", {}).get("attached_pic")), None)
    if source_video is None or not 5 <= stream_duration(source_video) <= MAX_SECONDS:
        raise PreviewError("Use a video track between 5 and 15 seconds long.")
    reported_rotation = [item.get("rotation", 0) for item in source_video.get("side_data_list", [])]
    if any(angle % 90 for angle in reported_rotation):
        raise PreviewError("The source rotation must be in 90-degree increments.")

    normalized_video, normalized_audio = job / VIDEO_NAME, job / AUDIO_NAME
    common = ("-nostdin", "-n", "-v", "error", "-xerror", "-protocol_whitelist", "file")
    strip_metadata = ("-map_metadata", "-1", "-map_metadata:s", "-1", "-map_chapters", "-1")
    with tempfile.TemporaryDirectory(dir=job) as scratch:
        pcm_source = Path(scratch) / "audio.wav"
        media_tool(
            "ffmpeg", *common, "-f", AUDIO_CONTAINERS[audio.suffix.lower()], "-i", audio,
            "-map", "0:a:0", "-t", MAX_SECONDS + 1 / FPS, *strip_metadata,
            "-ac", 1, "-ar", AUDIO_RATE, "-c:a", "pcm_s16le", pcm_source,
        )
        if Fraction(wav_samples(pcm_source), AUDIO_RATE) > stream_duration(source_video):
            raise PreviewError("The dialogue is longer than the source video.")
        prepare_audio(pcm_source, normalized_audio)
        media_tool(
            "ffmpeg", *common, "-f", "mov", "-i", video, "-map", "0:V:0",
            "-vf", f"fps={FPS},{SCALE_FILTER}", *strip_metadata,
            "-c:v", "libx264", "-crf", 16, "-pix_fmt", "yuv420p",
            "-movflags", "+faststart", normalized_video,
        )
    frames = check_inputs(normalized_video, normalized_audio)
    (track,) = tracks(normalized_video)
    samples = wav_samples(normalized_audio)
    rms, peak = audio_levels(normalized_audio, "wav", samples)
    report = {
        "version": 1, "owner_confirmed_consent": True, "fps": FPS,
        "width": track["width"], "height": track["height"],
        "video_seconds": float(stream_duration(track)),
        "audio_samples": samples, "audio_seconds": samples / AUDIO_RATE,
        "audio_rms_dbfs": round(rms, 2), "audio_peak_dbfs": round(peak, 2),
        "preview_frames": frames,
        "video_sha256": sha256(normalized_video), "audio_sha256": sha256(normalized_audio),
    }
    with (job / "job.json").open("x", encoding="utf-8") as manifest:
        json.dump(report, manifest, indent=2)
        manifest.write("\n")
    return report


def check_job(job):
    video, audio, manifest = job / VIDEO_NAME, job / AUDIO_NAME, job / "job.json"
    for path, limit in ((video, VIDEO_LIMIT), (audio, AUDIO_LIMIT), (manifest, 8192)):
        require_regular_file(path, limit)
    record = json.loads(manifest.read_text(encoding="utf-8"))
    if record["version"] != 1 or record["owner_confirmed_consent"] is not True:
        raise PreviewError("Prepare a new job with explicit owner consent.")
    if record["video_sha256"] != sha256(video) or record["audio_sha256"] != sha256(audio):
        raise PreviewError("Prepared media changed. Prepare a new job before transfer.")
    check_inputs(video, audio)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("check-inputs", "trim", "publish", "remux-labeled-preview"):
        command = commands.add_parser(name)
        command.add_argument("video", type=Path)
        command.add_argument("audio", type=Path)
        if name != "check-inputs":
            command.add_argument("destination", type=Path)
    verify_command = commands.add_parser("verify")
    verify_command.add_argument("video", type=Path)
    verify_command.add_argument("--source-audio", type=Path)
    audio_command = commands.add_parser("prepare-audio")
    audio_command.add_argument("source", type=Path)
    audio_command.add_argument("destination", type=Path)
    conditioning = commands.add_parser("conditioning-audio")
    conditioning.add_argument("source", type=Path)
    conditioning.add_argument("destination", type=Path)
    conditioning.add_argument("--normalize", action="store_true")
    preparation = commands.add_parser("prepare-job")
    preparation.add_argument("video", type=Path)
    preparation.add_argument("audio", type=Path)
    preparation.add_argument("job", type=Path)
    preparation.add_argument("--confirm-consent", required=True, action="store_true")
    commands.add_parser("check-job").add_argument("job", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "check-inputs":
            check_inputs(args.video, args.audio)
        elif args.command == "trim":
            trim(args.video, args.audio, args.destination)
        elif args.command == "publish":
            print(json.dumps(publish(args.video, args.audio, args.destination)))
        elif args.command == "remux-labeled-preview":
            print(json.dumps(publish(args.video, args.audio, args.destination, preserve_video=True)))
        elif args.command == "prepare-audio":
            prepare_audio(args.source, args.destination)
        elif args.command == "conditioning-audio":
            conditioning_audio(args.source, args.destination, normalize=args.normalize)
        elif args.command == "prepare-job":
            print(json.dumps(prepare_job(args.video.absolute(), args.audio.absolute(), args.job)))
        elif args.command == "check-job":
            check_job(args.job)
        else:
            print(json.dumps(verify(args.video, args.source_audio)))
    except PreviewError as error:
        sys.exit(str(error))
    except (KeyError, ValueError, TypeError, StopIteration, OSError, EOFError, wave.Error,
            subprocess.SubprocessError):
        sys.exit("MuseTalk preview media validation failed during " + args.command + ".")


if __name__ == "__main__":
    main()
