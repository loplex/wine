#!/bin/bash
# Keep the latest build of a branch in a draft release, which never expires.
# There is one draft per branch; published releases are never modified.
#
# Usage: GH_REPO=<owner/repo> release.sh <branch> <commit> <run url> <file>
set -euo pipefail

BRANCH=$1 COMMIT=$2 RUN_URL=$3 FILE=$4
: "${GH_REPO:?}"
TAG="macos-$(printf %s "$BRANCH" | tr -c 'A-Za-z0-9.-' '-')"
NAME=$(basename "$FILE")
NOTES="Wine for macOS (x86_64, runs 32-bit and 64-bit programs), built from branch \`$BRANCH\`, commit $COMMIT.

Build: $RUN_URL"

[ -f "$FILE" ]

find_draft()
{
    gh api --paginate "repos/$GH_REPO/releases" \
        --jq ".[] | select(.draft and (.tag_name == \"$TAG\" or .name == \"Wine $BRANCH\")) | .id" | head -n 1
}

id=$(find_draft)
if [ -z "$id" ]; then
    id=$(gh api "repos/$GH_REPO/releases" -F draft=true -f tag_name="$TAG" \
        -f target_commitish="$COMMIT" -f name="Wine $BRANCH" -f body="$NOTES" --jq .id)
fi

# Replace an asset left over from an earlier build of the same commit.
assets() { gh api "repos/$GH_REPO/releases/$id/assets" --jq '.[] | "\(.id) \(.name)"'; }
assets | while read -r asset name; do
    if [ "$name" = "$NAME" ]; then gh api -X DELETE "repos/$GH_REPO/releases/assets/$asset"; fi
done

curl -fsS --retry 3 -o /dev/null -X POST -T "$FILE" \
    -H "Authorization: Bearer ${GH_TOKEN:-$(gh auth token)}" \
    -H "Content-Type: application/x-xz" \
    "https://uploads.github.com/repos/$GH_REPO/releases/$id/assets?name=$NAME"

# The new build is stored, older ones can go.
assets | while read -r asset name; do
    if [ "$name" != "$NAME" ]; then gh api -X DELETE "repos/$GH_REPO/releases/assets/$asset"; fi
done
# Without tag_name, GitHub would reset the tag of the draft.
gh api -X PATCH "repos/$GH_REPO/releases/$id" -F draft=true -f tag_name="$TAG" \
    -f target_commitish="$COMMIT" -f body="$NOTES" --jq '"Stored in draft release: " + .html_url'
