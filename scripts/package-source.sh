#!/bin/bash
# Keep build products, user state, and local reference material out of the archive.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
python3 - <<'PY'
from zipfile import ZipFile, ZIP_DEFLATED
from pathlib import Path

base = Path("dist")
items = [Path(name) for name in (".gitignore", "README.md", "CONTRIBUTING.md", "scripts/pyproject.toml", "Package.swift", "Package.resolved")]
items.extend(Path(name) for name in ("Sources/Saurus/Success.wav", "Sources/Saurus/X11Colors.txt", "scripts/Saurus.sdef"))
for pattern in ("Sources/**/*.swift", "Sources/Saurus/*.json", "Tests/**/*.swift", "docs/**/*.md", "docs/*-LICENSE", "examples/*.lua", "examples/plugins/*.lua", "examples/*.go",
                "Resources/AppIcon/AppIcon.appiconset/*.png", "Resources/AppIcon/AppIcon.appiconset/Contents.json", "Resources/AppIcon/svg/**/*.svg",
                "docs/screenshots/*.png", "audio/*.c", "audio/*.h", "audio/*.plist", "server/*.go", "server/internal/**/*.go", "server/*.m", "server/*.lua", "server/*.terminfo", "server/go.mod", "server/go.sum", "scripts/*.sh",
                "scripts/*.py", "scripts/lab/*.py", "scripts/checks.toml", "scripts/fixtures/*.go", "scripts/*.swift", "scripts/Info.plist"):
    items.extend(sorted(Path(".").glob(pattern)))
archive = base / "Saurus-source.zip"
with ZipFile(archive, "w", ZIP_DEFLATED) as z:
    for item in items:
        if not item.is_file() or item.is_symlink():
            raise RuntimeError(item)
        z.write(item, str(Path("Saurus") / item))
with ZipFile(archive, "r") as z:
    if z.testzip() is not None:
        raise RuntimeError("Source archive verification failed")
    print(f"{archive} contains {len(z.namelist())} files.")
PY
