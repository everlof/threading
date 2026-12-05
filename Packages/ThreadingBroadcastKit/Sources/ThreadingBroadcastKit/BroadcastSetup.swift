import Foundation
import ThreadingRemoteKit

// MARK: - How a broadcast ends

/// Why a broadcast ended, in the terms the extension turns into the sentence the person reads.
///
/// Every one of them ends the broadcast for good: the phone never reconnects by itself, since the
/// Mac said why it refused, or the route is gone and trying again blindly would only spend the
/// battery and the extension's memory on an address that does not answer.
public enum BroadcastEnding: Error, Equatable, Sendable {
    /// No chat was handed over, or it was handed over too long ago to be the one meant.
    case notStartedFromChat
    /// The pairing the chat named is gone, is not this iPhone's own, or has nothing to check the
    /// Mac's certificate against.
    case notPaired
    /// The shared Keychain did not answer, or held something unreadable.
    case credentialsUnavailable
    /// The Mac has not told this iPhone an address on the local network.
    case noLocalAddress
    /// No address of the Mac answered.
    case unreachable
    /// An address answered with a certificate that is not the paired Mac's. Nothing was sent.
    case notThePairedMac
    /// The Mac refused or ended the broadcast, and said why.
    case refused(RemoteBroadcastRefusal)
    /// The Mac no longer accepts this iPhone's credential.
    case unauthorized
    /// This iPhone and the Mac speak protocol versions the other does not.
    case updateNeeded
    /// The Mac turned away too many attempts.
    case rateLimited
    /// The route to the Mac was lost.
    case lost

    /// The close codes a remote socket ends with, beside the share's own `ended`.
    enum CloseCode {
        static let unauthorized = 4001
        static let protocolMismatch = 4002
        static let forbidden = 4003
        static let rateLimited = 4008
    }

    /// How a socket the Mac closed ended the broadcast when no refusal came first. A socket that
    /// closed without a code the Mac chose is a lost route.
    public static func closed(code: Int) -> BroadcastEnding {
        switch code {
        case CloseCode.unauthorized, CloseCode.forbidden: return .unauthorized
        case CloseCode.protocolMismatch: return .updateNeeded
        case CloseCode.rateLimited: return .rateLimited
        case Int(RemoteSimulatorShareClose.ended): return .refused(.endedOnMac)
        default: return .lost
        }
    }
}

// MARK: - Where the socket goes

/// One address to try for the Mac's broadcast socket.
public struct BroadcastRoute: Equatable, Sendable {
    /// `/ws/broadcast/<session>` at one of the Mac's doors, `wss` for an `https` door.
    public let url: URL
    /// The host the Mac's pins are checked for.
    public let host: String
}

// MARK: - The setup

/// Everything a broadcast needs before it opens a socket, read from what the app shares: the
/// handoff that names the pairing and the chat, the pairing's address, bearer and pins, and this
/// iPhone's device id.
///
/// Only the iPhone's own pairing may broadcast, which the Mac checks again, and only over its LAN
/// doors, in the order the app tries them. A pairing with nothing to check the Mac's certificate
/// against is refused here rather than offered stock trust: every LAN door presents the Mac's
/// self-signed certificate, and the bearer must never go to a certificate nobody checked.
public struct BroadcastSetup: Equatable, Sendable {
    public let sessionID: String
    public let deviceID: String
    public let token: String
    public let pins: RemoteHostPinSet
    public let routes: [BroadcastRoute]

    /// The setup for `handoff`, or why there is none.
    public static func resolve(
        handoff: RemoteBroadcastHandoff?,
        pairings: [RemoteSharedPairing],
        deviceID: String,
        now: Date = Date()
    ) -> Result<BroadcastSetup, BroadcastEnding> {
        guard let handoff, handoff.isFresh(at: now) else { return .failure(.notStartedFromChat) }
        guard !deviceID.isEmpty else { return .failure(.credentialsUnavailable) }
        guard let pairing = pairings.first(where: { $0.id == handoff.pairingID }),
              pairing.isOwnerDevice,
              let pins = pairing.pinSet else { return .failure(.notPaired) }
        let routes = routes(for: pairing, sessionID: handoff.sessionID)
        guard !routes.isEmpty else { return .failure(.noLocalAddress) }
        return .success(BroadcastSetup(
            sessionID: handoff.sessionID,
            deviceID: deviceID,
            token: pairing.link.token,
            pins: pins,
            routes: routes
        ))
    }

    /// The broadcast socket at each of the pairing's LAN doors, in the app's order.
    static func routes(for pairing: RemoteSharedPairing, sessionID: String) -> [BroadcastRoute] {
        pairing.lanEndpoints.compactMap { endpoint in
            guard let link = RemoteConnectionLink(baseURL: endpoint.baseURL, token: pairing.link.token),
                  let url = link.broadcastWebSocketURL(sessionID: sessionID),
                  let host = url.host, !host.isEmpty else { return nil }
            return BroadcastRoute(url: url, host: host)
        }
    }

    /// The socket's first message: the pairing's bearer, bound to this iPhone's device id, and the
    /// protocol versions this build speaks. `deviceName` is a label for the Mac's sharing pane.
    public func authMessage(deviceName: String) -> String? {
        let message = RemoteClientMessage(
            type: "auth",
            token: token,
            device: deviceID,
            deviceName: deviceName,
            protocolVersion: RemoteProtocol.current,
            protocolMinimum: RemoteProtocol.minimumSupported
        )
        guard let data = try? JSONEncoder().encode(message) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
