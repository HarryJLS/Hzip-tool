"""Compare real archive workers on varied, deterministic data (median of 3).

Usage: python3 scripts/compare_compression.py [--before path/to/old-worker]
Timing excludes data generation and includes startup, compression and fsync.
Every archive is tested by the bundled independent 7-Zip decoder.
"""
import argparse
import gzip
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / "vendor/7zip/7zz"
ENV = dict(os.environ, FASTZIP_ENGINE=str(ENGINE))


def datasets(root):
    rng = random.Random(2026)
    source = root / "data"
    source.mkdir()
    repetitive = source / "repetitive"
    repetitive.mkdir()
    block = b'{"message":"FastZip benchmark","value":123456}\n'
    (repetitive / "text.jsonl").write_bytes((block * (4*1048576//len(block)+1))[:4*1048576])
    varied = source / "varied-text"
    varied.mkdir()
    vocabulary = [f"word{i:04}" for i in range(1024)]
    lines = [json.dumps(dict(id=i, category=i % 37, message=" ".join(rng.choices(vocabulary,k=24))))+"\n" for i in range(20000)]
    (varied / "records.jsonl").write_text("".join(lines))
    binary = source / "random"
    binary.mkdir()
    (binary / "data.bin").write_bytes(rng.randbytes(4*1048576))
    packed = source / "already-compressed"
    packed.mkdir()
    (packed / "records.gz").write_bytes(gzip.compress((varied / "records.jsonl").read_bytes(),mtime=0))
    small = source / "similar-small-files"
    small.mkdir()
    shared = "\n".join(lines[:128])
    for i in range(128):
        (small / f"record-{i:03}.txt").write_text(f"document {i}\n" + shared)
    return list(source.iterdir())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before",type=Path)
    parser.add_argument("--repeats",type=int,default=3)
    args = parser.parse_args()
    if args.repeats < 1: parser.error("--repeats must be positive")
    variants = []
    if args.before:
        variants += [("before-deflate-fast",args.before.resolve(),"zip","",1,False)]
    worker = ROOT / "core/target/release/fastzip-core"
    variants += [("deflate-fast",worker,"zip","deflate",1,False),
                 ("deflate-standard",worker,"zip","deflate",5,False),
                 ("deflate-ultra",worker,"zip","deflate",9,False),
                 ("zstd-fast",worker,"zip","zstd",1,False),
                 ("zstd-standard",worker,"zip","zstd",5,False),
                 ("zstd-ultra",worker,"zip","zstd",9,False),
                 ("7z-fast",worker,"7z","",1,False),
                 ("7z-solid-standard",worker,"7z","",5,True)]
    rows = []
    with tempfile.TemporaryDirectory(prefix="fastzip-compare-") as temp:
        root = Path(temp)
        for source in datasets(root):
            original = sum(p.stat().st_size for p in source.rglob("*") if p.is_file())
            for name, binary, fmt, method, level, solid in variants:
                times, worker_times = [], []
                for repeat in range(args.repeats):
                    output = root / f"{name}-{repeat}.{fmt}"
                    payload = dict(action="compress",paths=[str(source)],destination=str(output),format=fmt,
                                   zip_method=method,level=level,threads=1,dictionary_mb=4 if level==1 else 8,solid=solid)
                    started = time.perf_counter()
                    p = subprocess.run([binary],input=json.dumps(payload),text=True,capture_output=True,env=ENV,timeout=120)
                    times.append(time.perf_counter()-started)
                    events = [json.loads(line) for line in p.stdout.splitlines()]
                    if p.returncode: raise RuntimeError((events,p.stderr))
                    worker_times.append(events[-1]["seconds"])
                    check = subprocess.run([ENGINE,"t","--",output],capture_output=True,timeout=120)
                    if check.returncode: raise RuntimeError(check.stdout.decode(errors="replace"))
                    size = output.stat().st_size
                    output.unlink()
                elapsed = statistics.median(times)
                row = dict(dataset=source.name,variant=name,input_bytes=original,output_bytes=size,
                           archive_percent=round(size/original*100,3),median_seconds=round(elapsed,6),
                           median_worker_seconds=round(statistics.median(worker_times),6),
                           mib_per_second=round(original/1048576/elapsed,2),all_seconds=times)
                rows.append(row)
                print(json.dumps(row),flush=True)
    result = dict(system=platform.platform(),repeats=args.repeats,
                  description="Deterministic synthetic datasets; warm cache; sequential single-thread workers; median wall time includes startup and fsync; 7-Zip integrity check for every archive. No peak-memory measurement in this comparison.",results=rows)
    target = ROOT / "build/review/compression-comparison.json"
    target.parent.mkdir(parents=True,exist_ok=True)
    target.write_text(json.dumps(result,ensure_ascii=False,indent=2))


if __name__ == "__main__":
    main()
