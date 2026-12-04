#!/usr/bin/env python3
"""Installed-client check for fixed-energy LI-NEB on the packaged Morse input.

The check reads the CON output without readcon: each frame carries its
metadata as one JSON object on the second line of the frame, and no other
line of a CON frame starts with a brace.
"""

from __future__ import annotations

import json
import math
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from pathlib import Path

ANSI = re.compile(r"\x1b\[[0-9;]*m")
REFERENCE_ACTION = 36.6004
ACTION_TOLERANCE = 5e-3

LINEB_ENABLED = (
    "rginstanton fixed-energy LI-NEB",
    "LI-NEB phase-resolved counts",
    "LI-NEB rate orbit output",
    "LI-NEB measured turning point",
    "LI-NEB image Hessians and rate counts",
)
KEPT_BACKENDS = ("Metatomic", "XTB", "Serve Mode", "Fortran", "CuH2")
RGPOT_ARM = "RGPOT direct in-process (NWChemPot/CPMDPot dlopen)"


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


def feature_status(text: str, name: str) -> str:
    match = re.search(
        rf"(?m)^\s*{re.escape(name)}:\s*(enabled|disabled)\s*$",
        text,
    )
    if match is None:
        fail(f"feature line missing: {name}\n{text}")
    return match.group(1)


def check_features() -> None:
    completed = subprocess.run(
        ["eonclient", "--features"],
        check=False,
        text=True,
        capture_output=True,
    )
    if completed.returncode != 0:
        fail(completed.stdout + completed.stderr)
    text = ANSI.sub("", completed.stdout)
    for name in LINEB_ENABLED:
        status = feature_status(text, name)
        if status != "enabled":
            fail(f"{name} is {status}")
    for name in KEPT_BACKENDS:
        status = feature_status(text, name)
        if status != "enabled":
            fail(f"{name} is {status}")
    rgpot = feature_status(text, RGPOT_ARM)
    expect = "disabled" if sys.platform == "win32" else "enabled"
    if rgpot != expect:
        fail(f"{RGPOT_ARM} is {rgpot}, expected {expect}")
    print("eonclient --features includes LI-NEB and the existing backends")


def read_frames(path: Path) -> list[dict]:
    """Return the metadata object of every frame in a CON file."""
    frames: list[dict] = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        text = line.strip()
        if not text.startswith("{"):
            continue
        try:
            metadata = json.loads(text)
        except json.JSONDecodeError as err:
            fail(f"{path}:{number} metadata is not JSON: {err}")
        if not isinstance(metadata, dict) or "con_spec_version" not in metadata:
            fail(f"{path}:{number} is not a CON metadata line")
        frames.append(metadata)
    return frames


def prepare(destination: Path, beads: int) -> Path:
    packaged = Path("examples/lineb-morse")
    config_path = packaged / "config.ini"
    seed_path = packaged / "seed.con"
    if not config_path.is_file() or not seed_path.is_file():
        fail("packaged Morse input examples/lineb-morse is missing")
    destination.mkdir()
    text = config_path.read_text(encoding="utf-8")
    if beads == 0:
        written = text
    else:
        written = text.replace("beads = 0", f"beads = {beads}", 1)
        if written == text:
            fail("packaged config has no 'beads = 0' line to set the rate run")
    (destination / "config.ini").write_text(written, encoding="utf-8")
    shutil.copyfile(seed_path, destination / "seed.con")
    return destination


def run_client(directory: Path) -> None:
    completed = subprocess.run(
        ["eonclient"],
        cwd=directory,
        check=False,
        text=True,
        capture_output=True,
    )
    if completed.returncode != 0:
        sys.stderr.write(completed.stdout)
        sys.stderr.write(completed.stderr)
        fail(f"eonclient in {directory} exited {completed.returncode}")


def check_total(counts: dict) -> None:
    if counts["total"] != sum(value for phase, value in counts.items() if phase != "total"):
        fail(f"phase counts do not sum to the solver total: {counts}")


def check_path_only(root: Path) -> None:
    directory = prepare(root / "morse-path", 0)
    run_client(directory)
    path = directory / "lineb.con"
    if not path.is_file():
        fail("path-only run did not write lineb.con")
    if (directory / "lineb-orbit.con").exists():
        fail("path-only run wrote lineb-orbit.con")
    frames = read_frames(path)
    if len(frames) < 3:
        fail(f"path-only lineb.con has {len(frames)} frames")
    metadata = frames[0]
    counts = metadata["evaluation_counts"]["surface_calls"]
    if counts["rate"] != 0:
        fail(f"path-only run counted rate work: {counts}")
    check_total(counts)
    lineb = metadata["lineb"]
    if lineb.get("log_rate_over_reactant") is not None:
        fail(f"path-only rate is {lineb.get('log_rate_over_reactant')!r}")
    action = float(lineb["action"])
    if not math.isclose(action, REFERENCE_ACTION, abs_tol=ACTION_TOLERANCE, rel_tol=0):
        fail(f"path-only action {action} is outside {REFERENCE_ACTION}")
    print(f"path-only Morse action {action:.6f}, rate null, frames {len(frames)}")


def check_rate(root: Path) -> None:
    directory = prepare(root / "morse-rate", 8)
    run_client(directory)
    orbit_path = directory / "lineb-orbit.con"
    if not orbit_path.is_file():
        fail("rate run did not write lineb-orbit.con")
    band = read_frames(directory / "lineb.con")
    if not band:
        fail("rate run lineb.con has no frames")
    metadata = band[0]
    counts = metadata["evaluation_counts"]["surface_calls"]
    if counts["rate"] <= 0:
        fail(f"rate run counted no rate work: {counts}")
    check_total(counts)
    lineb = metadata["lineb"]
    if lineb.get("beads") != 8:
        fail(f"rate run beads metadata is {lineb.get('beads')!r}")
    rate = lineb.get("log_rate_over_reactant")
    if rate is None:
        fail("rate run log_rate_over_reactant is null")
    rate_value = float(rate)
    if not math.isfinite(rate_value):
        fail(f"non-finite log rate: {rate_value}")
    orbit = read_frames(orbit_path)
    if len(orbit) != 8:
        fail(f"lineb-orbit.con has {len(orbit)} frames")
    print(f"rate Morse log_rate_over_reactant {rate_value:.6f}, orbit frames {len(orbit)}")


def main() -> None:
    check_features()
    with TemporaryDirectory() as scratch:
        check_path_only(Path(scratch))
        check_rate(Path(scratch))


if __name__ == "__main__":
    main()
