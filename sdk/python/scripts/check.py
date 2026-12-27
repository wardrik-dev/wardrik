"""Run every check at once, and print the output of those that fail.

uv run scripts/check.py
"""

import subprocess
import sys

CHECKS = [
    ["scripts/generate.py", "--check"],
    ["-m", "ruff", "check", "."],
    ["-m", "ruff", "format", "--check", "."],
    ["-m", "mypy"],
    ["-m", "pytest", "-q"],
]


def main() -> None:
    running = [
        subprocess.Popen(
            [sys.executable, *check], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
        )
        for check in CHECKS
    ]
    failed = False
    for check, process in zip(CHECKS, running, strict=True):
        output, _ = process.communicate()
        print(f"{'failed' if process.returncode else 'ok':>6}  {' '.join(check)}")
        if process.returncode:
            failed = True
            print(output)
    sys.exit(failed)


if __name__ == "__main__":
    main()
