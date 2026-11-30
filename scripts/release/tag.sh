#!/usr/bin/env bash
# Tags COMMIT with VERSION and pushes the tag to origin: an annotated tag, by
# mecatchdev <me@catch.dev>, like every release before it. Run by .github/workflows/release.yml
# when decide.sh says tag; tested by scripts/release/test.sh.
#
# The repository is public, so the tagger is set here rather than taken from the machine. A
# committer identity in the environment (GIT_COMMITTER_NAME/EMAIL) beats user.name and
# user.email, so both are set.
#
# A tag that is on origin already is never moved: the push is refused.
#
# Usage: tag.sh VERSION COMMIT
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: tag.sh VERSION COMMIT" >&2; exit 2; }
version=$1 commit=$2

GIT_COMMITTER_NAME=mecatchdev GIT_COMMITTER_EMAIL=me@catch.dev \
  git -c user.name=mecatchdev -c user.email=me@catch.dev \
  tag -a "$version" -m "$version" "$commit"
git push origin "refs/tags/$version"
