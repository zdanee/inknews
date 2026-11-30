#!/usr/bin/env python3
"""Build Ink News for the Xteink X4 / X4 Pro (stock XTOS "Licorice" firmware).

    python3 build.py                     # set up, then build dist/inknews.xtapp
    python3 build.py --install /media/SD # ... and copy it to the reader's SD card root
    python3 build.py --test              # ... and run the tests in the inkemu emulator first
    python3 build.py --latest            # use the newest packer instead of the pinned one

What it does, all inside this folder:
  1. creates a virtual environment in .venv/ and installs what the packer needs
     (cryptography, pillow; with --test also inkemu and pytest);
  2. downloads the packer (xtpack.py and its two helpers, MIT licensed) from
     github.com/omer-faruq-xteink/touch-licorice-apps into .packer/, pinned to a known commit;
  3. packs inknews/ into dist/inknews.xtapp, encrypted for the reader's public device key, which
     the packer carries. No account, key or secrets.json is needed: Ink News uses no API keys.

Needs Python 3.9+ and internet access for the first run.
"""
import argparse
import os
import shutil
import subprocess
import sys
import urllib.request
import venv
from pathlib import Path

ROOT = Path(__file__).resolve().parent
VENV = ROOT / ".venv"
PACKER = ROOT / ".packer"
APP = ROOT / "inknews"
DIST = ROOT / "dist"

REPO = "https://raw.githubusercontent.com/omer-faruq-xteink/touch-licorice-apps"
PINNED = "00dedf9d079089085925cbc69389080d8ad37cba"   # the packer version Ink News was built with
PACKER_FILES = ["xtpack.py", "tools/vendor/xtapp.py", "tools/vendor/mksd.py"]
DEPS = ["cryptography", "pillow"]
TEST_DEPS = ["inkemu", "pytest"]


def venv_python():
    return VENV / ("Scripts/python.exe" if os.name == "nt" else "bin/python")


def ensure_venv(with_tests):
    """Create .venv and install the dependencies (once); return its python."""
    py = venv_python()
    if not py.exists():
        print("* creating .venv/")
        venv.EnvBuilder(with_pip=True).create(VENV)
    marker = VENV / (".deps-test" if with_tests else ".deps")
    if not marker.exists():
        pkgs = DEPS + (TEST_DEPS if with_tests else [])
        print("* installing " + ", ".join(pkgs))
        subprocess.run([str(py), "-m", "pip", "install", "--quiet", "--upgrade", "pip"], check=True)
        subprocess.run([str(py), "-m", "pip", "install", "--quiet", *pkgs], check=True)
        marker.touch()
    return py


def ensure_packer(latest):
    """Download the packer files into .packer/ (again when the wanted version changes)."""
    ref = "main" if latest else PINNED
    stamp = PACKER / ".ref"
    if stamp.exists() and stamp.read_text().strip() == ref and not latest:
        return PACKER / "xtpack.py"
    print(f"* downloading the packer ({'latest' if latest else 'commit ' + PINNED[:7]})")
    for rel in PACKER_FILES:
        dest = PACKER / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(f"{REPO}/{ref}/{rel}", timeout=60) as r:
            dest.write_bytes(r.read())
    stamp.write_text(ref)
    return PACKER / "xtpack.py"


def main():
    ap = argparse.ArgumentParser(description="Build (and optionally test / install) Ink News.")
    ap.add_argument("--install", metavar="DIR", help="copy the package to this folder (the reader's SD card root, in USB mode)")
    ap.add_argument("--test", action="store_true", help="run the emulator tests before packing")
    ap.add_argument("--latest", action="store_true", help="use the newest packer (if a firmware update rotated the device key)")
    args = ap.parse_args()

    py = ensure_venv(args.test)
    if args.test:
        print("* running the tests")
        subprocess.run([str(py), "-m", "pytest", "-q", str(ROOT / "tests")], check=True, cwd=ROOT)

    xtpack = ensure_packer(args.latest)
    DIST.mkdir(exist_ok=True)
    out = DIST / "inknews.xtapp"
    print("* packing")
    subprocess.run([str(py), str(xtpack), str(APP), "-o", str(out)], check=True)
    print(f"* built {out.relative_to(ROOT)} ({out.stat().st_size // 1024} KB)")

    if args.install:
        target = Path(args.install).expanduser()
        if not target.is_dir():
            sys.exit(f"not a folder: {target} (is the reader connected in USB mode?)")
        shutil.copy2(out, target / out.name)
        print(f"* copied to {target / out.name}: eject the reader, then install it from All Files")
    else:
        print("  next: copy it to the reader's SD card root, or run again with --install <SD folder>")


if __name__ == "__main__":
    main()
