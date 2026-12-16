#!/bin/sh
# summary: Print a file as Base64, unless it's too large.
# args: <path> <most bytes>

size=$(wc -c < "$1") || exit 1
if [ "$size" -gt "$2" ]; then echo "$1 has $size bytes. The most is $2."; exit 1; fi
base64 < "$1"
