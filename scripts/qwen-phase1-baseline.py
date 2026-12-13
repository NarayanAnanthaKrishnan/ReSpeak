"""Generate the two approved native Qwen previews on the Phase One inference host."""

import argparse
import contextlib
import json
import os
import sys
import tempfile
from importlib.metadata import version
from pathlib import Path
from time import perf_counter


MODEL_REVISION = "5d83992436eae1d760afd27aff78a71d676296fc"
VERSIONS = {"qwen-tts": "0.1.1", "torch": "2.8.0+cu126", "torchaudio": "2.8.0+cu126",
            "transformers": "4.57.3", "accelerate": "1.12.0"}
LINES = {
    "short": "Please bring the blue mug",
    "long": "Before we begin, put the blue mug beside the paper map.",
}


def generate(snapshot, run_dir):
    started = perf_counter()
    for package, expected in VERSIONS.items():
        if version(package) != expected:
            raise ValueError(f"Unexpected package version for {package}.")

    destination = run_dir / "preview"
    if destination.exists():
        raise FileExistsError("A speech preview already exists for this run.")

    os.environ["HF_HUB_OFFLINE"] = "1"
    with open(os.devnull, "w") as sink, contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
        import soundfile
        import torch
        from qwen_tts import Qwen3TTSModel

        transcript = (run_dir / "reference.txt").read_text(encoding="utf-8-sig").strip()
        reference = run_dir / "reference.wav"
        info = soundfile.info(reference)
        if (not transcript or info.format != "WAV" or info.subtype != "PCM_16"
                or info.channels != 1 or info.samplerate != 24000 or not 0 < info.duration <= 15):
            raise ValueError("The prepared reference WAV and exact transcript are required.")
        samples, sample_rate = soundfile.read(reference, dtype="float32")
        if torch.cuda.device_count() != 1 or torch.cuda.get_device_name() != "NVIDIA L4":
            raise RuntimeError("The approved L4 is required.")

        torch.manual_seed(0)
        torch.cuda.reset_peak_memory_stats()
        model = Qwen3TTSModel.from_pretrained(
            str(snapshot), device_map="cuda:0", dtype=torch.bfloat16,
            attn_implementation="sdpa", local_files_only=True,
        )
        torch.cuda.synchronize()
        metric = {"cold_start_seconds": round(perf_counter() - started, 3), "lines": {}}
        with tempfile.TemporaryDirectory(dir=run_dir) as stage:
            output = Path(stage) / "preview"
            output.mkdir()
            for name, line in LINES.items():
                started = perf_counter()
                audio, rate = model.generate_voice_clone(
                    text=line, language="English", ref_audio=(samples, sample_rate),
                    ref_text=transcript, x_vector_only_mode=False, max_new_tokens=512,
                )
                torch.cuda.synchronize()
                generation_seconds = round(perf_counter() - started, 3)
                if len(audio) != 1 or audio[0].ndim != 1 or audio[0].size == 0:
                    raise ValueError("Qwen returned an invalid waveform.")
                wav = output / f"{name}.wav"
                soundfile.write(wav, audio[0], rate, subtype="PCM_16")
                decoded, decoded_rate = soundfile.read(wav)
                if decoded_rate != rate or decoded.shape != audio[0].shape:
                    raise ValueError("Preview WAV decoding failed.")
                metric["lines"][name] = {
                    "generation_seconds": generation_seconds,
                    "wav_seconds": round(len(decoded) / rate, 6),
                }
            output.rename(destination)
        metric["torch_peak_allocated_mib"] = round(torch.cuda.max_memory_allocated() / 2**20, 1)
        metric["torch_peak_reserved_mib"] = round(torch.cuda.max_memory_reserved() / 2**20, 1)
    return metric


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path, help="Pinned local Hugging Face snapshot directory.")
    parser.add_argument("run_dir", type=Path, help="Owner-only directory with reference.wav and reference.txt.")
    args = parser.parse_args()
    if sys.platform != "linux" or os.geteuid() == 0:
        parser.error("Run as the non-root owner on the approved Linux inference host.")
    os.umask(0o077)
    snapshot = args.snapshot.resolve()
    run_dir = args.run_dir.resolve()
    if snapshot.name != MODEL_REVISION or not snapshot.is_dir():
        parser.error("The pinned Qwen snapshot directory is required.")
    if not run_dir.is_dir() or run_dir.stat().st_mode & 0o077:
        parser.error("The run directory must be owner-only.")

    try:
        metrics = generate(snapshot, run_dir)
    except Exception as error:
        parser.exit(1, f"Native Qwen baseline failed ({type(error).__name__}).\n")
    print(json.dumps({"model_revision": MODEL_REVISION, "packages": VERSIONS, **metrics}, indent=2))


if __name__ == "__main__":
    main()
