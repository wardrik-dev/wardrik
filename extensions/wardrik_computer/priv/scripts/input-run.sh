#!/bin/sh
# summary: Read the size of the input, then that many bytes of base64 from standard input, which set the command's environment variables. Then run the command, with no standard input.
# args: <command> [<argument>...]

IFS= read -r size || exit 125
variables=$(head -c "$size" | base64 -d) || exit 125
eval "$variables"
exec "$@" < /dev/null
