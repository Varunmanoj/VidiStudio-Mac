#!/usr/bin/env bash
set -e
# Report filenames only so rejected keys never appear in commit output.
if git grep --cached -I -l -E 'AIza[A-Za-z0-9_-]{35}|AQ\.[A-Za-z0-9_-]{40,}|GOCSPX-[A-Za-z0-9_-]{20,}' --; then
  echo 'Remove the Google credential from the staged files listed above.' >&2
  exit 1
else
  status=$?
  [[ $status == 1 ]] || exit "$status"
fi
