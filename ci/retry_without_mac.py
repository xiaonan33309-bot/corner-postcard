"""Runs a test run again when GitHub had no Mac for it, waiting longer each time.

GitHub ends such a job after about 15 minutes and calls the run failed. The same run is started again, so a shortage
leaves one entry in the list and not one for each try."""

import json
import os
import subprocess
import time

WAITS = (30, 60, 120)  # minutes
QUEUE = 25  # minutes in which GitHub either assigns a Mac or gives up


def gh(*arguments):
    text = subprocess.check_output(["gh", "api", *arguments], text=True, timeout=60)
    return json.loads(text) if text.strip() else None


def had_no_mac(jobs):
    ended = [job for job in jobs if job["conclusion"] in ("failure", "cancelled")]
    return bool(ended) and not any(job["runner_name"] for job in ended)


def replaced(repository, run):
    """Whether the branch has moved on, is gone, or has a newer run."""
    branch = f"repos/{repository}/git/matching-refs/heads/{run['head_branch']}"
    heads = {ref["ref"]: ref["object"]["sha"] for ref in gh(branch)}
    if heads.get(f"refs/heads/{run['head_branch']}") != run["head_sha"]:
        return True
    runs = gh("-X", "GET", f"repos/{repository}/actions/workflows/ios.yml/runs",
              "-f", f"branch={run['head_branch']}", "-f", "per_page=20")["workflow_runs"]
    return any(other["id"] > run["id"] for other in runs)


def got_mac_or_ended(path):
    """Waits until the new attempt has a Mac (True) or has ended (False)."""
    for _ in range(QUEUE):
        time.sleep(60)
        if any(job["runner_name"] for job in gh(f"{path}/jobs")["jobs"]):
            return True
        if gh(path)["status"] == "completed":
            return False
    return False


def main():
    repository = os.environ["GITHUB_REPOSITORY"]
    path = f"repos/{repository}/actions/runs/{int(os.environ['RUN_ID'])}"
    for wait in WAITS:
        run = gh(path)
        if run["status"] != "completed" or run["conclusion"] != "failure" or not had_no_mac(gh(f"{path}/jobs")["jobs"]):
            print("The run did not fail for want of a Mac: nothing to do.")
            return
        print(f"No Mac for {run['html_url']} (attempt {run['run_attempt']}). Next try in {wait} minutes.", flush=True)
        time.sleep(wait * 60)
        if gh(path)["run_attempt"] != run["run_attempt"] or replaced(repository, run):
            print("Somebody started it again, or the branch has a newer commit or run: stopping.")
            return
        gh("-X", "POST", f"{path}/rerun-failed-jobs")
        if got_mac_or_ended(path):
            print("It has a Mac now.")
            return
    print("Still no Mac after the last try. Start the run again by hand later.")


if __name__ == "__main__":
    main()
