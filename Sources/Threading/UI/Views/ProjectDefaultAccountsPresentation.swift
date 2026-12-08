import Foundation

/// How a project's listed logins are put into words: the editor's state lines, the composer's
/// provenance, and the receipt a send that moved logins leaves behind.
@MainActor
enum ProjectDefaultAccountsPresentation {

    // MARK: - Public Methods

    /// One short line for a listed login's row: whether a new chat could start on it now.
    static func stateLine(_ state: ProjectAccountOrder.State, at now: Date = Date()) -> String {
        switch state {
        case .usable:
            return L10n.string("Has room")
        case .unverified:
            return L10n.string("Usage unknown")
        case .spent(let until, .provider):
            guard let until else { return L10n.string("Out of usage") }
            return L10n.format("Out until %@", UsageFormat.absolute(until, from: now))
        case .spent(let until, .ownLimit):
            guard let until else { return L10n.string("At your limit") }
            return L10n.format("At your limit until %@", UsageFormat.absolute(until, from: now))
        case .unavailable(.disabled):
            return L10n.string("Switched off")
        case .unavailable(.removed):
            return L10n.string("Removed from Threading")
        case .unavailable(.missing), .unavailable(.enabled):
            return L10n.string("Login not found")
        }
    }

    /// The visible name of a listed login, or its handle when it is no longer discovered.
    static func name(of accountID: AccountID) -> String {
        guard let account = AgentAccountDiscovery.everyAccount(for: accountID.provider)
            .first(where: { $0.handle == accountID.handle }) else {
            return accountID.handle.name
        }
        return account.presentation(in: .chooser).visibleName
    }

    /// The receipt a send leaves when it started on another listed login: which one, why the one
    /// the draft showed was passed over, and why this one rather than another.
    static func receipt(
        for substitution: ProjectDefaultAccounts.Substitution,
        at now: Date = Date()
    ) -> ToastRequest {
        let from = name(of: substitution.from)
        let reason: String
        switch (substitution.wasOwnLimit, substitution.fromResetsAt) {
        case (false, let until?):
            reason = L10n.format("%@ is out until %@.", from, UsageFormat.absolute(until, from: now))
        case (false, nil):
            reason = L10n.format("%@ is out of usage.", from)
        case (true, let until?):
            reason = L10n.format(
                "%@ is at your limit until %@.",
                from,
                UsageFormat.absolute(until, from: now)
            )
        case (true, nil):
            reason = L10n.format("%@ is at your limit.", from)
        }
        let chosen: String
        switch (substitution.source, substitution.choseOnRoom) {
        case (.project, true):
            chosen = L10n.string("It has the most room of this project's default accounts.")
        case (.project, false):
            chosen = L10n.string("It is next in this project's default accounts.")
        case (.company(let company), true):
            chosen = L10n.format("It has the most room of %@'s accounts.", company.name)
        case (.company(let company), false):
            chosen = L10n.format("It is next in %@'s accounts.", company.name)
        }
        return ToastRequest(
            message: L10n.format("Started on %@", name(of: substitution.to)),
            detail: reason + " " + chosen,
            identifier: "composer.toast.project-default-account"
        )
    }

    /// The composer's provenance for a login the list chose, for its tooltip: "Project default",
    /// or "Sonda's accounts" when a company stood in for the list, plus the logins passed over,
    /// and a line of its own when a pool chose it on its numbers.
    static func provenance(
        _ resolution: ProjectAccountOrder.Resolution?,
        at now: Date = Date()
    ) -> String? {
        guard let resolution, resolution.chosen != nil else { return nil }
        let skipped = resolution.skipped.map { entry in
            "\(name(of: entry.accountID)): \(stateLine(entry.state, at: now))"
        }
        let words = ProvenanceWords(resolution.source)
        if resolution.isEverythingSpent { return words.everythingSpent }
        let source = skipped.isEmpty ? words.source : words.skipped(skipped.joined(separator: ", "))
        guard resolution.choseOnRoom else { return source }
        return [source, words.mostRoom].joined(separator: "\n")
    }

    /// The composer's provenance for a draft its company moved off the app rule's login when it
    /// opened (`IdentitySource.companyDefault`): whose accounts chose it, and the login passed
    /// over with why — the two logins the receipt will name.
    static func provenance(
        standIn substitution: ProjectDefaultAccounts.Substitution,
        at now: Date = Date()
    ) -> String? {
        provenance(
            ProjectAccountOrder.Resolution(
                entries: [
                    .init(accountID: substitution.from, state: substitution.fromState),
                    .init(accountID: substitution.to, state: substitution.toState)
                ],
                chosen: substitution.to,
                pick: substitution.pick,
                source: substitution.source
            ),
            at: now
        )
    }

    /// The editor's sentence for how a list is read.
    static func pickNote(_ pick: ProjectAccountPick) -> String {
        switch pick {
        case .inOrder:
            return L10n.string("New chats in this project start on the first account here that has usage left.")
        case .mostRoom:
            return L10n.string("New chats in this project start on the account here with the most room.")
        }
    }

    /// The choice's own name, for the editor's control.
    static func pickTitle(_ pick: ProjectAccountPick) -> String {
        switch pick {
        case .inOrder: return L10n.string("In order")
        case .mostRoom: return L10n.string("Most room")
        }
    }

    // MARK: - Private Types

    /// The tooltip's sentences for whose logins chose: the project's own list, or a company's.
    private struct ProvenanceWords {
        let source: String
        let everythingSpent: String
        let mostRoom: String
        let skipped: (String) -> String

        init(_ listSource: ProjectAccountListSource) {
            switch listSource {
            case .project:
                source = L10n.string("Project default")
                everythingSpent = L10n.string(
                    "Project default · every listed account is out; this one returns first"
                )
                mostRoom = L10n.string("The most room of the listed accounts")
                skipped = { L10n.format("Project default · skipped %@", $0) }
            case .company(let company):
                // One fact per line: whose accounts chose, then what was passed over.
                let name = company.name
                let source = L10n.format("%@'s accounts", name)
                self.source = source
                everythingSpent = L10n.format(
                    "Every one of %@'s accounts is out; this one returns first",
                    name
                )
                mostRoom = L10n.format("The most room of %@'s accounts", name)
                skipped = { [source, L10n.format("Skipped %@", $0)].joined(separator: "\n") }
            }
        }
    }
}
