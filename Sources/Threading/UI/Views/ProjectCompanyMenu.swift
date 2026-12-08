import AppKit

// MARK: - Project Company Menu

/// The project row's **Company** submenu, shown in place of **Default Accounts…** while
/// companies are switched on: Automatic (naming what the project follows), each company by name,
/// No Company, then **Custom List…** — the Default Accounts editor, whose list overrides the
/// company for new chats — and **Edit Companies…**, which opens Settings ▸ Companies.
///
/// A value builder rather than part of the sidebar controller, so every state of the menu can be
/// asserted without a sidebar: the sidebar hands it the project, the companies and the automatic
/// answer, and the actions to run.
@MainActor
enum ProjectCompanyMenu {

    /// What the menu's rows do, supplied by the surface that shows it.
    struct Actions {
        /// The row chosen: nil for Automatic, otherwise a company or No Company. The writer
        /// decides what to store (`storedChoice`).
        let choose: (ProjectCompanyChoice?) -> Void
        let openCustomList: () -> Void
        let openCompanies: () -> Void
    }

    /// The submenu's entries for `project`.
    ///
    /// **The checkmark reads the record, not the resolution**: Automatic while the project has
    /// no choice of its own, the company it chose, or No Company for an explicit none — and for a
    /// choice naming a company deleted since, which resolves to none as well. Custom List… is
    /// checked while the project has a Default Accounts list, because that list is what its new
    /// chats start on.
    static func entries(
        for project: Project,
        companies: [Company],
        automatic: ProjectCompanyResolution.Answer,
        actions: Actions
    ) -> [ThemedMenuEntry] {
        let known = Set(companies.map(\.id))
        var automaticItem = ThemedMenuItem(
            title: L10n.string("Automatic"),
            help: followsLine(automatic.source),
            isSelected: project.company == nil,
            onChoose: { actions.choose(nil) }
        )
        // One fact per label: the company it follows is a quiet word after the title, never
        // joined to it.
        automaticItem.titleDetail = automatic.company?.name

        var entries: [ThemedMenuEntry] = [.item(automaticItem), .separator]
        entries += orderedByName(companies).map { company in
            .item(ThemedMenuItem(
                title: company.name,
                isSelected: project.company == .company(company.id),
                onChoose: { actions.choose(.company(company.id)) }
            ))
        }
        let explicitlyNone: Bool
        switch project.company {
        case .noCompany: explicitlyNone = true
        case .company(let id): explicitlyNone = !known.contains(id)
        case nil: explicitlyNone = false
        }
        entries.append(.item(ThemedMenuItem(
            title: L10n.string("No Company"),
            isSelected: explicitlyNone,
            onChoose: { actions.choose(.noCompany) }
        )))
        entries.append(.separator)
        entries.append(.item(ThemedMenuItem(
            title: L10n.string("Custom List…"),
            help: L10n.string("This project's own default accounts, which new chats here start on instead of its company's."),
            representedValue: AppCommands.ID.projectDefaultAccounts,
            isSelected: project.defaultAccounts != nil,
            onChoose: actions.openCustomList
        )))
        entries.append(.item(ThemedMenuItem(
            title: L10n.string("Edit Companies…"),
            onChoose: actions.openCompanies
        )))
        return entries
    }

    /// What a choice is stored as: nothing when it is what the project would follow anyway, so
    /// it keeps following its repository or its list as they change, as the curfew and limit
    /// recovery writers store nothing for an answer they would inherit.
    static func storedChoice(
        _ choice: ProjectCompanyChoice?,
        automatic: ProjectCompanyResolution.Answer
    ) -> ProjectCompanyChoice? {
        switch choice {
        case nil:
            return nil
        case .company(let id):
            return automatic.company?.id == id ? nil : choice
        case .noCompany:
            return automatic.company == nil ? nil : choice
        }
    }

    /// Where a project's company comes from when it did not choose one: Automatic's help here,
    /// and an inherited project's tooltip on its company's card. Nil for a choice and for none.
    static func followsLine(_ source: ProjectCompanySource) -> String? {
        switch source {
        case .repository: return L10n.string("Follows another checkout of its repository.")
        case .defaultAccounts: return L10n.string("Follows its default accounts.")
        case .explicit, .none: return nil
        }
    }

    private static func orderedByName(_ companies: [Company]) -> [Company] {
        companies.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
