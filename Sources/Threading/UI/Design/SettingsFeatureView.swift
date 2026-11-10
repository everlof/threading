import AppKit

// MARK: - Settings Feature View

/// One feature on a settings card — a way in, an account, an integration — as one card row: the
/// header `SettingsUI.featureRow` builds, and the facts and finer controls that fold out under it.
///
/// The detail is kept rather than rebuilt, so a page goes on writing live values into it while it
/// is folded away and opening it shows them at once. Folded, it leaves the view tree instead of
/// hiding in it: a hidden row still answers a search for its title, and a reveal that scrolls to
/// a view nobody can see has done nothing. The settings search asks the feature to open instead
/// (`SettingsRowReveal.swift`).
///
/// Chooses no visible styling of its own: the header and the detail draw themselves, and the
/// card the feature sits in draws the dividers between features.
final class SettingsFeatureView: NSView {

    // MARK: - Properties

    /// The header's disclosure, which owns the open state and the chevron that shows it.
    let disclosure: ThemedDisclosureRow
    /// What folds out, or nil for a feature with nothing more to say.
    let detail: NSView?
    /// Called after the person opens or closes the feature — never when the page sets it.
    var onToggle: ((Bool) -> Void)?

    var isExpanded: Bool { disclosure.isExpanded }

    private let stack = NSStackView()

    // MARK: - Initialization

    init(header: NSView, disclosure: ThemedDisclosureRow, detail: NSView?) {
        self.disclosure = disclosure
        self.detail = detail
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        header.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        disclosure.onToggle = { [weak self] expanded in
            guard let self else { return }
            showDetail(expanded)
            onToggle?(expanded)
        }
        showDetail(disclosure.isExpanded)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    /// Opens or closes the feature as the page decides, without calling `onToggle`.
    func setExpanded(_ expanded: Bool) {
        disclosure.isExpanded = expanded
        showDetail(expanded)
    }

    // MARK: - Private Methods

    /// Puts the detail into the stack or takes it out. Its width constraint goes with it, so a
    /// detail laid out once more after it returns is laid out at the stack's width, not the last.
    private func showDetail(_ expanded: Bool) {
        guard let detail else { return }
        let isShown = detail.superview === stack
        guard expanded != isShown else { return }
        if expanded {
            detail.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(detail)
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            stack.removeArrangedSubview(detail)
            detail.removeFromSuperview()
        }
    }
}
