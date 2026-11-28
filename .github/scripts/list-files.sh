#!/usr/bin/env bash
# Print the repo's shell scripts or PHP files, one per line:
#   list-files.sh shell   *.sh, or a shebang that runs sh/bash
#   list-files.sh php     *.php, or a shebang that runs php
# Chosen by shebang so a new script (or a launcher split into sh + .php) is
# linted without editing the workflows. Must run under macOS's /bin/bash 3.2.
set -euo pipefail
kind=${1:?usage: list-files.sh shell|php}
case "$kind" in
  shell) ext=sh  re='^#!.*[/[:space:]](ba)?sh([[:space:]]|$)' ;;
  php)   ext=php re='^#!.*[/[:space:]]php([[:space:]]|$)' ;;
  *) echo "usage: list-files.sh shell|php" >&2; exit 2 ;;
esac
cd "$(git rev-parse --show-toplevel)"
git ls-files --cached --others --exclude-standard | while IFS= read -r f; do
  [ -f "$f" ] || continue
  if [[ "$f" == *."$ext" ]]; then echo "$f"; continue; fi
  first=$(head -n 1 "$f" 2>/dev/null || true)
  if [[ "$first" =~ $re ]]; then echo "$f"; fi
done
