#!/bin/sh
# summary: Print a file's size in bytes, then its first 32 bytes as Base64.
# args: <path>

wc -c < "$1" || exit 1
head -c 32 "$1" | base64
