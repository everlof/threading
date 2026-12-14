import CryptoKit
import Foundation
import XCTest
@testable import Threading

final class ManagedAgentReleaseResolverTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()

    func testSignedCatalogSelectsOnlyThisAppsCompatibilityTrack() throws {
        let data = try signed(tracks: [track(compatibility: 2, version: "100.0.0"), track()])
        let releases = try ManagedAgentReleaseResolver.verify(data, publicKey: key.publicKey.rawRepresentation)
        XCTAssertEqual(releases.map(\.version), ["99.0.0", "99.0.0"])
        XCTAssertEqual(releases.map(\.kind), [.claude, .codex])
        for release in releases {
            XCTAssertEqual(release.executable, ManagedAgentCatalog.release(for: release.kind).executable)
        }
        let unsupported = try signed(tracks: [track(compatibility: 2)])
        XCTAssertTrue(try ManagedAgentReleaseResolver.verify(unsupported, publicKey: key.publicKey.rawRepresentation).isEmpty)
    }

    func testManagedCheckCarriesTheSignedReleaseToInstallationAndNeverOffersDowngrades() async throws {
        let data = try signed()
        let transport: AgentCLIUpdateChecker.Transport = { request in
            XCTAssertEqual(request.url, ManagedAgentReleaseResolver.catalogURL)
            return AgentCLIUpdateHTTPResponse(data: data, statusCode: 200)
        }
        let resolver = ManagedAgentReleaseResolver(transport: transport, publicKey: key.publicKey.rawRepresentation)
        for installed in ["1.0.0", "100.0.0"] {
            let checker = AgentCLIUpdateChecker(definitions: [AgentKind.codex.cliUpdateDefinition], localReader: { _ in
                .success(ResolvedAgentCLI(executablePath: "/fixture/codex", effectivePATH: "/usr/bin:/bin",
                                          version: installed, managed: true))
            }, transport: transport, managedReleases: resolver)
            let report = await checker.check()
            XCTAssertTrue(report.failures.isEmpty)
            if installed == "1.0.0" {
                let update = try XCTUnwrap(report.updates.first)
                XCTAssertEqual(update.latestVersion, "99.0.0")
                XCTAssertEqual(update.managedRelease?.version, update.latestVersion)
                XCTAssertEqual(update.managedRelease?.integrity, Self.integrity)
            } else { XCTAssertTrue(report.updates.isEmpty) }
        }
    }

    func testBadSignaturesExpiredFeedsAndDuplicateTracksFailClosed() throws {
        let data = try signed()
        XCTAssertThrowsError(try ManagedAgentReleaseResolver.verify(data,
            publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
        XCTAssertThrowsError(try ManagedAgentReleaseResolver.verify(data, publicKey: nil))
        for invalid in [
            try signed(expires: Date().timeIntervalSince1970 - 1),
            try signed(expires: Date().timeIntervalSince1970 + 100 * 86_400),
            try signed(tracks: [track(), track()]),
            Data(repeating: 32, count: 64 * 1_024 + 1)
        ] {
            XCTAssertThrowsError(try ManagedAgentReleaseResolver.verify(invalid, publicKey: key.publicKey.rawRepresentation))
        }
    }

    func testEvenSignedEntriesCannotChangePublisherPlatformOrAcceptPrereleases() throws {
        for changes: [String: Any] in [
            ["archiveURL": "https://evil.example/cli.tgz"], ["integrity": "sha512-YQ=="],
            ["version": "99.0.0-beta.1"], ["version": "99.0"], ["version": "99.0.0/../../other"],
            ["provider": "unknown"]
        ] {
            var entry = try release(.claude)
            entry.merge(changes) { _, value in value }
            let data = try signed(tracks: [["compatibilityVersion": 1, "releases": [entry]]])
            XCTAssertThrowsError(try ManagedAgentReleaseResolver.verify(data, publicKey: key.publicKey.rawRepresentation))
        }
    }

    func testUnavailableFeedKeepsBundledCatalogButOtherFailuresAreNotHidden() async throws {
        let absent = ManagedAgentReleaseResolver(transport: { _ in .init(data: Data(), statusCode: 404) })
        let release = try await absent.latest(for: .codex)
        XCTAssertEqual(release, ManagedAgentCatalog.release(for: .codex))
        let broken = ManagedAgentReleaseResolver(transport: { _ in .init(data: Data(), statusCode: 503) })
        do { _ = try await broken.latest(for: .codex); XCTFail("Hidden feed failure") }
        catch { XCTAssertEqual(error as? AgentCLIUpdateFailure.Reason, .httpStatus(503)) }
    }

    func testOtherProvidersKeepTheirTestedCatalogWithoutNetworkWork() async throws {
        for kind in [AgentKind.grok, .openCode, .cursor, .antigravity] {
            let resolver = ManagedAgentReleaseResolver(transport: { _ in
                XCTFail("Pinned provider should not fetch metadata")
                throw AgentCLIUpdateFailure.Reason.transport
            })
            let release = try await resolver.latest(for: kind)
            XCTAssertEqual(release, ManagedAgentCatalog.release(for: kind))
        }
    }

    private static let integrity = "sha512-" + Data(repeating: 42, count: 64).base64EncodedString()

    private func release(_ kind: AgentKind, version: String = "99.0.0") throws -> [String: Any] {
        ["provider": kind.rawValue, "version": version,
         "archiveURL": try ManagedAgentReleaseResolver.archiveURL(for: kind, version: version).absoluteString,
         "integrity": Self.integrity]
    }

    private func track(compatibility: Int = 1, version: String = "99.0.0") throws -> [String: Any] {
        ["compatibilityVersion": compatibility,
         "releases": try [release(.claude, version: version), release(.codex, version: version)]]
    }

    private func signed(tracks: [[String: Any]]? = nil, expires: TimeInterval? = nil) throws -> Data {
        let now = Date().timeIntervalSince1970
        let payload = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "publishedAt": now - 60, "expiresAt": expires ?? now + 86_400,
            "tracks": try tracks ?? [track()]
        ])
        return try JSONSerialization.data(withJSONObject: [
            "payload": payload.base64EncodedString(), "signature": key.signature(for: payload).base64EncodedString()
        ])
    }
}
