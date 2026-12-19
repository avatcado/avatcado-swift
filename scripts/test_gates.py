"""Guard the candidate step against missing tests and damaged source archives."""

import tempfile
import unittest
import zipfile
from pathlib import Path

from offline import PINS, ROOT, install_dependency, stage_sources
from verify import check_report, extract_package

from api import check_api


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
        self.assertIn('swift: "6.4.4"', workflow)
        self.assertIn('swift: "6.2.1"', workflow)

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
