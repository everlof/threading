import AppKit

/// A container that reports pointer enter and exit without drawing or acting as a control.
///
/// Hover-presented surfaces use it as their root so the scheduler that opened them can count the
/// pointer crossing from the anchor onto the surface as staying. Keeping the tracking primitive
/// in the design system avoids each popover inventing another subtly different tracking area.
final class HoverTrackingView: NSView {

    var onHoverChange: ((Bool) -> Void)?
    /// Menus and popovers are presented outside this view's subtree. This callback lets a
    /// hover-owned container count them as part of the interaction that began inside it.
    var onThemedPresentationChange: ((Bool) -> Void)?

    /// An edge sensor observes geometry but must leave every click and drag to the content
    /// underneath it. Surface roots keep ordinary hit testing.
    var passesHitTestingThrough = false

    /// A window-edge affordance belongs only to the front window. Popover surface roots use
    /// `.activeAlways`, because an actionable child panel may temporarily become key.
    var tracksOnlyInKeyWindow = false {
        didSet { updateTrackingAreas() }
    }

    /// Whether the pointer's position is read again each time tracking is rebuilt (this view was
    /// placed, moved or resized), so a view built under a still pointer reports it as arriving,
    /// and one that moved out from under it as leaving.
    ///
    /// Off by default, for `hoverIsStale`'s reason: an arrival drives dwell timers and popovers,
    /// and synthesising one on every relayout would open a popover under a pointer that never
    /// moved. A row that only reveals its own controls has nothing to open, and needs it: a list
    /// rebuilt by the press of one of those controls (a login moved up a place) puts a new row
    /// under the pointer, and AppKit says nothing about a pointer that was inside a tracking area
    /// before the area existed, so the row would hide the control the next press is aimed at.
    var rederivesHoverFromPointer = false

    private var hoverTrackingArea: NSTrackingArea?
    /// The last answer given, so a re-read reports only a change.
    private var reportedHover = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [
                .mouseEnteredAndExited,
                tracksOnlyInKeyWindow ? .activeInKeyWindow : .activeAlways,
                .inVisibleRect
            ],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
        if rederivesHoverFromPointer { rederiveHover() }
    }

    override func mouseEntered(with event: NSEvent) {
        reportedHover = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        reportedHover = false
        onHoverChange?(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Leaving the window is a departure no tracking area reports.
        guard rederivesHoverFromPointer, window == nil, reportedHover else { return }
        reportedHover = false
        onHoverChange?(false)
    }

    /// Reports where the pointer is now, when that differs from the last report. Measured
    /// against the part of the view that is on screen, as the `.inVisibleRect` area is, and in a
    /// window that is not key only when the area is `.activeAlways`.
    private func rederiveHover() {
        guard let window else { return }
        let visible = bounds.intersection(visibleRect)
        let inside = !isHiddenOrHasHiddenAncestor
            && (!tracksOnlyInKeyWindow || window.isKeyWindow)
            && visible.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        guard inside != reportedHover else { return }
        reportedHover = inside
        onHoverChange?(inside)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        passesHitTestingThrough ? nil : super.hitTest(point)
    }
}

extension HoverTrackingView: ThemedMenuPresentationObserving {
    func themedMenuPresentationDidChange(isPresented: Bool) {
        onThemedPresentationChange?(isPresented)
    }
}

extension HoverTrackingView: ThemedPopoverPresentationObserving {
    func themedPopoverPresentationDidChange(isPresented: Bool) {
        onThemedPresentationChange?(isPresented)
    }
}
