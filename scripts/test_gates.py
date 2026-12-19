"""Guard the candidate step against missing tests and damaged source archives."""

import tempfile
import unittest
import zipfile
from pathlib import Path

from offline import PINS, ROOT, install_dependency, stage_sources
from verify import check_report, extract_package

from api import check_api, surface


class SafetyTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_missing_suite(self):
        with self.assertRaises(RuntimeError):
            check_report(self.root / "missing.xml")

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
        with self.assertRaisesRegex(RuntimeError, "ambiguousRateLimitsCannotRepeatWrites"):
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
