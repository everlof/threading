import Foundation
import ThreadingBroadcastKit
import ThreadingRemoteKit

/// What the person reads when a broadcast ends: one sentence for each way it can end, saying what
/// to do about it wherever something can be done. ReplayKit shows it in the system's alert.
enum BroadcastWords {
    static let errorDomain = SampleHandler.identifier

    /// The error `finishBroadcastWithError` is given. The sentence travels in the user info, which
    /// survives the trip to the system's alert; a Swift error's own description is computed in this
    /// process and would arrive as a generic one.
    static func error(for ending: BroadcastEnding) -> NSError {
        NSError(
            domain: errorDomain,
            code: code(for: ending),
            userInfo: [NSLocalizedDescriptionKey: sentence(for: ending)]
        )
    }

    static func sentence(for ending: BroadcastEnding) -> String {
        switch ending {
        case .notStartedFromChat:
            return String(localized: "Start showing this iPhone from a chat in Threading: open the chat’s Workspace and tap Show This iPhone.")
        case .notPaired:
            return String(localized: "This iPhone isn’t paired with that Mac any more. Pair it again in Threading.")
        case .credentialsUnavailable:
            return String(localized: "Threading couldn’t read this iPhone’s pairing. Open Threading, then try again.")
        case .noLocalAddress:
            return String(localized: "The Mac hasn’t given this iPhone its address on your network yet. Open Threading on the Mac’s Wi-Fi, then try again.")
        case .unreachable:
            return String(localized: "Threading couldn’t reach the Mac. Check that this iPhone is on the Mac’s Wi-Fi and that Threading is open on the Mac.")
        case .notThePairedMac:
            return String(localized: "The computer that answered isn’t the Mac this iPhone is paired with, so nothing was sent.")
        case .refused(let refusal):
            return sentence(for: refusal)
        case .unauthorized:
            return String(localized: "The Mac no longer accepts this iPhone. Pair it again in Threading.")
        case .updateNeeded:
            return String(localized: "Update Threading on this iPhone and on the Mac to show this iPhone there.")
        case .rateLimited:
            return String(localized: "The Mac turned away too many attempts. Wait a minute, then try again.")
        case .lost:
            return String(localized: "The Mac stopped answering, so the broadcast ended.")
        }
    }

    private static func sentence(for refusal: RemoteBroadcastRefusal) -> String {
        switch refusal {
        case .notOwnerDevice:
            return String(localized: "Only an iPhone paired as one of your own devices can show its screen on the Mac.")
        case .chatNotFound:
            return String(localized: "The Mac no longer has this chat. Open the chat in Threading and try again.")
        case .phoneUnknown:
            return String(localized: "The Mac doesn’t know this iPhone yet. Connect it to the Mac with a cable once so Xcode can see it, then try again.")
        case .phoneAmbiguous:
            return String(localized: "The Mac knows more than one iPhone of this model on this iOS version, so it can’t tell which one this is.")
        case .replaced:
            return String(localized: "A newer broadcast from this iPhone took this one’s place.")
        case .endedOnMac:
            return String(localized: "The broadcast was ended on the Mac.")
        case .notIntroduced, .creditExceeded, .frameRefused, .unknown:
            return String(localized: "The Mac stopped the broadcast because something went wrong. Try again.")
        }
    }

    /// A stable number per ending, for a report that carries the error without its sentence.
    private static func code(for ending: BroadcastEnding) -> Int {
        switch ending {
        case .notStartedFromChat: return 1
        case .notPaired: return 2
        case .credentialsUnavailable: return 3
        case .noLocalAddress: return 4
        case .unreachable: return 5
        case .notThePairedMac: return 6
        case .unauthorized: return 7
        case .updateNeeded: return 8
        case .rateLimited: return 9
        case .lost: return 10
        case .refused(let refusal):
            switch refusal {
            case .notOwnerDevice: return 101
            case .chatNotFound: return 102
            case .notIntroduced: return 103
            case .phoneUnknown: return 104
            case .phoneAmbiguous: return 105
            case .creditExceeded: return 106
            case .frameRefused: return 107
            case .replaced: return 108
            case .endedOnMac: return 109
            case .unknown: return 199
            }
        }
    }
}
