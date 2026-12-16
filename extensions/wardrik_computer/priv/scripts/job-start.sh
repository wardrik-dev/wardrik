#!/bin/sh
# summary: Run a job's command, and keep its process ID and exit status in the job's directory.
# args: <job directory> <command>

echo $$ > "$1/pid"
if command -v bash >/dev/null 2>&1; then bash -c "$2"; else sh -c "$2"; fi
echo $? > "$1/status.new"
mv "$1/status.new" "$1/status"
