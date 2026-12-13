#!/usr/bin/env bash
# Decides whether a commit is a release. Run by .github/workflows/release.yml, tested by
# scripts/release/test.sh. It only reads the repository: it never tags.
#
# Bumping the version is the decision to release. The version is the one SDKInfo.swift names
# at the commit. The checks, in the order they run:
#
#   fail  it is not X.Y.Z, or the README's `from:` line names another
#   skip  it is tagged already, as X.Y.Z or vX.Y.Z: nothing to release (the usual case)
#   fail  CHANGELOG.md does not begin with this version's entry, or the entry is empty. Notes
#         still under "## Unreleased" would go out under no version: the commit that raises
#         the version gives them its heading.
#   fail  it is not newer than the newest tag
#   fail  it is not the next patch, minor or major after the newest tag (after 0.1.6 come
#         0.1.7, 0.2.0 and 1.0.0), unless --allow-version-jump. A typo like 0.1.60 would
#         otherwise be released, and no smaller version could ever follow it.
#   fail  the commit is not on main
#   fail  CI has not passed on the commit, on main
#   skip  a newer commit on main has passed CI: that commit's run releases instead
#   tag   otherwise
#
# A newer push cancels CI in progress on main. If it cancels the bump's run, the version still
# has no tag at the newer commit, so the newer commit's green run releases it.
#
# Usage: decide.sh [--commit REV] [--main REF] [--green FILE] [--dry-run] [--allow-version-jump]
#   --commit              the commit to decide about (default HEAD)
#   --main                main as it is now (default origin/main)
#   --green               the commits CI passed on, on main: one full SHA per line
#   --dry-run             note the three checks about main instead of acting on them, so that
#                         a branch can be checked too
#   --allow-version-jump  release a version that skips ahead: a jump made on purpose
#
# Prints decision, version, commit, newest_tag and summary as key=value lines on stdout, and
# one line per check (a Markdown list) on stderr. Exits 1 when the decision is fail.
set -euo pipefail

usage() {
  echo "usage: decide.sh [--commit REV] [--main REF] [--green FILE] [--dry-run] [--allow-version-jump]" >&2
  exit 2
}

rev=HEAD main=origin/main green=/dev/null dry_run=no allow_version_jump=no
while [ $# -gt 0 ]; do
  case $1 in
    --commit) [ $# -ge 2 ] || usage; rev=$2; shift 2 ;;
    --main) [ $# -ge 2 ] || usage; main=$2; shift 2 ;;
    --green) [ $# -ge 2 ] || usage; green=$2; shift 2 ;;
    --dry-run) dry_run=yes; shift ;;
    --allow-version-jump) allow_version_jump=yes; shift ;;
    *) usage ;;
  esac
done
[ -r "$green" ] || { echo "decide.sh: cannot read $green" >&2; exit 2; }
sha=$(git rev-parse --verify --quiet "$rev^{commit}") || { echo "decide.sh: no commit $rev" >&2; exit 2; }
short=${sha:0:7}
version='' newest='' newest_tag=''

# check TEXT: one fact that was checked.
check() { echo "- $*" >&2; }

# decide DECISION SUMMARY: print the outcome and stop.
decide() {
  printf '%s\n' "decision=$1" "version=$version" "commit=$sha" "newest_tag=$newest_tag" "summary=$2"
  if [ "$1" = fail ]; then exit 1; fi
  exit 0
}

# refuse REASON: what only a real release requires. A dry run notes it and goes on.
refuse() {
  if [ "$dry_run" = yes ]; then check "note: $1 (a real release refuses it)"; else decide fail "$1"; fi
}

# newer A B: whether version A is newer than version B, both X.Y.Z.
newer() {
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<< "$1"
  IFS=. read -r b1 b2 b3 <<< "$2"
  if [ "$a1" -ne "$b1" ]; then [ "$a1" -gt "$b1" ]; return; fi
  if [ "$a2" -ne "$b2" ]; then [ "$a2" -gt "$b2" ]; return; fi
  [ "$a3" -gt "$b3" ]
}

semver='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# The newest version among the tags, by number. A tag counts when it is X.Y.Z or vX.Y.Z:
# Swift Package Manager resolves both.
for t in $(git tag -l); do
  v=${t#v}
  if [[ $v =~ $semver ]] && { [ -z "$newest" ] || newer "$v" "$newest"; }; then newest=$v newest_tag=$t; fi
done

# A file as the commit has it, whatever is checked out.
file() { git show "$sha:$1" 2> /dev/null; }

# What is being released: the version SDKInfo.swift names, which the README's `from:` line
# must name too.
sdkinfo=$(file Sources/CatchDev/SDKInfo.swift) || decide fail "there is no Sources/CatchDev/SDKInfo.swift at $short"
found=$(sed -n -E 's/^[[:space:]]*(public[[:space:]]+)?static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]*)".*/\2/p' <<< "$sdkinfo")
case $found in
  '') decide fail "SDKInfo.swift has no static let version" ;;
  *$'\n'*) decide fail "SDKInfo.swift has more than one static let version" ;;
