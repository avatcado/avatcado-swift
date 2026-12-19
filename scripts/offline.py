"""Prepare the portable Swift gateway using pinned archives and a fixed, local-only manifest."""

import argparse
import hashlib
import json
import re
import shutil
import tarfile
import urllib.request
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
PINS = json.loads((ROOT / "scripts/linux-dependencies.json").read_text())


def archive(cache, pin):
    return cache / (pin["name"] + "-" + pin["version"] + ".tar.gz")


def check_digest(path, pin):
    if (
        path.is_symlink()
        or not path.is_file()
        or path.stat().st_size > 32 * 1024 * 1024
    ):
        raise RuntimeError("Missing or invalid source archive")
    if hashlib.sha256(path.read_bytes()).hexdigest() != pin["sha256"]:
        raise RuntimeError("Dependency digest mismatch for " + pin["name"])


def fetch(cache):
    cache.mkdir(parents=True, exist_ok=True)
    for pin in PINS:
        dest = archive(cache, pin)
        if not dest.exists():
            expected = (
                "https://codeload.github.com/apple/"
                + pin["name"]
                + "/tar.gz/"
                + pin["revision"]
            )
            if pin["url"] != expected:
                raise RuntimeError("Unexpected archive URL")
            with urllib.request.urlopen(expected, timeout=60) as response:
                data = response.read(32 * 1024 * 1024 + 1)
            if hashlib.sha256(data).hexdigest() != pin["sha256"]:
                raise RuntimeError("Downloaded bytes did not match the reviewed pin")
            with dest.open("xb") as file:
                file.write(data)
        check_digest(dest, pin)


def install_dependency(cache, destination, pin):
    path = archive(cache, pin)
    check_digest(path, pin)
    prefix = pin["name"] + "-" + pin["revision"]
    root = destination / pin["name"]
    root.mkdir(exist_ok=False)
    total = 0
    with tarfile.open(path, "r:gz") as source:
        for entry in source:
            parts = PurePosixPath(entry.name).parts
            if (
                not parts
                or parts[0] != prefix
                or ".." in parts
                or not (entry.isfile() or entry.isdir())
            ):
                raise RuntimeError("Unexpected dependency archive entry")
            if entry.isdir():
                continue
            total += entry.size
            if total > 100 * 1024 * 1024:
                raise RuntimeError("Unexpected dependency size")
            target = root.joinpath(*parts[1:])
            target.parent.mkdir(exist_ok=True, parents=True)
            with source.extractfile(entry) as contents, target.open("xb") as output:
                shutil.copyfileobj(contents, output)
            if entry.mode & 0o111:
                target.chmod(0o755)


def stage_sources(candidate, destination):
    sources = candidate / "Sources/Avatcado"
    if sources.is_symlink() or sources.parent.is_symlink() or not sources.is_dir():
        raise RuntimeError("Expected standalone Swift library sources")
    inputs = list(sources.iterdir())
    if not inputs or len(inputs) > 80:
        raise RuntimeError("Unexpected source count")
    for path in inputs:
        if (
            path.is_symlink()
            or not path.is_file()
            or path.stat().st_size > 1024 * 1024
            or not re.fullmatch(r"[a-zA-Z0-9_]+[.]swift", path.name)
        ):
            raise RuntimeError("Unexpected library source")
    library = destination / "Sources/Avatcado"
    library.mkdir(parents=True)
    for path in inputs:
        shutil.copyfile(path, library / path.name)
    runner = destination / "Sources/GatewayCheck"
    runner.mkdir()
    shutil.copyfile(
        ROOT / "scripts/gateway/Package.swift", destination / "Package.swift"
    )
    shutil.copyfile(
        ROOT / "scripts/gateway/GatewayCheck.swift", runner / "GatewayCheck.swift"
    )
    shutil.copyfile(ROOT / "tests/Contract.swift", runner / "Contract.swift")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["fetch", "stage"])
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--candidate", type=Path, default=ROOT)
    args = parser.parse_args()
    if args.action == "fetch":
        fetch(args.cache)
        return
    if not args.out:
        parser.error("stage requires a fresh --out directory")
    args.out.mkdir(parents=True, exist_ok=False)
    for pin in PINS:
        install_dependency(args.cache, args.out, pin)
    stage_sources(args.candidate, args.out / "app")
    print("Offline source tree prepared")


if __name__ == "__main__":
    main()
