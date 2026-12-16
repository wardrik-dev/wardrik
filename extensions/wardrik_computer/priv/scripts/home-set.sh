#!/bin/sh
# summary: Set HOME to the user's home directory where it isn't set. Runs first, in the same shell as the script a command asks for.
# args: none

if [ -z "$HOME" ] && user=$(id -un 2>/dev/null); then HOME=$(eval echo "~$user"); fi
case "$HOME" in /*) ;; *) HOME=/tmp ;; esac
export HOME
