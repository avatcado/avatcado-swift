"""Review the public Swift symbol graph as a portable, sorted text API."""

import argparse
import json
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


# Swift 6.2 expands these names and omits @Sendable in the declaration text.
# Swift 6.4 uses the source spellings. Only restore reviewed types identified
# by the compiler, so lookalikes and a non-Sendable callback still fail the gate.
SENDABLE_INITIALIZER = (
    "s:8AvatcadoAAV6apiKey7baseURL7timeout12totalTimeout10maxRetries0I10RetryDelay9transport"
    "9onAttemptABSS_SSs8DurationVALSiAlA13HTTPTransport_pyAA0O0VYbctKcfc"
)


def declaration_text(symbol):
    parts = symbol["declarationFragments"]
    text = "".join(part["spelling"] for part in parts)
    types = {part.get("preciseIdentifier") for part in parts}
    if symbol["identifier"]["precise"] == SENDABLE_INITIALIZER:
        return text.replace(
            "onAttempt: @escaping (", "onAttempt: @escaping @Sendable ("
        )
    if "s:8Avatcado0A5ErrorV4KindO" in types and text == "let kind: Kind":
        return "let kind: AvatcadoError.Kind"
    if "s:s7DecoderP" in types and text == "init(from decoder: Decoder) throws":
        return "init(from decoder: any Decoder) throws"
    if "s:s7EncoderP" in types and text == "func encode(to encoder: Encoder) throws":
        return "func encode(to encoder: any Encoder) throws"
    return text


def surface(graph):
    symbols = graph["symbols"]
    names = {s["identifier"]["precise"]: ".".join(s["pathComponents"]) for s in symbols}
    entries = set()
    for symbol in symbols:
        path = names[symbol["identifier"]["precise"]]
        entries.add(path + " | " + declaration_text(symbol))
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
    outputs = "*/symbolgraph/Avatcado.symbols.json"
    build = ROOT / ".build"
    for jobs in ("2", "1"):
        # A crashed planner can leave an incomplete graph behind.
        for stale in build.glob(outputs):
            if stale.is_symlink() or not stale.resolve().is_relative_to(ROOT):
                raise RuntimeError("Unexpected symbol graph location")
            stale.unlink()
        try:
            subprocess.run(
                [
                    "swift",
                    "package",
                    "-j",
                    jobs,
                    "--disable-index-store",
                    "dump-symbol-graph",
                    "--skip-synthesized-members",
                ],
                cwd=ROOT,
                check=True,
            )
            break
        except subprocess.CalledProcessError as error:
            if (
                sys.platform != "linux"
                or jobs != "2"
                or error.returncode != -signal.SIGSEGV
            ):
                raise
            print(
                "SwiftPM crashed on Linux. Retrying symbol extraction once with one job.",
                file=sys.stderr,
            )
    graphs = list(build.glob(outputs))
    if (
        len(graphs) != 1
        or graphs[0].is_symlink()
        or not graphs[0].resolve().is_relative_to(ROOT)
    ):
        raise RuntimeError("Expected one fresh Avatcado symbol graph")
    file = graphs[0]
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
