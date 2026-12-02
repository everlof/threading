import SwiftUI
import ThreadingRemoteKit
import UIKit

/// Host-owned offers: the target, insertion policy and activation authority are never supplied
/// by a theme or inferred from terminal output. There are at most three rows before views exist.
struct MobileSessionActionTray: View {
    @ObservedObject var connection: RemoteSessionConnection
    let insert: (String) -> Bool
    @Environment(\.remoteTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var contentHeight: CGFloat = MobileSessionActionMetrics.maximumHeight

    var body: some View {
        VStack(spacing: 0) {
            if let publication = connection.displayedSessionActions {
                ScrollView(.vertical) {
                    VStack(spacing: MobileDesign.Spacing.tight) {
                        ForEach(publication.actions) { action in
                            row(action, publicationID: publication.publicationID)
                        }
                        if let notice = connection.sessionActionNotice {
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(theme.label)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(MobileDesign.Spacing.small)
                                .background(theme.floatingSurface, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                .accessibilityIdentifier("session-actions-notice")
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: min(contentHeight, MobileSessionActionMetrics.maximumHeight))
                .scrollBounceBehavior(.basedOnSize)
                .padding(.horizontal, MobileDesign.Spacing.small)
                .padding(.vertical, MobileDesign.Spacing.tight)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(MobileL10n.string("Agent actions"))
                .accessibilityIdentifier("session-actions-tray")
            }
        }
        .onAppear { connection.sessionActionSurfaceIsVisible = true }
        .onDisappear { connection.sessionActionSurfaceIsVisible = false }
        // Observe activation even when only the toolbar shortcut remains.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            connection.expireSessionActions()
        }
    }

    private func row(_ action: RemoteSessionAction, publicationID: String) -> some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: MobileDesign.Spacing.small) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
                        detail(action)
                        activateButton(action, publicationID: publicationID)
                    }
                } else {
                    HStack(spacing: MobileDesign.Spacing.small) {
                        detail(action)
                        activateButton(action, publicationID: publicationID)
                    }
                }
            }
            Button { connection.dismissSessionAction(action, publicationID: publicationID) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.medium))
                    .frame(width: MobileDesign.Size.minimumTapTarget, height: MobileDesign.Size.minimumTapTarget)
            }
            .buttonStyle(MobileSessionActionButtonStyle(theme: theme))
            .accessibilityLabel(MobileL10n.string("Dismiss action"))
            .accessibilityValue(action.label)
            .accessibilityIdentifier("session-action-dismiss-\(action.id)")
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .padding(.leading, MobileDesign.Spacing.medium)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? MobileDesign.Spacing.small : MobileDesign.Spacing.tight)
        .background(theme.floatingSurface, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .accessibilityElement(children: .contain)
    }

    private func detail(_ action: RemoteSessionAction) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
            Text(action.label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.label)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
            // Horizontal reading preserves every character without letting a 4-KiB command
            // consume the terminal. VoiceOver receives the complete target as one value.
            ScrollView(.horizontal, showsIndicators: true) {
                Text(action.kind == .install ? (action.destinationHost ?? "") : action.value)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(action.kind == .command ? MobileL10n.string("Command") : MobileL10n.string("Destination"))
            .accessibilityValue(action.kind == .install ? (action.destinationHost ?? "") : action.value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activateButton(_ action: RemoteSessionAction, publicationID: String) -> some View {
        Button {
            connection.performSessionAction(
                action, publicationID: publicationID,
                isActive: UIApplication.shared.applicationState == .active,
                fromArchive: connection.savedSessionActions?.actions.contains(action) == true,
                insert: insert,
                open: { url, completion in
                    UIApplication.shared.open(url, options: [:]) { opened in
                        Task { @MainActor in completion(opened) }
                    }
                }
            )
        } label: {
            HStack(spacing: MobileDesign.Spacing.tight) {
                if connection.sessionActionOpeningID == action.id {
                    Text("Opening…")
                } else {
                    Text(buttonTitle(action.kind))
                }
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, MobileDesign.Spacing.tight)
            .frame(minWidth: MobileDesign.Size.minimumTapTarget, minHeight: MobileDesign.Size.minimumTapTarget)
        }
        .buttonStyle(MobileSessionActionButtonStyle(theme: theme, emphasized: true))
        .disabled(!connection.canUseSessionActions || connection.sessionActionOpeningID != nil
            || (action.kind == .command && !connection.canInsertSessionAction))
        .accessibilityLabel(action.kind == .command ? MobileL10n.string("Insert command") : action.kind == .link ? MobileL10n.string("Open on iPhone") : MobileL10n.string("Install app"))
        .accessibilityValue(action.label)
        .accessibilityHint(action.kind == .command ? MobileL10n.string("You press Enter to run") : "")
        .accessibilityIdentifier("session-action-\(action.id)")
    }

    private func buttonTitle(_ kind: RemoteSessionAction.Kind) -> String {
        switch kind {
        case .command: MobileL10n.string("Insert")
        case .link: MobileL10n.string("Open")
        case .install: MobileL10n.string("Install")
        }
    }
}

private struct MobileSessionActionButtonStyle: ButtonStyle {
    let theme: RemoteThemePalette
    var emphasized = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? (emphasized ? theme.accent : theme.secondaryLabel) : theme.secondaryLabel)
            .background(
                configuration.isPressed ? theme.controlHover : Color.clear,
                in: RoundedRectangle(cornerRadius: theme.controlRadius)
            )
            .contentShape(RoundedRectangle(cornerRadius: theme.controlRadius))
    }
}

private enum MobileSessionActionMetrics {
    /// Three compact rows fit at the standard text size without a separate heading band.
    /// Larger text still scrolls inside this bound; hit targets never shrink with the chrome.
    static let maximumHeight: CGFloat = 3 * (MobileDesign.Size.minimumTapTarget + 2 * MobileDesign.Spacing.tight)
        + 2 * MobileDesign.Spacing.tight
}
