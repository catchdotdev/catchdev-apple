#!/usr/bin/env bash
# Does an app that was written against the last release still build with this?
#
# An app that asks for CatchDev `from: "0.1.8"` gets every newer 0.x when it next updates its
# packages, and a release can't be taken back. So this compiles the sources of the newest release and
# of this checkout, for the iOS Simulator, and has Swift's own tool list and compare what an app can
# call of each (swift-api-digester, which `swift package diagnose-api-breaking-changes` runs). CI
# fails (.github/workflows/ci.yml), and with it the release, on
#   - what the tool calls a break: a thing gone, renamed or of another type, a new enum case, a new
#     protocol requirement, a default value or a conformance gone, another Objective-C name;
#   - what the tool lists and says nothing about: a function made `async`, a closure made
#     `@escaping` or `@Sendable`, `@objc` gone, a `var` made `let`, `@MainActor` or a newer iOS
#     asked for, or another `@available` that is no `deprecated`;
#   - Package.swift no longer naming the same oldest iOS, Swift version or library.
# What is only new is fine, and so is any change to what is there for our own tests
# (`@_spi(CatchDevTesting)`). It does not see
#   - a second function of the same name that leaves a call two answers;
#   - a whole extension that asks for a newer iOS or is made `@_spi` (`catchdevScreen` is in one), or a
#     thing moved into one;
#   - a property whose getter is made `async` or `throws`, or one global actor in another's place;
#   - what only a device's build has (`#if`);
#   - the rest of Package.swift, such as a target's name: the release is built as a package of its own
#     before it is out (scripts/release/verify.sh).
#
# To change something on purpose, put the lines this prints in scripts/public-api-allowed-VERSION.txt,
# VERSION being the release it compared with. Nothing reads that file after the next release.
#
# Usage: public-api.sh [VERSION]   compares with the newest release, or with VERSION
#        public-api.sh --test      sees that the comparison finds what it is for
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/public-api.XXXXXX")
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)

# describe NAME: of the package in $work/NAME, what its Package.swift tells an app's build
# ($work/NAME.package) and what Swift's tool lists of its module ($work/NAME.json).
describe() {
  perl -0ne 'print "Swift $1\n" if m|^// *swift-tools-version: *([\d.]+)|; s|//.*||g;
    print "iOS $1\n" while /\.iOS\(\s*"?\.?v?([\d.]+)"?\s*\)/g;
    print "library $1\n" while /\.library\(\s*name:\s*"([^"]+)"/g' "$work/$1/Package.swift" | sort > "$work/$1.package"
  target="arm64-apple-ios$(sed -n 's/^iOS //p' "$work/$1.package" | sed -n 1p).0-simulator"
  find "$work/$1/Sources/CatchDev" -name '*.swift' -print0 | xargs -0 xcrun swiftc -target "$target" -sdk "$sdk" \
    -swift-version 5 -suppress-warnings -parse-as-library -module-name CatchDev \
    -emit-module -emit-module-path "$work/$1/CatchDev.swiftmodule"
  list "$1"
}

# Without -abort-on-module-fail the tool lists nothing of a module it can't load, and calls that a success.
list() {
  xcrun swift-api-digester -dump-sdk -abort-on-module-fail -module CatchDev -I "$work/$1" -sdk "$sdk" \
    -target "$target" -o "$work/$1.json"
}

