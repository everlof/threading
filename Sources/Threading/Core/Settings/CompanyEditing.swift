import Foundation

// MARK: - Company Editing

/// The edits Settings ▸ Companies makes that reach past one company record: deleting a company
/// together with the project choices that named it, making a new one under a name nobody has,
/// and turning a suggestion into a company.
///
/// Owned here rather than by the page, so the rule is one operation a test can run without a
/// view, and so the project menu or a later surface gets the same answer. Every input is a store
/// passed in, never reached for, as `ProjectCompanyResolution` takes its records.
@MainActor
enum CompanyEditing {

    // MARK: - Deleting

    /// Deletes a company in one operation, without asking: its logins return to no company, and
    /// every project whose own choice named it returns to automatic (`setCompany(nil, …)`), so a
    /// worktree follows its repository again rather than keeping a choice that now resolves to
    /// no company.
    ///
    /// The projects go first, so the store never announces a project naming a company that is
    /// already gone. A project that cannot be saved keeps its choice, which resolves to no
    /// company on its own (`ProjectCompanyResolution`); the company is deleted either way, and the
    /// answer says the project half fell short.
    @discardableResult
    static func delete(
        _ id: CompanyID,
        companies: CompanyStore,
        projects: ProjectStore
    ) -> CompanyMutationResult {
        guard companies.company(withID: id) != nil else { return .notFound }
        var projectsSaved = true
        for project in projects.projects where project.company == .company(id) {
            if !projects.setCompany(nil, forProjectID: project.id).succeeded {
                projectsSaved = false
            }
        }
        let result = companies.delete(id)
        guard result.succeeded else { return result }
        return projectsSaved ? result : .persistenceRefused
    }

    // MARK: - Making One

    /// The name a new company starts with: "New Company", then "New Company 2", "New Company 3"
    /// and so on, the first that no company has by `CompanyStore.namesCollide`. Localized,
    /// because it is the name the person sees and is about to replace.
    static func defaultName(among companies: [Company]) -> String {
        let base = L10n.string("New Company")
        let taken = companies.map(\.name)
        func isFree(_ name: String) -> Bool {
            !taken.contains { CompanyStore.namesCollide($0, name) }
        }
        if isFree(base) { return base }
        // Bounded by the companies there are: of `count + 1` numbered names at least one is free.
        for number in 2...(taken.count + 2) {
            let numbered = L10n.format("New Company %lld", Int64(number))
            if isFree(numbered) { return numbered }
        }
        return base
    }

    /// Makes a company under `defaultName`, holding `members` (taken out of any company that held
    /// them). Nil when the store is full or could not save.
    @discardableResult
    static func createNew(in store: CompanyStore, members: [AccountID] = []) -> Company? {
        store.create(named: defaultName(among: store.companies), members: members)
    }

    // MARK: - Suggestions

    /// Makes a suggestion real, in place: a company of that name with those logins, or, when the
    /// person already has a company of the same family (`existingCompanyID`), those logins added
    /// to it, since a second company of the same name would be refused and would split one payer
    /// in two. Nil when nothing could be made or stored.
    @discardableResult
    static func adopt(_ suggestion: CompanySuggestion, in store: CompanyStore) -> Company? {
        if let existingID = suggestion.existingCompanyID,
           let existing = store.company(withID: existingID) {
            let joined = existing.members + suggestion.members.filter { !existing.members.contains($0) }
            guard store.setMembers(joined, of: existingID).succeeded else { return nil }
            return store.company(withID: existingID)
        }
        return store.create(named: suggestion.name, members: suggestion.members)
    }
}
