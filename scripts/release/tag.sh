#!/usr/bin/env bash
# Makes the release tag: an annotated tag VERSION at COMMIT, by mecatchdev <me@catch.dev>,
# unsigned, like every release before it. With --push, also pushes it to origin.
# .github/workflows/release.yml makes it once without --push, in the job that builds the tag
# before anyone can see it, then with --push, in the job that publishes it. Tested by
# scripts/release/test.sh.
#
# The repository is public, so nothing about the machine may reach the tag. A committer in the
# environment (GIT_COMMITTER_NAME/EMAIL) beats user.name and user.email, so both are set, and
# --no-sign keeps a signing key the machine has set up (tag.gpgSign) out of the tag: an SSH
# signature carries its public key.
#
# A tag that is on origin already is never moved: the push is refused. And a dry run never
# pushes: with DRY_RUN=true (the workflow sets it for every step of a dry run), --push is
# refused before anything is made. The workflow's own conditions stop a dry run first; this is
# the guard behind them.
#
# Usage: tag.sh [--push] VERSION COMMIT
set -euo pipefail

push=no
if [ "${1:-}" = --push ]; then push=yes; shift; fi
[ $# -eq 2 ] || { echo "usage: tag.sh [--push] VERSION COMMIT" >&2; exit 2; }
version=$1 commit=$2
if [ "$push" = yes ] && [ "${DRY_RUN:-}" = true ]; then
  echo "tag.sh: this is a dry run (DRY_RUN=true), and a dry run never pushes a tag" >&2
  exit 1
fi

GIT_COMMITTER_NAME=mecatchdev GIT_COMMITTER_EMAIL=me@catch.dev \
  git -c user.name=mecatchdev -c user.email=me@catch.dev \
  tag -a --no-sign "$version" -m "$version" "$commit"
if [ "$push" = yes ]; then
  git push origin "refs/tags/$version"
fi
