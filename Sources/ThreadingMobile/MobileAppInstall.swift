import Foundation
import ThreadingMarkdownModel
import ThreadingRemoteKit

/// A deliberately narrow action, separate from MarkdownLinkPolicy's ordinary web links.
/// The label is a proposal from the answer; iOS verifies the package and owns installation.
struct MobileAppInstallLink: Equatable, Sendable {
    static let maximumSourceBytes = 64 * 1_024
    static let maximumURLBytes = 4_096
    let title: String
    let manifestURL: URL
    let url: URL
    let host: String

    init?(title: String, destination: String) {
        guard let target = RemoteAppInstallURL(destination) else { return nil }
        let title = String(title.unicodeScalars.prefix(160))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        guard !title.isEmpty, !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.title = title
        self.manifestURL = target.manifestURL
        self.url = target.url
        self.host = target.host
    }

    /// Runs on the result worker for a settled answer. Never scans transcript history or
    /// fetches the manifest. Two offers fit beside Review within the existing three-card bound.
    static func links(in answer: String) -> [Self] {
        let bounded = String(decoding: answer.utf8.prefix(maximumSourceBytes), as: UTF8.self)
        guard bounded.range(of: "itms-services:", options: .caseInsensitive) != nil else { return [] }
        var result: [Self] = []
        func collect(_ runs: [MarkdownInline]) {
            for run in runs {
                guard result.count < 2 else { return }
                switch run {
                case .link(let label, let destination):
                    if let offer = Self(title: MarkdownInline.plainText(label), destination: destination),
                       !result.contains(where: { $0.manifestURL == offer.manifestURL }) { result.append(offer) }
                case .strong(let children), .emphasis(let children), .strikethrough(let children): collect(children)
                default: break
                }
            }
        }
        for block in MarkdownDocument(parsing: bounded).blocks {
            guard result.count < 2 else { break }
            switch block {
            case .paragraph(let runs), .heading(_, let runs): collect(runs)
            case .bullets(let items), .ordered(_, let items):
                for runs in items { collect(runs) }
            default: break // Quoted examples, code and tables do not offer installations.
            }
        }
        return result
    }

    /// The native prose renderer keeps this action's label readable without printing a long
    /// bearer URL. It stays plain text; the separate card is the only installation control.
    static func inlineLabel(in characters: [Character], at index: Int) -> (text: String, end: Int)? {
        guard characters[index] == "[",
              let close = characters[index..<min(characters.count, index + 162)].firstIndex(of: "]"),
              close + 2 < characters.count, characters[close + 1] == "(",
              String(characters[(close + 2)..<min(characters.count, close + 16)]).lowercased() == "itms-services:",
              let end = characters[(close + 2)..<min(characters.count, close + 2 + maximumURLBytes)].firstIndex(of: ")"),
              let offer = Self(title: String(characters[(index + 1)..<close]), destination: String(characters[(close + 2)..<end])) else { return nil }
        return (offer.title, end + 1)
    }
}

/// One in-flight handoff per conversation, including across cell reuse. A short monotonic
/// guard also absorbs the second tap of a double tap if UIKit completes the first immediately.
@MainActor
final class MobileAppInstallHandoff {
    struct State: Equatable {
        enum Phase { case opening, handedOff, failed }
        let url: URL
        let phase: Phase
    }
    private(set) var state: State?
    private var lastStart: TimeInterval?

    func request(
        _ offer: MobileAppInstallLink,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        open: (URL, @escaping @MainActor (Bool) -> Void) -> Void,
        changed: @escaping @MainActor (State) -> Void
    ) {
        guard state?.phase != .opening, lastStart.map({ now - $0 >= 2 }) ?? true else { return }
        lastStart = now
        let opening = State(url: offer.url, phase: .opening)
        state = opening
        changed(opening)
        open(offer.url) { [weak self] opened in
            guard let self else { return }
            let result = State(url: offer.url, phase: opened ? .handedOff : .failed)
            self.state = result
            changed(result)
        }
    }
}
