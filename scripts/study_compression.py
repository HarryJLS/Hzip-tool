"""Compare existing archive modes and isolated algorithm candidates.

Run after `cargo build --release --locked --manifest-path core/Cargo.toml`.
Requires local zstd, lz4 and brotli CLIs. No production source is modified.
Every repetition is extracted and checked against the complete input SHA-256
manifest. TAR creation and final fsync are included in compression timings.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import statistics
import subprocess
import tarfile
import tempfile
import time

from compare_compression import datasets

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / "vendor/7zip/7zz"
ENV = dict(os.environ, FASTZIP_ENGINE=str(ENGINE))
OUTPUT = ROOT / "build/algorithm-study"


def execute(command, **kwargs):
    result = subprocess.run([str(p) for p in command], capture_output=True,
                            timeout=180, **kwargs)
    if result.returncode:
        raise RuntimeError(f"{command}: {result.stdout!r} {result.stderr!r}")
    return result


def manifest(source):
    return {str(p.relative_to(source)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(source.rglob("*")) if p.is_file()}


def build_candidate():
    """Change only the two parameter ceilings in a disposable source copy."""
    target_dir = OUTPUT / "candidate-target"
    with tempfile.TemporaryDirectory(prefix="hzip-candidate-") as temporary:
        copied = Path(temporary) / "core"
        shutil.copytree(ROOT / "core/src", copied / "src")
        for name in ("Cargo.toml", "Cargo.lock"):
            shutil.copy2(ROOT / "core" / name, copied / name)
        path = copied / "src/native_zip.rs"
        text = path.read_text()
        needle = "r.level.min(9)\n            } as i64)"
        if text.count(needle) != 1:
            raise RuntimeError("ZIP source changed; review candidate patch")
        path.write_text(text.replace(needle, 'r.level.min(if r.zip_method == "zstd" { 22 } else { 9 })\n            } as i64)'))
        path = copied / "src/main.rs"
        text = path.read_text()
        if text.count("r.dictionary_mb.clamp(1, 32)") != 1:
            raise RuntimeError("7Z source changed; review candidate patch")
        text = text.replace("r.dictionary_mb.clamp(1, 32)", "r.dictionary_mb.clamp(1, 128)")
        text = text.replace('"-mmemuse=256m"', '"-mmemuse=1024m"', 1)
        path.write_text(text)
        execute(["cargo", "build", "--release", "--locked", "--offline",
                 "--manifest-path", copied / "Cargo.toml", "--target-dir", target_dir])
    return target_dir / "release/fastzip-core"


def variants(worker, candidate):
    def archive(name, fmt, method="", level=9, solid=False, dictionary=32,
                threads=1, binary=worker):
        return dict(name=name, kind="archive", binary=str(binary), format=fmt,
                    zip_method=method, level=level, solid=solid,
                    dictionary_mb=dictionary, threads=threads)
    return [
        archive("zip-store", "zip", level=0),
        archive("zip-deflate-fast", "zip", "deflate", level=1),
        archive("zip-deflate-9", "zip", "deflate"),
        archive("zip-zstd-1", "zip", "zstd", level=1),
        archive("zip-zstd-9", "zip", "zstd"),
        archive("zip-zstd-19-candidate", "zip", "zstd", level=19, binary=candidate),
        archive("zip-zstd-22-candidate", "zip", "zstd", level=22, binary=candidate),
        archive("7z-lzma2-9-nonsolid-32", "7z"),
        archive("7z-lzma2-9-solid-32", "7z", solid=True),
        archive("7z-lzma2-9-solid-64-candidate", "7z", solid=True,
                dictionary=64, binary=candidate),
        archive("7z-lzma2-9-solid-128-candidate", "7z", solid=True,
                dictionary=128, binary=candidate),
        archive("7z-lzma2-9-solid-64-t4-candidate", "7z", solid=True,
                dictionary=64, threads=4, binary=candidate),
        dict(name="7z-ppmd-64", kind="ppmd"),
        dict(name="tar-zstd-3", kind="stream", codec="zstd", level=3),
        dict(name="tar-zstd-19", kind="stream", codec="zstd", level=19),
        dict(name="tar-lz4-1", kind="stream", codec="lz4", level=1),
        dict(name="tar-brotli-11", kind="stream", codec="brotli", level=11),
    ]


def compress(source, output, variant, tar_path):
    kind = variant["kind"]
    if kind == "archive":
        payload = {key: value for key, value in variant.items()
                   if key not in ("name", "kind", "binary")}
        payload.update(action="compress", paths=[str(source)], destination=str(output))
        result = execute([variant["binary"]], input=json.dumps(payload).encode(), env=ENV)
        events = [json.loads(line) for line in result.stdout.splitlines()]
        if not events or events[-1].get("event") != "result":
            raise RuntimeError(events)
    elif kind == "ppmd":
        execute([ENGINE, "a", "-t7z", "-m0=PPMd:mem=64m:o=8", "-ms=on",
                 "-mmt=1", "-bso0", output, "--", source.name], cwd=source.parent)
    else:
        with tarfile.open(tar_path, "w", format=tarfile.USTAR_FORMAT) as archive:
            archive.add(source, arcname=source.name)
        codec, level = variant["codec"], variant["level"]
        if codec == "zstd":
            execute(["zstd", "-q", f"-{level}", "-T1", "-o", output, tar_path])
        elif codec == "lz4":
            execute(["lz4", "-q", f"-{level}", tar_path, output])
        else:
            execute(["brotli", "-q", str(level), "-o", output, tar_path])
    with output.open("rb") as file:
        os.fsync(file.fileno())


def extract(output, destination, variant, decoded_tar):
    if variant["kind"] != "stream":
        execute([ENGINE, "x", "-y", "-bso0", f"-o{destination}", "--", output])
    else:
        codec = variant["codec"]
        if codec == "zstd":
            execute(["zstd", "-q", "-d", "-o", decoded_tar, output])
        elif codec == "lz4":
            execute(["lz4", "-q", "-d", output, decoded_tar])
        else:
            execute(["brotli", "-d", "-o", decoded_tar, output])
        # Only extracts our own generated USTAR, never externally supplied data.
        with tarfile.open(decoded_tar) as archive:
            if hasattr(tarfile, "data_filter"):
                archive.extractall(destination, filter="data")
            else:
                archive.extractall(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--candidate", type=Path,
                        help="Reuse a previously built isolated candidate")
    parser.add_argument("--datasets", nargs="+", help="Optional dataset-name filter")
    parser.add_argument("--variants", nargs="+", help="Optional variant-name filter")
    parser.add_argument("--long-distance", action="store_true",
                        help="Add 80 MiB containing a 40 MiB random block repeated twice")
    parser.add_argument("--output", type=Path, default=OUTPUT / "results.json")
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("--repeats must be positive")
    for command in ("zstd", "lz4", "brotli", "cargo"):
        if not shutil.which(command):
            parser.error(f"Missing local tool: {command}")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    worker = ROOT / "core/target/release/fastzip-core"
    candidate = args.candidate.resolve() if args.candidate else build_candidate()
    modes = variants(worker, candidate)
    if args.variants:
        modes = [mode for mode in modes if mode["name"] in args.variants]
        if len(modes) != len(set(args.variants)):
            parser.error("Unknown variant")
    rows = []
    result = dict(date=time.strftime("%Y-%m-%d"), system=platform.platform(),
                  cpu=execute(["sysctl", "-n", "machdep.cpu.brand_string"]).stdout.decode().strip(),
                  repeats=args.repeats, variants=modes,
                  worker_sha256=hashlib.sha256(worker.read_bytes()).hexdigest(),
                  candidate_sha256=hashlib.sha256(candidate.read_bytes()).hexdigest(),
                  tools={name: execute([name, "--version"]).stdout.decode().strip()
                         for name in ("zstd", "lz4", "brotli")},
                  methodology="Sequential workers, warm cache, median wall time including startup and fsync; TAR packing included. Extraction includes all files; SHA-256 verification excluded from timings. No peak-memory measurement. 7Z extraction uses engine defaults; stream TAR extraction uses Python.",
                  results=rows)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="hzip-study-") as temporary:
        root = Path(temporary)
        sources = datasets(root)
        real = root / "data/project-source"
        real.mkdir()
        for directory in ("core/src", "macos", "scripts"):
            shutil.copytree(ROOT / directory, real / directory,
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        shutil.copy2(ROOT / "README.md", real / "README.md")
        sources.append(real)
        if args.long_distance:
            import random
            distant = root / "data/long-distance-80m"
            distant.mkdir()
            block = random.Random(20261130).randbytes(40 * 1048576)
            (distant / "repeated.bin").write_bytes(block + block)
            del block
            sources.append(distant)
        if args.datasets:
            sources = [source for source in sources if source.name in args.datasets]
            if len(sources) != len(set(args.datasets)):
                parser.error("Unknown dataset")
        for source in sources:
            expected = manifest(source)
            original = sum(p.stat().st_size for p in source.rglob("*") if p.is_file())
            for variant in modes:
                compress_times, extract_times, sizes = [], [], []
                for repeat in range(args.repeats):
                    extension = (variant["format"] if variant["kind"] == "archive"
                                 else "7z" if variant["kind"] == "ppmd"
                                 else "tar." + variant["codec"])
                    output = root / f"archive.{extension}"
                    packed_tar, decoded_tar = root / "packed.tar", root / "decoded.tar"
                    destination = root / "extracted"
                    started = time.perf_counter()
                    compress(source, output, variant, packed_tar)
                    compress_times.append(time.perf_counter() - started)
                    sizes.append(output.stat().st_size)
                    started = time.perf_counter()
                    extract(output, destination, variant, decoded_tar)
                    extract_times.append(time.perf_counter() - started)
                    if manifest(destination / source.name) != expected:
                        raise RuntimeError(f"SHA-256 roundtrip failed: {source.name}, {variant['name']}")
                    shutil.rmtree(destination)
                    for path in (output, packed_tar, decoded_tar):
                        path.unlink(missing_ok=True)
                elapsed = statistics.median(compress_times)
                row = dict(dataset=source.name, variant=variant["name"], files=len(expected),
                           input_bytes=original, output_bytes=statistics.median(sizes),
                           archive_percent=round(statistics.median(sizes) / original * 100, 4),
                           compress_seconds=round(elapsed, 6),
                           extract_seconds=round(statistics.median(extract_times), 6),
                           compress_mib_s=round(original / 1048576 / elapsed, 2),
                           compress_all_seconds=compress_times, extract_all_seconds=extract_times,
                           verified_sha256=True)
                rows.append(row)
                print(json.dumps(row), flush=True)
                args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
