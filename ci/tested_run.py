"""Finds a full run of ios.yml that passed on exactly the files checked out here, so that a release does not test the
same files again. Prints it and writes `run` to the step's outputs; empty when there is none, and then the release
runs the tests itself."""

import json
import os
import subprocess


def gh(path):
    return json.loads(subprocess.check_output(["gh", "api", path], text=True, timeout=60))


def main():
    repository = os.environ["GITHUB_REPOSITORY"]
    files = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], text=True).strip()
    runs = gh(f"repos/{repository}/actions/workflows/ios.yml/runs?status=success&per_page=30")["workflow_runs"]
    found = ""
    for run in runs:
        # A run of only some tests, or of a fork's own workflow file, says nothing about a release.
        if run["display_title"] != "iOS build and tests: all" or run["event"] != "workflow_dispatch":
            continue
        if run["head_repository"]["full_name"] != repository:
            continue
        if gh(f"repos/{repository}/git/commits/{run['head_sha']}")["tree"]["sha"] == files:
            found = str(run["id"])
            print(f"The same files passed all tests in {run['html_url']}")
            break
    else:
        print("No full test run has passed on these files: they are tested now.")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"run={found}\n")


if __name__ == "__main__":
    main()
