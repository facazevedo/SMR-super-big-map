"""Read evidence from a single retail game's stdout or engine log."""

import argparse
import json
import re
import struct
from pathlib import Path


RECORD = re.compile(
    r"\bSBM_RETAIL_V1 snapshot (?P<revision>\d+) (?P<event>map_change|save_loaded) "
    r"(?P<map>[A-Za-z0-9_.-]+) (?P<layer>Surface|Underground) "
    r"(?P<width>\d+) (?P<height>\d+) (?P<sectors>\d+) "
    r"(?P<capture>SBMRetail-[A-Za-z0-9_.-]+\.png|unavailable|failed|blocked)\s*$"
)
PNG_HEADER = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
PNG_END = b"\x00\x00\x00\x00IEND\xae\x42\x60\x82"


def parse_snapshots(lines, revision):
    snapshots = []
    for line in lines:
        match = RECORD.search(line)
        if match is None:
            continue
        record = match.groupdict()
        for field in ("revision", "width", "height", "sectors"):
            record[field] = int(record[field])
        if record["revision"] == revision:
            snapshots.append(record)
    return snapshots


def png_dimensions(path):
    try:
        with path.open("rb") as image:
            header = image.read(24)
            if len(header) != 24 or not header.startswith(PNG_HEADER):
                return None
            image.seek(-len(PNG_END), 2)
            if image.read() != PNG_END:
                return None
    except FileNotFoundError:
        return None
    width, height = struct.unpack(">II", header[16:])
    return (width, height) if width and height else None


def report(log, appdata, revision):
    with log.open(encoding="utf-8-sig", errors="replace") as lines:
        snapshots = parse_snapshots(lines, revision)
    for snapshot in snapshots:
        capture = snapshot["capture"]
        if capture.endswith(".png"):
            path = appdata / capture
            size = png_dimensions(path)
            if size:
                snapshot["screenshot"] = str(path.resolve())
                snapshot["screenshot_size"] = size
            else:
                snapshot["capture"] = "missing_or_invalid"
    return snapshots


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--appdata", required=True, type=Path)
    parser.add_argument("--revision", required=True, type=int)
    parser.add_argument("--require-capture", action="store_true")
    args = parser.parse_args()
    try:
        snapshots = report(args.log, args.appdata, args.revision)
    except OSError as exc:
        parser.exit(2, f"could not read retail probe evidence: {exc}\n")
    print(json.dumps(snapshots, indent=2))
    if not snapshots or (args.require_capture and not any("screenshot" in row for row in snapshots)):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
