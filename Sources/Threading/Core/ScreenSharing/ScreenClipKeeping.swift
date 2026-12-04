import Foundation
import ThreadingScreenKit

/// The last 30 seconds of a chat's screens: which tabs keep them, and sending them to the chat as
/// a movie.
///
/// Keeping is per tab and only while the person has turned it on, so nothing survives a relaunch,
/// and nothing reaches disk until a clip is sent. A keeper is one more consumer of the tab's
/// screen, so the tab keeps capturing while it is hidden, and a tab that closes takes its keeper
/// with it. Each ring holds at most 30 seconds and 16 MB, and four run at once at most.
@MainActor
final class ScreenClipKeeping {
    static let shared = ScreenClipKeeping()
    /// Four rings at 16 MB each bound what keeping can hold on this Mac.
    static let maximumKeepers = 4

    enum SendOutcome: Equatable {
        case sent
        case notKeeping
        case nothingKeptYet
        /// The chat has no input to take a movie now.
        case chatUnavailable
        case writeFailed

        /// What the tab's status line says about it.
        var statusMessage: String {
            switch self {
            case .sent: return L10n.string("Sent the last 30 seconds to the chat")
            case .notKeeping: return L10n.string("Keep the last 30 seconds first.")
            case .nothingKeptYet: return L10n.string("Nothing kept yet")
            case .chatUnavailable: return L10n.string("The chat cannot take it now")
            case .writeFailed: return L10n.string("Could not write the movie")
            }
        }
    }

    /// Where a clip goes: the chat beside its input, in the app.
    struct Destination {
        var canReceive: @MainActor (SessionID) -> Bool
        /// Files the movie with the chat and stages it; false when the chat refused it.
        var stage: @MainActor (_ movie: URL, _ screenName: String, _ sessionID: SessionID) -> Bool

        static var chat: Destination {
            Destination(
                canReceive: { SessionContextHandoff.canReceiveContext(for: $0) },
                stage: { ScreenClipChatHandoff.stage($0, screenName: $1, for: $2) }
            )
        }
    }

    private var keepers: [ObjectIdentifier: ScreenClipKeeper] = [:]
    private let makeRecorder: () -> ScreenClipRecorder
    private let destination: Destination

    init(makeRecorder: @escaping () -> ScreenClipRecorder = { ScreenClipRecorder() }, destination: Destination = .chat) {
        self.makeRecorder = makeRecorder
        self.destination = destination
    }

    var keeperCount: Int { keepers.count }

    func isKeeping(_ source: any SharedScreenSource) -> Bool {
        keepers[ObjectIdentifier(source)]?.keeps(source) == true
    }

    /// Whether this tab could start keeping: it shows a screen, and fewer than four are kept.
    func canStartKeeping(_ source: any SharedScreenSource) -> Bool {
        source.shareScreenID != nil && keepers.count < Self.maximumKeepers
    }

    /// Starts keeping the tab's last 30 seconds, or stops and forgets them. Starting is refused
    /// when the tab shows nothing or four tabs keep theirs already. Returns whether it keeps them
    /// now.
    @discardableResult
    func toggleKeeping(_ source: any SharedScreenSource) -> Bool {
        let key = ObjectIdentifier(source)
        if let keeper = keepers.removeValue(forKey: key) {
            // Asked before stopping, which forgets the source. A keeper of a tab that has gone and
            // left its address to this one is only cleared away.
            let keptThisTab = keeper.keeps(source)
            keeper.stop()
            if keptThisTab { return false }
        }
        guard canStartKeeping(source) else { return false }
        let keeper = ScreenClipKeeper(recorder: makeRecorder())
        keeper.onEnded = { [weak self, weak keeper] in
            guard let self, let keeper, self.keepers[key] === keeper else { return }
            self.keepers[key] = nil
        }
        keepers[key] = keeper
        keeper.keep(source)
        return true
    }

    /// Why a tab has no movie of its last seconds to give.
    enum MovieUnavailable: Error, Equatable {
        case notKeeping
        case nothingKeptYet
        case writeFailed

        var sendOutcome: SendOutcome {
            switch self {
            case .notKeeping: return .notKeeping
            case .nothingKeptYet: return .nothingKeptYet
            case .writeFailed: return .writeFailed
            }
        }
    }

    /// Writes the tab's last 30 seconds as a movie and stages it in the chat beside its input.
    func sendLastSeconds(of source: any SharedScreenSource, to sessionID: SessionID) async -> SendOutcome {
        guard isKeeping(source) else { return .notKeeping }
        guard destination.canReceive(sessionID) else { return .chatUnavailable }
        let staged = await withLastSecondsMovie(of: source) { movie in
            self.destination.stage(movie, source.shareScreenName, sessionID)
        }
        switch staged {
        case .success(let accepted): return accepted ? .sent : .chatUnavailable
        case .failure(let unavailable): return unavailable.sendOutcome
        }
    }

    /// Hands `use` the tab's kept seconds as a movie, named the way captures are, that exists only
    /// while `use` runs. Sending stages it in the chat; the agent's `screen_view` reads it as a
    /// sheet of pictures.
    func withLastSecondsMovie<Value>(
        of source: any SharedScreenSource,
        _ use: (URL) async -> Value
    ) async -> Result<Value, MovieUnavailable> {
        guard let keeper = keepers[ObjectIdentifier(source)], keeper.keeps(source) else {
            return .failure(.notKeeping)
        }
        guard let clip = await keeper.clip(endingAt: .now) else { return .failure(.nothingKeptYet) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("threading-clip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent(Self.movieName(for: source.shareScreenName))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await ScreenClipWriter.write(clip, to: movie)
        } catch {
            EventLog.shared.record(.session, "Could not write a screen's last 30 seconds", [
                "error": String(describing: error),
            ])
            return .failure(.writeFailed)
        }
        return .success(await use(movie))
    }

    /// "<screen> last 30 seconds yyyy-MM-dd at HH.mm.ss.mp4", the way captures are named.
    static func movieName(for screenName: String, at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let safeName = screenName.replacingOccurrences(of: "/", with: "-")
        return "\(safeName) last 30 seconds \(formatter.string(from: date)).mp4"
    }
}

/// Hands a screen's last 30 seconds to its chat: the movie filed with the chat's attachments, then
/// staged beside its input with the path an agent opens it by, since `video_frames` reads a movie
/// by its path.
@MainActor
enum ScreenClipChatHandoff {
    @discardableResult
    static func stage(_ movie: URL, screenName: String, for sessionID: SessionID) -> Bool {
        guard SessionContextHandoff.canReceiveContext(for: sessionID),
              let attachment = SessionAttachmentStore.shared.recordSnapshot(
                of: movie,
                sessionID: sessionID,
                origin: .user,
                preferredName: movie.lastPathComponent
              ) else { return false }
        let context = ConversationContextAttachment(
            kind: .reference,
            source: .attachment,
            title: L10n.format("Last 30 seconds of %@", screenName),
            excerpt: attachment.url.path,
            locator: attachment.relativePath
        )
        SessionContextHandoff.stage(context, fileURL: attachment.url, for: sessionID)
        EventLog.shared.record(.session, "Staged a screen's last 30 seconds", [
            "session": sessionID.uuidString,
        ])
        return true
    }
}
