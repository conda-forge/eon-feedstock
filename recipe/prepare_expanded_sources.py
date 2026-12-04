#!/usr/bin/env python3
"""Lay out expanded wrap sources the way Meson would after a fetch.

An archive extracted into ``target_directory`` does not get the wrap's
``diff_files`` or ``patch_directory``. This applies those, and only those,
and flattens a single top-level archive directory when the build tool left
it in place.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path


RGPOT_MARKERS = (
    "CppCore/rgpot/PotentialCache.hpp",
    "bool is_open()",
    "CppCore/rgpot/LennardJones/LJPot.cc",
    "row_forces",
    "CppCore/meson.build",
    "link_whole",
    "meson.build",
    "FortranRuntime.dynamic.lib",
    "CppCore/meson.build",
    "capnp_rpc_dep",
    "CppCore/rgpot/Potential.hpp",
    "result_key",
)


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)


def flatten(directory: Path, marker: str) -> None:
    if (directory / marker).exists():
        return
    if not directory.is_dir():
        fail(f"missing expanded source {directory}")
    children = [path for path in directory.iterdir()]
    directories = [path for path in children if path.is_dir()]
    files = [path for path in children if path.is_file()]
    if files or len(directories) != 1:
        fail(f"{directory} has no {marker} and is not a single archive root")
    inner = directories[0]
    if not (inner / marker).exists():
        fail(f"{inner} has no {marker}")
    for entry in inner.iterdir():
        destination = directory / entry.name
        if destination.exists():
            fail(f"cannot move {entry.name} onto {destination}")
        entry.rename(destination)
    inner.rmdir()
    if not (directory / marker).exists():
        fail(f"flatten left {directory} without {marker}")


def wrap_diff_files(wrap_path: Path) -> list[str]:
    names: list[str] = []
    for raw in wrap_path.read_text(encoding="utf-8").splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line.startswith("diff_files"):
            continue
        value = line.split("=", 1)[1]
        names.extend(part.strip() for part in value.split(",") if part.strip())
    return names


def apply_diff_files(wrap_name: str, root: Path) -> None:
    wrap_path = Path("subprojects") / wrap_name
    names = wrap_diff_files(wrap_path)
    if not names:
        fail(f"{wrap_path} lists no diff_files")
    patch_dir = Path("subprojects") / "packagefiles"
    for name in names:
        patch_path = patch_dir / name
        if not patch_path.is_file():
            fail(f"wrap {wrap_name} lists missing diff file {patch_path}")
        result = subprocess.run(
            [
                "patch",
                "--batch",
                "--forward",
                "-p1",
                "-d",
                str(root),
                "-i",
                str(patch_path.resolve()),
            ],
            text=True,
            capture_output=True,
        )
        if result.returncode != 0:
            fail(
                f"diff_files entry {name} did not apply to {root}\n"
                f"{result.stdout}\n{result.stderr}"
            )
        print(f"applied {name} to {root}")


def copy_overlay(name: str) -> None:
    source = Path("subprojects") / "packagefiles" / name
    destination = Path("subprojects") / name
    if not source.is_dir():
        fail(f"missing patch_directory {source}")
    copied = 0
    for path in source.rglob("*"):
        if not path.is_file():
            continue
        target = destination / path.relative_to(source)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
        copied += 1
    if copied == 0:
        fail(f"patch_directory {source} is empty")
    print(f"copied {copied} patch_directory files onto {destination}")


def cargo_version(path: Path) -> str:
    for line in path.read_text(encoding="utf-8").splitlines()[:20]:
        if line.startswith("version ="):
            return line.split("=", 1)[1].strip().strip('"').strip("'")
    fail(f"{path} has no version assignment")
    return ""


def require_version(path: Path, expected: str) -> None:
    found = cargo_version(path)
    if found != expected:
        fail(f"{path} version is {found}, expected {expected}")


def require_text(path: Path, needle: str) -> None:
    text = path.read_text(encoding="utf-8", errors="replace")
    if needle not in text:
        fail(f"{path} has no {needle!r} after diff_files")


def main() -> None:
    source_root = Path(os.environ.get("SRC_DIR", ".")).resolve()
    os.chdir(source_root)
    if shutil.which("patch") is None:
        fail("patch is not on PATH")

    flatten(Path("subprojects/rgpot"), "meson.build")
    flatten(Path("subprojects/readcon-core"), "Cargo.toml")
    flatten(Path("subprojects/minimage"), "Cargo.toml")
    flatten(Path("subprojects/linkcell"), "Cargo.toml")
    flatten(Path("subprojects/readcon-db"), "Cargo.toml")
    flatten(Path("subprojects/rginstanton"), "Cargo.toml")

    # Inspect the wrap lists. Patches that sit in packagefiles but are not
    # named by diff_files are not part of this source.
    apply_diff_files("rgpot.wrap", Path("subprojects/rgpot"))
    apply_diff_files("readcon-core.wrap", Path("subprojects/readcon-core"))
    copy_overlay("readcon-core")
    copy_overlay("minimage")
    copy_overlay("linkcell")
    copy_overlay("rginstanton")

    require_version(Path("subprojects/readcon-core/Cargo.toml"), "0.20.0")
    require_version(Path("subprojects/minimage/Cargo.toml"), "0.1.4")
    require_version(Path("subprojects/linkcell/Cargo.toml"), "0.3.11")
    require_version(Path("subprojects/readcon-db/Cargo.toml"), "0.1.6")
    require_version(Path("subprojects/rginstanton/Cargo.toml"), "0.1.0")
    require_text(Path("subprojects/rgpot/meson.build"), "version: '3.7.0'")
    require_text(
        Path("subprojects/readcon-core/include/readcon-core.hpp"),
        "cell_cache_{}",
    )
    markers = iter(RGPOT_MARKERS)
    for relative in markers:
        needle = next(markers)
        require_text(Path("subprojects/rgpot") / relative, needle)
    print("expanded rgpot diff_files and readcon sources are in place")


if __name__ == "__main__":
    main()
