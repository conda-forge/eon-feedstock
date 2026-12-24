#!/usr/bin/env python3
"""Stop Meson from passing C warning flags to flang.

Meson's LLVM flang compiler inherits Clang's compiler-check arguments.
flang 22 rejects those C diagnostic options, so the Fortran sanity check
fails. Override the check arguments on the flang compiler classes so they
keep only the no-optimization flags.
"""

from __future__ import annotations

import importlib.util
import os
import shutil
from pathlib import Path


MARKER = "FEEDSTOCK_FLANG_CHECK_ARGS"

OVERRIDE = '''
    def get_compiler_check_args(self, mode: CompileCheckMode) -> T.List[str]:
        # FEEDSTOCK_FLANG_CHECK_ARGS
        # Clang's -Werror=... check flags are C diagnostics that flang rejects.
        return self.get_no_optimization_args()

'''


def candidates() -> list[Path]:
    found: list[Path] = []
    spec = importlib.util.find_spec("mesonbuild")
    if spec and spec.origin:
        found.append(Path(spec.origin).resolve().parent / "compilers" / "fortran.py")
    meson = shutil.which("meson")
    if meson:
        exe = Path(meson).resolve()
        for parent in exe.parents:
            for rel in (
                Path("Lib") / "site-packages" / "mesonbuild" / "compilers" / "fortran.py",
                Path("lib") / "site-packages" / "mesonbuild" / "compilers" / "fortran.py",
            ):
                found.append(parent / rel)
            lib = parent / "lib"
            if lib.is_dir():
                found.extend(lib.glob("python*/site-packages/mesonbuild/compilers/fortran.py"))
            libw = parent / "Lib"
            if libw.is_dir():
                found.extend(libw.glob("site-packages/mesonbuild/compilers/fortran.py"))
    for key in ("BUILD_PREFIX", "PREFIX"):
        prefix = os.environ.get(key)
        if not prefix:
            continue
        root = Path(prefix)
        for rel in (
            Path("Lib") / "site-packages" / "mesonbuild" / "compilers" / "fortran.py",
            Path("Library") / "lib" / "site-packages" / "mesonbuild" / "compilers" / "fortran.py",
            Path("lib") / "site-packages" / "mesonbuild" / "compilers" / "fortran.py",
        ):
            found.append(root / rel)
        for base in (root / "lib", root / "Lib"):
            if base.is_dir():
                found.extend(base.glob("python*/site-packages/mesonbuild/compilers/fortran.py"))
    unique: list[Path] = []
    seen: set[Path] = set()
    for path in found:
        resolved = path.resolve() if path.exists() else path
        if path.is_file() and resolved not in seen:
            seen.add(resolved)
            unique.append(path)
    return unique


def patch(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print(f"already patched {path}")
        return
    if "CompileCheckMode" not in text:
        raise SystemExit(f"{path}: CompileCheckMode is not imported")
    for cls in ("ClassicFlangFortranCompiler", "LlvmFlangFortranCompiler"):
        header = f"class {cls}("
        start = text.find(header)
        if start < 0:
            raise SystemExit(f"{path}: {cls} is missing")
        next_method = text.find("\n    def ", text.find("def __init__", start) + 1)
        if next_method < 0:
            raise SystemExit(f"{path}: cannot find insertion point in {cls}")
        text = text[: next_method + 1] + OVERRIDE + text[next_method + 1 :]
    # Conda hardlinks package files into the package cache.
    tmp = path.with_name(path.name + ".feedstock-tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)
    print(f"patched {path}")


def main() -> None:
    paths = candidates()
    if not paths:
        raise SystemExit("mesonbuild/compilers/fortran.py was not found")
    for path in paths:
        patch(path)


if __name__ == "__main__":
    main()
