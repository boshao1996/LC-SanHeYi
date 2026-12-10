#!/usr/bin/env python3
"""Package a directory of theme assets into a verified .lctheme ZIP archive."""
import json
import pathlib
import sys
import zipfile

ALLOWED_EXTS = {
    ".json", ".png", ".jpg", ".jpeg", ".heic", ".gif",
    ".mp4", ".mov", ".ttf", ".otf", ".mp3", ".aac", ".wav", ".m4a",
}
STORE_EXTS = {".png", ".jpg", ".jpeg", ".heic", ".mp4", ".mov", ".mp3", ".aac", ".m4a"}

src_dir = pathlib.Path(sys.argv[1]).resolve()
out_file = pathlib.Path(sys.argv[2]).resolve()
out_file.parent.mkdir(parents=True, exist_ok=True)

manifest_path = src_dir / "manifest.json"
assert manifest_path.is_file(), f"Missing manifest.json in {src_dir}"
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
assert "name" in manifest and "formatVersion" in manifest

files = sorted(p for p in src_dir.rglob("*") if p.is_file())
with zipfile.ZipFile(out_file, "w") as zf:
    for f in files:
        rel = f.relative_to(src_dir).as_posix()
        ext = f.suffix.lower()
        assert ext in ALLOWED_EXTS, f"Disallowed extension in theme pack: {rel}"
        comp = zipfile.ZIP_STORED if ext in STORE_EXTS else zipfile.ZIP_DEFLATED
        zf.write(f, arcname=rel, compress_type=comp)

print(f"Packed {len(files)} files into {out_file} ({out_file.stat().st_size} bytes)")
