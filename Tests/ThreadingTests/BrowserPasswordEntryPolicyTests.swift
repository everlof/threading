import XCTest
@testable import Threading

/// Which pages an agent may type a password into. The page script repeats the comparison at
/// delivery (`BrowserAgentFrameTests`); this is the half decided before it is sent.
final class BrowserPasswordEntryPolicyTests: XCTestCase {
    func testLoopbackPagesTakeTheAgentsPassword() {
        let pages = [
            "http://localhost:3000/login": "http://localhost:3000",
            "http://127.0.0.1:5173/": "http://127.0.0.1:5173",
            "http://127.1.2.3/sign-in": "http://127.1.2.3",
            "http://app.localhost:8080/": "http://app.localhost:8080",
            "http://[::1]:4000/": "http://::1:4000",
            "https://localhost/": "https://localhost"
        ]
        for (page, key) in pages {
            XCTAssertEqual(
                BrowserPasswordEntryPolicy.origin(pageURL: page, targetRefs: [nil])?.key,
                key,
                page
            )
        }
    }

    /// `127.` is a legal subdomain label, so a host that merely looks like the loopback is not one.
    func testEveryOtherPageKeepsTheTakeover() {
        let pages: [String?] = [
            "https://example.com/login",
            "http://127.evil.com/",
            "http://localhost.evil.com/",
            "http://10.0.0.2:3000/",
            "http://192.168.1.10/",
            "about:blank",
            "file:///Users/someone/login.html",
            nil
        ]
        for page in pages {
            XCTAssertNil(
                BrowserPasswordEntryPolicy.origin(pageURL: page, targetRefs: [nil]),
                page ?? "nil"
            )
        }
    }

    /// A frame is another document with its own grant, so its password fields stay with the user
    /// even on a loopback page, and one frame ref in a batch withholds the answer from all of it.
    func testATargetInsideAFrameKeepsTheTakeover() {
        let page = "http://localhost:3000/"
        XCTAssertNil(BrowserPasswordEntryPolicy.origin(pageURL: page, targetRefs: ["f1e3"]))
        XCTAssertNil(BrowserPasswordEntryPolicy.origin(pageURL: page, targetRefs: ["e2", "f1e3"]))
        XCTAssertNotNil(BrowserPasswordEntryPolicy.origin(pageURL: page, targetRefs: ["e2", "e3", nil]))
    }
}
