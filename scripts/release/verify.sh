#!/usr/bin/env bash
# Checks a release the way an app gets it: a new Swift package that depends on CatchDev from
# GitHub resolves it with `swift package resolve`, then builds for the iOS Simulator. Run by
# .github/workflows/release.yml once the tag is pushed (and, in a dry run, for the commit).
#
# Usage: verify.sh DIR exact VERSION COMMIT   the tag VERSION, which must be COMMIT
#        verify.sh DIR revision COMMIT        the commit itself, untagged (a dry run)
#
# DIR must not exist yet: the package is made there. DESTINATION overrides where it builds
# for (default generic/platform=iOS Simulator, which needs no simulator device).
set -euo pipefail

url=https://github.com/catchdotdev/catchdev-apple.git
destination=${DESTINATION:-generic/platform=iOS Simulator}

usage() { echo "usage: verify.sh DIR exact VERSION COMMIT | verify.sh DIR revision COMMIT" >&2; exit 2; }
fail() { echo "verify.sh: $*" >&2; exit 1; }

[ $# -ge 3 ] || usage
dir=$1 kind=$2 version=''
case $kind in
  exact) [ $# -eq 4 ] || usage; version=$3 commit=$4 ;;
  revision) [ $# -eq 3 ] || usage; commit=$3 ;;
  *) usage ;;
esac
[[ $commit =~ ^[0-9a-f]{40}$ ]] || fail "not a full commit SHA: $commit"
if [ "$kind" = exact ]; then
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "not an X.Y.Z version: $version"
  requirement="exact: \"$version\""
else
  requirement="revision: \"$commit\""
fi

mkdir "$dir" || fail "$dir exists: verify.sh makes a new package there"
mkdir -p "$dir/Sources/ReleaseCheck"
cat > "$dir/Package.swift" << EOF
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReleaseCheck",
    platforms: [.iOS(.v15), .macOS(.v11)],
    products: [.library(name: "ReleaseCheck", targets: ["ReleaseCheck"])],
    dependencies: [.package(url: "$url", $requirement)],
    targets: [
        .target(name: "ReleaseCheck", dependencies: [.product(name: "CatchDev", package: "catchdev-apple")])
    ]
)
EOF
cat > "$dir/Sources/ReleaseCheck/ReleaseCheck.swift" << 'EOF'
import CatchDev

// Calls the SDK as an app does, so a public API that went missing fails the build.
public func startCatchDev() {
    CatchDev.start(apiKey: "ck_release_check")
    #if canImport(UIKit)
    CatchDev.presentReporter()
    #endif
    print(SDKInfo.version)
}
EOF
cd "$dir"

# A tag pushed a moment ago can take a little while to be served everywhere.
for attempt in 1 2 3 4; do
  if swift package resolve; then break; fi
  [ "$attempt" -lt 4 ] || fail "$url did not resolve at $requirement"
  echo "swift package resolve failed: trying again in $((attempt * 15)) s" >&2
  sleep $((attempt * 15))
done

pin=$(jq -r '.pins[] | select(.identity == "catchdev-apple") | "\(.state.revision) \(.state.version // "none")"' Package.resolved)
read -r resolved_commit resolved_version <<< "$pin"
[ "$resolved_commit" = "$commit" ] || fail "$requirement resolved to ${resolved_commit:-nothing}, not $commit"
if [ "$kind" = exact ] && [ "$resolved_version" != "$version" ]; then
  fail "$requirement resolved to version $resolved_version"
fi

sdkinfo=.build/checkouts/catchdev-apple/Sources/CatchDev/SDKInfo.swift
reports=$(sed -n -E 's/^[[:space:]]*(public[[:space:]]+)?static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]*)".*/\2/p' "$sdkinfo")
if [ "$kind" = exact ] && [ "$reports" != "$version" ]; then
  fail "the SDK resolved at $requirement reports version $reports"
fi

xcodebuild build -quiet -scheme ReleaseCheck -destination "$destination" \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO

echo "Verified: a new package resolved $requirement to ${commit:0:7}, whose SDKInfo.version is $reports, and built it for $destination."
