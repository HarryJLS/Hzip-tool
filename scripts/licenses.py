"""Bundle dependency notices and the upstream license files."""
import json
from pathlib import Path
import subprocess
import sys

metadata = json.loads(subprocess.check_output(["cargo","metadata","--locked","--format-version=1","--manifest-path","core/Cargo.toml"]))
parts = ["Hzip-tool — third-party notices\n\n7-Zip 26.06 is a separate bundled executable.\nCopyright (c) Igor Pavlov. See 7zip-License.txt.\nSource: https://github.com/ip7z/7zip/releases/tag/26.06\n\nmacOS system libarchive is dynamically linked; no libarchive binary is redistributed.\n"]
system_license = Path("vendor/libarchive-COPYING.txt")
if system_license.exists(): parts.append(system_license.read_text())
for package in sorted(metadata["packages"],key=lambda p:p["name"]):
    if not package.get("source"): continue
    parts.append(f"\n{'='*60}\n{package['name']} {package['version']}\nLicense: {package.get('license')}\nSource: {package.get('repository') or package.get('homepage') or 'https://crates.io/crates/'+package['name']}\n")
    directory = Path(package["manifest_path"]).parent
    files = [p for p in directory.iterdir() if p.is_file() and p.name.upper().startswith(("LICENSE","LICENCE","COPYING"))]
    for path in sorted(files):
        try: parts.append("\n"+path.name+"\n"+path.read_text())
        except UnicodeDecodeError: pass
Path(sys.argv[1]).write_text("\n".join(parts))
