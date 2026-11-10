import XCTest
@testable import Threading

/// Every state the Hosted Direct row can be in, as values: most of them take an outage, a full
/// pilot or a revoked enrollment to reach on purpose, so none of them is left to a live service.
final class RemoteHostedPresentationTests: XCTestCase {

    private func accountless(
        _ state: RemoteHostedServiceState,
        enrollmentIsOff: Bool = false,
        isLinked: Bool? = nil,
        error: String? = nil
    ) -> RemoteHostedPresentation {
        .resolve(anonymous: true, enrollmentIsOff: enrollmentIsOff, state: state,
                 isLinked: isLinked, canIssueCredentials: true, error: error)
    }

    func testAMacThatHasNotChosenHostedAccessIsOfferedTheOnePressThatTurnsItOn() {
        let off = accountless(.stopped, enrollmentIsOff: true)
        XCTAssertEqual(off.badge, RemoteStatusBadge(text: "Off", tone: .neutral))
        XCTAssertEqual(off.action, .enable)
        XCTAssertNil(off.removal, "a Mac with nothing to remove is offered to remove it")
    }

    func testAPilotThatNeedsAnInvitationAsksForOne() {
        let invite = accountless(.unavailable("pilot-invitation"))
        XCTAssertEqual(invite.action, .enterInvitation)
        XCTAssertEqual(invite.badge.tone, .caution)
        XCTAssertEqual(invite.status, "Enter a valid pilot invitation to connect this Mac.")
        // What the service said about the last invitation outranks the general sentence.
        XCTAssertEqual(
            accountless(.unavailable("pilot-invitation"), error: "That invitation was used.").status,
            "That invitation was used."
        )
    }

    func testALinkedMacSaysWhoseAccountItIsInAndCanLeaveIt() {
        let linked = accountless(.ready, isLinked: true)
        XCTAssertEqual(linked.badge, RemoteStatusBadge(text: "Linked", tone: .positive))
        XCTAssertEqual(linked.account, "Linked to your Threading account")
        XCTAssertTrue(linked.canUnlink)
        XCTAssertEqual(linked.removal, .removeHostedAccess)

        let unlinked = accountless(.ready, isLinked: false)
        XCTAssertEqual(unlinked.badge, RemoteStatusBadge(text: "Ready", tone: .positive))
        XCTAssertEqual(unlinked.account, "Not in a Threading account")
        XCTAssertEqual(unlinked.accountHint, "Link it from Account in Threading on your iPhone.")
        XCTAssertFalse(unlinked.canUnlink)

        // Until the service has answered, nothing is claimed either way.
        XCTAssertNil(accountless(.ready, isLinked: nil).account)
    }

    func testAnOutageNeedsAttentionAndABuildWithoutTheServiceDoesNot() {
        XCTAssertEqual(
            accountless(.unavailable("pilot-full")).badge,
            RemoteStatusBadge(text: "Pilot full", tone: .caution)
        )
        let down = accountless(.unavailable("http-503"))
        XCTAssertEqual(down.badge, RemoteStatusBadge(text: "Not available", tone: .caution))
        XCTAssertEqual(down.status, "Temporarily unavailable")
        XCTAssertEqual(accountless(.notConfigured).badge.tone, .neutral,
                       "a build that has no service is not the person's to fix")
        XCTAssertEqual(accountless(.connecting).badge, RemoteStatusBadge(text: "Connecting", tone: .neutral))
    }

    func testAFailedOperationSaysSoAndKeepsRemovalWithinReach() {
        let failed = accountless(.ready, isLinked: true,
                                 error: "This Mac couldn’t leave the account. Try again.")
        XCTAssertEqual(failed.badge.tone, .caution)
        XCTAssertEqual(failed.status, "This Mac couldn’t leave the account. Try again.")
        XCTAssertEqual(failed.removal, .removeHostedAccess)
    }

    func testASignedInServiceOffersSignInOrSignOutAndDeletion() {
        let signedOut = RemoteHostedPresentation.resolve(
            anonymous: false, enrollmentIsOff: false, state: .stopped, isLinked: nil,
            canIssueCredentials: false, error: nil
        )
        XCTAssertEqual(signedOut.action, .signIn)
        XCTAssertNil(signedOut.removal)

        let ready = RemoteHostedPresentation.resolve(
            anonymous: false, enrollmentIsOff: false, state: .ready, isLinked: nil,
            canIssueCredentials: true, error: nil
        )
        XCTAssertEqual(ready.badge.tone, .positive)
        XCTAssertEqual(ready.account, "Signed in")
        XCTAssertTrue(ready.canSignOut)
        XCTAssertEqual(ready.removal, .deleteAccount)
        XCTAssertNil(ready.action)
        XCTAssertFalse(ready.canUnlink, "an account this Mac signed into is left by signing out")
    }

    /// A badge is a word or two, the facts never repeat it, and nothing joins two facts.
    func testNoStateSaysItselfTwiceOrJoinsTwoFacts() {
        let states: [RemoteHostedServiceState] = [
            .stopped, .notConfigured, .signInRequired, .connecting, .ready,
            .unavailable("pilot-full"), .unavailable("http-503"), .unavailable("pilot-invitation")
        ]
        for anonymous in [true, false] {
            for state in states {
                for linked in [true, false, nil] as [Bool?] {
                    let row = RemoteHostedPresentation.resolve(
                        anonymous: anonymous, enrollmentIsOff: false, state: state,
                        isLinked: linked, canIssueCredentials: true, error: nil
                    )
                    let words = [row.badge.text, row.status, row.account, row.accountHint]
                        .compactMap { $0 }
                    for text in words {
                        XCTAssertFalse(text.contains("·"), text)
                    }
                    XCTAssertNotEqual(row.badge.text, row.status, "\(state) says its state twice")
                    XCTAssertLessThanOrEqual(
                        row.badge.text.split(separator: " ").count, 2,
                        "a badge is a word or two, not “\(row.badge.text)”"
                    )
                }
            }
        }
    }

    // MARK: - Ways in

    /// A way in's badge follows the status its facts print, not its switch.
    func testAWayInsBadgeFollowsItsStatus() {
        XCTAssertEqual(
            RemoteDoorStatus(text: "Reachable at 192.168.1.42:8760", tone: .ready,
                             boundAddress: "192.168.1.42:8760").badge,
            RemoteStatusBadge(text: "Reachable", tone: .positive)
        )
        XCTAssertEqual(
            RemoteDoorStatus(text: "Reachable at 192.168.1.42:8760", tone: .attention,
                             boundAddress: "192.168.1.42:8760").badge,
            RemoteStatusBadge(text: "May be blocked", tone: .caution)
        )
        XCTAssertEqual(
            RemoteDoorStatus(text: "Not currently reachable.", tone: .attention).badge,
            RemoteStatusBadge(text: "Not reachable", tone: .caution)
        )
        XCTAssertEqual(RemoteDoorStatus.remoteAccessOff().badge.tone, .neutral)
    }
}
