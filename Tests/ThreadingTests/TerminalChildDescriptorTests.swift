import Darwin
import SwiftTerm
import XCTest

/// A terminal's shell starts with standard input, output and error, and nothing else of the app's.
///
/// SwiftTerm forks with `forkpty`, which copies every descriptor the app holds, and `execve` keeps
/// whatever is not close-on-exec. Two login shells this app had started held the Face ID approvals
/// listener, cache files, pipes and `project-activity.json` a day later.
final class TerminalChildDescriptorTests: XCTestCase {
    func testAShellInheritsNoDescriptorAboveStandardError() throws {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        defer { ends.forEach { close($0) } }
        // A pipe is not close-on-exec unless asked: what a host leaves open by accident.
        XCTAssertEqual(fcntl(ends[1], F_GETFD) & FD_CLOEXEC, 0)
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        let script = "[ -e /dev/fd/\(ends[1]) ] && echo INHERITED || echo CLOSED"
        let child = try XCTUnwrap(PseudoTerminalHelpers.fork(
            andExec: "/bin/sh", args: ["/bin/sh", "-c", script], env: ["PATH=/usr/bin:/bin"],
            desiredWindowSize: &size
        ))
        defer { close(child.masterFd) }

        let output = Self.readUntilClosed(child.masterFd, within: 5)
        var status: Int32 = 0
        _ = waitpid(child.pid, &status, 0)
        XCTAssertTrue(output.contains("CLOSED"), output)
        XCTAssertFalse(output.contains("INHERITED"), output)
    }

    /// What the child wrote, until its side of the terminal closes or the deadline passes.
    private static func readUntilClosed(_ descriptor: Int32, within seconds: Int) -> String {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        while Date() < deadline {
            var readable = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&readable, 1, 100) >= 0 else { break }
            guard readable.revents != 0 else { continue }
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            output.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
