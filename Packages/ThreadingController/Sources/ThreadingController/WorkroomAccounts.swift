import Foundation

// A workroom person invited through the hosted service is reached by signing in, not by holding a
// link. The Mac registers an invitation for the person; the person claims it with their account;
// from then on every device signed into that account can ask to reach this Mac as that person.
// This record is the Mac's half of that binding, and it is what keeps the Mac the authority: the
// service says which account claimed which person, and a device is admitted only for a person
// this Mac invited, and only for the one account that claimed the invitation. Ending it — Sign
// Out, Remove — ends every device at once, whatever the service still holds.
//
// A record kind of its own rather than fields on `WorkroomPerson`: an older build rewrites a
// person's whole payload on every edit and would drop fields it does not know, and it never
// reads a kind it does not know. No schema change.

public enum WorkroomAccountState: String, Codable, Sendable { case invited, bound }

public struct WorkroomAccountBinding: Codable, Equatable, Sendable {
    public let person: WorkroomPersonID
    public internal(set) var state: WorkroomAccountState
    /// While invited, when the hosted service stops accepting the invitation. A claim the
    /// service accepted before then is still admitted after it: the service holds the clock.
    public internal(set) var invitationExpiresAt: String?
    /// Once bound, the account as the hosted service names it to this Mac alone (`wm_…`). Two
    /// Macs are given different names for one account, so nothing here identifies a person
    /// anywhere else.
    public internal(set) var member: String?
    public internal(set) var boundAt: String?
    public internal(set) var revision: Int
    public let createdAt: String
}

extension ControllerStore {
    static let workroomAccountKind = "workroomAccount"
    /// The most bindings a Mac holds, the hosted service's own bound per host.
    public static let maximumWorkroomAccountBindings = 64

    /// Records that this Mac invited the person through the hosted service. A new invitation
    /// replaces an unclaimed one. Refused for a removed person, and for one already bound to an
    /// account: that person is signed out first, which ends the binding.
    public func inviteWorkroomAccount(_ person: WorkroomPersonID, expiresAt: Date) throws -> WorkroomAccountBinding {
        try db.transaction {
            let owner: WorkroomPerson = try required("workroomPerson", person.description)
            guard owner.state == .active else { throw ControllerError.notFound }
            let expiry = ISO8601DateFormatter().string(from: expiresAt)
            if var prior: WorkroomAccountBinding = try optional(Self.workroomAccountKind, person.description) {
                guard prior.state == .invited else { throw ControllerError.conflict }
                prior.invitationExpiresAt = expiry
                prior.revision += 1
                try update(Self.workroomAccountKind, person.description, state: prior.state.rawValue, value: prior)
                try event("workroom.account_invited", person.description)
                return prior
            }
            let binding = WorkroomAccountBinding(person: person, state: .invited, invitationExpiresAt: expiry,
                                                 member: nil, boundAt: nil, revision: 1, createdAt: Self.now())
            try insert(Self.workroomAccountKind, person.description, parent: person.description,
                       state: binding.state.rawValue, value: binding)
            try event("workroom.account_invited", person.description)
            return binding
        }
    }

    /// Admits the account the hosted service says claimed this person's invitation, the first
    /// time a device of that account arrives, and the same account every time after. Any other
    /// account is refused, as is a person this Mac never invited or no longer has.
    public func bindWorkroomAccount(_ person: WorkroomPersonID, member: String) throws -> WorkroomAccountBinding {
        guard Self.isWorkroomMember(member) else { throw ControllerError.invalidInput("member") }
        return try db.transaction {
            let owner: WorkroomPerson = try required("workroomPerson", person.description)
            guard owner.state == .active,
                  var binding: WorkroomAccountBinding = try optional(Self.workroomAccountKind, person.description)
            else { throw ControllerError.forbidden }
            switch binding.state {
            case .bound:
                guard binding.member == member else { throw ControllerError.forbidden }
                return binding
            case .invited:
                binding.state = .bound
                binding.member = member
                binding.boundAt = Self.now()
                binding.invitationExpiresAt = nil
                binding.revision += 1
                try update(Self.workroomAccountKind, person.description, state: binding.state.rawValue, value: binding)
                try event("workroom.account_bound", person.description)
                return binding
            }
        }
    }

    public func workroomAccountBinding(_ person: WorkroomPersonID) throws -> WorkroomAccountBinding? {
        try optional(Self.workroomAccountKind, person.description)
    }

    /// Every binding and invitation this Mac holds, oldest first, for comparing with the hosted
    /// service's own list.
    public func workroomAccountBindings() throws -> [WorkroomAccountBinding] {
        let rows = try db.rows("""
            SELECT payload FROM record INDEXED BY record_page WHERE kind=? ORDER BY sequence LIMIT ?
            """, [.text(Self.workroomAccountKind), .integer(Int64(Self.maximumWorkroomAccountBindings))])
        return try rows.map { try decode($0.text(0)) }
    }

    /// Ends the person's account binding or unclaimed invitation, and answers what it ended.
    @discardableResult
    public func endWorkroomAccountBinding(_ person: WorkroomPersonID) throws -> WorkroomAccountBinding? {
        try db.transaction { try endWorkroomAccount(person) }
    }

    /// The same, inside a caller's transaction: Sign Out and Remove end it with everything else.
    @discardableResult
    func endWorkroomAccount(_ person: WorkroomPersonID) throws -> WorkroomAccountBinding? {
        guard let binding: WorkroomAccountBinding = try optional(Self.workroomAccountKind, person.description) else {
            return nil
        }
        try db.run("DELETE FROM record WHERE kind=? AND id=?",
                   [.text(Self.workroomAccountKind), .text(person.description)])
        try event("workroom.account_ended", person.description)
        return binding
    }

    /// `wm_` and 43 characters of base64url, exactly as the hosted service names a member.
    static func isWorkroomMember(_ value: String) -> Bool {
        guard value.hasPrefix("wm_") else { return false }
        let body = value.dropFirst(3)
        return body.count == 43 && body.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 45, 48...57, 65...90, 95, 97...122: true
            default: false
            }
        }
    }
}