# breaks OLD NEW: what in NEW stops the build of an app that was written against OLD. Every line is one.
breaks() {
  xcrun swift-api-digester -diagnose-sdk -ignore-spi-group CatchDevTesting \
    -input-paths "$work/$1.json" -input-paths "$work/$2.json" > "$work/said" 2>&1 ||
    { cat "$work/said" >&2; echo "swift-api-digester stopped without an answer: nothing was compared" >&2; exit 1; }
  grep -vE '^$|^/\*' "$work/said" || true
  python3 - "$work/$1.json" "$work/$2.json" <<'EOF' | xcrun swift-demangle
import json, sys
def listed(file):  # for each name an app can write: what it gives an app, and what it asks of one
    things = {}
    def walk(node, path):
        if node.get('spi_group_names'): return  # there for our own tests
        if node.get('declKind') not in (None, 'Import'):
            path = path + [node.get('printedName', '?')]
            attributes = node.get('declAttributes', [])
            gives, asks = things.setdefault('.'.join(path), (set(), set()))
            shape = node.get('mangledName', '')  # says every type, and async, throws, @escaping, @Sendable
            gives.add(shape)
            if 'ObjC' in attributes: gives.add('@objc')
            if node['declKind'] == 'Var' and not node.get('isLet'): gives.add('a var')
            if 'Custom' in attributes: asks.add((shape, 'an attribute such as @MainActor'))
            if 'intro_iOS' in node: asks.add((shape, 'iOS ' + node['intro_iOS']))
            elif 'Available' in attributes and not node.get('deprecated'): asks.add((shape, 'an @available of another kind'))
        for child in node.get('children', []): walk(child, path)
    walk(json.load(open(file))['ABIRoot'], [])
    return things
old, new = listed(sys.argv[1]), listed(sys.argv[2])
for name in sorted(set(old) & set(new)):
    gone = old[name][0] - new[name][0]
    asked = [what for shape, what in sorted(new[name][1] - old[name][1]) if shape in old[name][0]]
    if gone: print(name, 'is no longer:', ', '.join(sorted(gone)))
    if asked: print(name, 'now asks for', ', '.join(asked))
EOF
  comm -23 "$work/$1.package" "$work/$2.package" | sed 's/^/Package.swift no longer says /'
}

case "${1:-}" in
  --test)
    # A package of its own: `old` is a release, `new` is `old` after the changes below. Each is
    # `the change => the name it has to be reported under`, or `=> nothing` when it stops nobody's build.
    mkdir -p "$work/old/Sources/CatchDev"
    printf '%s\n' '// swift-tools-version:5.9' 'let package = Package(name: "CatchDev", platforms: [.iOS(.v15)],' \
      '    products: [.library(name: "CatchDev", targets: ["CatchDev"])])' > "$work/old/Package.swift"
    cat > "$work/old/Sources/CatchDev/Thing.swift" <<'EOF'
import Foundation
@objc(CDVThing) public final class Thing: NSObject {
    @objc public static func reset() {}
    @objc public static func setEmail(_ email: String?) {}
    @objc(startWithKey:) public static func start(key: String) {}
    @objc public static func setEnvironment(_ environment: String?) {}
    @objc public static func setMetadata(_ metadata: [String: String]) {}
    @objc public static func record(url: String, status: Int) {}
    @objc public static func legacy() {}
    public static func send(_ text: String, retries: Int = 3) {}
    public static func flush() {}
    public static func pause() {}
    public static func share() {}
    public static func peek() {}
    public static func each(_ body: () -> Void) {}
    public static func later(_ seconds: Int) {}
    public static func resize(_ width: Int) {}
    public static var areas: [String] { get { [] } set {} }
    public struct Options { public enum Mode { case quiet } }
}
@_spi(CatchDevTesting) public enum Hooks {
    public static func open() {}
    public static func close() {}
}
public protocol Naming { var name: String? { get } }
public struct Report: Sendable { public init() {} }
public var limit = 5
EOF
    cp -R "$work/old" "$work/new"
    files=("$work/new/Package.swift" "$work/new/Sources/CatchDev/Thing.swift")
    while IFS= read -r row; do
      before=$(cat "${files[@]}" | cksum)
      perl -0pi -e "${row%% => *}" "${files[@]}"
      [ "$before" != "$(cat "${files[@]}" | cksum)" ] || { echo "the test's own change did nothing: $row" >&2; exit 1; }
      [ "${row#* => }" = nothing ] || echo "${row#* => }" >> "$work/expected"
    done <<'EOF'
