"""Retry the watch suite after app termination failures on main.

Pull requests retry only the affected methods after launch or termination errors.
Xcode's errors can also indicate an app lifecycle fault.
An upstream simulator report awaits maintainer follow-up.
"""
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path


TARGET = "SlackwaterWatchUITests"
APP = r"io\.openwaters\.slackwater\.watchkitapp"
TERMINATION = re.compile(rf"Failed to terminate {APP}:\d+: Failed to terminate {APP}:\d+")
MISSING_PID = "Application 'io.openwaters.slackwater.watchkitapp' does not have a process ID"
SERVICE = re.compile(
    rf"Failed to launch <XCUIApplicationImpl: [^>\n]+ {APP} at [^>\n]+> via Xcode: "
    rf"Timed out while launching application via Xcode\.|{TERMINATION.pattern}"
)


def nodes(roots, kind):
    for node in roots:
        if node["nodeType"] == kind:
            yield node
        yield from nodes(node.get("children", []), kind)


def results(bundle):
    def read(kind):
        return json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", bundle]))

    return read("summary"), read("tests")["testNodes"]


def report(message):
    print(message, flush=True)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a", encoding="utf-8") as summary:
            print(message, file=summary)


def verify(summary, tree, *, rerun=False):
    bundles = list(nodes(tree, "UI test bundle"))
    if len(bundles) != 1 or bundles[0]["name"] != TARGET:
        raise ValueError("Missing watch test bundle")
    cases = list(nodes(bundles, "Test Case"))
    seen = sorted(TARGET + "/" + case["nodeIdentifier"] for case in cases)
    counts = Counter(case["result"] for case in cases)
    reported = {status: summary[status.lower() + "Tests"] for status in ("Passed", "Failed", "Skipped")}
    if (len(set(seen)) != len(cases) or len(cases) != summary["totalTestCount"] or not counts["Passed"]
            or counts.keys() - reported.keys() or any(counts[s] != value for s, value in reported.items())):
        raise ValueError("Incomplete watch test results")
    failed = sorted(TARGET + "/" + case["nodeIdentifier"] for case in cases if case["result"] == "Failed")
    issues = summary["testFailures"]
    messages = [n["name"] for n in nodes(tree, "Failure Message")]
    eligible = SERVICE if os.environ.get("GITHUB_EVENT_NAME") == "pull_request" else TERMINATION
    # After XCTest fails to terminate the app, a subsequent launch can lose its PID.
    # Require the termination evidence in both xcresult views before qualifying that error.
    failure_texts = [i["failureText"] for i in issues]
    terminated = all(any(TERMINATION.fullmatch(m) for m in view) for view in (messages, failure_texts))
    if rerun:
        if summary["result"] != "Passed" or counts["Failed"] or issues or messages:
            raise ValueError("Watch retry did not pass")
    elif (summary["result"] != "Failed" or not failed or not messages
          or any(not list(nodes([case], "Failure Message")) for case in cases if case["result"] == "Failed")
          or {i["targetName"] + "/" + i["testIdentifierString"] for i in issues} != set(failed)
          or not all(eligible.fullmatch(m) or (terminated and m == MISSING_PID) for m in messages + failure_texts)):
        raise ValueError("Watch failures include an assertion, an unknown error, or missing XCTest service evidence")
    skipped = {TARGET + "/" + case["nodeIdentifier"] for case in cases if case["result"] == "Skipped"}
    return seen, failed, skipped


def retry(watch):
    seen, failed, initially_skipped = verify(*results("build/watch.xcresult"))
    command = ["xcodebuild", "test-without-building", "-project", "Slackwater.xcodeproj", "-scheme", "SlackwaterWatch",
               "-derivedDataPath", "build/DerivedData", "-clonedSourcePackagesDirPath",
               os.environ.get("SLACKWATER_SOURCE_PACKAGES") or "build/SourcePackages",
               "-destination", f"platform=watchOS Simulator,id={watch}", "-parallel-testing-enabled", "NO"]
    manifest = Path("build/watch-expected.json")
    subprocess.run(command + ["-only-testing:" + TARGET, "-enumerate-tests", "-test-enumeration-style", "flat",
                              "-test-enumeration-format", "json", "-test-enumeration-output-path", manifest], check=True)
    plan = json.loads(manifest.read_text())
    expected = sorted(t["identifier"] for value in plan["values"] for t in value["enabledTests"])
    if plan["errors"] or seen != expected:
        raise ValueError("Original watch run did not finish the complete set of enabled tests")
    if os.environ.get("GITHUB_EVENT_NAME") == "pull_request":
        selected, allowed_skips = failed, set()
        selectors = ["-only-testing:" + test.removesuffix("()") for test in failed]
        report("Retrying " + ", ".join(failed) + " on the same watch simulator.")
    else:
        # A test can fail to terminate the app instance left behind by the preceding method.
        selected, allowed_skips = expected, initially_skipped
        selectors = ["-only-testing:" + TARGET]
        report("Retrying the complete watch suite on the same simulator.")
    outcomes = {}
    try:
        run = subprocess.run(command + ["-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES",
                                       "-default-test-execution-time-allowance", "360", "-resultBundlePath", "build/watch-retry.xcresult"]
                             + selectors)
        summary, tree = results("build/watch-retry.xcresult")
        outcomes = {bundle["name"] + "/" + case["nodeIdentifier"]: case["result"]
                    for bundle in nodes(tree, "UI test bundle") for case in nodes([bundle], "Test Case")}
    finally:
        unexpected = {test for test, outcome in outcomes.items()
                      if outcome != "Passed" and (outcome != "Skipped" or test not in allowed_skips)}
        missing = set(selected) - outcomes.keys() if outcomes else set()
        for test in sorted(set(failed) | unexpected | missing):
            report(f"- `{test}` — {outcomes.get(test, 'No recorded result')}")
    run.check_returncode()
    retried, _, skipped = verify(summary, tree, rerun=True)
    if retried != selected or skipped - allowed_skips:
        raise ValueError("Retry did not run every selected watch method without adding skips")


if __name__ == "__main__":
    try:
        if sys.argv[1] == "--check":
            verify(*results("build/watch.xcresult"))
        else:
            retry(sys.argv[1])
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        report(f"Watch result check failed ({exc}).")
        sys.exit(1)
