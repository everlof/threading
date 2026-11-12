import Foundation

/// The optional `cedar_ember` block requested by Claude Code 2.1.312. A malformed or
/// oversized block withholds reset inventory without discarding the account's usage windows.
struct ClaudeResetInventory: Decodable {
    let eligible: Bool
    let grants: [Grant]?

    struct Grant: Decodable {
        let id: String
        let label: String?
        let resetsLeft: Int
        let startsAt: String?
        let endsAt: String?
        let clears: [String]
        let type: String?
        let paused: Bool?
        let usableNow: Bool?
    }

    private enum CodingKeys: String, CodingKey { case eligible, grants }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        eligible = try container.decode(Bool.self, forKey: .eligible)
        guard container.contains(.grants),
              try !container.decodeNil(forKey: .grants) else {
            grants = nil
            return
        }
        var rows = try container.nestedUnkeyedContainer(forKey: .grants)
        var decoded: [Grant] = []
        var identities: Set<String> = []
        while !rows.isAtEnd {
            guard decoded.count < UsageResetDefaults.maximumGrants else {
                throw DecodingError.dataCorruptedError(in: rows, debugDescription: "Too many reset grants")
            }
            let grant = try rows.decode(Grant.self)
            guard !grant.id.isEmpty, grant.id.count <= UsageResetDefaults.maximumTextLength,
                  identities.insert(grant.id).inserted,
                  (0...UsageResetDefaults.maximumUsesPerGrant).contains(grant.resetsLeft),
                  grant.clears.count <= UsageResetDefaults.maximumClearedWindows,
                  grant.endsAt.map({ UsageHTTP.parseISO8601($0) != nil }) ?? true,
                  grant.startsAt.map({ UsageHTTP.parseISO8601($0) != nil }) ?? true else {
                throw DecodingError.dataCorruptedError(in: rows, debugDescription: "Invalid reset grant")
            }
            decoded.append(grant)
        }
        grants = decoded
    }

    func apply(to usage: inout AccountUsage, at now: Date) {
        // Eligibility can reject the client surface or version while the account still owns
        // grants. Only an eligible, explicit inventory can establish a count, including zero.
        guard eligible, let grants else { return }
        usage.resetCreditDetails = grants.map { grant in
            let expiry = grant.endsAt.flatMap(UsageHTTP.parseISO8601)
            let start = grant.startsAt.flatMap(UsageHTTP.parseISO8601)
            let available = grant.resetsLeft > 0
                && (expiry.map { $0 > now } ?? true)
                && (start.map { $0 <= now } ?? true)
            let fableOnly = grant.clears.contains("seven_day_overage_included")
                && !grant.clears.contains("seven_day")
            let fallback = fableOnly ? "Fable reset"
                : grant.type == "full" ? "Full reset" : "Limit reset"
            let label = grant.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AccountUsage.ResetCredit(
                id: grant.id,
                title: String((label.isEmpty ? fallback : label)
                    .prefix(UsageResetDefaults.maximumTextLength)),
                grantedAt: start,
                expiresAt: expiry,
                status: available ? "available" : "unavailable",
                resetType: fableOnly ? "claudeFable" : "claudeLimit",
                remainingCount: grant.resetsLeft,
                usableNow: grant.paused == true ? false : grant.usableNow
            )
        }
        usage.resetCredits = usage.resetCreditDetails.reduce(0) {
            $0 + ($1.isAvailable ? $1.remainingCount : 0)
        }
    }
}