s/\@objc public static func reset/\@objc static func reset/ => Func Thing.reset() has
s/setEmail\(_ email/setEmail(to email/ => Func Thing.setEmail(_:) has
s/\@objc\(startWithKey:\)/\@objc(startWithApiKey:)/ => Func Thing.start(key:) has
s/(\@objc public static func setEnvironment)/\@available(*, unavailable, message: "gone") $1/ => Func Thing.setEnvironment(_:) has
s/retries: Int = 3/retries: Int/ => Func Thing.send(_:retries:) has
s/_ width: Int\)/_ width: Double)/ => Thing.resize(_:)
s/ set \{\}// => Accessor Thing.areas.Set() has
s/case quiet/case quiet; \@available(iOS 17, *) case loud/ => EnumElement Thing.Options.Mode.loud has
s/(var name: String\? \{ get \})/$1; var group: String? { get }/ => Var Naming.group has
s/Report: Sendable/Report/ => Struct Report has
s/func flush\(\)/func flush() async/ => Thing.flush() is no longer: static
s/_ body: \(\)/_ body: \@escaping ()/ => Thing.each(_:) is no longer: static
s/\@objc (public static func legacy)/$1/ => Thing.legacy() is no longer: @objc
s/public var limit/public let limit/ => limit is no longer: a var
s/(\@objc public static func setMetadata)/\@MainActor $1/ => Thing.setMetadata(_:) now asks for an attribute such as @MainActor
s/(\@objc public static func record)/\@available(iOS 17, *) $1/ => Thing.record(url:status:) now asks for iOS 17
s/(public static func pause)/\@available(*, noasync) $1/ => Thing.pause() now asks for an @available of another kind
s/(public static func share)/\@available(iOSApplicationExtension, unavailable) $1/ => Thing.share() now asks for an @available of another kind
s/\.iOS\(\.v15\)/.iOS(.v16) \/\/ it was .iOS(.v15)/ => Package.swift no longer says iOS 15
s/tools-version:5.9/tools-version:5.10/ => Package.swift no longer says Swift 5.9
s/library\(name: "CatchDev"/library(name: "CatchDevKit"/ => Package.swift no longer says library CatchDev
s/(public static func peek)/\@_spi(CatchDevTesting) $1/ => Func Thing.peek() is now with @_spi
s/static func open/static func show/ => nothing
s/(public static func close)/\@available(iOS 17, *) $1/ => nothing
s/(public static func later)/\@available(*, deprecated, message: "unavailable from 1.0") $1/ => nothing
s/_ seconds: Int\)/_ seconds: Int = 1)/ => nothing
s/\z/extension Thing {\n    \@MainActor \@available(iOS 17, *) public static func later(_ date: Date) {}\n}\n/ => nothing
s/\z/public enum Level { case low, high }\npublic protocol Refreshing { func refresh() }\nextension Report: Equatable {}\n/ => nothing
EOF
    describe old; describe new; breaks old new > "$work/found"
    while IFS= read -r line; do
      grep -qF -- "$line" "$work/found" || { echo "not noticed: $line. It found:" >&2; cat "$work/found" >&2; exit 1; }
    done < "$work/expected"
    ! grep -vFf "$work/expected" "$work/found" >&2 || { echo "^ stops nobody's build, and it was called a break" >&2; exit 1; }
    same=$(breaks old old); [ -z "$same" ] || { echo "a release differs from itself: $same" >&2; exit 1; }
    rm "$work/old/CatchDev.swiftmodule"
    ! list old 2> /dev/null || { echo "it went on without the module it was to list" >&2; exit 1; }
    echo "ok: it notices what would stop an app's build, and nothing else"; exit ;;
  -*) grep -E '^# (Usage: |  +)public-api' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2 ;;
esac

mkdir "$work/now"; cp -R "$root/Sources" "$root/Package.swift" "$work/now/"
describe now
last=${1:-$(git -C "$root" ls-remote --tags --refs origin | sed -nE 's|.*refs/tags/([0-9]+\.[0-9]+\.[0-9]+)$|\1|p' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)}
[ -n "$last" ] || { echo "there is no release to compare with" >&2; exit 1; }
# Into a repository of its own: a fetch with --depth in this checkout would cut its history short.
git init -q --bare "$work/release.git"
git -C "$work/release.git" fetch -q --depth 1 "$(git -C "$root" remote get-url origin)" "refs/tags/$last"
mkdir "$work/last"; git -C "$work/release.git" archive FETCH_HEAD Sources Package.swift | tar -x -C "$work/last"
describe last
breaks last now > "$work/found"
ok="what apps can call of $last is all here, and nothing more is asked of them"
allowed="$root/scripts/public-api-allowed-$last.txt"
if [ -f "$allowed" ]; then
  grep -vxFf "$allowed" "$work/found" > "$work/left" || [ $? -eq 1 ]
  cmp -s "$work/left" "$work/found" || ok="what can stop the build of an app written against $last is all in scripts/${allowed##*/}"
  mv "$work/left" "$work/found"
fi
if [ -s "$work/found" ]; then
  echo "An app written against $last may not build with this:" >&2
  cat "$work/found" >&2
  echo "If that is meant, put those lines, as they are here, in scripts/public-api-allowed-$last.txt" >&2
  exit 1
fi
echo "ok: $ok"
