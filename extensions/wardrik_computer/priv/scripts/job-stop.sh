#!/bin/sh
# summary: Stop a job, with every process in its process group.
# args: <key>

pid=$(cat "$HOME/.wardrik/jobs/$1/pid") || exit 0
kill -s TERM -- "-$pid" 2>/dev/null
sleep 1
kill -s KILL -- "-$pid" 2>/dev/null
exit 0
