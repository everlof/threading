import Foundation
import ThreadingController

// MARK: - Workroom Person Revocation

/// Ending a Linked Workroom person's access wherever it is held: their app memberships, which are
/// guest shares in the Keychain (`RemoteAccessCoordinator`); their browsers, unused web links and
/// the account they signed in with, which are in `mailbox.db`; and that account's binding at the
/// hosted service. Settings' Sign Out and Remove both come here, so neither can end one part and
/// leave another — Sign Out once revoked the app and the browsers and left an unused web link
/// working, and nothing removed a person at all.
///
/// Sign Out keeps the person, so they can be invited again. Remove ends the person too: agents
/// can no longer address them, `WorkroomRemoteBridge` refuses them even if a phone's grant
/// survived, and their questions and answers stay as history.
///
/// Both halves are attempted even when one fails, and the first failure is returned.
@MainActor
enum WorkroomPersonRevocation {

    enum Failure: LocalizedError, Equatable {
        /// The Keychain refused the change, so a phone keeps its membership until it is tried
        /// again. After Remove the bridge refuses that phone anyway.
        case appAccessKept
        case store(String)

        var errorDescription: String? {
            switch self {
            case .appAccessKept:
                L10n.string("Their app access could not be saved as ended. Try again after unlocking this Mac.")
            case .store(let message):
                message
            }
        }
    }

    /// Ends the person's app memberships; false when the change could not be saved.
    typealias AppAccessRevoker = @MainActor (WorkroomPersonID) -> Bool
    /// Ends the person at the hosted service. Nothing waits for it: by then this Mac refuses
    /// every device of theirs, and a withdrawal the service missed is settled the next time
    /// the member lists are compared.
    typealias AccountWithdrawer = @MainActor (WorkroomPersonID) -> Void

    // MARK: - Public Methods

    static func signOut(_ person: WorkroomPersonID, store: ControllerStore,
                        revokeAppAccess: AppAccessRevoker = defaultRevoker,
                        withdrawAccount: AccountWithdrawer = defaultWithdrawer) async -> Failure? {
        let app = revokeAppAccess(person)
        do {
            try await store.signOutWorkroomPerson(person)
        } catch {
            return .store(MacMailbox.describe(error))
        }
        withdrawAccount(person)
        return app ? nil : .appAccessKept
    }

    /// The store goes first: once the person is removed the bridge refuses their phones, whatever
    /// happens to the Keychain afterwards.
    static func remove(_ person: WorkroomPersonID, store: ControllerStore,
                       settings: AppSettings = .shared,
                       revokeAppAccess: AppAccessRevoker = defaultRevoker,
                       withdrawAccount: AccountWithdrawer = defaultWithdrawer) async -> Failure? {
        let removed: WorkroomPerson
        do {
            removed = try await store.removeWorkroomPerson(id: person)
        } catch {
            _ = revokeAppAccess(person)
            return .store(MacMailbox.describe(error))
        }
        withdrawAccount(person)
        // Questions for the owner would go nowhere: nobody may be asked under a removed handle.
        if settings.workroomOwnerHandle == removed.handle { settings.workroomOwnerHandle = nil }
        return revokeAppAccess(person) ? nil : .appAccessKept
    }

    /// The live coordinator; a default argument, so it cannot be private.
    static func defaultRevoker(_ person: WorkroomPersonID) -> Bool {
        RemoteAccessCoordinator.shared.revokeWorkroomShares(person)
    }

    /// The same, for the hosted service's half.
    static func defaultWithdrawer(_ person: WorkroomPersonID) {
        RemoteAccessCoordinator.shared.withdrawWorkroomMember(person)
    }
}
