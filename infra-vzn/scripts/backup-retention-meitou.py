#!/usr/bin/env python3

import re
import sys
import hashlib
from pathlib import Path
from datetime import datetime

BASE = Path("/mnt/dados/backups/meitou")
APPLY = "--apply" in sys.argv

pattern = re.compile(r"meitou-(\d{8}-\d{6})\.tar\.zst")

files = []

for p in BASE.iterdir():
    match = pattern.fullmatch(p.name)
    checksum = Path(str(p) + ".sha256")

    if not match or p.is_symlink() or not p.is_file():
        continue

    if checksum.is_symlink() or not checksum.is_file():
        print("IGNORE: checksum ausente ou invalido:", p.name)
        continue

    try:
        stamp = datetime.strptime(
            match.group(1), "%Y%m%d-%H%M%S"
        )
    except ValueError:
        continue

    files.append((stamp, p))

files.sort(reverse=True)

keep = set()

def select(limit, group):
    seen = set()

    for stamp, path in files:
        key = group(stamp)

        if key in seen:
            continue

        if len(seen) >= limit:
            break

        seen.add(key)
        keep.add(path)

select(7, lambda d: d.date())
select(4, lambda d: d.isocalendar()[:2])
select(3, lambda d: (d.year, d.month))

if not keep:
    sys.exit("Nenhum backup valido encontrado.")

for p in sorted(keep):
    checksum = Path(str(p) + ".sha256")
    parts = checksum.read_text().strip().split(maxsplit=1)

    if len(parts) != 2 or parts[1] != p.name:
        sys.exit(f"Checksum invalido: {p.name}")

    digest = hashlib.sha256()

    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)

    if digest.hexdigest() != parts[0]:
        sys.exit(f"Falha de integridade: {p.name}")

    print("KEEP:", p.name)

for stamp, p in files:
    if p in keep:
        continue

    print("REMOVE:" if APPLY else "DRY-RUN:", p.name)

    if APPLY:
        p.unlink()
        Path(str(p) + ".sha256").unlink()

print("Retencao de backups finalizada.")
