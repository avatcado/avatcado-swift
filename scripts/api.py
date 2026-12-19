"""Review the public Swift symbol graph as a portable, sorted text API."""

import argparse
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def surface(graph):
    symbols = graph["symbols"]
    names = {s["identifier"]["precise"]: ".".join(s["pathComponents"]) for s in symbols}
    entries = set()
    for symbol in symbols:
        path = names[symbol["identifier"]["precise"]]
        declaration = "".join(
            part["spelling"] for part in symbol["declarationFragments"]
        )
        entries.add(path + " | " + declaration)
    for relation in graph["relationships"]:
        if relation["kind"] not in {"conformsTo", "inheritsFrom"}:
            continue
        source = names.get(relation["source"])
        target = names.get(relation["target"], relation.get("targetFallback"))
        if source and target:
            normalized = target.replace("FoundationEssentials.", "Foundation.")
            entries.add(source + " | " + relation["kind"] + " " + normalized)
    if not entries:
        raise RuntimeError("The Swift symbol graph is empty")
    return "\n".join(sorted(entries)) + "\n"


def check_api(baseline, current):
    if current != baseline:
        raise RuntimeError("Public Swift API differs from the reviewed baseline")


def verify(update=False):
    subprocess.run(
        [
            "swift",
            "package",
            "-j",
            "2",
            "--disable-index-store",
            "dump-symbol-graph",
            "--skip-synthesized-members",
        ],
        cwd=ROOT,
        check=True,
    )
    (file,) = (ROOT / ".build").glob("*/symbolgraph/Avatcado.symbols.json")
    current = surface(json.loads(file.read_text()))
    baseline = ROOT / "api/Avatcado.api"
    if update:
        baseline.parent.mkdir(exist_ok=True)
        baseline.write_text(current)
    else:
        check_api(baseline.read_text(), current)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--update", action="store_true", help="Record a reviewed API change"
    )
    verify(parser.parse_args().update)
