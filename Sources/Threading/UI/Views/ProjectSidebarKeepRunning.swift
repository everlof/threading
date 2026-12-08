import AppKit

// MARK: - Keep Running Guide

/// The Keep Running guide's two entrances on the sidebar: the session row menu's **Keep
/// Running…** and the `session.keepRunning` command, which both land here, and the fixes it
/// performs with the sidebar's own store and routes.
extension ProjectSidebarViewController {

    /// Opens the guide for one chat beside its row, replacing a guide already open.
    func presentKeepRunningGuide(for sessionID: SessionID) {
        keepRunningGuide?.close()
        guard projectStore.session(withID: sessionID) != nil else { return }

        let store = projectStore
        let guide = KeepRunningGuidePresenter(
            sessionID: sessionID,
            inputs: {
                KeepRunningReadiness.Inputs.live(
                    sessionID: sessionID,
                    store: store,
                    settings: .shared,
                    canSwitchSurface: SessionSurfaceTogglePresentation.canSwitchSurface
                )
            },
            perform: { [weak self] action in
                self?.performKeepRunningFix(action, for: sessionID)
            },
            anchor: { [weak self] in
                guard let anchor = self?.popoverAnchor(for: .session(sessionID)) else { return nil }
                return KeepRunningGuidePresenter.Anchor(
                    rect: anchor.rect,
                    view: anchor.view,
                    row: anchor.row
                )
            }
        )
        guide.onClose = { [weak self, weak guide] in
            guard let self, self.keepRunningGuide === guide else { return }
            self.keepRunningGuide = nil
        }
        keepRunningGuide = guide
        guide.show()
    }

    /// Carries out one of the guide's fixes, the way the matching row-menu item does.
    func performKeepRunningFix(
        _ action: KeepRunningReadiness.Fix.Action,
        for sessionID: SessionID
    ) {
        let fixes = KeepRunningFixes(
            store: projectStore,
            settings: .shared,
            useTerminal: { [weak self] sessionID in
                guard let self else { return }
                self.delegate?.projectSidebar(self, setUsesNativeUI: false, for: sessionID)
            },
            chooseDefaultAccounts: { [weak self] projectID in
                // Closed first: the editor opens beside the project's row, where it would stand
                // over the guide, and the first click in it would close the guide anyway.
                self?.keepRunningGuide?.close()
                self?.presentDefaultAccounts(for: projectID)
            },
            openAccounts: { [weak self] in
                guard let self else { return }
                self.keepRunningGuide?.close()
                self.delegate?.projectSidebar(self, didSelectSettingsPage: SettingsPages.accountsID)
            },
            saveFailed: { [weak self] in
                self?.presentProjectNotice(L10n.string("The project data could not be saved."))
            },
            openCompanies: { [weak self] in
                guard let self else { return }
                self.keepRunningGuide?.close()
                self.delegate?.projectSidebar(self, didSelectSettingsPage: SettingsPages.companiesID)
            }
        )
        guard fixes.perform(action, for: sessionID) else {
            reload()
            return
        }
        // Pinning moves the row; the menu's own Pin reloads for the same reason.
        if action == .pin { reload() }
    }
}
