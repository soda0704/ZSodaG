#!/usr/bin/env bash
set -eu
cd -- "$(dirname "$0")"

notify_error() {
    printf '%s\n' "$1" >&2
    if [[ "$(uname -s)" == Darwin ]]; then
        osascript -e 'on run argv' -e 'display alert "NorthernLab" message (item 1 of argv)' -e 'end run' "$1"
    elif command -v zenity >/dev/null; then
        zenity --error --title=NorthernLab --text="$1"
    elif command -v notify-send >/dev/null; then
        notify-send NorthernLab "$1"
    fi
    exit 1
}

for python in python3 python3.14 python3.13 python3.12 python3.11; do
    if command -v "$python" >/dev/null && "$python" -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
        if [[ $# -gt 0 ]]; then
            exec "$python" -B tools/build.py "$@"
        fi
        if "$python" -c 'import tkinter' 2>/dev/null; then
            exec "$python" -B tools/launcher_desktop.py
        fi
    fi
done
notify_error 'Нужен Python 3.11+ с Tk. На macOS установите Python с python.org, на Linux проверьте пакет python3-tk. Без окна доступна команда python3 tools/build.py.'
