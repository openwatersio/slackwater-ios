import importlib.util
import io
import os
import subprocess
import sys
sys.dont_write_bytecode = True
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch
from pathlib import Path
import json

spec = importlib.util.spec_from_file_location("localization", Path(__file__).with_name("localization.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class Completeness(unittest.TestCase):
    def export_project(self, files):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(directory.name)
        for name in ("Slackwater", "Slackwater.xcodeproj", "TestPlans", "build"):
            Path(name).mkdir()
        Path("Slackwater.storekit").touch()
        project = {"files": files, "localizations": {"development": "en", "supported": ["en", "fr"]}}
        plutil = patch.object(subprocess, "check_output", return_value=json.dumps(project))
        plutil.start()
        self.addCleanup(plutil.stop)

    def test_comparison_strings_export_without_private_inputs(self):
        generated = Path("build/StillwellBundle.swift")
        self.export_project([{"path": "Slackwater"}, {"path": str(generated)}])

        def export(args, *, cwd, **kwargs):
            self.assertIn("STILLWELL_FLAG=STILLWELL_COMPARISON", args)
            self.assertIn("STILLWELL_EXCLUDE=", args)
            self.assertIn("[String: Data] = [:]", (cwd / generated).read_text())
            return subprocess.CompletedProcess(args, 0)

        with patch.object(subprocess, "run", side_effect=export):
            self.assertFalse(module.main(Path("cache")))
            generated.write_text("private")
            self.assertFalse(module.main(Path("cache")))
            self.assertEqual(generated.read_text(), "private")

    def test_failed_or_interrupted_export_leaves_current_work_intact(self):
        self.export_project([{"name": "App", "children": [{"name": "Sources", "children": [
            {"path": "Slackwater"}, {"path": "Extras/Standalone.swift"}, {"path": "<PRODUCTS>/Slackwater.app"},
        ]}]}])
        catalog = Path("Slackwater/Localizable.xcstrings")
        new_source = Path("Slackwater/Uncommitted.swift")
        new_source.write_text('Text("New key")')
        standalone = Path("Extras/Standalone.swift")
        standalone.parent.mkdir()
        standalone.write_text('Text("Standalone")')
        cache = Path("studio-cache").resolve()
        log = Path("build/localization-export.log")
        for interrupted in (False, True):
            with self.subTest(interrupted=interrupted):
                original = json.dumps({"sourceLanguage": "en", "strings": {"New key": {}}})
                catalog.write_text(original)

                def export(args, *, cwd, stdout, **kwargs):
                    self.assertEqual(catalog.read_text(), original)
                    self.assertEqual(json.loads((cwd / catalog).read_text())["strings"], {})
                    self.assertEqual((cwd / new_source).read_text(), new_source.read_text())
                    self.assertEqual((cwd / standalone).read_text(), standalone.read_text())
                    self.assertEqual(args[args.index("-clonedSourcePackagesDirPath") + 1], str(cache))
                    catalog.write_text(original.replace("New key", "Typed during export"))
                    if interrupted:
                        stdout.write("partial log")
                        raise KeyboardInterrupt
                    stdout.write("completed log")
                    return subprocess.CompletedProcess(args, 65)

                with patch.object(subprocess, "run", side_effect=export), redirect_stdout(io.StringIO()):
                    if interrupted:
                        with self.assertRaises(KeyboardInterrupt):
                            module.main(cache)
                    else:
                        self.assertEqual(module.main(cache), 65)
                self.assertIn("Typed during export", catalog.read_text())
                self.assertEqual(log.read_text(), "completed log")

    def test_overlapping_exports_report_their_own_completed_logs(self):
        self.export_project([{"path": "Slackwater"}])
        cache = Path("studio-cache")
        published = Path("build/localization-export.log")
        published.write_text("previous export")

        def second(args, *, stdout, **kwargs):
            stdout.write("second failed")
            stdout.flush()
            self.assertEqual(published.read_text(), "previous export")
            return subprocess.CompletedProcess(args, 2)

        def first(args, *, stdout, **kwargs):
            stdout.write("first failed")
            stdout.flush()
            with patch.object(subprocess, "run", side_effect=second), redirect_stdout(io.StringIO()) as message:
                self.assertEqual(module.main(cache), 2)
            self.assertEqual(message.getvalue().strip(), "second failed")
            self.assertEqual(published.read_text(), "second failed")
            return subprocess.CompletedProcess(args, 1)

        with patch.object(subprocess, "run", side_effect=first), redirect_stdout(io.StringIO()) as message:
            self.assertEqual(module.main(cache), 1)
        self.assertEqual(message.getvalue().strip(), "first failed")
        self.assertEqual(published.read_text(), "first failed")

    def test_shortcut_phrase_sets(self):
        key = "Tides in ${applicationName}"
        catalog = {key: {"localizations": {"ja": {"stringSet": {
            "state": "translated", "values": ["${applicationName}の潮汐", "潮汐を表示"]}}}}}
        self.assertEqual(module.check(catalog, catalog, ["ja"]),
                         ["ja: mismatched placeholders: Tides in ${applicationName}"])
        catalog[key]["localizations"]["ja"]["stringSet"]["values"] = ["${applicationName}の潮汐"]
        self.assertEqual(module.check(catalog, catalog, ["ja"]), [])

    def test_missing_plural_branch(self):
        unit = {"stringUnit": {"state": "translated", "value": "%lld alerts"}}
        catalog = {"%lld alerts": {"localizations": {
            "en": {"variations": {"plural": {"one": unit, "other": unit}}},
            "de": {"variations": {"plural": {"one": unit}}}, "ja": unit}}}
        self.assertEqual(module.check(catalog, catalog, ["de", "ja"]),
                         ["de: missing plural categories: %lld alerts (other)"])

    def test_remaining_languages_require_plural_branches(self):
        unit = {"stringUnit": {"state": "translated", "value": "%lld alerts"}}
        locales = ["da", "fi", "it", "pt-PT", "sv"]
        translations = {locale: unit for locale in locales + ["ko"]}
        translations["en"] = {"variations": {"plural": {"one": unit, "other": unit}}}
        catalog = {"%lld alerts": {"localizations": translations}}
        self.assertEqual(module.check(catalog, catalog, locales + ["ko"]),
                         [f"{locale}: missing plural categories: %lld alerts (one, other)" for locale in locales])

    def test_gaelic_requires_its_own_plural_branches(self):
        unit = {"stringUnit": {"state": "translated", "value": "%lld alerts"}}
        two = {"variations": {"plural": {"one": unit, "other": unit}}}
        catalog = {"%lld alerts": {"localizations": {"en": two, "ga": two, "gd": two}}}
        self.assertEqual(module.check(catalog, catalog, ["ga", "gd"]), [
            "ga: missing plural categories: %lld alerts (few, many, two)",
            "gd: missing plural categories: %lld alerts (few, two)"])

    def test_translations_preserve_format_arguments(self):
        key = "At %@: %lld boats"
        catalog = {key: {"localizations": {"de": {"stringUnit": {
            "state": "translated", "value": "Bei %@: %@ Boote"}}}}}
        self.assertEqual(module.check([key], catalog, ["de"]),
                         ["de: mismatched placeholders: At %@: %lld boats"])
        catalog[key]["localizations"]["de"]["stringUnit"]["value"] = "%2$lld Boote bei %1$@"
        self.assertEqual(module.check([key], catalog, ["de"]), [])

    def test_shortcut_preserves_app_name_token(self):
        key = "When is high tide in ${applicationName}"
        catalog = {key: {"localizations": {"ja": {"stringUnit": {
            "state": "translated", "value": "満潮はいつですか"}}}}}
        self.assertEqual(module.check([key], catalog, ["ja"]),
                         ["ja: mismatched placeholders: When is high tide in ${applicationName}"])

    def test_export_keys(self):
        self.assertEqual(module.source_keys(Path(__file__).parent, Path("Slackwater/Localizable.xcstrings")), {"Hello", "%lld days", "Brand"})

    def test_missing_export_fails_closed(self):
        with self.assertRaises(ValueError):
            module.source_keys(Path(__file__).parent, Path("Missing.xcstrings"))

    def test_catalog_fixtures(self):
        fixtures = json.loads(Path(__file__).with_name("localization-fixtures.json").read_text())
        for fixture in fixtures:
            with self.subTest(fixture=fixture["name"]):
                self.assertEqual(module.check(fixture["source"], fixture["catalog"], ["es-ES", "fr-CA"]), fixture["errors"])

if __name__ == "__main__":
    unittest.main()
