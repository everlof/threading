import SwiftUI
import ThreadingRemoteKit

/// Everything the Simulator stage draws over the device. Like Mirror's, it is media chrome over
/// arbitrary content, so it keeps its own dark, translucent plate rather than the app palette, and
/// draws nothing at all until the person calls it or the Mac has something to say.
struct MobileSimulatorStageOverlay: View {
    @ObservedObject var model: MobileSimulatorStageModel

    var body: some View {
        ZStack {
            if model.hasPicture, model.phase != .live {
                // The last picture stays, quieter, while the Mac is busy with the device.
                Rectangle().fill(.black.opacity(0.35)).ignoresSafeArea().allowsHitTesting(false)
            }
            statusLayer

            VStack {
                if let line = topLine {
                    pill(line)
                        .padding(.top, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Spacer()
                if model.showsControls {
                    MobileSimulatorStageControls(model: model)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.showsControls)
        .animation(.easeOut(duration: 0.2), value: topLine)
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var statusLayer: some View {
        switch model.phase {
        case .connecting where !model.hasPicture:
            MobileLoadingPlaceholder(
                model.macName.map { MobileL10n.string("Connecting to %@", $0) }
                    ?? MobileL10n.string("Connecting…"),
                standsOnContent: true
            )
            .padding(.horizontal, 32)
        case .ended(let reason):
            statusCard(MobileSimulatorStageText.ended(reason, isIPhone: model.isIPhone))
        case .connecting, .live, .paused:
            EmptyView()
        }
    }

    /// One line at the top: what the Mac says, a touch it refused, or the gesture to remember.
    private var topLine: String? {
        if let notice = model.notice { return notice }
        switch model.phase {
        case .paused(let reason): return MobileSimulatorStageText.paused(reason, isIPhone: model.isIPhone)
        case .connecting where model.hasPicture: return MobileL10n.string("Reconnecting…")
        default: break
        }
        if model.forwardsTouches, model.touchHolder == .someoneElse {
            return MobileL10n.string("Someone else is touching the Simulator")
        }
        if model.showsGestureHint, model.phase == .live {
            return model.forwardsTouches
                ? MobileL10n.string("Hold two fingers for the controls")
                : MobileL10n.string("Tap for the controls")
        }
        return nil
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(MobileMirrorChrome.plate, in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private func statusCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Text(verbatim: message)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
            Button(MobileL10n.string("Close")) { model.close() }
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .padding(22)
        .background(MobileMirrorChrome.plate, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(32)
    }
}

/// The capsule: which device on which Mac, what this phone may do with it, and the way out.
private struct MobileSimulatorStageControls: View {
    @ObservedObject var model: MobileSimulatorStageModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.phase == .live ? Color.green : Color.gray)
                    .frame(width: 7, height: 7)
                Text(verbatim: model.deviceName)
                    .lineLimit(1)
                if let macName = model.macName {
                    // One fact per label: the Mac is its own, quieter line-mate.
                    Text(verbatim: macName)
                        .lineLimit(1)
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))

            HStack(spacing: 6) {
                Label {
                    Text(verbatim: model.access.allowsInput
                        ? MobileL10n.string("You can control")
                        : MobileL10n.string("View only"))
                        .lineLimit(1)
                } icon: {
                    Image(systemName: model.access.allowsInput ? "hand.tap" : "eye")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    model.access.allowsInput ? Color.blue.opacity(0.28) : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .accessibilityElement(children: .combine)

                Button {
                    model.close()
                } label: {
                    Text("Close")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                }
            }

            // Nothing on the Mac lets a phone touch a physical iPhone, so there is nothing to allow.
            if !model.access.allowsInput, !model.isIPhone {
                Text("Allow control from iPhone on the Mac to tap and swipe here.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(MobileMirrorChrome.plate, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .simultaneousGesture(TapGesture().onEnded { model.scheduleControlsHide() })
    }
}

/// The stage's words and its few timings, named once.
enum MobileSimulatorStageText {
    /// How long a refused touch is explained.
    static let noticeDwell: TimeInterval = 2.5
    /// How long the arrival hint stays.
    static let hintDwell: TimeInterval = 3.5
    /// Moves leave no faster than the display draws.
    static let minimumMoveInterval: TimeInterval = 1.0 / 60

    static func paused(_ reason: RemoteSimulatorReason?, isIPhone: Bool = false) -> String {
        switch reason {
        case .deviceBusy?: MobileL10n.string("The Mac is installing or opening an app")
        case .reconnecting?: MobileL10n.string("Reconnecting…")
        case .deviceUnavailable?: unavailable(isIPhone: isIPhone)
        default: MobileL10n.string("Paused on the Mac")
        }
    }

    static func ended(_ reason: RemoteSimulatorReason?, isIPhone: Bool = false) -> String {
        switch reason {
        case .removed?: isIPhone
            ? MobileL10n.string("The iPhone was closed on the Mac.")
            : MobileL10n.string("The Simulator was closed on the Mac.")
        case .sessionUnavailable?: MobileL10n.string("This chat is no longer available.")
        case .revoked?: MobileL10n.string("This iPhone can no longer reach the Mac.")
        case .tooManyViewers?: isIPhone
            ? MobileL10n.string("Too many devices are already watching this iPhone.")
            : MobileL10n.string("Too many devices are already watching this Simulator.")
        case .deviceUnavailable?: unavailable(isIPhone: isIPhone)
        default: isIPhone
            ? MobileL10n.string("The iPhone view ended.")
            : MobileL10n.string("The Simulator view ended.")
        }
    }

    /// A physical iPhone is only watched, so every touch the Mac refuses has the one reason.
    static func refusal(_ refusal: RemoteSimulatorRefusal, isIPhone: Bool = false) -> String {
        if isIPhone { return MobileL10n.string("You can only watch this iPhone") }
        return switch refusal {
        case .viewOnly: MobileL10n.string("You can only watch this Simulator")
        case .touchHeld: MobileL10n.string("Someone else is touching the Simulator")
        case .controlNotAllowed: MobileL10n.string("Control isn’t allowed on the Mac")
        case .deliveryFailed, .unknown: MobileL10n.string("The touch didn’t reach the Simulator")
        }
    }

    private static func unavailable(isIPhone: Bool) -> String {
        isIPhone
            ? MobileL10n.string("The iPhone isn’t connected to the Mac")
            : MobileL10n.string("The Simulator isn’t available on the Mac")
    }
}
