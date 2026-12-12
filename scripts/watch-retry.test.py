import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch


sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("watch_retry", Path(__file__).with_name("watch-retry.py"))
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)
LAUNCH = ("Failed to launch <XCUIApplicationImpl: 0x123 io.openwaters.slackwater.watchkitapp at /build/SlackwaterWatch.app>"
          " via Xcode: Timed out while launching application via Xcode.")
STOP = "Failed to terminate io.openwaters.slackwater.watchkitapp:36: Failed to terminate io.openwaters.slackwater.watchkitapp:0"


def result(cases):
    summary = {"result": "Passed", "totalTestCount": len(cases), "passedTests": 0, "failedTests": 0, "skippedTests": 0, "testFailures": []}
    children = []
    for name, status, messages in cases:
        summary[status.lower() + "Tests"] += 1
        case = {"nodeType": "Test Case", "nodeIdentifier": name, "result": status,
                "children": [{"nodeType": "Failure Message", "name": m} for m in messages]}
        children.append(case)
        if status == "Failed":
            summary["result"] = status
            summary["testFailures"].extend({"targetName": watch.TARGET, "testIdentifierString": name, "failureText": m}
                                           for m in messages)
    return summary, [{"nodeType": "UI test bundle", "name": watch.TARGET, "children": children}]


A, B, C = ("WatchUITests/test" + s + "()" for s in "ABC")
GOOD = (A, "Passed", [])
SKIP = (C, "Skipped", [])


