import CoreGraphics
import Foundation

/// Turns one finger on the phone into what the Mac's own pane sends for a pointer: a tap for a
/// touch that neither moved nor lingered, and a continuous touch — began, moved, ended — for a
/// drag, or for a press held long enough to be a long press. It is the rule `SimulatorScreenView`
/// applies to a mouse on the Mac, with a finger's larger allowance for movement, so a quick tap
/// stays one acknowledged tap instead of a stream of moves.
///
/// Points are in whatever space the caller uses; the stage feeds it view points and converts
/// what comes out.
struct MobileSimulatorTouchClassifier: Equatable {
    enum Output: Equatable {
        case tap(CGPoint)
        case began(CGPoint)
        case moved(CGPoint)
        case ended(CGPoint)
        case cancelled
    }

    /// How far a finger may wander, in points, before a touch is a drag.
    static let dragThreshold: CGFloat = 8
    /// How long a still finger takes to become a long press.
    static let holdDuration: TimeInterval = 0.5

    private enum Phase: Equatable {
        case idle
        case pending(start: CGPoint)
        case streaming
    }

    private var phase: Phase = .idle

    /// Whether a continuous touch is under way.
    var isStreaming: Bool { phase == .streaming }

    /// Whether a finger is down, as a tap still to be decided or as a stream.
    var isTracking: Bool { phase != .idle }

    mutating func down(at point: CGPoint) -> [Output] {
        let wasStreaming = phase == .streaming
        phase = .pending(start: point)
        // A second down without an up is a lost lift: end what was streaming first.
        return wasStreaming ? [.cancelled] : []
    }

    mutating func move(to point: CGPoint) -> [Output] {
        switch phase {
        case .idle:
            return []
        case .pending(let start):
            guard hypot(point.x - start.x, point.y - start.y) > Self.dragThreshold else { return [] }
            phase = .streaming
            return [.began(start), .moved(point)]
        case .streaming:
            return [.moved(point)]
        }
    }

    /// The finger stayed still for `holdDuration`: a long press begins where it rests.
    mutating func holdElapsed() -> [Output] {
        guard case .pending(let start) = phase else { return [] }
        phase = .streaming
        return [.began(start)]
    }

    mutating func up(at point: CGPoint) -> [Output] {
        defer { phase = .idle }
        switch phase {
        case .idle: return []
        case .pending(let start): return [.tap(start)]
        case .streaming: return [.ended(point)]
        }
    }

    /// The system took the touch, or a second finger arrived for the controls.
    mutating func cancel() -> [Output] {
        defer { phase = .idle }
        return phase == .streaming ? [.cancelled] : []
    }
}
