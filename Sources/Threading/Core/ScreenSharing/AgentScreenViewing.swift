import Foundation
import ThreadingScreenKit

/// `screen_view`: the chat's agent looking at a screen in the chat's panel.
///
/// One read-only tool for every kind of screen. It lists the chat's screens and returns the newest
/// picture of one (`ScreenLook`), sized for a model, or, while that screen's last 30 seconds are
/// kept, a sheet of the seconds before now, read the way `video_frames` reads a recording. A look
/// joins the screen and leaves, so nothing is captured between questions and nothing streams into
/// the conversation. Whether the agent may see a screen is `AgentScreenView`'s answer, asked again
/// on every call. The agent is given no way to ask for a personal screen with a prompt: it is told
/// which menu row the person would choose.
@MainActor
enum AgentScreenViewing {
    /// The longest look back: everything a ring keeps.
    static let maximumSeconds = 30.0

    /// What happens to a screen once it is chosen, so tests can stand in for capture and the ring.
    struct Seeing {
        var look: @MainActor (any SharedScreenSource) async -> Result<ScreenLook.Picture, ScreenLook.Failure>
        var keepsLastSeconds: @MainActor (any SharedScreenSource) -> Bool
        var lastSeconds: @MainActor (any SharedScreenSource, Double) async -> Result<VideoFrameSheetResult, SheetFailure>

        static var live: Seeing {
            Seeing(
                look: { await ScreenLook.take(of: $0) },
                keepsLastSeconds: { ScreenClipKeeping.shared.isKeeping($0) },
                lastSeconds: { await AgentScreenViewing.sheet(ofLast: $1, secondsOf: $0) }
            )
        }
    }

    enum SheetFailure: Error, Equatable {
        case unavailable(ScreenClipKeeping.MovieUnavailable)
        case unreadable(String)
    }

    static func view(
        _ arguments: ScreenViewArguments,
        among screens: [any SharedScreenSource],
        seeing: Seeing = .live
    ) async -> MCPToolResult {
        let listed = screens.filter { $0.shareScreenID != nil }
        guard !listed.isEmpty else {
            return .failure(
                "This chat's panel shows no screen. simulator_prepare puts a Simulator there; "
                    + "the person shows their own iPhone with the iPhone button in the pane header."
            )
        }
        if let seconds = arguments.seconds, !(seconds > 0 && seconds <= maximumSeconds) {
            return .failure("seconds must be more than 0 and at most 30.")
        }

        let target: any SharedScreenSource
        if let requested = arguments.screen?.trimmingCharacters(in: .whitespacesAndNewlines),
           !requested.isEmpty {
            guard let match = listed.first(where: { $0.shareScreenID?.rawValue == requested }) else {
                return .failure("No screen \(requested) in this chat's panel.\n\n" + list(listed, seeing))
            }
            target = match
        } else {
            let viewable = listed.filter(AgentScreenView.mayView)
            if viewable.count == 1 {
                target = viewable[0]
            } else if viewable.isEmpty {
                return .failure(notAllowed(listed[0]) + "\n\n" + list(listed, seeing))
            } else {
                return .success(
                    "This chat's panel shows several screens. Call again with screen set to one of "
                        + "these ids.\n\n" + list(listed, seeing)
                )
            }
        }

        guard AgentScreenView.mayView(target) else {
            return .failure(notAllowed(target) + "\n\n" + list(listed, seeing))
        }
        if let seconds = arguments.seconds {
            return await lastSeconds(seconds, of: target, seeing: seeing)
        }
        return await newestPicture(of: target, seeing: seeing)
    }

    // MARK: - Private Methods

    private static func newestPicture(of target: any SharedScreenSource, seeing: Seeing) async -> MCPToolResult {
        switch await seeing.look(target) {
        case .success(let picture):
            return .picture(
                "\(title(of: target)), \(picture.pixelWidth)×\(picture.pixelHeight), "
                    + age(of: picture.time) + " Looking never touches it.",
                jpegData: picture.jpeg
            )
        case .failure(.noPicture):
            return .failure(
                "No picture of \(target.shareScreenName) arrived within 5 seconds; it is "
                    + "\(statusWords(target.shareStatus)). Try again in a moment."
            )
        case .failure(.wentAway):
            return .failure("The tab showing \(target.shareScreenName) closed while you were looking.")
        case .failure(.encodingFailed):
            return .failure("The picture of \(target.shareScreenName) could not be encoded.")
        }
    }

