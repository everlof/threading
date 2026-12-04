import WebKit

/// An operation needs runnable host/WebKit processes while native keyboard focus stays user-owned.
/// Restore idle scheduling and window-occlusion detection when the final overlapping operation
/// finishes, including failures and native deadlines.
@MainActor
final class BrowserExecutionActivity {
    private struct Entry {
        var count: Int
        let restore: () -> Void
    }

    @MainActor
    private struct RenderingEntry {
        var count: Int
        let host: BackgroundRenderingHost?
        let restoreOcclusionDetection: () -> Void
        let finishKeyboardFocus: () -> Void

        func restore() {
            // WebKit's setter only changes a flag. Restore it before reattachment so the
            // ensuing visibility update observes the idle policy, including while locked.
            restoreOcclusionDetection()
            host?.restore()
            finishKeyboardFocus()
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var renderingEntries: [ObjectIdentifier: RenderingEntry] = [:]
    private var processActivity: (any NSObjectProtocol)?
    private var presentationUpdateScheduled = false

    func begin(for page: WKWebView) -> () -> Void {
        let pageKey = ObjectIdentifier(page)
        // Protect focus before reparenting the page, and retire it with the rendering entry.
        let finishKeyboardFocus = renderingEntries[pageKey]?.finishKeyboardFocus
            ?? BrowserKeyboardFocus.beginAgentOperation(on: page)
        let preferences = page.configuration.preferences
        let key = ObjectIdentifier(preferences)
        if entries.isEmpty {
            processActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Completing an agent browser operation"
            )
        }
        if var entry = entries[key] {
            entry.count += 1
            entries[key] = entry
        } else {
            let restore: () -> Void
            if #available(macOS 14.0, *) {
                let previous = preferences.inactiveSchedulingPolicy
                preferences.inactiveSchedulingPolicy = .none
                restore = { preferences.inactiveSchedulingPolicy = previous }
            } else {
                restore = {}
            }
            entries[key] = Entry(count: 1, restore: restore)
        }
        if var entry = renderingEntries[pageKey] {
            entry.count += 1
            renderingEntries[pageKey] = entry
        } else {
            // Even our transparent transport becomes occluded at screen lock. Process
            // scheduling alone cannot resume WebKit's visibility-gated animation callbacks.
            let restoreOcclusionDetection = BrowserWindowOcclusionPolicy.disable(for: page)
            let host = page.superview == nil ? nil : BackgroundRenderingHost(content: page)
            renderingEntries[pageKey] = RenderingEntry(
                count: 1, host: host, restoreOcclusionDetection: restoreOcclusionDetection,
                finishKeyboardFocus: finishKeyboardFocus
            )
        }
        var finished = false
        return {
            guard !finished else { return }
            finished = true
            self.endRendering(pageKey)
            self.end(key)
        }
    }

    func updatePresentation() {
        // Only operations currently in flight, never all retained tabs or sessions.
        for entry in renderingEntries.values { entry.host?.update() }
    }

    func presentationDidChange() {
        updatePresentation()
        guard !renderingEntries.isEmpty, !presentationUpdateScheduled else { return }
        presentationUpdateScheduled = true
        // AppKit reports a child's window attachment before DisplayPane finishes unhiding its
        // ancestor. Recheck once after that hierarchy transaction, coalescing its callbacks.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentationUpdateScheduled = false
            self.updatePresentation()
        }
    }

    func setFrame(_ frame: CGRect, for page: WKWebView) {
        if let host = renderingEntries[ObjectIdentifier(page)]?.host {
            host.setFrame(frame)
        } else {
            page.frame = frame
        }
    }

    func isRenderingInBackground(_ page: WKWebView) -> Bool {
        renderingEntries[ObjectIdentifier(page)]?.host?.isRenderingInBackground == true
    }

    private func endRendering(_ key: ObjectIdentifier) {
        guard var entry = renderingEntries[key] else { return }
        entry.count -= 1
        if entry.count > 0 {
            renderingEntries[key] = entry
        } else {
            renderingEntries.removeValue(forKey: key)
            entry.restore()
        }
    }

    private func end(_ key: ObjectIdentifier) {
        guard var entry = entries[key] else { return }
        entry.count -= 1
        if entry.count > 0 {
            entries[key] = entry
        } else {
            entries.removeValue(forKey: key)
            entry.restore()
            if entries.isEmpty, let processActivity {
                ProcessInfo.processInfo.endActivity(processActivity)
                self.processActivity = nil
            }
        }
    }

    isolated deinit {
        for entry in renderingEntries.values { entry.restore() }
        for entry in entries.values { entry.restore() }
        if let processActivity { ProcessInfo.processInfo.endActivity(processActivity) }
    }
}

/// Isolates the WebKit SPI also used by WebKitTestRunner and Playwright's Cocoa host.
/// There is no public equivalent for page visibility. Missing accessors leave the existing
/// host/readiness deadline in force; never assume an OS version guarantees private API.
@MainActor
private enum BrowserWindowOcclusionPolicy {
    private static let getter = NSSelectorFromString("_windowOcclusionDetectionEnabled")
    private static let setter = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    private typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    private typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void

    static func disable(for page: WKWebView) -> () -> Void {
        guard page.responds(to: getter), page.responds(to: setter),
              let getImplementation = page.method(for: getter),
              let setImplementation = page.method(for: setter)
        else { return {} }
        let read = unsafeBitCast(getImplementation, to: Getter.self)
        let write = unsafeBitCast(setImplementation, to: Setter.self)
        let previous = read(page, getter)
        write(page, setter, false)
        return { write(page, setter, previous) }
    }
}