@patch.dict(watch.os.environ, GITHUB_EVENT_NAME="pull_request")
class WatchRetryTest(unittest.TestCase):
    def run_recovery(self, original, expected, rerun, retry_status=0):
        self.reruns = []
        with tempfile.TemporaryDirectory() as directory:
            manifest = Path(directory) / "watch-expected.json"
            summary = Path(directory) / "summary"

            def xcode(args, check=False):
                self.assertIn("test-without-building", args)
                self.assertIn("platform=watchOS Simulator,id=warm", args)
                if "-enumerate-tests" in args:
                    self.assertTrue(check)
                    manifest.write_text(json.dumps({"errors": [], "values": [{"enabledTests": [
                        {"identifier": watch.TARGET + "/" + name} for name in expected]}]}))
                else:
                    self.reruns.append([s for s in args if s.startswith("-only-testing:")])
                    return watch.subprocess.CompletedProcess(args, retry_status)

            with patch.dict(watch.os.environ, GITHUB_STEP_SUMMARY=str(summary)), redirect_stdout(io.StringIO()), \
                    patch.object(watch, "Path", return_value=manifest), patch.object(watch.subprocess, "run", side_effect=xcode), \
                    patch.object(watch, "results", side_effect=[result(original), result(rerun) if rerun is not None else OSError("missing bundle")]):
                try:
                    watch.retry("warm")
                finally:
                    self.summary = summary.read_text() if summary.exists() else ""

    def test_retries_only_named_service_failures_once(self):
        initial = [GOOD, (B, "Failed", [LAUNCH]), (C, "Failed", [STOP])]
        self.run_recovery(initial, [A, B, C], [(B, "Passed", []), (C, "Passed", [])])
        self.assertEqual(self.reruns, [["-only-testing:SlackwaterWatchUITests/WatchUITests/testB",
                                       "-only-testing:SlackwaterWatchUITests/WatchUITests/testC"]])
        for name in (B, C):
            self.assertIn(f"`{watch.TARGET}/{name}` — Passed", self.summary)

    @patch.dict(watch.os.environ, GITHUB_EVENT_NAME="push")
    def test_push_retries_only_termination_failures(self):
        with self.assertRaises(ValueError):
            self.run_recovery([GOOD, (B, "Failed", [STOP, LAUNCH])], [A, B], [])
        self.assertEqual(self.reruns, [])
        original = [GOOD, (B, "Failed", [STOP]), SKIP]
        self.run_recovery(original, [A, B, C], [GOOD, (B, "Passed", []), SKIP])
        self.assertEqual(self.reruns, [["-only-testing:SlackwaterWatchUITests"]])
        for rerun, test, outcome in (
            ([GOOD, (B, "Passed", [])], C, "No recorded result"),
            ([GOOD, (B, "Skipped", []), SKIP], B, "Skipped"),
            ([(A, "Skipped", []), (B, "Passed", []), SKIP], A, "Skipped"),
        ):
            with self.subTest(rerun=rerun):
                with self.assertRaises(ValueError):
                    self.run_recovery(original, [A, B, C], rerun)
                self.assertIn(f"`{watch.TARGET}/{test}` — {outcome}", self.summary)
        with self.assertRaises(watch.subprocess.CalledProcessError):
            self.run_recovery(original, [A, B, C], [(A, "Failed", ["Assertion failed"]), (B, "Passed", []), SKIP],
                              retry_status=65)
        self.assertIn(f"`{watch.TARGET}/{A}` — Failed", self.summary)

    @patch.dict(watch.os.environ, GITHUB_EVENT_NAME="workflow_dispatch")
    def test_launch_timeout_requires_pull_request_event(self):
        with self.assertRaises(ValueError):
            self.run_recovery([GOOD, (B, "Failed", [LAUNCH])], [A, B], [])
        self.assertEqual(self.reruns, [])

    @patch.dict(watch.os.environ, GITHUB_EVENT_NAME="push")
    def test_missing_pid_requires_termination_evidence(self):
        initial = [GOOD, (B, "Failed", [STOP]), (C, "Failed", [watch.MISSING_PID])]
        self.run_recovery(initial, [A, B, C], [GOOD, (B, "Passed", []), (C, "Passed", [])])
        with self.assertRaises(ValueError):
            self.run_recovery([GOOD, (C, "Failed", [watch.MISSING_PID])], [A, C], [])
        self.assertEqual(self.reruns, [])

    def test_failed_retry_reports_each_attempted_method(self):
        initial = [GOOD, (B, "Failed", [LAUNCH]), (C, "Failed", [STOP])]
        with self.assertRaises(watch.subprocess.CalledProcessError):
            self.run_recovery(initial, [A, B, C], [(B, "Passed", []), (C, "Failed", [STOP])], retry_status=65)
        self.assertIn(f"Retrying {watch.TARGET}/{B}, {watch.TARGET}/{C} on the same watch simulator.", self.summary)
        self.assertIn(f"`{watch.TARGET}/{B}` — Passed", self.summary)
        self.assertIn(f"`{watch.TARGET}/{C}` — Failed", self.summary)
        with self.assertRaises(OSError):
            self.run_recovery(initial, [A, B, C], None)
        self.assertIn(f"`{watch.TARGET}/{B}` — No recorded result", self.summary)

    def test_refuses_empty_partial_unknown_or_mixed_first_attempt(self):
        for cases in ([], [GOOD], [GOOD, (B, "Failed", [STOP])], [GOOD, SKIP, (B, "Failed", [])],
                      [GOOD, SKIP, (B, "Failed", ["XCTAssertTrue failed - " + LAUNCH])],
                      [GOOD, SKIP, (B, "Failed", [LAUNCH, "XCTAssertEqual failed"])],
                      [GOOD, SKIP, (B, "Failed", ["Test exceeded execution time allowance of 6 minutes"])]):
            with self.subTest(cases=cases):
                with self.assertRaises(ValueError):
                    self.run_recovery(cases, [A, B, C], [])
                self.assertEqual(self.reruns, [])

    def test_requires_an_exact_passing_rerun(self):
        for rerun in ([], [GOOD], [(B, "Skipped", [])], [(B, "Failed", [STOP])], [(B, "Passed", []), GOOD]):
            with self.subTest(rerun=rerun), self.assertRaises(ValueError):
                self.run_recovery([GOOD, SKIP, (B, "Failed", [STOP])], [A, B, C], rerun)


if __name__ == "__main__":
    unittest.main()
