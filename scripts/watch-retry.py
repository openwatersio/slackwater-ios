"""Retry watch app termination failures, and launch timeouts on pull requests.

Xcode's launch and termination errors can also indicate an app startup fault.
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
    if rerun:
        if summary["result"] != "Passed" or counts["Passed"] != len(cases) or issues or messages:
            raise ValueError("Every selected watch test must pass on retry")
    elif (summary["result"] != "Failed" or not failed or not messages
          or any(not list(nodes([case], "Failure Message")) for case in cases if case["result"] == "Failed")
          or {i["targetName"] + "/" + i["testIdentifierString"] for i in issues} != set(failed)
          or not all(eligible.fullmatch(m) for m in messages + [i["failureText"] for i in issues])):
        raise ValueError("Watch failures include an assertion, an unknown error, or missing XCTest service evidence")
    return seen, failed


def retry(watch):
    seen, failed = verify(*results("build/watch.xcresult"))
    command = ["xcodebuild", "test-without-building", "-project", "Slackwater.xcodeproj", "-scheme", "SlackwaterWatch",
               "-derivedDataPath", "build/DerivedData", "-clonedSourcePackagesDirPath", "build/SourcePackages",
               "-destination", f"platform=watchOS Simulator,id={watch}", "-parallel-testing-enabled", "NO"]
    manifest = Path("build/watch-expected.json")
    subprocess.run(command + ["-only-testing:" + TARGET, "-enumerate-tests", "-test-enumeration-style", "flat",
                              "-test-enumeration-format", "json", "-test-enumeration-output-path", manifest], check=True)
    plan = json.loads(manifest.read_text())
    expected = sorted(t["identifier"] for value in plan["values"] for t in value["enabledTests"])
    if plan["errors"] or seen != expected:
        raise ValueError("Original watch run did not finish the complete set of enabled tests")
    report("Retrying " + ", ".join(failed) + " on the same watch simulator.")
    outcomes = {}
    try:
        run = subprocess.run(command + ["-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES",
                                       "-default-test-execution-time-allowance", "360", "-resultBundlePath", "build/watch-retry.xcresult"]
                             + ["-only-testing:" + test.removesuffix("()") for test in failed])
        summary, tree = results("build/watch-retry.xcresult")
        outcomes = {bundle["name"] + "/" + case["nodeIdentifier"]: case["result"]
                    for bundle in nodes(tree, "UI test bundle") for case in nodes([bundle], "Test Case")}
    finally:
        for test in failed:
            report(f"- `{test}` — {outcomes.get(test, 'No recorded result')}")
    run.check_returncode()
    passed, _ = verify(summary, tree, rerun=True)
    if passed != failed:
        raise ValueError("Retry result does not match the exact failed watch methods")


if __name__ == "__main__":
    try:
        if sys.argv[1] == "--check":
            verify(*results("build/watch.xcresult"))
        else:
            retry(sys.argv[1])
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        report(f"Watch result check failed ({exc}).")
        sys.exit(1)
