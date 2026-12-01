#!/usr/bin/env bash
# Checks a release the way an app gets it: a new Swift package that depends on CatchDev at
# `exact: VERSION` resolves it from URL, finds COMMIT and an SDK that reports VERSION, and
# loads the package graph. Loading the graph is what refuses things Swift Package Manager
# allows in a root package (what CI builds) but not in a dependency, such as unsafeFlags:
# resolving alone succeeds. With --build, it then builds the package for the iOS Simulator.
#
# .github/workflows/release.yml runs it before the tag is public, with --build, against a copy
# of the repository that has the tag (a file:// URL), and again after the push, against GitHub.
#
# Usage: verify.sh [--build] DIR URL VERSION COMMIT
#
# DIR must not exist yet: the package is made there. DESTINATION overrides where --build builds
# for (default generic/platform=iOS Simulator, which needs no simulator device).
set -euo pipefail

usage() { echo "usage: verify.sh [--build] DIR URL VERSION COMMIT" >&2; exit 2; }
fail() { echo "verify.sh: $*" >&2; exit 1; }

build=no
if [ "${1:-}" = --build ]; then build=yes; shift; fi
[ $# -eq 4 ] || usage
dir=$1 url=$2 version=$3 commit=$4
destination=${DESTINATION:-generic/platform=iOS Simulator}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "not an X.Y.Z version: $version"
[[ $commit =~ ^[0-9a-f]{40}$ ]] || fail "not a full commit SHA: $commit"
case $url in https://* | file:///*) ;; *) fail "not an https:// or file:// URL: $url" ;; esac
# Swift Package Manager names a package after the last part of its URL.
identity=$(basename "$url" .git | tr '[:upper:]' '[:lower:]')

mkdir "$dir" || fail "$dir exists: verify.sh makes a new package there"
mkdir -p "$dir/Sources/ReleaseCheck"
cat > "$dir/Package.swift" << EOF
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReleaseCheck",
    platforms: [.iOS(.v15), .macOS(.v11)],
    products: [.library(name: "ReleaseCheck", targets: ["ReleaseCheck"])],
    dependencies: [.package(url: "$url", exact: "$version")],
    targets: [
        .target(name: "ReleaseCheck", dependencies: [.product(name: "CatchDev", package: "$identity")])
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

# Resolve as a first install does: no cache or fingerprints from an earlier resolve.
spm() { swift package --cache-path .spm/cache --config-path .spm/config --security-path .spm/security "$@"; }

# A tag pushed a moment ago can take a little while to be served everywhere.
for attempt in 1 2 3 4; do
  if spm resolve; then break; fi
  [ "$attempt" -lt 4 ] || fail "$url did not resolve at exact: \"$version\""
  echo "swift package resolve failed: trying again in $((attempt * 15)) s" >&2
  sleep $((attempt * 15))
done

resolved=$(jq -r --arg id "$identity" '.pins[] | select(.identity == $id) | .state.revision' Package.resolved)
[ "$resolved" = "$commit" ] || fail "exact: \"$version\" resolved to ${resolved:-nothing}, not $commit"

sdkinfo=.build/checkouts/$identity/Sources/CatchDev/SDKInfo.swift
reports=$(sed -n -E 's/^[[:space:]]*(public[[:space:]]+)?static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]*)".*/\2/p' "$sdkinfo")
[ "$reports" = "$version" ] || fail "the SDK resolved at $version reports version ${reports:-none}"

spm show-dependencies > /dev/null || fail "the package does not load as a dependency at $version"

if [ "$build" = yes ]; then
  xcodebuild build -quiet -scheme ReleaseCheck -destination "$destination" \
    -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
  built=", and built it for $destination"
else
  built=''
fi

echo "Verified: a new package resolved $version from $url to ${commit:0:7}, whose SDKInfo.version is $version, and loaded it as a dependency$built."
