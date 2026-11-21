import XCTest
@testable import Threading

@MainActor
final class TranscriptFactReaderTests: XCTestCase {
    private func file(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptFactReaderTests-\(UUID().uuidString).jsonl")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testCopyRevokesAnInflightRefusalAndPreCopyWaitersButKeepsPostCopyRequests() async throws {
        let url = try file("old refusal")
        let gate = FactScanGate()
        let reader = TranscriptFactReader<String> { gate.read($0) }
        defer { gate.release.signal() }
        reader.revalidate(at: url) { _ in XCTFail("Pre-copy result must not be delivered") }
        await fulfillment(of: [gate.started], timeout: 3)
        reader.revalidate(at: url) { _ in XCTFail("Pre-copy waiter must not be delivered") }

        reader.seedCopiedTranscript(at: url, byteCount: "old refusal".utf8.count, value: nil)
        XCTAssertNil(reader.known(at: url))
        try "new account output".write(to: url, atomically: true, encoding: .utf8)
        let current = expectation(description: "new output after copy")
        reader.revalidate(at: url) { value in
            XCTAssertEqual(value, "new account output")
            current.fulfill()
        }
        gate.release.signal()
        await fulfillment(of: [current], timeout: 3)
        XCTAssertEqual(reader.known(at: url), "new account output")
        XCTAssertEqual(gate.maximumConcurrentScans, 1)
    }

    func testResetRevokesInflightWorkWithoutStartingOverlappingScans() async throws {
        let url = try file("before reset")
        let gate = FactScanGate()
        let reader = TranscriptFactReader<String> { gate.read($0) }
        defer { gate.release.signal() }
        reader.revalidate(at: url) { _ in XCTFail("Discarded result must not be delivered") }
        await fulfillment(of: [gate.started], timeout: 3)
        reader.revalidate(at: url) { _ in XCTFail("Discarded waiter must not be delivered") }
        reader.forgetAll()
        try "after reset".write(to: url, atomically: true, encoding: .utf8)

        let current = expectation(description: "read after reset")
        reader.revalidate(at: url) { value in
            XCTAssertEqual(value, "after reset")
            current.fulfill()
        }
        gate.release.signal()
        await fulfillment(of: [current], timeout: 3)
        XCTAssertEqual(reader.known(at: url), "after reset")
        XCTAssertEqual(gate.maximumConcurrentScans, 1)
    }

    func testForgettingAStoppedTranscriptKeepsOtherRunningReadings() async throws {
        let stopped = try file("stopped mode")
        let running = try file("running mode")
        let reader = TranscriptFactReader<String> { try? String(contentsOf: $0, encoding: .utf8) }
        let firstReads = expectation(description: "both observations")
        firstReads.expectedFulfillmentCount = 2
        reader.revalidate(at: stopped) { _ in firstReads.fulfill() }
        reader.revalidate(at: running) { _ in firstReads.fulfill() }
        await fulfillment(of: [firstReads], timeout: 3)

        reader.forget(at: stopped)
        XCTAssertNil(reader.known(at: stopped))
        XCTAssertEqual(reader.known(at: running), "running mode")

        let resumed = expectation(description: "fresh observation on resume")
        reader.revalidate(at: stopped) { value in
            XCTAssertEqual(value, "stopped mode")
            resumed.fulfill()
        }
        await fulfillment(of: [resumed], timeout: 3)
    }

    // MARK: - Current

    /// A decision asks for the fact now. A change-only callback never answers a reading that has
    /// not moved, so `current` answers once either way — the case a subagent's permission ceiling
    /// is decided in, where the parent's mode has usually not changed since the last read.
    func testCurrentAnswersOnceEvenWhenTheFactHasNotMoved() async throws {
        let url = try file("auto")
        let reader = TranscriptFactReader<String> { try? String(contentsOf: $0, encoding: .utf8) }
        let first = expectation(description: "first read answers")
        reader.current(at: url) { value in
            XCTAssertEqual(value, "auto")
            first.fulfill()
        }
        await fulfillment(of: [first], timeout: 3)

        let unchanged = expectation(description: "an unmoved reading still answers")
        reader.revalidate(at: url) { _ in XCTFail("nothing moved, so the change callback stays quiet") }
        reader.current(at: url) { value in
            XCTAssertEqual(value, "auto")
            unchanged.fulfill()
        }
        await fulfillment(of: [unchanged], timeout: 3)
    }

