import AppKit
import XCTest
@testable import Threading

/// Every built-in settings page in the shipping shell, light and dark, for review.
///
/// Settings is reviewed by picture. The defects a page accumulates — a sentence where a fact
/// belongs, one state said in four vocabularies, a button stretched across a card — pass every
/// assertion about frames, and are obvious on a page drawn whole. Opt-in, because it builds every
/// page with whatever the developer's own data gives it: set `THREADING_RENDER_OUT`.
@MainActor
final class SettingsPagesRenderTests: HostedStoreTestCase {

    private enum Render {
        /// Taller than any page, so the whole of one is inside the scroll view's clip; the
        /// picture is then trimmed to what the page actually holds.
        static let height: CGFloat = 4_000

        /// Pages that build their rows on appearance, which a window that is never shown does
        /// not deliver — drawn without it, they were a header over nothing. Only pages whose
        /// appearance work is a local read: Usage Windows asks the network for fresh readings
        /// and Motion starts listening to system audio, so neither is woken here.
        static let loadsOnAppearance: Set<String> = ["remote-hosts", "archived"]
    }

    func testRendersEveryPageToImages() throws {
        guard let output = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"],
              !output.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw every settings page")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for page in SettingsPages.builtIn {
            for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                var png: Data?
                appearance.performAsCurrentDrawingAppearance {
                    png = render(page, appearance: appearance)
                }
                let data = try XCTUnwrap(png, "\(page.id) rendered nothing in \(name)")
                try data.write(
                    to: directory.appendingPathComponent("settings-page-\(page.id)-\(name).png")
                )
            }
        }
    }

    /// One page in a pane the shell's own installer pins it into, inside a window that is never
    /// ordered on screen.
    private func render(_ page: SettingsPages.Page, appearance: NSAppearance) -> Data? {
        let size = NSSize(
            width: SettingsUIDefaults.pageWidth + Design.Spacing.large * 2,
            height: Render.height
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = root
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        root.addSubview(host)
        host.appearance = appearance
        host.wantsLayer = true
        host.layer?.backgroundColor = Design.Surface.ground.cgColor

        let controller = page.make()
        controller.view.appearance = appearance
        SettingsUI.install(page: controller.view, in: host)
        if Render.loadsOnAppearance.contains(page.id) {
            controller.viewWillAppear()
        }
        AppThemeRefresh.repaint(host)
        host.layoutSubtreeIfNeeded()

        if let scroll = Self.walk(controller.view).compactMap({ $0 as? NSScrollView }).first,
           let document = scroll.documentView {
            let chrome = controller.view.frame.height - scroll.frame.height
            let needed = (chrome + document.fittingSize.height).rounded(.up)
            if needed > 0, needed < host.frame.height {
                host.setFrameSize(NSSize(width: host.frame.width, height: needed))
                host.layoutSubtreeIfNeeded()
            }
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    private static func walk(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { walk($0) }
    }
}