    private static func lastSeconds(
        _ seconds: Double,
        of target: any SharedScreenSource,
        seeing: Seeing
    ) async -> MCPToolResult {
        guard seeing.keepsLastSeconds(target) else {
            return .failure(
                "The last 30 seconds of \(target.shareScreenName) are not being kept, so there is "
                    + "nothing to look back over. The person turns that on with Keep the Last 30 "
                    + "Seconds in its menu. Without seconds you get the picture on screen now."
            )
        }
        switch await seeing.lastSeconds(target, seconds) {
        case .success(let sheet):
            return .screenshot(
                sheet.report(
                    fileName: "\(title(of: target)), the last \(Self.seconds(seconds))",
                    destination: "Times count from the start of what was kept, which ends now. "
                        + "Shown to you only; call again with fewer seconds to look closer."
                ),
                pngData: sheet.pngData,
                includeImage: true
            )
        case .failure(.unavailable(.notKeeping)):
            return .failure("The last 30 seconds of \(target.shareScreenName) stopped being kept.")
        case .failure(.unavailable(.nothingKeptYet)):
            return .failure("Nothing of \(target.shareScreenName) has been kept yet. Try again in a moment.")
        case .failure(.unavailable(.writeFailed)):
            return .failure("The kept seconds of \(target.shareScreenName) could not be written.")
        case .failure(.unreadable(let reason)):
            return .failure("The kept seconds of \(target.shareScreenName) could not be read: \(reason)")
        }
    }

    /// The kept seconds of a screen as a sheet over the last `seconds` of them.
    static func sheet(
        ofLast seconds: Double,
        secondsOf target: any SharedScreenSource
    ) async -> Result<VideoFrameSheetResult, SheetFailure> {
        let read = await ScreenClipKeeping.shared.withLastSecondsMovie(of: target) { movie in
            do {
                let clip = try await VideoFrameSheet.probe(movie)
                let request = VideoFrameSheetRequest(
                    url: movie,
                    start: max(0, clip.duration - seconds),
                    end: nil,
                    crop: nil,
                    frames: nil
                )
                return Result<VideoFrameSheetResult, SheetFailure>.success(try await VideoFrameSheet.make(request))
            } catch {
                return .failure(.unreadable(error.localizedDescription))
            }
        }
        switch read {
        case .success(let sheet): return sheet
        case .failure(let unavailable): return .failure(.unavailable(unavailable))
        }
    }

    /// One line per screen: its id, what it is, whether the agent may see it, and whether it can
    /// be looked back over.
    private static func list(_ screens: [any SharedScreenSource], _ seeing: Seeing) -> String {
        "Screens in this chat's panel:\n" + screens.map { screen in
            var line = "- \(screen.shareScreenID?.rawValue ?? ""): \(title(of: screen)), "
                + statusWords(screen.shareStatus)
            if !AgentScreenView.mayView(screen) {
                line += "; not shown to you until the person allows it"
            }
            if seeing.keepsLastSeconds(screen) {
                line += "; its last 30 seconds are kept"
            }
            return line
        }.joined(separator: "\n")
    }

    private static func notAllowed(_ screen: any SharedScreenSource) -> String {
        "\(screen.shareScreenName) is the person's own iPhone, which shows everything on it, "
            + "notifications included, so you see it only while they allow it: they choose Let the "
            + "Agent See This Screen in its menu, or in the menu of the iPhone button in the pane "
            + "header. Tell them that rather than calling again."
    }

    private static func title(of screen: any SharedScreenSource) -> String {
        "\(screen.shareScreenName) (\(kind(of: screen)))"
    }

    private static func kind(of screen: any SharedScreenSource) -> String {
        switch screen.shareScreenID {
        case .simulator: return "iOS Simulator"
        case .android: return "Android device"
        case .iPhone: return screen.shareTraits.isPersonal ? "the person's own iPhone" : "iPhone"
        case nil: return "screen"
        }
    }

    private static func statusWords(_ status: SharedScreenStatus) -> String {
        switch status {
        case .connecting: return "starting"
        case .live: return "live"
        case .busy: return "busy for a moment"
        case .reconnecting: return "reconnecting"
        case .unavailable: return "unavailable"
        }
    }

    private static func seconds(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) seconds" : String(format: "%.1f seconds", value)
    }

    /// A look takes an older picture only when no newer one came, which a still screen and a
    /// tab that could not capture both look like; the age lets the agent tell.
    static func age(of time: SharedScreenTime, now: SharedScreenTime = .now) -> String {
        let elapsed = now > time ? Double(now.uptimeNanoseconds - time.uptimeNanoseconds) / 1_000_000_000 : 0
        guard elapsed >= 1 else { return "the picture on screen just now." }
        return "the newest picture, shown \(Int(elapsed.rounded())) seconds ago: the screen has not "
            + "changed since, or a newer picture could not be captured."
    }
}
