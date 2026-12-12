#!/bin/bash
# Store a build in a new draft release, which never expires (unlike artifacts).
#
# Usage: GH_REPO=<owner/repo> release.sh <branch> <commit> <run number> <run url> <file>
set -euo pipefail

BRANCH=$1 COMMIT=$2 RUN=$3 RUN_URL=$4 FILE=$5
SLUG=$(printf %s "$BRANCH" | tr -c 'A-Za-z0-9.-' '-')

# The tag is only created if the draft gets published.
gh release create "macos-$SLUG-$RUN" "$FILE" --draft --target "$COMMIT" \
    --title "Wine $BRANCH, build $RUN ($(date -u +%Y-%m-%d))" \
    --notes "Wine for macOS (x86_64, runs 32-bit and 64-bit programs), built from branch \`$BRANCH\`, commit $COMMIT.

Build: $RUN_URL"
