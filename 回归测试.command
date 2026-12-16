#!/bin/sh
cd "$(dirname "$0")" || exit 1
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
python3 regression.py "$@"
rc=$?
if [ -t 0 ] && [ "$#" -eq 0 ]; then
    printf '\n按回车键退出 '
    read -r answer
fi
exit "$rc"
