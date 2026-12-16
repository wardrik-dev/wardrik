#!/bin/sh
# summary: Run a command with bash, or with sh where there's no bash.
# args: <command>

if command -v bash >/dev/null 2>&1; then exec bash -c "$1"; else exec sh -c "$1"; fi
