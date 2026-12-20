import Foundation
import Testing
@testable import MuseMacControlCore

struct OTAUpdaterTests {
    @Test func semVerParsesOptionalVPrefixAndRejectsInvalidStrings() {
        #expect(SemVer("v0.3.1") == SemVer(major: 0, minor: 3, patch: 1))
        #expect(SemVer("0.3.0") == SemVer(major: 0, minor: 3, patch: 0))
        #expect(SemVer("V1.0.0") == SemVer(major: 1, minor: 0, patch: 0))
        #expect(SemVer("0.3") == nil)
        #expect(SemVer("v") == nil)
        #expect(SemVer("abc") == nil)
        #expect(SemVer("1.2.3.4") == nil)
        #expect(SemVer("") == nil)
        #expect(SemVer("0.3.x") == nil)
    }

    @Test func semVerOrdersMajorMinorPatch() throws {
        let a = try #require(SemVer("0.3.1"))
        let b = try #require(SemVer("0.3.0"))
        let c = try #require(SemVer("0.10.0"))
        let d = try #require(SemVer("0.9.9"))
        let e = try #require(SemVer("1.0.0"))
        let f = try #require(SemVer("0.99.0"))
        #expect(a > b)
        #expect(c > d)
        #expect(e > f)
        #expect(b < a)
        #expect(!(a < a))
    }

    @Test func parseGitHubReleaseReadsAssetDigest() throws {
        let json = releaseJSON(
            digest: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            body: "No checksum in the notes."
        )
        let release = try OTAUpdater.parseGitHubRelease(Data(json.utf8))
        #expect(release.version == SemVer(major: 0, minor: 4, patch: 0))
        #expect(release.tagName == "v0.4.0")
        #expect(release.assetName == "MuseMacControl-v0.4.0-macos-arm64.zip")
        #expect(release.expectedSHA256 == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        #expect(release.assetSizeBytes == 1234)
        #expect(release.htmlURL.absoluteString == "https://github.com/example/muse-mac-control/releases/tag/v0.4.0")
    }

    @Test func parseGitHubReleaseFallsBackToBodyChecksum() throws {
        let json = releaseJSON(
            digest: nil,
            body: "Checksum\nSHA-256: `bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb`\n"
        )
        let release = try OTAUpdater.parseGitHubRelease(Data(json.utf8))
        #expect(release.expectedSHA256 == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    }

    @Test func parseGitHubReleaseRejectsMissingChecksum() {
        let json = releaseJSON(digest: nil, body: "Notes without a hash.")
        #expect(throws: OTAError.missingChecksum) {
            try OTAUpdater.parseGitHubRelease(Data(json.utf8))
        }
        let short = releaseJSON(digest: "sha256:abcd", body: "still missing")
        #expect(throws: OTAError.missingChecksum) {
            try OTAUpdater.parseGitHubRelease(Data(short.utf8))
        }
    }

    @Test func sha256HexStreamsTemporaryFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("muse-ota-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        let digest = try OTAUpdater.sha256Hex(of: url)
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func everyLocalizationKeyIsNonEmptyInEnglishAndItalian() {
        let english = AppLocalization.catalog(for: .english)
        let italian = AppLocalization.catalog(for: .italian)
        #expect(english.count == LocalizationKey.allCases.count)
        #expect(italian.count == LocalizationKey.allCases.count)
        for key in LocalizationKey.allCases {
            #expect(!(english[key] ?? "").isEmpty)
            #expect(!(italian[key] ?? "").isEmpty)
        }
    }

    private func releaseJSON(digest: String?, body: String) -> String {
        let digestField: String
        if let digest {
            digestField = "\"digest\": \"\(digest)\","
        } else {
            digestField = ""
        }
        let escapedBody = body
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return """
        {
          "tag_name": "v0.4.0",
          "name": "v0.4.0",
          "body": "\(escapedBody)",
          "html_url": "https://github.com/example/muse-mac-control/releases/tag/v0.4.0",
          "assets": [
            {
              "name": "MuseMacControl-v0.4.0-macos-arm64.zip",
              \(digestField)
              "size": 1234,
              "browser_download_url": "https://github.com/example/muse-mac-control/releases/download/v0.4.0/MuseMacControl-v0.4.0-macos-arm64.zip"
            }
          ]
        }
        """
    }
}
