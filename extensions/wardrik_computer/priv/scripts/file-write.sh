#!/bin/sh
# summary: Read the size of the input, then that many bytes of base64 from standard input, and write them decoded to the file, creating its folders and replacing what was there.
# args: <path>

IFS= read -r size || exit 1
mkdir -p "$(dirname "$1")" || exit 1
head -c "$size" | base64 -d > "$1.part" && mv "$1.part" "$1"
