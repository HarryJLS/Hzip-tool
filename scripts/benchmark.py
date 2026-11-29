"""A reproducible warm-cache benchmark; worker + engine RSS is sampled."""
import json
import os
from pathlib import Path
import platform
import random
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT/"core/target/release/fastzip-core"
ENV = dict(os.environ,FASTZIP_ENGINE=str(ROOT/"vendor/7zip/7zz"))
rows = []
with tempfile.TemporaryDirectory(prefix="fastzip-benchmark-") as temp:
    root = Path(temp); source = root/"dataset"; source.mkdir()
    text = (b'{"message":"FastZip benchmark","value":123456}\n'*1600)[:65536]
    text = (text+b' ' * 65536)[:65536]
    generator = random.Random(2026)
    with (source/"text.jsonl").open("wb") as out:
        for _ in range(512): out.write(text)
    with (source/"binary.dat").open("wb") as out:
        for _ in range(512): out.write(generator.randbytes(65536))
    for name,fmt,level,dictionary,password,threads,method in [
        ("ZIP 打包","zip",0,4,"",1,"deflate"), ("ZIP 快速","zip",1,4,"",1,"deflate"),
        ("ZIP 标准","zip",5,4,"",1,"deflate"), ("ZIP 极限","zip",9,4,"",1,"deflate"),
        ("ZIP Zstandard 快速","zip",1,4,"",1,"zstd"), ("ZIP Zstandard 标准","zip",5,4,"",1,"zstd"),
        ("7Z 快速 · 1 线程","7z",1,4,"",1,""), ("7Z 标准 · 1 线程","7z",5,8,"",1,""),
        ("7Z 快速 · 2 线程","7z",1,4,"",2,""),
        ("ZIP 中文密码 AES","zip",1,4,"测试密码123",1,"deflate"),
        ("ZIP Zstandard 中文密码 AES","zip",1,4,"测试密码123",1,"zstd"),
    ]:
        output = root/(name+"."+fmt)
        payload = dict(action="compress",paths=[str(source)],destination=str(output),format=fmt,level=level,threads=threads,dictionary_mb=dictionary,password=password,zip_method=method)
        started = time.perf_counter()
        proc = subprocess.Popen([CORE],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=ENV,text=True)
        proc.stdin.write(json.dumps(payload)); proc.stdin.close()
        peak = 0
        while proc.poll() is None:
            sample = subprocess.run(["ps","-axo","pid=,ppid=,rss="],text=True,capture_output=True)
            rss = 0
            for line in sample.stdout.splitlines():
                fields = line.split()
                if len(fields) == 3 and (int(fields[0]) == proc.pid or int(fields[1]) == proc.pid): rss += int(fields[2])
            peak = max(peak,rss)
            time.sleep(0.05)
        seconds = time.perf_counter()-started
        events = [json.loads(line) for line in proc.stdout.read().splitlines()]
        error = proc.stderr.read(); proc.stdout.close(); proc.stderr.close()
        assert proc.returncode == 0, (events,error)
        rows.append(dict(name=name,seconds=round(seconds,3),worker_seconds=round(events[-1]["seconds"],3),mib_per_second=round(64/seconds,1),peak_sampled_worker_rss_mib=round(peak/1024,1) if peak else None,output_mib=round(output.stat().st_size/1048576,2)))
result = dict(system=platform.platform(),input_mib=64,description="32 MiB repetitive text + 32 MiB deterministic random bytes; warm filesystem cache; RSS includes worker and engine, not GUI; null indicates task finished before a sample",results=rows)
(ROOT/"build").mkdir(exist_ok=True)
(ROOT/"build/benchmark.json").write_text(json.dumps(result,ensure_ascii=False,indent=2))
print(json.dumps(result,ensure_ascii=False,indent=2))
