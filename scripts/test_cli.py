"""Real archive round trips and failure checks. No third-party Python packages."""
import io
import json
import lzma
import os
from pathlib import Path
import signal
import stat
import subprocess
import struct
import tarfile
import tempfile
import time
import unittest
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "core/target/release/fastzip-core"
ENGINE = ROOT / "vendor/7zip/7zz"
ENV = dict(os.environ, FASTZIP_ENGINE=str(ENGINE))


def request(payload, success=True):
    p = subprocess.run([CORE], input=json.dumps(payload), text=True, capture_output=True, env=ENV, timeout=45)
    events = [json.loads(line) for line in p.stdout.splitlines()]
    if success:
        assert p.returncode == 0, (events, p.stderr)
        assert events[-1]["event"] == "result", events
    else:
        assert p.returncode != 0 and events[-1]["event"] == "error", events
    return events


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="fastzip-test-")
        self.root = Path(self.temp.name)
        self.source = self.root / "资料 文件夹"
        self.source.mkdir()
        (self.source / "中文 空格.txt").write_text("FastZip 测试\n" * 5000)
        (self.source / ".DS_Store").write_bytes(b"metadata")
        (self.source / "临时.tmp").write_text("temporary")
        (self.source / "empty").mkdir()
        (self.source / "nested").mkdir()
        (self.source / "nested/data.bin").write_bytes(bytes(range(256)) * 100)

    def tearDown(self):
        self.temp.cleanup()

    def compress(self, fmt="zip", **options):
        archive = self.root / ("archive." + fmt)
        r = dict(action="compress", paths=[str(self.source)], destination=str(archive), format=fmt,
                 level=1, threads=2, dictionary_mb=4, excludes=[".DS_Store", "*.tmp"])
        r.update(options)
        result = request(r)[-1]
        return Path(result["output"])

    def round_trip(self, fmt="zip", password="", **options):
        archive = self.compress(fmt, password=password, **options)
        entries = request(dict(action="list", paths=[str(archive)], password=password))
        names = [e["entry"]["path"] for e in entries if e["event"] == "entry"]
        self.assertTrue(any("中文 空格.txt" in n for n in names), names)
        self.assertFalse(any(".DS_Store" in n or ".tmp" in n for n in names), names)
        out = self.root / "restored"
        request(dict(action="extract", paths=[str(archive)], destination=str(out), password=password, threads=2))
        for relative in ["中文 空格.txt", "nested/data.bin"]:
            self.assertEqual((out/self.source.name/relative).read_bytes(), (self.source/relative).read_bytes())
        self.assertTrue((out/self.source.name/"empty").is_dir())
        request(dict(action="test", paths=[str(archive)], password=password, threads=2))
        return archive

    def test_skips_special_files_with_warning(self):
        (self.source / "pipe").unlink(missing_ok=True)
        os.mkfifo(self.source / "pipe")
        for fmt in ("zip", "7z"):
            archive = self.compress(fmt)
            events = request(dict(action="list", paths=[str(archive)]))
            names = [e["entry"]["path"] for e in events if e["event"] == "entry"]
            self.assertFalse(any(name.endswith("/pipe") for name in names))
            compress_events = request(dict(action="compress", paths=[str(self.source)], destination=str(self.root / ("again." + fmt)), format=fmt, level=1, threads=1, dictionary_mb=4))
            self.assertTrue(any(e.get("event") == "warning" for e in compress_events))

    def test_escapes_windows_style_source_names(self):
        name = r"D:\logs\ANLINKsdk-message.log.2026-01-28"
        payload = b"unsafe source name\n" * 10000
        (self.source / name).write_bytes(payload)
        safe_name = "D%3A%5Clogs%5CANLINKsdk-message.log.2026-01-28"
        for fmt in ("zip", "7z"):
            archive = self.compress(fmt, split_mb=1 if fmt == "7z" else 0)
            entries = request(dict(action="list", paths=[str(archive)]))
            names = [e["entry"]["path"] for e in entries if e["event"] == "entry"]
            self.assertIn(self.source.name + "/" + safe_name, names)
            out = self.root / ("unsafe-" + fmt)
            request(dict(action="extract", paths=[str(archive)], destination=str(out), threads=2))
            self.assertEqual((out / self.source.name / safe_name).read_bytes(), payload)
        root_file = self.root / "root\nname.txt"
        root_file.write_text("root newline")
        for fmt in ("zip", "7z"):
            archive = self.root / ("root-newline." + fmt)
            request(dict(action="compress", paths=[str(root_file)], destination=str(archive), format=fmt, level=1, threads=1, dictionary_mb=4))
            names = [e["entry"]["path"] for e in request(dict(action="list", paths=[str(archive)])) if e["event"] == "entry"]
            self.assertIn("root%0Aname.txt", names)

    def test_zip_round_trip(self): self.round_trip()
    def test_7z_round_trip(self): self.round_trip("7z")
    def test_zip_ascii_password(self):
        archive = self.round_trip(password="test-password!123")
        with zipfile.ZipFile(archive) as z:
            self.assertEqual(
                z.read(self.source.name + "/中文 空格.txt", pwd=b"test-password!123"),
                (self.source / "中文 空格.txt").read_bytes(),
            )
        unzip = subprocess.run(
            ["/usr/bin/unzip", "-P", "test-password!123", "-t", str(archive)],
            capture_output=True,
        )
        self.assertEqual(unzip.returncode, 0, unzip.stdout + unzip.stderr)
        wrong = request(
            dict(
                action="extract",
                paths=[str(archive)],
                destination=str(self.root / "wrong-pw"),
                password="wrong",
            ),
            success=False,
        )
        self.assertEqual(wrong[-1]["kind"], "password")

    def test_zip_aes256_encryption_option(self):
        archive = self.round_trip(password="中文密码🔐123", zip_encryption="aes256")
        info = subprocess.run(
            [str(ENGINE), "l", "-slt", str(archive), self.source.name + "/中文 空格.txt"],
            capture_output=True,
            text=True,
        )
        self.assertIn("AES-256", info.stdout)
        for fmt, enc in [("zip", "unknown"), ("7z", "zipcrypto")]:
            request(
                dict(
                    action="compress",
                    paths=[str(self.source)],
                    destination=str(self.root / ("invalid-enc." + fmt)),
                    format=fmt,
                    zip_encryption=enc,
                ),
                success=False,
            )

    def test_7zz_backspace_progress_stream_many_files(self):
        # 7zz -bsp1 separates progress updates with backspaces (0x08) instead of
        # newlines. Many entries must not trigger the 64 KiB line-length guard.
        many = self.root / "many-files"
        many.mkdir()
        for i in range(2500):
            (many / f"entry_{i:04d}_{'x' * 40}.txt").write_bytes(b"payload")
        archive = self.root / "many.zip"
        request(dict(action="compress", paths=[str(many)], destination=str(archive), format="zip", level=1))
        request(dict(action="test", paths=[str(archive)], threads=2))
        out = self.root / "many-out"
        request(dict(action="extract", paths=[str(archive)], destination=str(out), threads=2))
        self.assertTrue((out / "many-files" / f"entry_2499_{'x' * 40}.txt").is_file())
    def test_zip_unicode_password(self): self.round_trip(password="中文密码🔐123")
    def test_zip_unicode_password_preserves_links(self):
        link = self.source/"unicode-password-link"
        link.symlink_to("中文 空格.txt")
        self.round_trip(password="中文密码🔐123")
        restored = self.root/"restored"/self.source.name/link.name
        self.assertEqual(os.readlink(restored),"中文 空格.txt")
    def test_zstd_zip_round_trip(self):
        archive = self.round_trip(zip_method="zstd")
        with zipfile.ZipFile(archive) as z:
            self.assertTrue(all(i.compress_type == 93 for i in z.infolist() if not i.is_dir()))
    def test_zstd_zip_unicode_password(self): self.round_trip(zip_method="zstd", password="中文密码🔐123")
    def test_zstd_zip_ascii_password(self): self.round_trip(zip_method="zstd", password="test-password!123")
    def test_zstd_zip_split(self):
        (self.source/"large.bin").write_bytes(os.urandom(2*1024*1024))
        self.round_trip(zip_method="zstd", password="中文密码🔐123", split_mb=1)
    def test_store_overrides_zip_algorithm(self):
        archive = self.round_trip(zip_method="zstd", level=0)
        with zipfile.ZipFile(archive) as z:
            self.assertTrue(all(i.compress_type == 0 for i in z.infolist() if not i.is_dir()))
    def test_rejects_invalid_algorithm(self):
        for fmt, method in [("zip","unknown"),("7z","zstd")]:
            request(dict(action="compress",paths=[str(self.source)],destination=str(self.root/("invalid."+fmt)),format=fmt,zip_method=method),success=False)
    def test_overlapping_inputs(self):
        archive = self.compress(paths=[str(self.source/"中文 空格.txt"),str(self.source),str(self.source)])
        with zipfile.ZipFile(archive) as z:
            self.assertEqual(len(z.namelist()),len(set(z.namelist())))
            self.assertEqual(z.read(self.source.name+"/中文 空格.txt"),(self.source/"中文 空格.txt").read_bytes())
    def test_preserves_input_links(self):
        link = self.source/"link"
        link.symlink_to("中文 空格.txt")
        nested = self.source/"nested-link"
        nested.symlink_to("nested")
        broken = self.source/"broken"
        broken.symlink_to("missing-target")
        loop = self.source/"loop"
        loop.symlink_to(".")
        for fmt in ["zip","7z"]:
            archive = self.root/("links."+fmt)
            request(dict(action="compress",paths=[str(self.source)],destination=str(archive),format=fmt))
            entries = request(dict(action="list",paths=[str(archive)]))
            names = [e["entry"]["path"] for e in entries if e["event"] == "entry"]
            for name in ["link","nested-link","broken","loop"]:
                self.assertIn(self.source.name+"/"+name,names)
            if fmt == "zip":
                with zipfile.ZipFile(archive) as z:
                    info = z.getinfo(self.source.name+"/link")
                    self.assertEqual(stat.S_IFMT(info.external_attr >> 16),stat.S_IFLNK)
                    self.assertEqual(z.read(info),"中文 空格.txt".encode())
            out = self.root/("links-out-"+fmt)
            request(dict(action="extract",paths=[str(archive)],destination=str(out)))
            restored = out/self.source.name
            self.assertEqual(os.readlink(restored/"link"),"中文 空格.txt")
            self.assertEqual(os.readlink(restored/"nested-link"),"nested")
            self.assertEqual(os.readlink(restored/"broken"),"missing-target")
            self.assertEqual(os.readlink(restored/"loop"),".")
        top = self.root/"selected-link"
        top.symlink_to("资料 文件夹/中文 空格.txt")
        archive = self.root/"selected-link.zip"
        request(dict(action="compress",paths=[str(top)],destination=str(archive),format="zip"))
        out = self.root/"selected-link-out"
        request(dict(action="extract",paths=[str(archive)],destination=str(out)))
        self.assertEqual(os.readlink(out/"selected-link"),"资料 文件夹/中文 空格.txt")
        absolute = self.source/"absolute-link"
        absolute.symlink_to((self.source/"中文 空格.txt").resolve())
        for fmt in ["zip","7z"]:
            archive = self.root/("absolute-links."+fmt)
            request(dict(action="compress",paths=[str(self.source)],destination=str(archive),format=fmt))
            names = [e["entry"]["path"] for e in request(dict(action="list",paths=[str(archive)])) if e["event"] == "entry"]
            self.assertIn(self.source.name+"/absolute-link",names)
        for path in [link,nested,broken,loop,absolute,top]: path.unlink()
    def test_zip_unicode_preserves_modified_time(self):
        original = self.source/"中文 空格.txt"
        os.utime(original,(1700000000,1700000000))
        self.round_trip(password="中文密码123")
        restored = self.root/"restored"/self.source.name/"中文 空格.txt"
        self.assertLessEqual(abs(restored.stat().st_mtime-original.stat().st_mtime),2)
    def test_7z_unicode_header_encryption(self): self.round_trip("7z", password="中文密码🔐123", header_encryption=True)
    def test_solid_7z(self): self.round_trip("7z", solid=True, level=5)
    def test_store_zip(self): self.round_trip(level=0)
    def test_store_7z(self): self.round_trip("7z", level=0)

    def test_split_7z(self):
        (self.source/"large.bin").write_bytes(os.urandom(3*1024*1024))
        archive = self.round_trip("7z", level=0, split_mb=1)
        self.assertTrue(archive.name.endswith(".001"))
        self.assertTrue(archive.with_suffix(".003").exists())

    def test_split_zip(self):
        (self.source/"large.bin").write_bytes(os.urandom(3*1024*1024))
        self.round_trip(level=0, split_mb=1)

    def test_split_zip_unicode_password(self):
        (self.source/"large.bin").write_bytes(os.urandom(3*1024*1024))
        self.round_trip(password="中文密码123", level=0, split_mb=1)

    def test_password_failure_preserves_destination(self):
        archive = self.compress("7z", password="correct", header_encryption=True)
        out = self.root/"out"
        events = request(dict(action="extract", paths=[str(archive)], destination=str(out), password="wrong"),success=False)
        self.assertEqual(events[-1]["kind"],"password")
        self.assertFalse(out.exists())
        self.assertFalse(list(self.root.glob(".fastzip-*")))

    def test_no_overwrite(self):
        archive = self.compress()
        original = archive.read_bytes()
        request(dict(action="compress",paths=[str(self.source)],destination=str(archive),format="zip"),success=False)
        self.assertEqual(archive.read_bytes(),original)

    def test_preview_extracts_one_member(self):
        archive = self.compress()
        member = self.source.name+"/中文 空格.txt"
        out = self.root/"preview"
        result = request(dict(action="preview",paths=[str(archive)],destination=str(out),member=member))[-1]
        self.assertEqual(Path(result["output"]).read_bytes(),(self.source/"中文 空格.txt").read_bytes())
        self.assertEqual(len([p for p in out.rglob("*") if p.is_file()]),1)

    def test_merge_keeps_existing_files(self):
        archive = self.compress()
        out = self.root/"merged"; out.mkdir(); (out/self.source.name).write_text("keep me")
        request(dict(action="extract",paths=[str(archive)],destination=str(out),merge=True))
        self.assertEqual((out/self.source.name).read_text(),"keep me")
        self.assertTrue((out/(self.source.name+" (2)")).is_dir())

    def test_rejects_traversal(self):
        archive = self.root/"malicious.zip"
        with zipfile.ZipFile(archive,"w") as z: z.writestr("../escape.txt","escape")
        request(dict(action="extract",paths=[str(archive)],destination=str(self.root/"out")),success=False)
        self.assertFalse((self.root/"escape.txt").exists())

    def test_rejects_archived_children_under_symlink(self):
        archive = self.root/"link.zip"
        with zipfile.ZipFile(archive,"w") as z:
            info = zipfile.ZipInfo("folder/link"); info.create_system = 3; info.external_attr = 0o120777 << 16
            z.writestr(info,"../../outside")
            z.writestr("folder/link/escape.txt","escape")
        request(dict(action="extract",paths=[str(archive)],destination=str(self.root/"out")),success=False)

    def test_tar_and_stream_formats(self):
        for mode,ext in [("w","tar"),("w:gz","tar.gz"),("w:bz2","tar.bz2"),("w:xz","tar.xz")]:
            archive = self.root/("test."+ext)
            with tarfile.open(archive,mode) as t: t.add(self.source,arcname="files")
            out = self.root/("out-"+ext)
            entries = request(dict(action="list",paths=[str(archive)]))
            self.assertTrue(any(e.get("entry",{}).get("path","").endswith("中文 空格.txt") for e in entries))
            request(dict(action="extract",paths=[str(archive)],destination=str(out)))
            self.assertEqual((out/"files/中文 空格.txt").read_bytes(),(self.source/"中文 空格.txt").read_bytes())

    def test_rejects_recursive_output(self):
        request(dict(action="compress",paths=[str(self.source)],destination=str(self.source/"recursive.zip"),format="zip"),success=False)

    def test_lzip_raw_and_tar(self):
        for is_tar in [False,True]:
            if is_tar:
                buf = io.BytesIO()
                with tarfile.open(fileobj=buf,mode="w") as t: t.add(self.source,arcname="files")
                payload = buf.getvalue()
            else: payload = (self.source/"中文 空格.txt").read_bytes()
            compressed = lzma.compress(payload,format=lzma.FORMAT_RAW,filters=[dict(id=lzma.FILTER_LZMA1,dict_size=1<<23,lc=3,lp=0,pb=2)])
            data = b'LZIP\x01\x17'+compressed+struct.pack('<IQQ',zlib.crc32(payload),len(payload),len(compressed)+26)
            archive = self.root/("test.tar.lz" if is_tar else "test.lz"); archive.write_bytes(data)
            out = self.root/("out-lzip-tar" if is_tar else "out-lzip")
            request(dict(action="extract",paths=[str(archive)],destination=str(out)))
            file = out/"files/中文 空格.txt" if is_tar else out/"test"
            self.assertEqual(file.read_bytes(),(self.source/"中文 空格.txt").read_bytes())

    def test_7z_skips_many_vanished_files_without_sigpipe(self):
        # Removing hundreds of files mid-compression causes 7zz to emit >64 KiB
        # of `WARNING: errno=2` lines on stderr and exit with code 1. The worker
        # must drain stderr completely (no SIGPIPE) and finish with warnings.
        import shutil
        (self.source / "000_big.bin").write_bytes(os.urandom(16 * 1024 * 1024))
        transient = self.source / ("transient_workspace_" * 2)
        transient.mkdir()
        for i in range(900):
            (transient / f"item_{i:04d}_with_long_name_for_stderr_volume.md").write_text("temp")
        out = self.root / "vanished.7z"
        r = dict(
            action="compress",
            paths=[str(self.source)],
            destination=str(out),
            format="7z",
            level=5,
            threads=2,
            dictionary_mb=8,
        )
        p = subprocess.Popen(
            [CORE],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=ENV,
        )
        p.stdin.write(json.dumps(r))
        p.stdin.close()
        deadline = time.monotonic() + 5
        while not list(self.root.glob(".fastzip-*/*.7z*")) and time.monotonic() < deadline:
            time.sleep(0.01)
        shutil.rmtree(transient, ignore_errors=True)
        stdout, stderr = p.communicate(timeout=45)
        events = [json.loads(line) for line in stdout.splitlines()]
        self.assertEqual(p.returncode, 0, (events, stderr))
        self.assertEqual(events[-1]["event"], "result", events)
        warnings = [e for e in events if e.get("event") == "warning"]
        self.assertGreaterEqual(sum(e.get("count", 1) for e in warnings), 500, warnings)
        self.assertLessEqual(len(warnings), 51, warnings)
        self.assertTrue(out.is_file())
        request(dict(action="test", paths=[str(out)], threads=2))

    def test_7z_still_fails_on_unreadable_file(self):
        secret = self.source / "secret.txt"
        secret.write_text("no access")
        secret.chmod(0)
        try:
            events = request(
                dict(
                    action="compress",
                    paths=[str(self.source)],
                    destination=str(self.root / "denied.7z"),
                    format="7z",
                    level=1,
                    threads=1,
                    dictionary_mb=4,
                ),
                success=False,
            )
            self.assertIn("Permission denied", events[-1]["message"])
        finally:
            secret.chmod(0o600)

    def test_cancel_cleans_staging(self):
        self.cancel_compression("7z")

    def test_zip_cancel_cleans_staging(self):
        self.cancel_compression("zip")

    def test_zip_large_file_reports_byte_progress(self):
        # A single large payload must report intermediate progress; a
        # per-file counter cannot satisfy this contract.
        (self.source/"large.bin").write_bytes(os.urandom(32*1024*1024))
        events = request(dict(action="compress",paths=[str(self.source/"large.bin")],destination=str(self.root/"progress.zip"),format="zip",level=9))
        progress = [e["percent"] for e in events if e["event"] == "progress"]
        self.assertTrue(any(0 < p < 99 for p in progress),events)
        self.assertEqual(progress,sorted(progress))

    def cancel_compression(self, fmt):
        (self.source/"large.bin").write_bytes(os.urandom(32*1024*1024))
        out = self.root/("cancel."+fmt)
        r = dict(action="compress",paths=[str(self.source)],destination=str(out),format=fmt,level=9,threads=1,dictionary_mb=32)
        p = subprocess.Popen([CORE],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=ENV)
        p.stdin.write(json.dumps(r)); p.stdin.close()
        deadline = time.monotonic()+5
        while not list(self.root.glob(".fastzip-*")) and time.monotonic()<deadline: time.sleep(0.01)
        time.sleep(0.08)
        os.killpg(p.pid,signal.SIGTERM)
        p.wait(timeout=10)
        events = [json.loads(line) for line in p.stdout.read().splitlines()]
        self.assertEqual(events[-1]["kind"],"cancelled")
        self.assertFalse(out.exists())
        self.assertFalse(list(self.root.glob(".fastzip-*")))
        p.stdout.close(); p.stderr.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
