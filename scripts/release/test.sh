#!/usr/bin/env bash
# Tests for decide.sh and tag.sh. Each test makes a git repository with the three files that
# name the version, commits, tags and the list of commits CI passed on, then runs the script
# against it. CI runs this file (.github/workflows/ci.yml).
#
# Usage: scripts/release/test.sh
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)

# Git as a new machine has it: no global or system config (signing, hooks, default branch).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

# --- Fixtures -------------------------------------------------------------------------------

# new_repo: an empty repository with a main branch, in $repo.
new_repo() {
  repo=$work/$current
  git init -q -b main "$repo"
}

# versions SDKINFO [PODSPEC] [README]: the three files that name the version, in the form the
# real ones have. PODSPEC and README name SDKINFO's version unless given.
versions() {
  mkdir -p "$repo/Sources/CatchDev"
  cat > "$repo/Sources/CatchDev/SDKInfo.swift" << EOF
import Foundation

public enum SDKInfo {
    public static let name = "catchdev-apple"
    public static let version = "$1"
}
EOF
  cat > "$repo/CatchDev.podspec" << EOF
Pod::Spec.new do |spec|
  spec.name             = 'CatchDev'
  spec.version          = '${2:-$1}'
  spec.source           = {
    :git => 'https://github.com/catchdotdev/catchdev-apple.git',
    :tag => spec.version.to_s
  }
end
EOF
  cat > "$repo/README.md" << EOF
Or in \`Package.swift\`:

\`\`\`swift
.package(url: "https://github.com/catchdotdev/catchdev-apple.git", from: "${3:-$1}")
\`\`\`
EOF
}

# commit MESSAGE: commit everything. Prints the commit's SHA.
commit() {
  git -C "$repo" add -A
  git -C "$repo" commit -q --allow-empty -m "$1"
  git -C "$repo" rev-parse HEAD
}

# change MESSAGE: a commit that leaves the version alone. Prints its SHA.
change() {
  echo "$1" >> "$repo/NOTES.md"
  commit "$1"
}

# tag VERSION [COMMIT]: an annotated tag, as the releases are.
tag() { git -C "$repo" tag -a "$1" -m "$1" "${2:-HEAD}"; }

# passed SHA...: CI passed on these commits, on main.
passed() { printf '%s\n' "$@" >> "$repo.green"; }

# origin: a bare repository, as origin.
origin() {
  git init -q --bare "$repo-origin.git"
  git -C "$repo" remote add origin "$repo-origin.git"
}

# run_decide [ARG...]: decide.sh in the repository, with main as main. Sets out, err, status.
run_decide() {
  touch "$repo.green"
  status=0
  out=$(cd "$repo" && "$here/decide.sh" --main main --green "$repo.green" "$@" 2> "$repo.err") || status=$?
  err=$(cat "$repo.err")
}

fail() {
  printf '%s\n' "$1" "stdout:" "${out-}" "stderr:" "${err-}" >&2
  exit 1
}
expect() { grep -qxF -- "$1=$2" <<< "$out" || fail "expected $1=$2"; }
expect_status() { [ "$status" = "$1" ] || fail "expected exit status $1, got $status"; }
expect_check() { grep -qxF -- "- $1" <<< "$err" || fail "expected the check: $1"; }

# --- decide.sh ------------------------------------------------------------------------------

test_a_commit_without_a_bump_is_skipped() {
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  c=$(change "Fix a typo"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision skip
  expect version 0.1.6
  expect summary "0.1.6 is already tagged: nothing to release"
}

test_a_bump_is_tagged() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect version 0.1.7
  expect commit "$c"
  expect newest_tag 0.1.6
  expect summary "Release 0.1.7 at ${c:0:7}"
}

test_a_version_that_is_already_tagged_is_skipped() {
  # CI was run again on a commit that was released.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); tag 0.1.7 "$c"; passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision skip
  expect summary "0.1.7 is already tagged: nothing to release"
}

test_a_podspec_out_of_step_fails() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7 0.1.6; c=$(commit "Bump SDKInfo.swift and the README"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "CatchDev.podspec says 0.1.6 and SDKInfo.swift says 0.1.7: bump them together"
}

test_a_readme_out_of_step_fails() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7 0.1.7 0.1.6; c=$(commit "Bump SDKInfo.swift and the podspec"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "README.md installs from: \"0.1.6\" and SDKInfo.swift says 0.1.7: bump them together"
}

test_a_version_lower_than_the_newest_tag_fails() {
  new_repo
  versions 0.2.0; commit 0.2.0 > /dev/null; tag 0.2.0
  versions 0.1.9; c=$(commit "Go back to 0.1.9"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "0.1.9 is not newer than the newest tag, 0.2.0"
}

test_versions_compare_as_numbers() {
  # As text, 0.10.0 comes before 0.9.0.
  new_repo
  versions 0.9.0; commit 0.9.0 > /dev/null; tag 0.9.0
  versions 0.10.0; c=$(commit "Bump the version to 0.10.0"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect version 0.10.0
  expect newest_tag 0.9.0
}

test_a_version_that_is_not_x_y_z_fails() {
  new_repo
  versions 0.1.7-beta.1; c=$(commit "A pre-release"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "SDKInfo.swift says 0.1.7-beta.1: a release version is X.Y.Z"
}

test_a_commit_that_is_not_on_main_fails() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  git -C "$repo" checkout -q -b scratch
  versions 0.1.7; c=$(commit "Bump the version on a branch"); passed "$c"
  git -C "$repo" checkout -q main
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "${c:0:7} is not on main"
}

test_a_dry_run_from_a_branch_says_what_it_would_tag() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  git -C "$repo" checkout -q -b scratch
  versions 0.1.7; c=$(commit "Bump the version on a branch")
  run_decide --commit "$c" --dry-run
  expect_status 0
  expect decision tag
  expect version 0.1.7
  expect summary "Dry run: would tag 0.1.7 at ${c:0:7}"
  expect_check "note: ${c:0:7} is not on main (a real release refuses it)"
  [ -z "$(git -C "$repo" tag -l 0.1.7)" ] || fail "a dry run made a tag"
}

test_a_commit_whose_ci_has_not_passed_fails() {
  # A manual run with dry_run off, before CI has passed on main's head.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "CI has not passed on ${c:0:7} on main"
}

test_a_bump_whose_ci_was_cancelled_is_released_by_the_next_green_commit() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; commit "Bump the version to 0.1.7" > /dev/null # a newer push cancelled its CI
  c=$(change "A newer push"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect version 0.1.7
  expect commit "$c"
}

test_an_older_commit_is_not_tagged_once_a_newer_one_has_passed() {
  # The bump's CI passed, and so did a newer commit's before this run got its turn.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  b=$(change "A newer push"); passed "$a" "$b"
  run_decide --commit "$a"
  expect_status 0
  expect decision skip
  expect summary "${b:0:7}, newer on main, has passed CI: its run releases, not ${a:0:7}'s"
}

test_an_older_commit_is_tagged_while_no_newer_one_has_passed() {
  # The bump's CI passed just before a newer push, whose CI is still running (or failed).
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7"); passed "$a"
  change "A newer push" > /dev/null
  run_decide --commit "$a"
  expect_status 0
  expect decision tag
  expect commit "$a"
  expect_check "ok: no newer commit on main has passed CI"
}

test_the_repositorys_own_files_are_read_and_agree() {
  # This repository's SDKInfo.swift, podspec and README, as they are: decide.sh reads each.
  new_repo
  mkdir -p "$repo/Sources/CatchDev"
  cp "$root/Sources/CatchDev/SDKInfo.swift" "$repo/Sources/CatchDev/"
  cp "$root/CatchDev.podspec" "$root/README.md" "$repo/"
  c=$(commit "This repository's files, and no tags"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
}

# --- tag.sh ---------------------------------------------------------------------------------

test_a_tag_is_annotated_by_mecatchdev_and_pushed() {
  new_repo
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  origin
  # A committer in the environment beats user.name: it must not reach a public tag.
  (cd "$repo" && GIT_COMMITTER_NAME=someone GIT_COMMITTER_EMAIL=someone@example.com \
    "$here/tag.sh" 0.1.7 "$c") > "$repo.log" 2>&1 || { cat "$repo.log" >&2; fail "tag.sh failed"; }
  [ "$(git -C "$repo-origin.git" cat-file -t refs/tags/0.1.7)" = tag ] || fail "0.1.7 is not an annotated tag"
  [ "$(git -C "$repo-origin.git" rev-parse 'refs/tags/0.1.7^{commit}')" = "$c" ] || fail "0.1.7 is not at $c"
  tagger=$(git -C "$repo-origin.git" for-each-ref refs/tags/0.1.7 --format='%(taggername) %(taggeremail)')
  [ "$tagger" = "mecatchdev <me@catch.dev>" ] || fail "the tagger is $tagger"
}

test_a_tag_on_origin_is_never_moved() {
  new_repo
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  b=$(change "A newer push")
  origin
  tag 0.1.7 "$a"; git -C "$repo" push -q origin refs/tags/0.1.7; git -C "$repo" tag -d 0.1.7 > /dev/null
  if (cd "$repo" && "$here/tag.sh" 0.1.7 "$b") > /dev/null 2>&1; then fail "tag.sh pushed 0.1.7 again"; fi
  [ "$(git -C "$repo-origin.git" rev-parse 'refs/tags/0.1.7^{commit}')" = "$a" ] || fail "0.1.7 moved"
}

# --- Runner ---------------------------------------------------------------------------------

failed=0 count=0
tests=$(grep -oE '^test_[a-z0-9_]+' "${BASH_SOURCE[0]}")
for current in $tests; do
  count=$((count + 1))
  set +e
  (set -e; "$current") > "$work/$current.log" 2>&1
  result=$?
  set -e
  if [ "$result" -eq 0 ]; then
    echo "ok    $current"
  else
    echo "FAIL  $current"
    sed 's/^/      /' "$work/$current.log"
    failed=$((failed + 1))
  fi
done
echo "$((count - failed)) of $count passed"
[ "$failed" -eq 0 ]
