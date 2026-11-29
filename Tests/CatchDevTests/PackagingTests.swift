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
                "NSPrivacyCollectedDataTypeOtherDiagnosticData", // device, OS and app version
                "NSPrivacyCollectedDataTypeProductInteraction", // the screen and the breadcrumb trail
            ]
        )
        for type in collected {
            XCTAssertEqual(
                type["NSPrivacyCollectedDataTypeTracking"] as? Bool, false,
                "\(type["NSPrivacyCollectedDataType"] ?? "?") must not be marked as used for tracking"
            )
        }
    }

    /// CocoaPods reads the podspec, not `Package.swift`: it has to name the same version the
    /// SDK reports to the backend, and carry the same privacy manifest.
    func testThePodspecNamesTheVersionTheSDKReportsAndShipsThePrivacyManifest() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let podspec = try String(contentsOf: root.appendingPathComponent("CatchDev.podspec"), encoding: .utf8)

        let version = try XCTUnwrap(
            firstCapture(#"spec\.version\s*=\s*'([^']+)'"#, in: podspec), "no spec.version in the podspec"
        )
        XCTAssertEqual(version, SDKInfo.version, "bump the podspec and SDKInfo.version together")

        let resource = try XCTUnwrap(
            firstCapture(#"spec\.resource_bundles\s*=.*'([^']*PrivacyInfo\.xcprivacy)'"#, in: podspec),
            "the podspec's resource bundle does not list the privacy manifest"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(resource).path),
            "the podspec points at \(resource), which is not there"
        )
    }

    private func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
