"""Keep hosted Intel Metal failures visible without tolerating other crashes."""
import os
import signal
import unittest
from pathlib import Path


def check_renderer(result, name):
    # https://github.com/actions/runner-images/issues/15251
    if (os.getenv("GITHUB_ACTIONS") == "true"
            and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.getenv("RUNNER_OS") == "macOS"
            and os.getenv("RUNNER_ARCH") == "X64"
            and result.returncode == -signal.SIGABRT
            and "MTLLoader sliceIDForDevice:" in result.stderr
            and "failed assertion `Target device architecture is nil'" in result.stderr):
        message = f"{name} skipped: hosted Intel Metal unavailable (runner-images#15251). Verify on a physical Mac before release."
        print(f"::warning::{message}", flush=True)
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a", encoding="utf-8") as summary:
            summary.write(f"- {message}\n")
        raise unittest.SkipTest(message)
