import Foundation
import Testing
@testable import ThreadingController

/// The Mac's half of an account-backed workroom invitation: who it invited, and the one account
/// it admits for each person.
struct WorkroomAccountTests {
    private static let member = "wm_" + String(repeating: "a", count: 43)
    private static let otherMember = "wm_" + String(repeating: "b", count: 43)

    private func fixture() async throws -> (URL, ControllerStore, WorkroomPersonID) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ControllerStore(path: directory.appendingPathComponent("controller.db").path)
        let person = WorkroomPersonID()
        _ = try await store.addWorkroomPerson(id: person, handle: "viktor", name: "Viktor", language: "sv")
        return (directory, store, person)
    }

    @Test func anInvitedPersonIsBoundToTheFirstAccountAndOnlyThatOne() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let invited = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        #expect(invited.state == .invited)
        #expect(invited.member == nil)

        let bound = try await store.bindWorkroomAccount(person, member: Self.member)
        #expect(bound.state == .bound)
        #expect(bound.member == Self.member)
        #expect(bound.invitationExpiresAt == nil)
        // The same account again, from another of its devices.
        #expect(try await store.bindWorkroomAccount(person, member: Self.member) == bound)
        await #expect(throws: ControllerError.forbidden) {
            try await store.bindWorkroomAccount(person, member: Self.otherMember)
        }
        // A bound person is not invited again until they are signed out.
        await #expect(throws: ControllerError.conflict) {
            try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        }
    }

    /// The service holds the invitation's clock: a claim it accepted before the expiry is
    /// admitted when the person's first device arrives afterwards.
    @Test func aClaimArrivingAfterTheInvitationsExpiryIsStillAdmitted() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(-60))
        #expect(try await store.bindWorkroomAccount(person, member: Self.member).state == .bound)
    }

    @Test func aPersonThisMacNeverInvitedIsRefused() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: ControllerError.forbidden) {
            try await store.bindWorkroomAccount(person, member: Self.member)
        }
        await #expect(throws: ControllerError.notFound) {
            try await store.bindWorkroomAccount(WorkroomPersonID(), member: Self.member)
        }
        await #expect(throws: ControllerError.invalidInput("member")) {
            try await store.bindWorkroomAccount(person, member: "acct_raw-account-id")
        }
    }

    @Test func aNewInvitationReplacesAnUnclaimedOne() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(60))
        let second = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(7200))
        #expect(second.revision == first.revision + 1)
        #expect(second.invitationExpiresAt != first.invitationExpiresAt)
        #expect(try await store.workroomAccountBindings() == [second])
    }

    /// Sign Out ends the account with everything else, so the person can be invited again —
    /// possibly by another account. Remove ends it too, and a removed person is never bound.
    @Test func signingOutOrRemovingThePersonEndsTheBinding() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        _ = try await store.bindWorkroomAccount(person, member: Self.member)

        try await store.signOutWorkroomPerson(person)
        #expect(try await store.workroomAccountBinding(person) == nil)
        _ = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        #expect(try await store.bindWorkroomAccount(person, member: Self.otherMember).member == Self.otherMember)

        _ = try await store.removeWorkroomPerson(id: person)
        #expect(try await store.workroomAccountBinding(person) == nil)
        await #expect(throws: ControllerError.notFound) {
            try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        }
    }

    @Test func endingABindingAnswersWhatItEnded() async throws {
        let (directory, store, person) = try await fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try await store.endWorkroomAccountBinding(person) == nil)
        _ = try await store.inviteWorkroomAccount(person, expiresAt: Date().addingTimeInterval(3600))
        let bound = try await store.bindWorkroomAccount(person, member: Self.member)
        #expect(try await store.endWorkroomAccountBinding(person) == bound)
        #expect(try await store.workroomAccountBindings().isEmpty)
    }
}
