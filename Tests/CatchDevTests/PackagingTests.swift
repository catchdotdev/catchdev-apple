import XCTest
@testable import CatchDev

/// What ships beside the code. An app that embeds the SDK has to account, at App Store review,
/// for the "required reason" APIs its dependencies call, and it does so from the privacy
/// manifest each one bundles. A manifest that is missing from the built package, or that no
/// longer says what the SDK does, turns into the host app's rejected upload.
final class PackagingTests: XCTestCase {
    /// The manifest as the built package carries it (its resource bundle), not as it sits in
    /// the source tree.
    private func bundledManifest() throws -> [String: Any] {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
            "PrivacyInfo.xcprivacy is not in the package's resource bundle"
        )
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(plist as? [String: Any], "the manifest is not a property list dictionary")
    }

    /// The outbox reads the modification date of its own attempts file to space out attachment
    /// retries (`FeedbackOutbox.lastAttachmentAttempt`). That is a file-timestamp API, and
    /// C617.1 is its reason for files inside the app's own container.
    func testTheBundledPrivacyManifestDeclaresTheFileTimestampTheOutboxReads() throws {
        let accessed = try XCTUnwrap(try bundledManifest()["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let fileTimestamp = accessed.filter {
            $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryFileTimestamp"
        }
        XCTAssertEqual(fileTimestamp.count, 1, "one entry for the file-timestamp category")
        XCTAssertEqual(fileTimestamp.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["C617.1"])
    }

    func testTheBundledPrivacyManifestSaysNoTrackingAndListsWhatAReportCarries() throws {
        let manifest = try bundledManifest()
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)

        let collected = try XCTUnwrap(manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        XCTAssertEqual(
            Set(collected.compactMap { $0["NSPrivacyCollectedDataType"] as? String }),
            [
                "NSPrivacyCollectedDataTypeEmailAddress",       // setUser / the contact field
                "NSPrivacyCollectedDataTypeUserID",             // setUser
                "NSPrivacyCollectedDataTypeOtherUserContent",   // the note, screenshots, recordings, files
                "NSPrivacyCollectedDataTypePhotosorVideos",     // screenshots, recordings, attached images and videos
                "NSPrivacyCollectedDataTypeOtherDiagnosticData", // device, OS and app version, session and trace ids
                "NSPrivacyCollectedDataTypeProductInteraction", // the screen and the breadcrumb trail
            ]
        )
        for type in collected {
            let name = type["NSPrivacyCollectedDataType"] ?? "?"
            XCTAssertEqual(
                type["NSPrivacyCollectedDataTypeTracking"] as? Bool, false,
                "\(name) must not be marked as used for tracking"
            )
            // Every kind a report carries is tied to the user the app named, and is there for
            // the app's own use: the report it sends.
            XCTAssertEqual(type["NSPrivacyCollectedDataTypeLinked"] as? Bool, true, "\(name) is linked to the user")
            XCTAssertEqual(
                type["NSPrivacyCollectedDataTypePurposes"] as? [String],
                ["NSPrivacyCollectedDataTypePurposeAppFunctionality"],
                "\(name) is for app functionality"
            )
        }
    }

    /// Swift Package Manager is the only way the SDK ships. An app copies the README's install
    /// line, so its `from:` has to name the version the SDK reports to the backend, which is the
    /// version the release tags. And the privacy manifest reaches the app only as a resource of
    /// the `CatchDev` target that `Package.swift` declares.
    func testTheReadmeInstallsTheVersionTheSDKReportsAndThePackageShipsThePrivacyManifest() throws {
        // Every install line, as the release check (scripts/release/decide.sh) reads them.
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        let installed = captures(#"catchdev-apple[^\n]*?from:\s*"([^"]*)""#, in: readme)
        XCTAssertFalse(installed.isEmpty, "the README has no from: line for catchdev-apple")
        for version in installed {
            XCTAssertEqual(version, SDKInfo.version, "bump the README's from: line and SDKInfo.version together")
        }

        // The CatchDev target's own arguments: what follows its name, up to the parenthesis that
        // closes `.target(`.
        let package = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        let name = try XCTUnwrap(
            package.range(of: #"\.target\(\s*name:\s*"CatchDev""#, options: .regularExpression),
            "Package.swift declares no CatchDev target"
        )
        var depth = 1
        let arguments = package[name.upperBound...].prefix { character in
            if character == "(" { depth += 1 } else if character == ")" { depth -= 1 }
            return depth > 0
        }
        let resource = try XCTUnwrap(
            captures(#"resources:\s*\[[^\]]*\.(?:copy|process)\(\s*"([^"]*PrivacyInfo\.xcprivacy)"\s*\)"#,
                     in: String(arguments)).first,
            "the CatchDev target in Package.swift does not list PrivacyInfo.xcprivacy among its resources"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/CatchDev/\(resource)").path),
            "Package.swift points at \(resource), which is not in Sources/CatchDev"
        )
    }

    /// An app's team reads CHANGELOG.md to decide whether to update, so the commit that raises the
    /// version also adds its entry, at the top, headed `## X.Y.Z (YYYY-MM-DD)`. Above it there may be
    /// `## Unreleased`: what is merged and waits for the next version, which gets its number and
    /// its day in the commit that raises the version. A release refuses a changelog that still
    /// has that section (`scripts/release/decide.sh`).
    func testTheChangelogsNewestEntryIsTheVersionTheSDKReports() throws {
        let changelog = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        XCTAssertNil(Self.problem(in: changelog, version: SDKInfo.version))
    }

    func testWhatTheChangelogGuardRefuses() {
        func problem(_ lines: String...) -> String? {
            Self.problem(in: "# Changelog\n\nAbout it.\n\n" + lines.joined(separator: "\n") + "\n", version: "0.2.0")
        }
        XCTAssertNil(problem("## 0.2.0 (2026-12-12)", "", "- New.", "", "## 0.1.9 (2026-12-01)", "- Old."))
        XCTAssertNil(
            problem("## Unreleased", "", "### Added", "- Waiting.", "", "## 0.2.0 (2026-12-12)", "- New."),
            "notes that wait for the version after this one"
        )

        XCTAssertNotNil(problem(), "no entry")
        XCTAssertNotNil(problem("## 0.1.9 (2026-12-01)", "- Old."), "the version was raised and has no entry")
        XCTAssertNotNil(problem("## 0.2.0", "- New."), "no day")
        XCTAssertNotNil(problem("## v0.2.0 (2026-12-12)", "- New."), "another form")
        XCTAssertNotNil(problem("## 0.2.00 (2026-12-12)", "- New."), "another version")
        XCTAssertNotNil(problem("## 0.2.0 (2026-12-12)", "", "## 0.1.9 (2026-12-01)", "- Old."), "an entry that says nothing")
        XCTAssertNotNil(problem("## 0.2.0 (2026-12-12)", "### Added", "", "## 0.1.9 (2026-12-01)", "- Old."), "only a sub-heading")
        XCTAssertNotNil(problem("## 0.2.0 (2026-12-12)"), "an entry that says nothing, at the end of the file")
        // The version was raised and given a heading, and its notes stayed under Unreleased.
        XCTAssertNotNil(
            problem("## Unreleased", "- The new thing.", "", "## 0.2.0 (2026-12-12)", "", "## 0.1.9 (2026-12-01)", "- Old."),
            "a full Unreleased over an empty entry"
        )
        XCTAssertNotNil(problem("## Unreleased", "", "## 0.2.0 (2026-12-12)", "- New."), "an empty Unreleased")
        XCTAssertNotNil(problem("## Unreleased", "- Waiting.", "## 0.1.9 (2026-12-01)", "- Old."), "Unreleased over an older version")
        XCTAssertNotNil(problem("## Unreleased", "- Waiting."), "Unreleased and nothing else")
        XCTAssertNotNil(
            problem("## 0.2.0 (2026-12-12)", "- New.", "## Unreleased", "- Waiting."), "Unreleased anywhere but first"
        )
    }

    /// What is wrong with `changelog` for an SDK that reports `version`, or `nil`.
    private static func problem(in changelog: String, version: String) -> String? {
        // Each entry: its heading, in whatever form it was written, so that one in another form
        // is named as it is rather than passed over for an older entry, and whether anything but
        // sub-headings is under it.
        var entries: [(heading: String, says: Bool)] = []
        for line in changelog.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                entries.append((line, false))
            } else if !entries.isEmpty, !line.hasPrefix("#"), !line.trimmingCharacters(in: .whitespaces).isEmpty {
                entries[entries.count - 1].says = true
            }
        }
        let unreleased = "## Unreleased"
        if entries.first?.heading == unreleased {
            guard entries[0].says else {
                return "\"\(unreleased)\" is empty: remove the heading until something waits under it"
            }
            entries.removeFirst()
        }
        guard let newest = entries.first else { return "CHANGELOG.md has no entry" }
        if entries.contains(where: { $0.heading.lowercased().contains("unreleased") }) {
            return "\"\(unreleased)\" is the first heading of CHANGELOG.md or not there at all"
        }
        let expected = "^## " + NSRegularExpression.escapedPattern(for: version) + #" \(\d{4}-\d{2}-\d{2}\)$"#
        guard newest.heading.range(of: expected, options: .regularExpression) != nil else {
            return "the newest heading in CHANGELOG.md is \"\(newest.heading)\" and SDKInfo.version is \(version): "
                + "the newest entry is the version the SDK reports, headed \"## X.Y.Z (YYYY-MM-DD)\", "
                + "with the day of the release in UTC"
        }
        guard newest.says else {
            return "\"\(newest.heading)\" says nothing: the notes of \(version) go under its own heading, "
                + "not under \"\(unreleased)\""
        }
        return nil
    }

    /// The package's root folder, where README.md and Package.swift are.
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The first capture group of every match of `pattern` in `text`.
    private func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
