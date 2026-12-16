#!/bin/sh
# summary: Upload a file with one PUT request. Needs curl.
# args: <path> <URL> <header>...

path=$1
url=$2
shift 2
if ! command -v curl >/dev/null 2>&1; then echo "Sharing needs curl, which isn't installed here. Install it and try again."; exit 1; fi
count=$#
while [ "$count" -gt 0 ]; do
  set -- "$@" -H "$1"
  shift
  count=$((count - 1))
done
curl --silent --show-error --fail --max-time 300 --upload-file "$path" "$@" "$url"
