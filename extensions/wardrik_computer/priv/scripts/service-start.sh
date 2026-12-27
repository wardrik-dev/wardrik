#!/bin/sh
# summary: Start an app in the background in its folder, unless it already runs under the same name. Its output goes to a log beside its process ID.
# args: <name> <directory> <command> [<argument>...]

services="$HOME/.wardrik/services"
mkdir -p "$services" "$2" || exit 1
pid=$(cat "$services/$1.pid" 2>/dev/null)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then exit 0; fi
name=$1
cd "$2" || exit 1
shift 2
setsid "$@" > "$services/$name.log" 2>&1 < /dev/null &
echo $! > "$services/$name.pid"
