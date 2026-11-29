import Foundation

// MARK: - Agent Turn Failure

/// Why the provider refused a turn, where it said so in a typed field rather than only in words.
///
/// The words reach the transcript either way; this exists for the readers that must act on the
/// class of failure without parsing prose. The first is an unattended automation run, which used
/// to settle as "ended without reporting a result" when the real answer was a login that had
/// stopped signing in — and the person found out only by looking.
enum AgentTurnFailure: Equatable, Sendable {
    /// The provider rejected the login's credentials: an expired or revoked sign-in, or a
    /// token that is no longer valid. Retrying cannot help; the person has to sign in again.
    case authenticationFailed

    /// The login's usage allowance is spent. Another login with room can take the same work;
    /// this one cannot until `resetsAt`, which is nil when the provider did not say.
    ///
    /// `ranTools` says whether the refused turn had already asked for a tool. A turn refused
    /// before any did nothing, so nothing in its conversation is left to review — the fact an
    /// automation run needs to file its chat away rather than leave an empty one in the sidebar.
    case usageLimit(resetsAt: Date?, ranTools: Bool)

    /// The same failure, stated with what its turn had done before it. A stream line cannot say
    /// that on its own, so the session that read the whole turn restates it.
    func inTurn(ranTools: Bool) -> AgentTurnFailure {
        guard case .usageLimit(let resetsAt, _) = self else { return self }
        return .usageLimit(resetsAt: resetsAt, ranTools: ranTools)
    }
}

// MARK: - Claude Stream Wire

extension AgentTurnFailure {

    /// The failure one Claude `stream-json` line states, or nil when it states none.
    ///
    /// Measured on 2026-10-03 against CLI 2.1.288 with a deliberately invalid token. The stream
    /// writes two `system/api_retry` lines, then a synthetic assistant message and a failed
    /// result:
    ///
    /// ```json
    /// {"type":"assistant","error":"authentication_failed","is_api_error_message":true,
    ///  "message":{"model":"<synthetic>","content":[{"type":"text",
    ///  "text":"Failed to authenticate. API Error: 401 OAuth access token is invalid."}]}}
    /// {"type":"result","subtype":"success","is_error":true,"api_error_status":401,
    ///  "terminal_reason":"api_error","result":"Failed to authenticate. …"}
    /// ```
    ///
    /// The class lives on the assistant line only, so that is the line read. `is_api_error_message`
    /// is the fact and `error` its class; the sentence is never consulted, because a CLI that
    /// rewords it still refused the turn. The stream spells the flag in snake case where the
    /// transcript writes `isApiErrorMessage` (`ClaudeTranscriptAPIError`).
    ///
    /// A spent allowance was measured on 2026-11-29 against CLI 2.1.312 with a login at its weekly
    /// limit: one `rate_limit_event` line, then the same synthetic assistant shape with class
    /// `rate_limit`, status 429 and the window's reset in `api_error_params`:
    ///
    /// ```json
    /// {"type":"assistant","error":"rate_limit","is_api_error_message":true,
    ///  "api_error_status":429,"api_error":"usage_limit_reached",
    ///  "api_error_params":{"rate_limit_info":{"status":"rejected","resetsAt":1796302800,
    ///  "rateLimitType":"seven_day"}},"message":{"model":"<synthetic>","content":[{"type":"text",
    ///  "text":"You've hit your weekly limit · resets Dec 3 at 2pm (Europe/Stockholm)"}]}}
    /// ```
    ///
    /// A line alone cannot say what its turn did first, so a usage limit parses as
    /// `ranTools: false` and the session restates it (`inTurn(ranTools:)`).
    static func claudeStreamLine(_ line: String) -> AgentTurnFailure? {
        guard line.contains("\"\(ClaudeStreamFailureWire.flagKey)\""),
              let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return claudeStreamObject(object)
    }

    static func claudeStreamObject(_ object: [String: Any]) -> AgentTurnFailure? {
        guard object[ClaudeStreamFailureWire.typeKey] as? String == ClaudeStreamFailureWire.assistantType,
              object[ClaudeStreamFailureWire.flagKey] as? Bool == true else { return nil }
        switch object[ClaudeStreamFailureWire.classKey] as? String {
        case ClaudeStreamFailureWire.authenticationFailed: return .authenticationFailed
        case ClaudeStreamFailureWire.rateLimit: return .usageLimit(resetsAt: resetsAt(in: object), ranTools: false)
        default: return nil
        }
    }

    /// The reset the refusal names, in seconds since 1970. Optional by nature: the class is the
    /// fact, and a CLI that stops sending the window still refused the turn.
    private static func resetsAt(in object: [String: Any]) -> Date? {
        let parameters = object[ClaudeStreamFailureWire.parametersKey] as? [String: Any]
        let info = parameters?[ClaudeStreamFailureWire.rateLimitInfoKey] as? [String: Any]
        let value = info?[ClaudeStreamFailureWire.resetsAtKey]
        guard let seconds = (value as? Double) ?? (value as? Int).map(Double.init),
              seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// The keys and values of Claude's typed API-error fields on the stream.
enum ClaudeStreamFailureWire {
    static let typeKey = "type"
    static let assistantType = "assistant"
    static let flagKey = "is_api_error_message"
    static let classKey = "error"
    static let authenticationFailed = "authentication_failed"
    static let rateLimit = "rate_limit"
    static let parametersKey = "api_error_params"
    static let rateLimitInfoKey = "rate_limit_info"
    static let resetsAtKey = "resetsAt"
}

// MARK: - Reporting

/// A transport that can say why the provider refused the turn it most recently ran.
///
/// Cleared when a new turn is sent, so at a turn's end it describes that turn and nothing older.
@MainActor
protocol TurnFailureReportingConversation: AnyObject {
    var lastTurnFailure: AgentTurnFailure? { get }
}
