"""Prepare a separate V2 data directory. Never overwrites a nonempty destination."""
import argparse
import shutil
import sqlite3
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("source", type=Path)
parser.add_argument("destination", type=Path)
args = parser.parse_args()
source, destination = args.source.resolve(), args.destination.resolve()
if source == destination or source in destination.parents or destination in source.parents:
    parser.error("Source and destination must be separate, non-nested directories")
if not (source / "carvista.sqlite").is_file():
    parser.error("Source must contain carvista.sqlite")
if destination.exists() and any(destination.iterdir()):
    parser.error("Destination must be empty; existing files will not be overwritten")
destination.mkdir(parents=True, exist_ok=True)
# Copy media while the source service is stopped so files match the database snapshot.
for item in source.iterdir():
    if item.name in {"carvista.sqlite", "carvista.sqlite-wal", "carvista.sqlite-shm", "carvista.sqlite-journal"}:
        continue
    target = destination / item.name
    if item.is_dir():
        shutil.copytree(item, target)
    else:
        shutil.copy2(item, target)
with sqlite3.connect((source / "carvista.sqlite").as_uri() + "?mode=ro", uri=True) as original:
    with sqlite3.connect(destination / "carvista.sqlite") as copied:
        original.backup(copied)
        if copied.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
            raise RuntimeError("Copied database failed integrity_check")
print(f"V2 copy prepared: {destination}")
