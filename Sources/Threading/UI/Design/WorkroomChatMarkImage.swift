import AppKit
import ThreadingRemoteKit

// MARK: - Workroom Chat Mark Image

/// A chat's mark as an image: the same drawing the person's phone makes from the same indices
/// (`WorkroomChatMarkDrawing`), so the owner sees the chat the way the person answering it does.
///
/// Drawn when asked for and cached by what is drawn — the mark, the initial and the style — so a
/// rename that keeps the initial or a pane that redraws costs nothing. The colours are content,
/// not chrome: they identify a chat, and a theme does not repaint them.
@MainActor
enum WorkroomChatMarkImage {

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        // A pane shows one chat's mark; a handful of open chats keep theirs warm.
        cache.countLimit = 64
        return cache
    }()

    static func image(for mark: RemoteWorkroomChatMarkDTO, name: String, style: WorkroomChatMarkStyle,
                      side: CGFloat) -> NSImage {
        let key = [mark.key, String(mark.colour), String(mark.shape), String(mark.texture), mark.symbol ?? "",
                   WorkroomChatMarkDrawing.initial(of: name), style.rawValue, String(Int(side))]
            .joined(separator: "|") as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            WorkroomChatMarkDrawing.draw(mark, name: name, style: style, in: context, rect: bounds, flipped: false)
            return true
        }
        image.accessibilityDescription = name
        cache.setObject(image, forKey: key)
        return image
    }
}
