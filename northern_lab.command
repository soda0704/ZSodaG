#!/bin/bash
# Finder does not always inherit the user's interactive shell PATH.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
exec /bin/bash "$(dirname "$0")/northern_lab.sh" "$@"
