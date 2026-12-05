import Foundation
import XCTest

@testable import ThreadingRemoteKit

/// The app writes the handoff and its broadcast extension, built apart from it, reads it, so these
/// tests spell out what the two agree on: the key, the shape, and how long it is believed.
final class RemoteBroadcastHandoffTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "RemoteBroadcastHandoffTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    /// On-device storage: changing the key strands a handoff an installed app wrote.
    func testTheKeyStaysPut() {
        XCTAssertEqual(RemoteBroadcastHandoff.defaultsKey, "broadcast-handoff-v1")
    }

    func testAHandoffRoundTripsThroughTheDefaults() {
        let handoff = RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "chat-1", writtenAt: now)
        handoff.write(to: defaults)
        XCTAssertEqual(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(5)), handoff)
        XCTAssertNotNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(5)),
                        "reading it does not consume it")
    }

    func testOnlyAFreshHandoffIsBelieved() {
        let handoff = RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "chat-1", writtenAt: now)
        handoff.write(to: defaults)
        XCTAssertNotNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(9 * 60)))
        XCTAssertNotNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(RemoteBroadcastHandoff.freshness)))
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(RemoteBroadcastHandoff.freshness + 1)),
                     "a broadcast started long after the chat was chosen asks for one again")
        XCTAssertNotNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(-30)),
                        "a clock set back a little is forgiven")
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(-RemoteBroadcastHandoff.clockSkew - 1)))
    }

    func testANewerHandoffReplacesTheOlder() {
        RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "chat-1", writtenAt: now).write(to: defaults)
        let newer = RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "chat-2", writtenAt: now.addingTimeInterval(20))
        newer.write(to: defaults)
        XCTAssertEqual(RemoteBroadcastHandoff.read(from: defaults, now: now.addingTimeInterval(30)), newer)
    }

    func testAHandoffWithoutAPairingOrAChatIsNotBelieved() {
        RemoteBroadcastHandoff(pairingID: "", sessionID: "chat-1", writtenAt: now).write(to: defaults)
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now))
        RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "", writtenAt: now).write(to: defaults)
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now))
    }

    func testNothingOrSomethingElseUnderTheKeyIsNoHandoff() {
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now))
        defaults.set(Data("not a handoff".utf8), forKey: RemoteBroadcastHandoff.defaultsKey)
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now))
        defaults.set("a string", forKey: RemoteBroadcastHandoff.defaultsKey)
        XCTAssertNil(RemoteBroadcastHandoff.read(from: defaults, now: now))
    }

    /// The shape an app built from this commit writes, which a later extension must still read.
    func testTheWrittenShapeIsThreeNamedFields() throws {
        RemoteBroadcastHandoff(pairingID: "owner-pairing", sessionID: "chat-1", writtenAt: now).write(to: defaults)
        let data = try XCTUnwrap(defaults.data(forKey: RemoteBroadcastHandoff.defaultsKey))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["pairingID", "sessionID", "writtenAt"])
        XCTAssertEqual(object["pairingID"] as? String, "owner-pairing")
        XCTAssertEqual(object["sessionID"] as? String, "chat-1")
        XCTAssertEqual(object["writtenAt"] as? Double, now.timeIntervalSinceReferenceDate)
    }
}
