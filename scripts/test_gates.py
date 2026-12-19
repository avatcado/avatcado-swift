"""Guard the candidate step against missing tests and damaged source archives."""

import json
import signal
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import verify
from offline import PINS, ROOT, install_dependency, stage_sources
from verify import check_report, extract_package

import api
from api import check_api, surface


class SafetyTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()

    def test_missing_suite(self):
        with self.assertRaises(RuntimeError):
            check_report(self.root / "missing.xml")

    def test_in_repository_checkout_uses_this_source_even_before_a_tag(self):
        manifest = (ROOT / "Examples/Checkout/Package.swift").read_text()
        self.assertIn('.package(name: "avatcado-swift", path: "../..")', manifest)
        self.assertNotIn(".package(url:", manifest)
        self.assertIn(
            "/Examples/Checkout", (ROOT / ".github/dependabot.yml").read_text()
        )

    def test_extracted_consumer_uses_only_the_installed_package(self):
        manifest = (ROOT / "Examples/Checkout/Package.swift").read_text()
        clean = verify.consumer_manifest(manifest)
        self.assertIn('.package(path: "../avatcado-swift")', clean)
        self.assertNotIn("../..", clean)
        self.assertIn(verify.DEPENDENCY, (ROOT / "README.md").read_text())
        for bad in [
            manifest + manifest,
            manifest.replace("../..", ".."),
            manifest.replace(verify.LOCAL, verify.DEPENDENCY),
        ]:
            with self.assertRaises(RuntimeError):
                verify.consumer_manifest(bad)

    def test_readme_uses_the_exact_server_dependency_for_this_release(self):
        readme = (ROOT / "README.md").read_text()
        version = verify.NAME.removeprefix("avatcado-swift-").removesuffix(".zip")
        expected = (
            f'.package(url: "https://github.com/avatcado/avatcado-swift.git", exact: "{version}")'
        )
        self.assertEqual(verify.DEPENDENCY, expected)
        self.assertNotIn("Once the release tag is available", readme)
        self.assertIn("macOS 14", readme)
        self.assertIn("Package.resolved", readme)
        self.assertIn("swift package resolve", readme)
        self.assertIn("minor release", readme)
        self.assertEqual(len(verify.readme_examples(readme)), 3)

    def test_readme_rejects_stale_ambiguous_or_misplaced_install_instructions(self):
        readme = (ROOT / "README.md").read_text()
        package = verify.DEPENDENCY
        for bad in [
            readme.replace("exact:", "from:"),
            readme.replace(package, package.replace("avatcado-swift.git", "other.git")),
            readme.replace(package, package + "\n" + package),
            readme.replace("```swift-package", "```text"),
            readme.replace(package, "") + "\n" + package,
            readme + "\n```swift\nimport Avatcado\n```\n",
        ]:
            with self.assertRaisesRegex(RuntimeError, "README"):
                verify.readme_examples(bad)

    @patch("sys.stderr")
    def test_only_linux_symbol_graph_segfault_can_retry_once(self, errors):
        output = self.root / ".build/triple/symbolgraph/Avatcado.symbols.json"
        output.parent.mkdir(parents=True)
        graph = {
            "symbols": [
                {
                    "identifier": {"precise": "1"},
                    "pathComponents": ["A"],
                    "declarationFragments": [{"spelling": "struct A"}],
                }
            ],
            "relationships": [],
        }
        (self.root / "api").mkdir()
        (self.root / "api/Avatcado.api").write_text(surface(graph))

        def dump(command, *, cwd, check):
            self.assertTrue(check)
            self.assertEqual(cwd, self.root)
            self.assertEqual(
                command[-2:], ["dump-symbol-graph", "--skip-synthesized-members"]
            )
            self.assertFalse(output.exists())
            output.write_text(json.dumps(graph))
            if command[command.index("-j") + 1] == "2":
                raise subprocess.CalledProcessError(-signal.SIGSEGV, command)

        with (
            patch.object(api, "ROOT", self.root),
            patch("sys.platform", "linux"),
            patch("subprocess.run", side_effect=dump) as run,
        ):
            api.verify()
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args.args[0][3], "1")
            errors.write.assert_called()
            (self.root / "api/Avatcado.api").write_text("different")
            with self.assertRaisesRegex(RuntimeError, "baseline"):
                api.verify()
            self.assertEqual(run.call_count, 4)

    @patch("sys.stderr")
    def test_graph_errors_do_not_accept_stale_output_or_skip_comparison(self, _errors):
        output = self.root / ".build/triple/symbolgraph/Avatcado.symbols.json"
        output.parent.mkdir(parents=True)
        crash = subprocess.CalledProcessError(-signal.SIGSEGV, ["swift"])
        for platform, result, count in [
            ("darwin", crash, 1),
            ("linux", subprocess.CalledProcessError(1, ["swift"]), 1),
            ("linux", crash, 2),
        ]:
            with (
                patch.object(api, "ROOT", self.root),
                patch("sys.platform", platform),
                patch("subprocess.run", side_effect=result) as run,
            ):
                with self.assertRaises(subprocess.CalledProcessError):
                    api.verify()
                self.assertEqual(run.call_count, count)
        output.write_text("{}")
        with (
            patch.object(api, "ROOT", self.root),
            patch("sys.platform", "linux"),
            patch("subprocess.run", side_effect=[crash, None]),
            self.assertRaisesRegex(RuntimeError, "fresh"),
        ):
            api.verify()

    def test_skipped_test(self):
        report = self.root / "tests.xml"
        report.write_text(
            '<testsuites><testsuite tests="17" errors="0" failures="0" skipped="1"/></testsuites>'
        )
        with self.assertRaises(RuntimeError):
            check_report(report)

    def test_named_safety_groups(self):
        names = [
            "allOperations",
            "apiContract",
            "callerCancellationStopsExchange",
            "callerCancellationStopsRetryAfter",
            "invalidEventsNeverLeakInputs",
            "overallBudgetStopsWaiting",
        ]
        names.extend(f"anotherTest{number}" for number in range(22))
        report = self.root / "tests.xml"
        report.write_text(
            '<testsuites><testsuite tests="28" errors="0" failures="0" skipped="0">'
            + "".join(f'<testcase name="{name}()"/>' for name in names)
            + "</testsuite></testsuites>"
        )
        with self.assertRaisesRegex(
            RuntimeError, "ambiguousRateLimitsCannotRepeatWrites"
        ):
            check_report(report)

    def test_damaged_source(self):
        file = self.root / "broken.zip"
        with zipfile.ZipFile(file, "x") as archive:
            archive.writestr("Package.swift", "broken")
        with self.assertRaises(RuntimeError):
            extract_package(file, self.root / "package")

    def test_linux_build_pins_the_reviewed_release(self):
        manifest = (ROOT / "Package.swift").read_text()
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        crypto, asn = PINS
        self.assertEqual((crypto["name"], crypto["version"]), ("swift-crypto", "5.4.0"))
        self.assertEqual((asn["name"], asn["version"]), ("swift-asn1", "1.8.1"))
        self.assertIn('swift-crypto.git", from: "5.4.0"', manifest)
        self.assertIn('swift: "6.2.1"', workflow)
        mac, boundary, linux = workflow.partition("\n  verify-linux:\n")
        self.assertTrue(boundary, "Linux needs its own pinned Swift container")
        self.assertIn("swift-actions/setup-swift@", mac)
        self.assertNotIn("setup-swift", linux)
        self.assertIn("runs-on: ubuntu-24.04", linux)
        self.assertIn("name: Swift 6.4.4 on ubuntu-24.04", linux)
        self.assertIn(
            "image: swift:6.4.4-noble@sha256:bebbd782deedca01bba833c13bc9c59fdedfe021d6ef297d257e2ea316998a64",
            linux,
        )
        self.assertIn("swift --version", linux)
        self.assertIn("6.4.4-RELEASE", linux)
        self.assertIn("apt-get install --no-install-recommends -y python3", linux)
        self.assertIn("runuser -u ubuntu", linux)
        self.assertIn('safe.directory="$GITHUB_WORKSPACE"', linux)
        self.assertNotIn("safe.directory '*'", linux)
        self.assertNotIn("--privileged", linux)
        self.assertNotIn("sudo", linux)
        self.assertIn("persist-credentials: false", linux)
        self.assertNotIn("secrets.", workflow)
        self.assertIn("permissions:\n  contents: read", workflow)
        self.assertIn("python3 -B scripts/test_gates.py", linux)
        self.assertIn("python3 -B scripts/verify.py --out", linux)
        self.assertIn("scripts/offline.py stage", linux)
        self.assertIn("swift build --package-path", linux)
        self.assertIn("candidate-${{ github.sha }}-", linux)

    def test_symbol_spellings_preserve_swift_type_identity(self):
        def one_symbol(path, precise, declaration, type_id=None):
            symbol = {
                "pathComponents": path.split("."),
                "identifier": {"precise": precise},
                "declarationFragments": [
                    {"spelling": declaration, "preciseIdentifier": type_id}
                ],
            }
            return surface({"symbols": [symbol], "relationships": []})

        for path, declaration, expected, type_id in [
            (
                "AvatcadoError.kind",
                "let kind: Kind",
                "let kind: AvatcadoError.Kind",
                "s:8Avatcado0A5ErrorV4KindO",
            ),
            (
                "BatchItem.init(from:)",
                "init(from decoder: Decoder) throws",
                "init(from decoder: any Decoder) throws",
                "s:s7DecoderP",
            ),
            (
                "JSONValue.encode(to:)",
                "func encode(to encoder: Encoder) throws",
                "func encode(to encoder: any Encoder) throws",
                "s:s7EncoderP",
            ),
        ]:
            with self.subTest(path=path):
                baseline = path + " | " + expected + "\n"
                check_api(baseline, one_symbol(path, "value", declaration, type_id))
                with self.assertRaises(RuntimeError):
                    check_api(baseline, one_symbol(path, "value", declaration, "other"))

        # Apple Swift 6.2.1 omits @Sendable in this declaration but encodes it in the identifier.
        path = "Avatcado.init(apiKey:baseURL:timeout:totalTimeout:maxRetries:maxRetryDelay:transport:onAttempt:)"
        precise = (
            "s:8AvatcadoAAV6apiKey7baseURL7timeout12totalTimeout10maxRetries0I10RetryDelay9transport"
            "9onAttemptABSS_SSs8DurationVALSiAlA13HTTPTransport_pyAA0O0VYbctKcfc"
        )
        old = "init(onAttempt: @escaping (Attempt) -> Void) throws"
        current = "init(onAttempt: @escaping @Sendable (Attempt) -> Void) throws"
        baseline = path + " | " + current + "\n"
        check_api(baseline, one_symbol(path, precise, old))
        check_api(baseline, one_symbol(path, precise, current))
        with self.assertRaises(RuntimeError):
            check_api(baseline, one_symbol(path, precise.replace("Yb", ""), old))

    def test_wrong_interface(self):
        with self.assertRaises(RuntimeError):
            check_api("struct Avatcado", "struct Other")

    def test_wrong_source_digest(self):
        dependency = self.root / "swift-crypto-5.0.0.tar.gz"
        dependency.write_bytes(b"damaged")
        with self.assertRaisesRegex(RuntimeError, "digest"):
            install_dependency(
                self.root,
                self.root / "dest",
                {"name": "swift-crypto", "version": "5.0.0", "sha256": "0" * 64},
            )

    def test_reject_linked_source(self):
        source = self.root / "Sources/Avatcado"
        source.mkdir(parents=True)
        (source / "Avatcado.swift").symlink_to(__file__)
        with self.assertRaises(RuntimeError):
            stage_sources(self.root, self.root / "stage")


if __name__ == "__main__":
    unittest.main()
