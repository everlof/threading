import AppKit
import XCTest

/// Every SF Symbol the source names by a literal resolves on this system.
///
/// A name that does not exist is not an error anywhere: `NSImage(systemSymbolName:)` answers
/// `nil`, and the control, menu row or tool row it was meant to mark simply draws without it.
/// `arrow.right.folder` — the real symbol is `arrow.forward.folder` — left Move to Checkout,
/// each checkout under it, the `set_session_checkout` tool and its palette command without a
/// mark, and `person.crop.circle.badge.arrow.forward` did the same to the iPhone's Move Chat.
///
/// The iPhone app's names are checked here too: SF Symbols is one catalogue on both platforms,
/// so a name missing on the Mac is missing on the phone. A symbol that genuinely exists on iOS
/// alone would need an exception in `platformOnly`.
final class SymbolNameResolutionTests: XCTestCase {
    private static let scannedDirectories = ["Sources/Threading", "Sources/ThreadingMobile"]

    /// The places a symbol name is written as a literal: an argument label that only ever takes
    /// one, the menu icon helpers, and a `…Symbol` constant.
    private static let literalPattern = #"(?:\b(?:symbol|symbolName|systemSymbolName|systemImage|systemName|iconName|icon):\s*|\.(?:symbol|accessorySymbol)\(\s*|static let [A-Za-z]*[sS]ymbol\s*=\s*)"([a-z0-9]+(?:\.[a-z0-9]+)*)""#

    private static let platformOnly: Set<String> = []

    func testEverySymbolNamedInTheSourceResolves() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let expression = try NSRegularExpression(pattern: Self.literalPattern)
        var namesByFile: [String: Set<String>] = [:]

        for directory in Self.scannedDirectories {
            let root = repositoryRoot.appendingPathComponent(directory)
            let files = try XCTUnwrap(
                FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil),
                "\(directory) is missing, so this test checks nothing"
            )
            for case let file as URL in files where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                let range = NSRange(source.startIndex..., in: source)
                for match in expression.matches(in: source, range: range) {
                    guard let name = Range(match.range(at: 1), in: source).map({ String(source[$0]) })
                    else { continue }
                    namesByFile[file.path.replacingOccurrences(of: repositoryRoot.path + "/", with: ""),
                                default: []].insert(name)
                }
            }
        }

        let allNames = namesByFile.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        XCTAssertGreaterThan(allNames.count, 100, "the scan found too few names to be reading the source")

        for (file, names) in namesByFile.sorted(by: { $0.key < $1.key }) {
            for name in names.sorted() where !Self.platformOnly.contains(name) {
                XCTAssertNotNil(
                    NSImage(systemSymbolName: name, accessibilityDescription: nil),
                    "\(file) names the SF Symbol \"\(name)\", which does not exist; it draws nothing"
                )
            }
        }
    }
}