esac
version=$found
[[ $version =~ $semver ]] || decide fail "SDKInfo.swift says $version: a release version is X.Y.Z"
check "ok: SDKInfo.swift says $version"

readme=$(file README.md) || decide fail "there is no README.md at $short"
in_readme=$(sed -n -E '/catchdev-apple/s/.*from:[[:space:]]*"([^"]*)".*/\1/p' <<< "$readme")
[ -n "$in_readme" ] || decide fail "README.md has no from: line for catchdev-apple"
while IFS= read -r v; do
  [ "$v" = "$version" ] || decide fail "README.md installs from: \"$v\" and SDKInfo.swift says $version: bump them together"
done <<< "$in_readme"
check "ok: README.md installs from: \"$version\""

if git rev-parse --verify --quiet "refs/tags/$version" > /dev/null; then
  decide skip "$version is already tagged: nothing to release"
fi
if git rev-parse --verify --quiet "refs/tags/v$version" > /dev/null; then
  decide skip "$version is already tagged, as v$version: nothing to release"
fi
check "ok: $version has no tag yet"

# What an app's team reads before it updates: the newest entry of CHANGELOG.md is this
# version's, and says something. A "## Unreleased" section holds notes that were merged before
# the version was raised and never got its heading.
changelog=$(file CHANGELOG.md) || decide fail "there is no CHANGELOG.md at $short"
headings=$(grep -n -E '^## ' <<< "$changelog" || true)
first=$(head -n 1 <<< "$headings")
if grep -q -i -E '^[0-9]+:## +Unreleased' <<< "$headings"; then
  decide fail "CHANGELOG.md still has a \"## Unreleased\" section: give its notes the heading \"## $version (the date)\" in the commit that raises the version"
fi
case ${first#*:} in
  "## $version" | "## $version "*) ;;
  *) decide fail "CHANGELOG.md begins with \"${first#*:}\" and SDKInfo.swift says $version: the newest entry must be \"## $version (the date)\"" ;;
esac
from=${first%%:*}
to=$(sed -n '2p' <<< "$headings")
if [ -n "$to" ]; then to=$((${to%%:*} - 1)); else to=$(wc -l <<< "$changelog"); fi
if ! sed -n "$((from + 1)),$((to))p" <<< "$changelog" | grep -q '[^[:space:]]'; then
  decide fail "CHANGELOG.md has nothing under \"## $version\": say what the release changes"
fi
check "ok: CHANGELOG.md begins with the entry for $version"

if [ -z "$newest" ]; then
  check "ok: no version is tagged yet"
elif ! newer "$version" "$newest"; then
  decide fail "$version is not newer than the newest tag, $newest_tag"
else
  IFS=. read -r x y z <<< "$newest"
  patch=$x.$y.$((z + 1)) minor=$x.$((y + 1)).0 major=$((x + 1)).0.0
  case $version in
    "$patch" | "$minor" | "$major") check "ok: $version comes next after $newest_tag" ;;
    *)
      if [ "$allow_version_jump" = yes ]; then
        check "note: $version skips ahead of $newest_tag, and goes out anyway, as allow_version_jump asks"
      else
        decide fail "$version skips ahead of $newest_tag, after which come $patch, $minor or $major: to release $version on purpose, run Release by hand on main with allow_version_jump"
      fi
      ;;
  esac
fi

# Where it is: on main, green, and the newest commit on main that is.
git rev-parse --verify --quiet "$main^{commit}" > /dev/null || decide fail "there is no $main to check $short against"
greens=$(grep -E '^[0-9a-f]{40}$' "$green" || true)
passed() { grep -qxF "$1" <<< "$greens"; }

if git merge-base --is-ancestor "$sha" "$main"; then
  check "ok: $short is on main"
  if passed "$sha"; then check "ok: CI passed on $short"; else refuse "CI has not passed on $short on main"; fi
  newer_green=''
  for c in $(git rev-list "$sha..$main"); do
    if passed "$c"; then newer_green=$c; break; fi
  done
  if [ -z "$newer_green" ]; then
    check "ok: no newer commit on main has passed CI"
  elif [ "$dry_run" = yes ]; then
    check "note: ${newer_green:0:7}, newer on main, has passed CI (a real release skips $short)"
  else
    decide skip "${newer_green:0:7}, newer on main, has passed CI: its run releases, not ${short}'s"
  fi
else
  refuse "$short is not on main"
fi

if [ "$dry_run" = yes ]; then
  decide tag "Dry run: would tag $version at $short"
fi
decide tag "Release $version at $short"
