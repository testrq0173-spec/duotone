#!/bin/bash
# publish.sh <version> <file>: adds the file to that version's release, making it if the
# other app's build hasn't. WHATSNEW.md is what the apps show as new.
set -euo pipefail
tag="v$1"
if ! gh release view "$tag" >/dev/null 2>&1; then
  gh release create "$tag" --target "$GITHUB_SHA" --title "Duotone $1" --notes-file WHATSNEW.md || gh release view "$tag" >/dev/null
fi
gh release upload "$tag" "$2" --clobber
