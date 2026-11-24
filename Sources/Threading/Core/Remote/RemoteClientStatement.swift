import Foundation

/// What a remote client says about itself that the Mac only writes down: its app version, and
/// why it withdrew a registration. Neither decides anything, so neither is trusted — each is cut
/// to a short run of plain characters before it reaches the log, and anything else is dropped.
///
/// Added after a workroom member's phone lost its membership (2026-11-23) and the Mac's log could
/// say neither which build the phone ran nor that the phone had removed the membership itself.
enum RemoteClientStatement {
    private enum Limits {
        static let version = 32
        static let reason = 32
    }

    /// `1.0 (5)`: digits, letters, dots, spaces, parentheses and hyphens.
    static func version(_ value: String?) -> String? {
        clean(value, limit: Limits.version, allowing: CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: ". ()-")))
    }

    /// A machine token such as `workroomEnded`.
    static func reason(_ value: String?) -> String? {
        clean(value, limit: Limits.reason, allowing: CharacterSet.alphanumerics)
    }

    private static func clean(_ value: String?, limit: Int, allowing allowed: CharacterSet) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
              value.count <= limit,
              value.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else { return nil }
        return value
    }
}