    func testCurrentAnswersNilForATranscriptThatDoesNotExist() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptFactReaderTests-missing-\(UUID().uuidString).jsonl")
        let reader = TranscriptFactReader<String> { try? String(contentsOf: $0, encoding: .utf8) }
        let answered = expectation(description: "a missing file still answers")
        reader.current(at: missing) { value in
            XCTAssertNil(value)
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 3)
    }

    /// A reset revokes the scan a `current` caller is queued behind. A change waiter loses
    /// nothing by being dropped there; one promised an answer must still get exactly one.
    func testAResetStillAnswersAWaiterPromisedTheCurrentFact() async throws {
        let url = try file("before reset")
        let gate = FactScanGate()
        let reader = TranscriptFactReader<String> { gate.read($0) }
        defer { gate.release.signal() }
        reader.revalidate(at: url) { _ in XCTFail("Discarded result must not be delivered") }
        await fulfillment(of: [gate.started], timeout: 3)

        let queued = expectation(description: "a queued current waiter is answered after the reset")
        reader.current(at: url) { value in
            XCTAssertNil(value, "the reset forgot the reading, and nothing newer has landed")
            queued.fulfill()
        }
        reader.forget(at: url)
        await fulfillment(of: [queued], timeout: 3)
        gate.release.signal()
        XCTAssertEqual(gate.maximumConcurrentScans, 1)
    }

    func testSameSizeAtomicReplacementInvalidatesTheFact() async throws {
        let url = try file("limited")
        let reader = TranscriptFactReader<String> { try? String(contentsOf: $0, encoding: .utf8) }
        let first = expectation(description: "original refusal")
        reader.revalidate(at: url) { value in
            XCTAssertEqual(value, "limited")
            first.fulfill()
        }
        await fulfillment(of: [first], timeout: 3)

        try "working".write(to: url, atomically: true, encoding: .utf8)
        let next = expectation(description: "same-size replacement")
        reader.revalidate(at: url) { value in
            XCTAssertEqual(value, "working")
            next.fulfill()
        }
        await fulfillment(of: [next], timeout: 3)
    }

    func testSameSizeInPlaceRewriteInvalidatesTheFact() async throws {
        let url = try file("limited")
        let reader = TranscriptFactReader<String> { try? String(contentsOf: $0, encoding: .utf8) }
        let first = expectation(description: "original refusal")
        reader.revalidate(at: url) { _ in first.fulfill() }
        await fulfillment(of: [first], timeout: 3)

        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("working".utf8))
        try handle.close()
        // Make the modification boundary deterministic even on coarse timestamp filesystems.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path
        )
        let next = expectation(description: "same inode and size, changed contents")
        reader.revalidate(at: url) { value in
            XCTAssertEqual(value, "working")
            next.fulfill()
        }
        await fulfillment(of: [next], timeout: 3)
    }
}

/// The first scan reads old bytes and waits while the main actor changes ownership. No timing
/// sleeps: the test controls the exact point at which the stale worker is allowed to return.
private final class FactScanGate: @unchecked Sendable {
    let started = XCTestExpectation(description: "old bytes captured")
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    private var active = 0
    private var maximum = 0

    var maximumConcurrentScans: Int {
        lock.lock()
        defer { lock.unlock() }
        return maximum
    }

    func read(_ url: URL) -> String? {
        lock.lock()
        count += 1
        active += 1
        maximum = max(maximum, active)
        let first = count == 1
        lock.unlock()
        defer {
            lock.lock()
            active -= 1
            lock.unlock()
        }
        let value = try? String(contentsOf: url, encoding: .utf8)
        if first {
            started.fulfill()
            _ = release.wait(timeout: .now() + 5)
        }
        return value
    }
}
