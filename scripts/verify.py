"""Exercise an extracted Swift package in a clean consumer before emitting a source candidate."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

from broker import exercise

from api import verify as verify_api

ROOT = Path(__file__).resolve().parents[1]
NAME = "avatcado-swift-0.1.0.zip"
LOCAL = '.package(name: "avatcado-swift", path: "../..")'
DEPENDENCY = (
    '.package(url: "https://github.com/avatcado/avatcado-swift.git", exact: "0.1.0")'
)


def check_report(report):
    if not report.is_file():
        raise RuntimeError("Missing tests")
    suites = ET.parse(report).findall("testsuite")
    tests = [case.get("name") for suite in suites for case in suite.findall("testcase")]
    if len(tests) < 28 or any(
        int(suite.get(key))
        for suite in suites
        for key in ["errors", "failures", "skipped"]
    ):
        raise RuntimeError("A required Swift test failed, was skipped or is missing")
    for name in [
        "allOperations",
        "apiContract",
        "callerCancellationStopsExchange",
        "callerCancellationStopsRetryAfter",
        "invalidEventsNeverLeakInputs",
        "overallBudgetStopsWaiting",
        "ambiguousRateLimitsCannotRepeatWrites",
        "retryAfterRequiresAnUnambiguousDelay",
        "transportCancellationCannotBecomeANetworkRetry",
        "safeErrorLinksAndCodes",
        "contradictorySourceEvidenceIsUnresolved",
        "invalidEnvelopesAndRateTotalsAreUnresolved",
        "preserveDuplicateBatchAccounting",
        "webhookManagementNeedsCompleteEvidence",
        "asyncBatchBoundsAreEnforcedBeforeDispatch",
        "unknownOptionalFieldsRemainForwardCompatible",
        "signedCallbacksRequireUsableEvidence",
    ]:
        if not any(test.startswith(name + "(") for test in tests):
            raise RuntimeError("Missing test " + name)


def source_files():
    files = [
        ROOT / "Package.swift",
        ROOT / "LICENSE",
        ROOT / "tests/fixtures/contract-v1.json",
    ]
    for folder in ("Sources", "tests"):
        files.extend((ROOT / folder).rglob("*.swift"))
    return sorted(files)


def write_package(file):
    with zipfile.ZipFile(file, "x") as archive:
        for path in source_files():
            if (
                not path.is_file()
                or path.is_symlink()
                or not path.resolve().is_relative_to(ROOT)
            ):
                raise RuntimeError("Unexpected package input")
            entry = zipfile.ZipInfo(path.relative_to(ROOT).as_posix())
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, path.read_bytes())


def extract_package(file, where):
    expected = {p.relative_to(ROOT).as_posix(): p for p in source_files()}
    with zipfile.ZipFile(file) as archive:
        if sorted(archive.namelist()) != sorted(expected) or archive.testzip():
            raise RuntimeError("Unexpected source package")
        for name, path in expected.items():
            value = archive.read(name)
            if value != path.read_bytes():
                raise RuntimeError("Stale source archive")
            destination = where / name
            destination.parent.mkdir(exist_ok=True, parents=True)
            destination.write_bytes(value)


def consumer_manifest(source):
    if source.count(LOCAL) != 1 or source.count(".package(") != 1:
        raise RuntimeError("Unexpected checkout dependency")
    return source.replace(LOCAL, '.package(path: "../avatcado-swift")')


def readme_examples(readme):
    flags = re.MULTILINE | re.DOTALL
    install = re.findall(r"^```swift-package\n(.*?)^```$", readme, flags)
    if install != [DEPENDENCY + "\n"] or readme.count(".package(") != 1:
        raise RuntimeError("Missing or stale README dependency")
    snippets = re.findall(r"^```swift\n(.*?)^```$", readme, flags)
    if len(snippets) != 3:
        raise RuntimeError("Missing or stale README examples")
    return snippets


def consume(package, app):
    shutil.copytree(
        ROOT / "Examples/Checkout",
        app,
        ignore=shutil.ignore_patterns(".build", ".swiftpm", "Package.resolved"),
    )
    manifest = app / "Package.swift"
    if (
        package.resolve() != (app.parent / "avatcado-swift").resolve()
        or package.resolve() == ROOT
    ):
        raise RuntimeError("The consumer requires a separate extracted package")
    source = consumer_manifest(manifest.read_text())
    for target in ["GatewayCheck", "TransportCheck", "READMECheck"]:
        destination = app / "Sources" / target
        destination.mkdir()
        shutil.copy(ROOT / "scripts/gateway" / (target + ".swift"), destination)
        if target == "GatewayCheck":
            shutil.copy(ROOT / "tests/Contract.swift", destination)
        if target == "READMECheck":
            snippets = readme_examples((ROOT / "README.md").read_text())
            for idx, snippet in enumerate(snippets):
                (destination / f"Example{idx}.swift").write_text(snippet)
        line = f'.executableTarget(name:"{target}",dependencies:[.product(name:"Avatcado",package:"avatcado-swift")]),'
        source = source.replace("targets: [", "targets: [\n" + line + "\n")
    manifest.write_text(source)
    env = {k: v for k, v in os.environ.items() if not k.startswith("AVATCADO_")}
    build = [
        "swift",
        "build",
        "--package-path",
        str(app),
        "-j",
        "2",
        "--disable-index-store",
        "-c",
        "release",
    ]
    subprocess.run(build, check=True, env=env)
    executables = Path(
        subprocess.check_output([*build, "--show-bin-path"], text=True, env=env).strip()
    )
    result = subprocess.run(
        [executables / "Checkout"],
        cwd=app,
        env={},
        text=True,
        stdout=subprocess.PIPE,
        check=True,
    )
    if result.stdout.strip().splitlines() != [
        "verified",
        "negative",
        "editNumber",
        "tryLater",
    ]:
        raise RuntimeError("Unexpected checkout outcomes")
    fixture = json.loads((package / "tests/fixtures/contract-v1.json").read_bytes())
    callback = next(
        case["callbacks"][0] for case in fixture["cases"] if case["id"] == "async"
    )
    (app / "body.json").write_text(callback["body"])
    (app / "headers.json").write_text(json.dumps(callback["headers"]))
    (app / "secret.txt").write_text(fixture["webhook_secret"])
    readme = subprocess.check_output(
        [executables / "READMECheck"], cwd=app, env={}, text=True
    )
    if readme.strip() != "Swift README checks passed":
        raise RuntimeError("README checks failed")
    exercise(app, executables, package / "tests/fixtures/contract-v1.json")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--out", type=Path, help="Directory for a verified Swift package archive"
    )
    args = parser.parse_args()
    subprocess.run(
        [
            "swift",
            "format",
            "lint",
            "--strict",
            "--recursive",
            "Package.swift",
            "Sources",
            "tests",
            "Examples",
            "scripts/gateway",
        ],
        check=True,
        cwd=ROOT,
    )
    subprocess.run(["bash", "scripts/test-swift.sh"], cwd=ROOT, check=True)
    check_report(ROOT / ".build/tests.xml")
    verify_api()
    with tempfile.TemporaryDirectory(prefix="swift-consumer-") as directory:
        work = Path(directory)
        candidate = work / NAME
        write_package(candidate)
        package = work / "avatcado-swift"
        extract_package(candidate, package)
        consume(package, work / "Checkout")
        print(
            "Installed Swift package, checkout, gateway, redirect and cancellation checks passed"
        )
        if args.out:
            args.out.mkdir(exist_ok=True, parents=True)
            with (args.out / NAME).open("xb") as output:
                output.write(candidate.read_bytes())
            print(NAME, hashlib.sha256(candidate.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
