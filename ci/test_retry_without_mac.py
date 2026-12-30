import os
import unittest
from unittest.mock import patch

import retry_without_mac as retry

NO_MAC = {"conclusion": "cancelled", "runner_name": ""}
SKIPPED = {"conclusion": "skipped", "runner_name": None}
WITH_MAC = {"conclusion": "failure", "runner_name": "GitHub Actions 1"}


class GitHub:
    """Every attempt fails; the ones in `macs` had a Mac."""

    def __init__(self, macs=(), head="abc", newer=()):
        self.attempt, self.macs, self.head, self.newer, self.starts = 1, macs, head, list(newer), 0

    def __call__(self, *arguments):
        path = next(a for a in arguments if a.startswith("repos/"))
        if path.endswith("rerun-failed-jobs"):
            self.attempt += 1
            self.starts += 1
        elif path.endswith("/jobs"):
            return {"jobs": [WITH_MAC if self.attempt in self.macs else NO_MAC, SKIPPED]}
        elif "matching-refs" in path:
            return [{"ref": "refs/heads/work", "object": {"sha": self.head}},
                    {"ref": "refs/heads/work-2", "object": {"sha": "other"}}]
        elif path.endswith("ios.yml/runs"):
            return {"workflow_runs": [{"id": i} for i in [7, *self.newer]]}
        else:
            return {"id": 7, "status": "completed", "conclusion": "failure", "run_attempt": self.attempt,
                    "head_branch": "work", "head_sha": "abc", "html_url": "run"}


class RetryTests(unittest.TestCase):
    def run_with(self, github):
        with patch.object(retry, "gh", github), patch.object(retry.time, "sleep") as sleep, \
                patch.dict(os.environ, GITHUB_REPOSITORY="a/b", RUN_ID="7"), patch("builtins.print"):
            retry.main()
        return github.starts, [c.args[0] // 60 for c in sleep.call_args_list if c.args[0] > 60]

    def test_waits_longer_each_time_and_then_stops(self):
        self.assertEqual(self.run_with(GitHub()), (3, [30, 60, 120]))

    def test_stops_once_it_has_a_mac(self):
        self.assertEqual(self.run_with(GitHub(macs=(2,))), (1, [30]))

    def test_a_failed_test_is_not_run_again(self):
        self.assertEqual(self.run_with(GitHub(macs=(1,))), (0, []))

    def test_an_outdated_run_is_left_alone(self):
        self.assertEqual(self.run_with(GitHub(head="new")), (0, [30]))
        self.assertEqual(self.run_with(GitHub(newer=(9,))), (0, [30]))


if __name__ == "__main__":
    unittest.main()
