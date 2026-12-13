#!/usr/bin/env bash
# Tests for decide.sh, tag.sh and verify.sh. Each test makes a git repository with the two
# files that name the version, commits, tags and the list of commits CI passed on, then runs
# the script against it. The tests of verify.sh resolve with Swift Package Manager from a
# local repository (file://). Where swift or jq is missing they are skipped, unless
# REQUIRE_SWIFT=1, which makes that a failure. CI runs this file with REQUIRE_SWIFT=1
# (.github/workflows/ci.yml): the release workflow's last job needs Swift on that same image.
#
# Usage: scripts/release/test.sh [PATTERN]   (the tests whose names match PATTERN, or all)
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
  repo=$current
  git init -q -b main "$repo"
}

# versions SDKINFO [README]: the files that name the version, in the form the real ones have.
# README names SDKINFO's version unless given. The changelog's newest entry is SDKINFO's.
versions() {
  mkdir -p "$repo/Sources/CatchDev"
  cat > "$repo/Sources/CatchDev/SDKInfo.swift" << EOF
import Foundation

public enum SDKInfo {
    public static let name = "catchdev-apple"
    public static let version = "$1"
}
EOF
  cat > "$repo/README.md" << EOF
Or in \`Package.swift\`:

\`\`\`swift
.package(url: "https://github.com/catchdotdev/catchdev-apple.git", from: "${2:-$1}")
\`\`\`
EOF
  changelog "## $1 (2026-01-01)" "- Something an app's team would notice."
}

# changelog LINE...: CHANGELOG.md with these lines under its title.
changelog() {
  { printf '%s\n' "# Changelog" ""; printf '%s\n' "$@"; } > "$repo/CHANGELOG.md"
}

# package VERSION [unsafe]: a Swift package whose SDKInfo.swift names VERSION, in a repository
# named catchdev-apple, the name Swift Package Manager knows it by. With unsafe, its target
# has unsafeFlags, which a root package may have and a dependency may not.
package() {
  repo=$current/catchdev-apple
  git init -q -b main "$repo"
  local settings=''
  if [ "${2:-}" = unsafe ]; then settings=', swiftSettings: [.unsafeFlags(["-Onone"])]'; fi
  cat > "$repo/Package.swift" << EOF
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CatchDev",
    products: [.library(name: "CatchDev", targets: ["CatchDev"])],
    targets: [.target(name: "CatchDev"$settings)]
)
EOF
  versions "$1"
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

# tag NAME [COMMIT]: an annotated tag, as the releases are.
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

# needs_swift: the verify.sh tests need Swift Package Manager and jq. Without them a test is
# skipped (the runner counts exit 77 as a skip), or fails where REQUIRE_SWIFT=1.
needs_swift() {
  if command -v swift > /dev/null 2>&1 && command -v jq > /dev/null 2>&1; then return 0; fi
  if [ "${REQUIRE_SWIFT:-}" = 1 ]; then fail "swift or jq is missing, and REQUIRE_SWIFT=1 requires both"; fi
  exit 77
}

fail() {
  printf '%s\n' "$1" "stdout:" "${out-}" "stderr:" "${err-}" >&2
  exit 1
}
expect() { grep -qxF -- "$1=$2" <<< "$out" || fail "expected $1=$2"; }
expect_status() { [ "$status" = "$1" ] || fail "expected exit status $1, got $status"; }
expect_check() { grep -qxF -- "- $1" <<< "$err" || fail "expected the check: $1"; }

# --- decide.sh: what is released -------------------------------------------------------------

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

test_a_version_tagged_with_a_v_is_skipped() {
  # Someone tagged it by hand, as v0.1.7: Swift Package Manager resolves 0.1.7 to that tag.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); tag v0.1.7 "$c"
  d=$(change "A newer push"); passed "$d"
  run_decide --commit "$d"
  expect_status 0
  expect decision skip
  expect summary "0.1.7 is already tagged, as v0.1.7: nothing to release"
}

test_a_readme_out_of_step_fails() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7 0.1.6; c=$(commit "Bump SDKInfo.swift alone"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "README.md installs from: \"0.1.6\" and SDKInfo.swift says 0.1.7: bump them together"
}

test_a_readme_without_a_from_line_fails() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; echo "Install the latest version." > "$repo/README.md"
  c=$(commit "Bump the version and drop the install line"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "README.md has no from: line for catchdev-apple"
}

test_a_second_readme_line_out_of_step_fails() {
  # Every install line counts, not just the first.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7
  echo '.package(url: "https://github.com/catchdotdev/catchdev-apple.git", from: "0.1.6")' >> "$repo/README.md"
  c=$(commit "Bump the version and one of two install lines"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "README.md installs from: \"0.1.6\" and SDKInfo.swift says 0.1.7: bump them together"
}

test_a_version_that_is_not_x_y_z_fails() {
  new_repo
  versions 0.1.7-beta.1; c=$(commit "A pre-release"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "SDKInfo.swift says 0.1.7-beta.1: a release version is X.Y.Z"
}

# --- decide.sh: the changelog -----------------------------------------------------------------

test_notes_still_under_unreleased_are_not_released() {
  # The version was raised and got its heading, and the notes stayed where they were merged.
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  versions 0.2.0
  changelog "## Unreleased" "" "- The new thing." "" "## 0.2.0 (2026-02-01)" "" "## 0.1.6 (2026-01-01)" "- Older."
  c=$(commit "Bump the version to 0.2.0"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary 'CHANGELOG.md still has a "## Unreleased" section: give its notes the heading "## 0.2.0 (the date)" in the commit that raises the version'
}

test_an_unreleased_section_fails_a_release_wherever_it_is() {
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  for lines in '## Unreleased|- New.|## 0.1.7 (2026-02-01)|- Fix.' '## 0.1.7 (2026-02-01)|- Fix.|## unreleased|- New.' '##  Unreleased|## 0.1.7'; do
    versions 0.1.7
    IFS='|' read -r -a parts <<< "$lines"
    changelog "${parts[@]}"
    c=$(commit "Bump the version to 0.1.7: $lines"); passed "$c"
    run_decide --commit "$c"
    expect_status 1
    grep -q '^summary=CHANGELOG.md still has a "## Unreleased" section' <<< "$out" || fail "expected the Unreleased refusal for: $lines"
  done
}

test_the_changelogs_newest_entry_is_the_version() {
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  versions 0.1.7
  changelog "## 0.1.6 (2026-01-01)" "- Older."
  c=$(commit "Bump the version, not the changelog"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect summary 'CHANGELOG.md begins with "## 0.1.6 (2026-01-01)" and SDKInfo.swift says 0.1.7: the newest entry must be "## 0.1.7 (the date)"'

  # 0.1.70 is not 0.1.7.
  changelog "## 0.1.70 (2026-02-01)" "- New."
  c=$(commit "A heading for another version"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
}

test_an_empty_entry_is_not_released() {
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  versions 0.1.7
  changelog "## 0.1.7 (2026-02-01)" "" "   " "## 0.1.6 (2026-01-01)" "- Older."
  c=$(commit "Bump the version to 0.1.7"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect summary 'CHANGELOG.md has nothing under "## 0.1.7": say what the release changes'

  # The last entry of the file, with nothing after its heading.
  changelog "## 0.1.7"
  c=$(commit "Only a heading"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect summary 'CHANGELOG.md has nothing under "## 0.1.7": say what the release changes'
}

test_a_commit_without_a_changelog_is_not_released() {
  new_repo
  versions 0.1.7; rm "$repo/CHANGELOG.md"
  c=$(commit "No changelog"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
}

test_unreleased_notes_after_a_release_are_no_failure() {
  # The usual state of main between two releases: the version is tagged, and what was merged
  # since waits under Unreleased.
  new_repo
  versions 0.1.6; commit "Bump the version to 0.1.6" > /dev/null; tag 0.1.6
  changelog "## Unreleased" "- Merged, and waiting." "## 0.1.6 (2026-01-01)" "- Older."
  c=$(commit "Add a feature"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision skip
}

# --- decide.sh: against the newest tag --------------------------------------------------------

test_a_version_lower_than_the_newest_tag_fails() {
  new_repo
  versions 0.2.0; commit 0.2.0 > /dev/null; tag 0.2.0
  versions 0.1.9; c=$(commit "Go back to 0.1.9"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "0.1.9 is not newer than the newest tag, 0.2.0"
}

test_a_lower_major_fails() {
  new_repo
  versions 1.0.0; commit 1.0.0 > /dev/null; tag 1.0.0
  versions 0.9.10; c=$(commit "Go back to 0.9.10"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "0.9.10 is not newer than the newest tag, 1.0.0"
}

test_the_next_patch_minor_or_major_is_tagged() {
  for next in 0.1.7 0.2.0 1.0.0; do
    current=${current%/*}/$next
    mkdir -p "$current"
    new_repo
    versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
    versions "$next"; c=$(commit "Bump the version to $next"); passed "$c"
    run_decide --commit "$c"
    expect_status 0
    expect decision tag
    expect version "$next"
    expect_check "ok: $next comes next after 0.1.6"
  done
}

test_a_version_that_skips_ahead_fails() {
  # Typos of 0.1.7, 0.2.0 or 1.0.0. Released, each would lock out every smaller version.
  for typo in 0.1.60 0.16.0 1.1.6 6.1.0; do
    current=${current%/*}/$typo
    mkdir -p "$current"
    new_repo
    versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
    versions "$typo"; c=$(commit "Bump the version to $typo"); passed "$c"
    run_decide --commit "$c"
    expect_status 1
    expect decision fail
    expect summary "$typo skips ahead of 0.1.6, after which come 0.1.7, 0.2.0 or 1.0.0: to release $typo on purpose, run Release by hand on main with allow_version_jump"
  done
}

test_allow_version_jump_allows_a_jump_but_never_a_lower_version() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.3.0; c=$(commit "Jump to 0.3.0"); passed "$c"
  run_decide --commit "$c" --allow-version-jump
  expect_status 0
  expect decision tag
  expect version 0.3.0
  expect_check "note: 0.3.0 skips ahead of 0.1.6, and goes out anyway, as allow_version_jump asks"
  versions 0.1.5; d=$(commit "Go back to 0.1.5"); passed "$d"
  run_decide --commit "$d" --allow-version-jump
  expect_status 1
  expect summary "0.1.5 is not newer than the newest tag, 0.1.6"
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

test_the_newest_tag_is_the_highest_version_not_the_last_listed() {
  # git lists 0.10.0 before 0.9.0.
  new_repo
  versions 0.9.0; commit 0.9.0 > /dev/null; tag 0.9.0
  versions 0.10.0; commit 0.10.0 > /dev/null; tag 0.10.0
  versions 0.10.1; c=$(commit "Bump the version to 0.10.1"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect newest_tag 0.10.0
}

test_a_v_tag_counts_as_a_version() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6; tag v0.2.0
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); passed "$c"
  run_decide --commit "$c"
  expect_status 1
  expect decision fail
  expect summary "0.1.7 is not newer than the newest tag, v0.2.0"
}

test_a_version_tagged_both_ways_is_named_by_its_plain_tag() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6; tag v0.1.6
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect newest_tag 0.1.6
}

test_tags_that_are_not_versions_are_ignored() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null
  tag 0.1.6; tag latest; tag 9.9.9-rc.1; tag release-2.0.0; tag v3
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7"); passed "$c"
  run_decide --commit "$c"
  expect_status 0
  expect decision tag
  expect newest_tag 0.1.6
}

# --- decide.sh: where the commit is -----------------------------------------------------------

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

test_a_newer_green_commit_counts_when_a_merge_brought_it_in() {
  # Someone with main still at the bump made a commit, pulled (a merge whose first parent is
  # theirs) and pushed: the newer commit that passed CI is now the merge's second parent.
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  b=$(change "A newer push")
  git -C "$repo" checkout -q -b local "$a"
  echo local > "$repo/LOCAL.md"; commit "A commit made before pulling" > /dev/null
  git -C "$repo" merge -q --no-ff -m "Merge main" main
  git -C "$repo" checkout -q main; git -C "$repo" merge -q --ff-only local
  passed "$a" "$b"
  run_decide --commit "$a"
  expect_status 0
  expect decision skip
  expect summary "${b:0:7}, newer on main, has passed CI: its run releases, not ${a:0:7}'s"
}

test_a_dry_run_notes_a_newer_green_commit() {
  new_repo
  versions 0.1.6; commit 0.1.6 > /dev/null; tag 0.1.6
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  b=$(change "A newer push"); passed "$a" "$b"
  run_decide --commit "$a" --dry-run
  expect_status 0
  expect decision tag
  expect_check "note: ${b:0:7}, newer on main, has passed CI (a real release skips ${a:0:7})"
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
  # This repository's SDKInfo.swift and README, as they are: decide.sh reads both.
  new_repo
  mkdir -p "$repo/Sources/CatchDev"
  cp "$root/Sources/CatchDev/SDKInfo.swift" "$repo/Sources/CatchDev/"
  cp "$root/README.md" "$root/CHANGELOG.md" "$repo/"
  c=$(commit "This repository's files, and no tags"); passed "$c"
  run_decide --commit "$c"
  # Between two releases the changelog holds notes that wait for their version: as it stands,
  # the commit is no release, and that is the one thing in the way. Otherwise it is one.
  if grep -q '^## Unreleased' "$root/CHANGELOG.md"; then
    expect_status 1
    grep -q '^summary=CHANGELOG.md still has a "## Unreleased" section' <<< "$out" || fail "expected the Unreleased refusal"
  else
    expect_status 0
    expect decision tag
  fi
}

# --- tag.sh -----------------------------------------------------------------------------------

test_a_tag_is_annotated_by_mecatchdev_and_pushed() {
  new_repo
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  origin
  # A committer in the environment beats user.name: it must not reach a public tag. DRY_RUN is
  # as the workflow sets it for a real run.
  (cd "$repo" && GIT_COMMITTER_NAME=someone GIT_COMMITTER_EMAIL=someone@example.com DRY_RUN=false \
    "$here/tag.sh" --push 0.1.7 "$c") > "$repo.log" 2>&1 || { cat "$repo.log" >&2; fail "tag.sh failed"; }
  [ "$(git -C "$repo-origin.git" cat-file -t refs/tags/0.1.7)" = tag ] || fail "0.1.7 is not an annotated tag"
  [ "$(git -C "$repo-origin.git" rev-parse 'refs/tags/0.1.7^{commit}')" = "$c" ] || fail "0.1.7 is not at $c"
  tagger=$(git -C "$repo-origin.git" for-each-ref refs/tags/0.1.7 --format='%(taggername) %(taggeremail)')
  [ "$tagger" = "mecatchdev <me@catch.dev>" ] || fail "the tagger is $tagger"
}

test_a_tag_is_at_the_commit_it_names_not_head() {
  new_repo
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  change "A newer push" > /dev/null
  (cd "$repo" && "$here/tag.sh" 0.1.7 "$a") > /dev/null 2>&1 || fail "tag.sh failed"
  [ "$(git -C "$repo" rev-parse 'refs/tags/0.1.7^{commit}')" = "$a" ] || fail "0.1.7 is not at $a"
}

test_a_tag_is_never_signed_even_when_git_is_set_to_sign() {
  # A machine set up to sign every tag with an SSH key: the signature would carry the key.
  new_repo
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  ssh-keygen -q -t ed25519 -N '' -C someone@example.com -f "$repo.key"
  export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=tag.gpgSign GIT_CONFIG_VALUE_0=true
  export GIT_CONFIG_KEY_1=gpg.format GIT_CONFIG_VALUE_1=ssh
  export GIT_CONFIG_KEY_2=user.signingKey GIT_CONFIG_VALUE_2="$repo.key"
  # The setup signs a tag that git makes without tag.sh, so the check below means something.
  git -C "$repo" tag -a control -m control "$c"
  git -C "$repo" cat-file -p refs/tags/control | grep -q 'BEGIN SSH SIGNATURE' || fail "the setup signs nothing: the test proves nothing"
  (cd "$repo" && "$here/tag.sh" 0.1.7 "$c") > "$repo.log" 2>&1 || { cat "$repo.log" >&2; fail "tag.sh failed"; }
  if git -C "$repo" cat-file -p refs/tags/0.1.7 | grep -q 'SIGNATURE'; then fail "tag.sh signed the tag"; fi
}

test_without_push_the_tag_stays_here() {
  new_repo
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  origin
  (cd "$repo" && "$here/tag.sh" 0.1.7 "$c") > /dev/null 2>&1 || fail "tag.sh failed"
  [ -n "$(git -C "$repo" tag -l 0.1.7)" ] || fail "no tag here"
  [ -z "$(git -C "$repo-origin.git" tag -l 0.1.7)" ] || fail "tag.sh pushed without --push"
}

test_a_dry_run_never_pushes_a_tag() {
  # The guard behind the workflow's: if a dry run ever reached the push, tag.sh refuses it,
  # before it makes anything.
  new_repo
  versions 0.1.7; c=$(commit "Bump the version to 0.1.7")
  origin
  if (cd "$repo" && DRY_RUN=true "$here/tag.sh" --push 0.1.7 "$c") > "$repo.log" 2>&1; then
    fail "tag.sh pushed in a dry run"
  fi
  grep -qF "a dry run never pushes a tag" "$repo.log" || { cat "$repo.log" >&2; fail "tag.sh failed for another reason"; }
  [ -z "$(git -C "$repo-origin.git" tag -l 0.1.7)" ] || fail "the tag reached origin"
  [ -z "$(git -C "$repo" tag -l 0.1.7)" ] || fail "tag.sh made the tag before refusing"
}

test_a_tag_on_origin_is_never_moved() {
  new_repo
  versions 0.1.7; a=$(commit "Bump the version to 0.1.7")
  b=$(change "A newer push")
  origin
  tag 0.1.7 "$a"; git -C "$repo" push -q origin refs/tags/0.1.7; git -C "$repo" tag -d 0.1.7 > /dev/null
  if (cd "$repo" && "$here/tag.sh" --push 0.1.7 "$b") > /dev/null 2>&1; then fail "tag.sh pushed 0.1.7 again"; fi
  [ "$(git -C "$repo-origin.git" rev-parse 'refs/tags/0.1.7^{commit}')" = "$a" ] || fail "0.1.7 moved"
}

# --- verify.sh --------------------------------------------------------------------------------

test_verify_resolves_the_tag_as_a_dependency() {
  needs_swift
  package 0.1.7; c=$(commit "Bump the version to 0.1.7"); tag 0.1.7 "$c"
  "$here/verify.sh" "$current/consumer" "file://$repo" 0.1.7 "$c" > "$repo.log" 2>&1 || { cat "$repo.log" >&2; fail "verify.sh failed"; }
  grep -qF "Verified: a new package resolved 0.1.7 from file://$repo to ${c:0:7}" "$repo.log" || { cat "$repo.log" >&2; fail "no Verified line"; }
}

test_verify_refuses_unsafe_flags_that_a_root_package_allows() {
  needs_swift
  package 0.1.7 unsafe; c=$(commit "Bump the version to 0.1.7"); tag 0.1.7 "$c"
  # CI builds the package as the root package, where unsafeFlags are allowed.
  (cd "$repo" && swift package --cache-path "$repo.spm/cache" --config-path "$repo.spm/config" \
    --security-path "$repo.spm/security" describe > /dev/null 2>&1) || fail "the package does not load even as the root package"
  if "$here/verify.sh" "$current/consumer" "file://$repo" 0.1.7 "$c" > "$repo.log" 2>&1; then
    fail "verify.sh passed a package that loads only as the root package"
  fi
  grep -qF "the package does not load as a dependency at 0.1.7" "$repo.log" || { cat "$repo.log" >&2; fail "verify.sh failed for another reason"; }
}

test_verify_refuses_a_tag_at_another_commit() {
  needs_swift
  package 0.1.7; a=$(commit "Bump the version to 0.1.7"); tag 0.1.7 "$a"
  b=$(change "A newer push")
  if "$here/verify.sh" "$current/consumer" "file://$repo" 0.1.7 "$b" > "$repo.log" 2>&1; then
    fail "verify.sh passed a tag at another commit"
  fi
  grep -qF "resolved to $a, not $b" "$repo.log" || { cat "$repo.log" >&2; fail "verify.sh failed for another reason"; }
}

test_verify_refuses_a_tag_whose_sdk_reports_another_version() {
  needs_swift
  package 0.1.6; c=$(commit "The version is still 0.1.6"); tag 0.1.7 "$c"
  if "$here/verify.sh" "$current/consumer" "file://$repo" 0.1.7 "$c" > "$repo.log" 2>&1; then
    fail "verify.sh passed an SDK that reports 0.1.6 at 0.1.7"
  fi
  grep -qF "the SDK resolved at 0.1.7 reports version 0.1.6" "$repo.log" || { cat "$repo.log" >&2; fail "verify.sh failed for another reason"; }
}

test_a_missing_swift_is_skipped_here_and_fails_where_required() {
  # This file run again with a PATH that has what the runner needs, and no swift or jq.
  local bin=$current.bin tool only='^test_verify_resolves_the_tag_as_a_dependency$'
  mkdir -p "$bin"
  for tool in dirname mktemp rm grep mkdir sed cat; do ln -s "$(command -v "$tool")" "$bin/$tool"; done
  status=0
  out=$(PATH=$bin REQUIRE_SWIFT='' /bin/bash "$here/test.sh" "$only" 2>&1) || status=$?
  expect_status 0
  grep -qxF "skip  test_verify_resolves_the_tag_as_a_dependency (needs swift and jq)" <<< "$out" || fail "expected a skip"
  status=0
  out=$(PATH=$bin REQUIRE_SWIFT=1 /bin/bash "$here/test.sh" "$only" 2>&1) || status=$?
  expect_status 1
  grep -qxF "FAIL  test_verify_resolves_the_tag_as_a_dependency" <<< "$out" || fail "expected a failure"
  grep -qF "swift or jq is missing, and REQUIRE_SWIFT=1 requires both" <<< "$out" || fail "expected the reason"
}

# --- Runner -----------------------------------------------------------------------------------

failed=0 skipped=0 count=0
tests=$(grep -oE '^test_[a-z0-9_]+' "${BASH_SOURCE[0]}" | grep -E -- "${1:-.}" || true)
for name in $tests; do
  count=$((count + 1))
  current=$work/$name
  mkdir -p "$current"
  set +e
  (set -e; current=$current/run; "$name") > "$work/$name.log" 2>&1
  result=$?
  set -e
  if [ "$result" -eq 0 ]; then
    echo "ok    $name"
  elif [ "$result" -eq 77 ]; then
    echo "skip  $name (needs swift and jq)"
    skipped=$((skipped + 1))
  else
    echo "FAIL  $name"
    sed 's/^/      /' "$work/$name.log"
    failed=$((failed + 1))
  fi
done
echo "$((count - failed - skipped)) of $count passed, $skipped skipped"
[ "$failed" -eq 0 ]
