import SwiftUI
import ThreadingRemoteKit
import UIKit

/// The inbox as the person has paged it: each section's rows and where it resumes.
///
/// The Mac pages every section by 20 and says where each stopped. Paging one section asks for
/// the whole inbox with only that section's cursor moved and keeps only that section of the
/// answer, so the others are never duplicated or skipped.
struct WorkroomInboxPages: Equatable {
    struct Section: Equatable {
        let kind: RemoteWorkroomSectionKind
        var items: [RemoteWorkroomQuestionSummaryDTO]
        var next: Int64
        var more: Bool
        /// The owner's waiting section: whose its items are, in order. It is never paged; what
        /// a person's group does not show is in the section below it.
        var groups: [RemoteWorkroomWaitingGroupDTO]? = nil

        /// The items person by person, cut by the counts the Mac sent rather than by names, which
        /// two people may share. Nil without groups, or when the counts do not add up to the
        /// items; the section is then one list.
        var waitingGroups: [WaitingGroup]? {
            guard let groups, groups.allSatisfy({ $0.shown >= 0 }),
                  groups.reduce(0, { $0 + $1.shown }) == items.count else { return nil }
            var start = 0
            return groups.enumerated().map { index, person in
                defer { start += person.shown }
                return WaitingGroup(id: index, person: person, items: Array(items[start ..< start + person.shown]))
            }
        }
    }

    /// One person in the owner's waiting section, with the questions of theirs it shows.
    struct WaitingGroup: Equatable, Identifiable {
        let id: Int
        let person: RemoteWorkroomWaitingGroupDTO
        let items: [RemoteWorkroomQuestionSummaryDTO]
    }

    private(set) var sections: [Section] = []

    /// How many further pages of a section a refresh fetches again to keep what the person had
    /// shown; a section paged deeper than this comes back shorter.
    static let maximumRepagedPages = 5

    var isEmpty: Bool { sections.allSatisfy(\.items.isEmpty) }

    /// What waits is shown person by person above the rest, so the list below it is everything
    /// else rather than the latest questions.
    var showsWaitingByPerson: Bool {
        sections.contains { !$0.items.isEmpty && $0.waitingGroups != nil }
    }

    func count(of kind: RemoteWorkroomSectionKind) -> Int {
        sections.first { $0.kind == kind }?.items.count ?? 0
    }

    func hasMore(_ kind: RemoteWorkroomSectionKind) -> Bool {
        sections.first { $0.kind == kind }?.more == true
    }

    mutating func replace(with inbox: RemoteWorkroomInboxDTO) {
        sections = inbox.sections.map {
            Section(kind: $0.kind, items: $0.items, next: $0.next, more: $0.more, groups: $0.groups)
        }
    }

    mutating func append(_ page: RemoteWorkroomSectionDTO) {
        guard let index = sections.firstIndex(where: { $0.kind == page.kind }) else { return }
        let known = Set(sections[index].items.map(\.id))
        sections[index].items += page.items.filter { !known.contains($0.id) }
        sections[index].next = page.next
        sections[index].more = page.more
    }

    /// The cursors that ask for the next page of `kind` and the first page of the rest.
    func cursors(advancing kind: RemoteWorkroomSectionKind) -> MobileWorkroomInboxCursors {
        var cursors = MobileWorkroomInboxCursors()
        guard let next = sections.first(where: { $0.kind == kind })?.next else { return cursors }
        switch kind {
        case .replies: cursors.replies = next
        case .open: cursors.open = next
        case .recent, .latest: cursors.recent = next
        case .unknown: break
        }
        return cursors
    }
}

/// A participant's questions, or — pushed from an owner's dashboard — the latest questions on
/// this Mac, or from a chat's Workspace the ones that chat asked, whoever they went to. The
/// participant's is their root screen: it is everything a workroom link reaches.
///
/// From a Mac that lists chats (`RemoteRESTFeature.workroomChats`), the participant's root is the
/// chats that asked them — each with its mark, its name, the room it asked in and what waits —
/// and one chat's questions open under it, headed by the chat and what its room is for. A
/// question's origin was a grey line on its first row; a person answering for several chats had
/// to read it to know which they were in.
struct WorkroomInboxView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @Environment(\.remoteTheme) private var theme

    /// The participant's root carries the Mac switcher and Settings; the owner's list is pushed.
    let isRoot: Bool
    let openSettings: () -> Void
    /// The chat whose questions these are; nil is the whole list.
    var sessionID: String? = nil
    /// Where a row opens its question: the app's own stack unless the list was pushed onto
    /// another, as the Workspace drawer's is.
    var openQuestion: ((String) -> Void)? = nil
    /// One asking chat's questions, under the participant's list of chats.
    var chat: RemoteWorkroomChatDTO? = nil

    // Loaders (status-integrity review): each spinner is one awaited `RemoteClient` request —
    // the first inbox load, one section's next page, the notification permission prompt — bounded
    // by the client's request timeout. Success replaces it with rows, failure with
    // `WorkroomFailureCard` or the section's error; a newer load replaces an older one, and nothing
    // is restored from cache, so what is shown is always live.
    @State private var inbox: RemoteWorkroomInboxDTO?
    @State private var pages = WorkroomInboxPages()
    /// The participant's chats, when this root lists them instead of every question.
    @State private var chats: RemoteWorkroomChatsDTO?
    @State private var failure: String?
    /// The first load was refused because this phone's membership no longer opens the Mac.
    @State private var failureIsRevocation = false
    /// A later refresh failed while the rows stayed: said above them instead of nowhere.
    @State private var refreshFailure: String?
    @State private var loadingMore: RemoteWorkroomSectionKind?
    @State private var loadMoreFailure: (kind: RemoteWorkroomSectionKind, message: String)?
    /// The membership a person asked to leave, while the confirmation is up.
    @State private var leaving: PairedRemoteHost?
    /// Which control asked to leave, for the record a report reads back.
    @State private var leavingFrom = RemoteHostForgetting.Origin.workroomMenu
    /// The question a person asked to decline from its row, while the reason is asked for, and
    /// the same question kept for the action: the alert may clear the first before it runs it.
    @State private var declining: RemoteWorkroomQuestionSummaryDTO?
    @State private var declineTarget: RemoteWorkroomQuestionSummaryDTO?
    @State private var declineReason = ""
    @State private var actionError: String?
    /// Which kinds of workroom news reach this phone, opened from the inbox's own menu: the
    /// person answering questions should not have to find it in Settings.
    @State private var showsNotificationSettings = false

    private var viewer: RemoteWorkroomViewer {
        // Only a participant has chats to list.
        inbox?.viewer ?? (model.showsWorkroomInbox || chats != nil || chat != nil ? .participant : .owner)
    }

    private var isLeaving: Bool {
        guard let id = model.activeHostID else { return false }
        return model.forgettingHostIDs.contains(id)
    }

    /// The owner's list asks for what waits first, by person. Questions to two people were mixed
    /// with the recipient said only on the first row of a run (2026-11-27). A Mac that cannot
    /// answers with its one list, whose rows now say whom each went to.
    private var asksWaitingFirst: Bool { viewer == .owner }

    /// The participant's root lists the chats that asked them, when their Mac can.
    private var listsChats: Bool {
        isRoot && chat == nil && model.canListWorkroomChats
    }

    /// The fingerprint the poll compares: the chats' or the questions'.
    private var shownVersion: String? {
        listsChats ? chats?.state.version : inbox?.state.version
    }

    /// The membership this screen is the root of.
    private var membership: PairedRemoteHost? {
        guard isRoot, let host = model.activeHost, host.isWorkroomParticipant else { return nil }
        return host
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                if let membership {
                    Label(MobileL10n.string("Linked Workroom on %@", membership.name), systemImage: "questionmark.bubble")
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryLabel)
                        .padding(.horizontal, MobileDesign.Spacing.tight)
                }
                if viewer == .participant {
                    WorkroomNotificationCard()
                }
                if let refreshFailure, inbox != nil || chats != nil {
                    Label(MobileL10n.string("Couldn’t update: %@", refreshFailure), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(theme.warning)
                        .padding(.horizontal, MobileDesign.Spacing.tight)
                }
                content
            }
            .padding(MobileDesign.Spacing.inset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await pullToRefresh() }
        .background(theme.ground.ignoresSafeArea())
        // While its Mac is told (`RemoteAppModel.forget`, bounded by its budget), the membership
        // is on its way out: said in words, with nothing left to press, until the record goes.
        .disabled(isLeaving)
        .overlay {
            if isLeaving {
                Label(MobileL10n.string("Leaving…"), systemImage: "rectangle.portrait.and.arrow.right")
                    .font(.headline)
                    .foregroundStyle(theme.label)
                    .padding(MobileDesign.Spacing.pane)
                    .workroomCard(theme)
            }
        }
        .navigationTitle(chat?.name ?? (sessionID != nil ? MobileL10n.string("Linked Workroom")
                         : viewer == .owner ? MobileL10n.string("Linked Workrooms") : MobileL10n.string("Your questions")))
        .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
        .toolbarBackground(theme.surface, for: .navigationBar)
        .toolbar { toolbar }
        .confirmsForgetting($leaving, from: leavingFrom)
        .themedAlert(
            "Decline the question",
            message: "Say why, for example that someone else should answer. The question closes.",
            isPresented: Binding(get: { declining != nil }, set: { if !$0 { declining = nil } }),
            textField: ThemedDialogTextField("Reason", text: $declineReason),
            actions: [
                ThemedDialogAction("Cancel", role: .cancel) { declineReason = "" },
                ThemedDialogAction("Decline", role: .destructive) { decline() },
            ]
        )
        .themedAlert(
            "Couldn’t send",
            message: actionError ?? "",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } }),
            actions: [ThemedDialogAction("OK")]
        )
        .sheet(isPresented: $showsNotificationSettings) {
            NavigationStack {
                NotificationSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(MobileL10n.string("Done")) { showsNotificationSettings = false }
                        }
                    }
            }
            .environmentObject(model)
            .environmentObject(notifications)
            .mobileTheme(theme)
        }
        .task(id: model.activeHostID) {
            // As the root, this screen is what a Mac switch lands on. Switching discards the
            // previous Mac's connection, and the sessions dashboard rebuilds it when it appears;
            // without the same call here every request went to a torn-down connection and the
            // page said it could not reach the server until the person switched again.
            if isRoot { await model.activateDashboard() }
            if membership != nil { model.restoreWorkroomRouteIfPossible() }
            await poll()
        }
        // The Mac's features can arrive after the first read: the list of chats is then read at
        // once rather than at the next poll that finds nothing changed.
        .onChange(of: listsChats) { _, lists in
            if lists, chats == nil { Task { await reload() } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if listsChats {
            chatsContent
        } else {
            if let chat { WorkroomChatHeader(chat: chat) }
            questionsContent
        }
    }

    /// The chats that asked this person: what waits first, then the ones with nothing waiting.
    @ViewBuilder
    private var chatsContent: some View {
        if let chats {
            let waiting = chats.chats.filter { $0.waiting > 0 }
            let done = chats.chats.filter { $0.waiting == 0 }
            if chats.chats.isEmpty {
                WorkroomEmptyCard(viewer: viewer, notifies: notifications.isAuthorized, inChat: false)
            }
            ForEach(waiting) { chat in chatRow(chat) }
            if !done.isEmpty {
                Text(MobileL10n.string("Nothing waiting"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.secondaryLabel)
                    .padding(.top, MobileDesign.Spacing.small)
                    .padding(.horizontal, MobileDesign.Spacing.tight)
                ForEach(done) { chat in chatRow(chat) }
            }
            if !chats.chats.isEmpty { seenNotice }
        } else {
            loadingOrFailure
        }
    }

    private func chatRow(_ chat: RemoteWorkroomChatDTO) -> some View {
        Button {
            model.navigationPath.append(.workroomChat(chat))
        } label: {
            WorkroomChatRow(chat: chat)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workroom.chat")
    }

    /// The Mac keeps when each question was first opened, for its owner; the person answering is
    /// told so, once, where their questions are.
    private var seenNotice: some View {
        Text(MobileL10n.string("The Mac’s owner sees when you first open a question."))
            .font(.footnote)
            .foregroundStyle(theme.tertiaryLabel)
            .padding(.horizontal, MobileDesign.Spacing.tight)
            .padding(.top, MobileDesign.Spacing.small)
    }

    /// The card that offers Remove from This iPhone is the one most likely to end a membership
    /// by mistake, so a report says when it was shown and what put it there: the Mac refusing
    /// this membership, or the app having lost authorization (2026-11-24).
    private func recordEndedCard() {
        guard let membership else { return }
        MobileDiagnostics.record(.hostRefreshFailed, level: .warning, fields: [
            .peer: MobileDiagnostics.pseudonym(membership.id, prefix: "peer"),
            .kind: membership.diagnosticKind,
            .surface: RemoteHostForgetting.Origin.workroomEnded.rawValue,
            .reason: failureIsRevocation ? "refused" : "authorizationLost",
        ])
    }

    @ViewBuilder
    private var loadingOrFailure: some View {
        if membership != nil, failureIsRevocation || model.phase.failure?.cause == .authorizationLost {
            WorkroomEndedCard(
                remove: {
                    leavingFrom = .workroomEnded
                    leaving = membership
                },
                retry: { Task { await retry() } }
            )
            .onAppear { recordEndedCard() }
        } else if let failure = model.phase.failure?.message ?? failure {
            WorkroomFailureCard(
                title: MobileL10n.string("Couldn’t load the questions"),
                message: failure,
                retry: { Task { await retry() } }
            )
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    @ViewBuilder
    private var questionsContent: some View {
        if inbox == nil {
            loadingOrFailure
        } else if pages.isEmpty {
            WorkroomEmptyCard(viewer: viewer, notifies: notifications.isAuthorized, inChat: sessionID != nil)
        } else {
            ForEach(pages.sections.filter { !$0.items.isEmpty }, id: \.kind.rawValue) { section in
                sectionView(section)
            }
            if viewer == .participant { seenNotice }
        }
    }

    private func sectionView(_ section: WorkroomInboxPages.Section) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            sectionHeading(section)
            if let groups = section.waitingGroups {
                ForEach(groups) { group in waitingGroup(group) }
            } else {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    let previous = index > 0 ? section.items[index - 1] : nil
                    questionRow(
                        item,
                        isNew: section.kind == .replies,
                        // Inside one chat the header says who asked, and its open section says
                        // that every question in it waits.
                        showsOrigin: chat == nil && (previous.map { !WorkroomQuestionRow.sameOrigin($0, item) } ?? true),
                        showsWaiting: chat == nil || section.kind != .open
                    )
                }
            }
            // The owner's waiting section is never paged: what a person's group leaves out is in
            // the section below.
            if section.more, section.waitingGroups == nil {
                Button {
                    Task { await loadMore(section.kind) }
                } label: {
                    HStack(spacing: MobileDesign.Spacing.small) {
                        if loadingMore == section.kind { ProgressView().controlSize(.small) }
                        Text(MobileL10n.string("Show more"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .disabled(loadingMore != nil)
            }
            if let loadMoreFailure, loadMoreFailure.kind == section.kind {
                Label(loadMoreFailure.message, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(theme.negative)
                    .padding(.horizontal, MobileDesign.Spacing.tight)
            }
        }
    }

    /// A section's title; the owner's waiting section says beside it how many wait in all.
    private func sectionHeading(_ section: WorkroomInboxPages.Section) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MobileDesign.Spacing.small) {
            Text(title(of: section))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.secondaryLabel)
            if let groups = section.waitingGroups {
                Spacer(minLength: MobileDesign.Spacing.small)
                Text(verbatim: Self.count(groups.reduce(0) { $0 + $1.person.waiting },
                                          atLeast: groups.contains { $0.person.atLeast }))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.secondaryLabel)
            }
        }
        .padding(.top, MobileDesign.Spacing.small)
        .padding(.horizontal, MobileDesign.Spacing.tight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func title(of section: WorkroomInboxPages.Section) -> String {
        if section.waitingGroups != nil { return MobileL10n.string("Waiting for an answer") }
        if section.kind == .latest, pages.showsWaitingByPerson { return MobileL10n.string("Other questions") }
        if section.kind == .latest, sessionID != nil { return MobileL10n.string("Asked in this chat") }
        return Self.title(of: section.kind)
    }

    /// A count the Mac may have stopped short of, said as at least that many.
    static func count(_ count: Int, atLeast: Bool) -> String {
        atLeast ? "\(count)+" : String(count)
    }

    /// One person in the owner's waiting section: who, how many wait on them, and the newest of
    /// those. Their name heads the group, so its rows do not repeat it.
    private func waitingGroup(_ group: WorkroomInboxPages.WaitingGroup) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            HStack(alignment: .center, spacing: MobileDesign.Spacing.small) {
                WorkroomPersonBadge(name: group.person.name, colour: group.person.colour,
                                    side: WorkroomPersonBadgeDefaults.group)
                Text(group.person.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.label)
                    .lineLimit(1)
                Spacer(minLength: MobileDesign.Spacing.small)
                Text(MobileL10n.string("%@ waiting", Self.count(group.person.waiting, atLeast: group.person.atLeast)))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.warning)
            }
            .padding(.top, MobileDesign.Spacing.tight)
            .padding(.horizontal, MobileDesign.Spacing.tight)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                let previous = index > 0 ? group.items[index - 1] : nil
                questionRow(item, isNew: false,
                            showsOrigin: previous.map { !WorkroomQuestionRow.sameOrigin($0, item) } ?? true,
                            showsWaiting: false, namesRecipient: false)
            }
            if group.person.atLeast || group.person.waiting > group.items.count {
                Text(MobileL10n.string("The rest are under Other questions."))
                    .font(.footnote)
                    .foregroundStyle(theme.tertiaryLabel)
                    .padding(.horizontal, MobileDesign.Spacing.tight)
            }
        }
    }

    /// A question's row with what every row offers: open, the long press and the swipe.
    private func questionRow(_ item: RemoteWorkroomQuestionSummaryDTO, isNew: Bool, showsOrigin: Bool,
                             showsWaiting: Bool, namesRecipient: Bool = true) -> some View {
        // Not a `Button`: a button fires on touch-up anywhere in its bounds, so swiping a question
        // to decline it opened it (`mobileRowSwipeAction`). The tap is the swipe's `activate`, and
        // VoiceOver gets the same open as the row's action.
        WorkroomQuestionRow(item: item, viewer: viewer, isNew: isNew, showsOrigin: showsOrigin,
                            showsWaiting: showsWaiting, namesRecipient: namesRecipient)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(item) }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous))
            .contextMenu { rowActions(item) }
            .mobileRowSwipeAction(declineSwipe(item), allowsFullSwipe: false, activate: { open(item) })
    }

    private func open(_ item: RemoteWorkroomQuestionSummaryDTO) {
        if let openQuestion { return openQuestion(item.id) }
        model.navigationPath.append(.workroomQuestion(item.id))
    }

    /// Whether this person may decline the question from its row: their own, still waiting.
    private func declines(_ item: RemoteWorkroomQuestionSummaryDTO) -> Bool {
        viewer == .participant && item.state == .open
    }

    private func askToDecline(_ item: RemoteWorkroomQuestionSummaryDTO) {
        declineTarget = item
        declining = item
    }

    /// Decline as the row's swipe, for the question's own person while it waits. It opens the
    /// reason, so it never fires on a full swipe alone.
    private func declineSwipe(_ item: RemoteWorkroomQuestionSummaryDTO) -> MobileRowSwipeAction? {
        guard declines(item) else { return nil }
        return MobileRowSwipeAction("Decline", systemImage: "xmark.circle", role: .destructive) {
            askToDecline(item)
        }
    }

    /// A row's long press: open it, take its title elsewhere, or — for a question still waiting
    /// on this person — decline it without opening it.
    @ViewBuilder
    private func rowActions(_ item: RemoteWorkroomQuestionSummaryDTO) -> some View {
        Button {
            open(item)
        } label: {
            Label(MobileL10n.string("Open"), systemImage: "arrow.up.right")
        }
        Button {
            WorkroomCopy.put(item.title)
        } label: {
            Label(MobileL10n.string("Copy Title"), systemImage: "doc.on.doc")
        }
        if declines(item) {
            Button(role: .destructive) {
                askToDecline(item)
            } label: {
                Label(MobileL10n.string("Decline the Question…"), systemImage: "xmark.circle")
            }
        }
    }

    static func title(of kind: RemoteWorkroomSectionKind) -> String {
        switch kind {
        case .replies: return MobileL10n.string("New messages")
        case .open: return MobileL10n.string("Waiting for your answer")
        case .recent: return MobileL10n.string("Answered and closed")
        case .latest: return MobileL10n.string("Latest questions")
        case .unknown: return MobileL10n.string("Questions")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isRoot {
            if model.hosts.count > 1 {
                ToolbarItem(placement: .topBarLeading) {
                    MobileHostSwitcher()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        model.isPairing = true
                    } label: {
                        Label(MobileL10n.string("Add a connection"), systemImage: "qrcode.viewfinder")
                    }
                    if viewer == .participant {
                        Button {
                            showsNotificationSettings = true
                        } label: {
                            Label(MobileL10n.string("Notifications…"), systemImage: "bell.badge")
                        }
                    }
                    Button(action: openSettings) {
                        Label(MobileL10n.string("Settings"), systemImage: "gearshape")
                    }
                    if let membership {
                        Divider()
                        Button(role: .destructive) {
                            leavingFrom = .workroomMenu
                            leaving = membership
                        } label: {
                            Label(MobileL10n.string("Leave Linked Workroom…"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    MobileToolbarGlyph(systemName: "ellipsis")
                }
                .accessibilityLabel(MobileL10n.string("More"))
            }
        }
    }

    // MARK: Loading

    /// Loads, then asks for the cheap fingerprint while the screen is in front and the app is
    /// active, and reloads when it moved — or when the Mac answers again after a load that
    /// failed. Leaving the screen cancels the loop.
    private func poll() async {
        await reload()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(RemoteWorkroomLimits.pollInterval))
            guard !Task.isCancelled else { return }
            guard UIApplication.shared.applicationState == .active else { continue }
            guard let state = try? await model.fetchWorkroomState(sessionID: sessionID) else { continue }
            if WorkroomInboxRefreshPolicy.reloads(
                answered: state.version, shown: shownVersion, showsRefreshFailure: refreshFailure != nil
            ) {
                await reload()
            }
        }
    }

    /// The inbox again, to the depth the person had paged each section: Show more is not undone
    /// by the next change on the Mac. The pages are fetched again rather than kept, so a question
    /// that moved section or closed is shown where it is now, not where it was.
    private func reload() async {
        if listsChats { return await reloadChats() }
        do {
            let fresh = try await model.fetchWorkroomInbox(sessionID: sessionID, chat: chat?.mark.key,
                                                           waiting: asksWaitingFirst)
            var refreshed = WorkroomInboxPages()
            refreshed.replace(with: fresh)
            for section in pages.sections where section.items.count > refreshed.count(of: section.kind) {
                var rounds = 0
                while refreshed.hasMore(section.kind), refreshed.count(of: section.kind) < section.items.count,
                      rounds < WorkroomInboxPages.maximumRepagedPages {
                    let page = try await model.fetchWorkroomInbox(cursors: refreshed.cursors(advancing: section.kind),
                                                                  sessionID: sessionID, chat: chat?.mark.key,
                                                                  waiting: asksWaitingFirst)
                    guard let next = page.sections.first(where: { $0.kind == section.kind }) else { break }
                    refreshed.append(next)
                    rounds += 1
                }
            }
            inbox = fresh
            pages = refreshed
            failure = nil
            failureIsRevocation = false
            refreshFailure = nil
        } catch is CancellationError {
        } catch {
            // While the Mac is still being reached, a refused request is the connection not being
            // up yet, not a failure to report: the poll asks again, and a connection that does
            // fail says so through `model.phase`.
            if model.phase == .connecting { return }
            if inbox == nil {
                failure = error.localizedDescription
                failureIsRevocation = (error as? RemoteClientError)?.isAuthorizationRefusal == true
            } else {
                refreshFailure = error.localizedDescription
            }
        }
    }

    /// The chats again: one request, each with its counts.
    private func reloadChats() async {
        do {
            chats = try await model.fetchWorkroomChats()
            failure = nil
            failureIsRevocation = false
            refreshFailure = nil
        } catch is CancellationError {
        } catch {
            if model.phase == .connecting { return }
            if chats == nil {
                failure = error.localizedDescription
                failureIsRevocation = (error as? RemoteClientError)?.isAuthorizationRefusal == true
            } else {
                refreshFailure = error.localizedDescription
            }
        }
    }

    /// Try Again reaches the Mac again first when the connection is what failed.
    private func retry() async {
        failure = nil
        failureIsRevocation = false
        await reachMacIfConnectionFailed()
        await reload()
    }

    /// Pulling the list down is asking for it again, the way Try Again does.
    private func pullToRefresh() async {
        await reachMacIfConnectionFailed()
        await reload()
    }

    /// A person's own screens refresh the connection before they load when it is not known to
    /// stand: the model can still say online after the route under it ended, and a membership
    /// reached only through the hosted tunnel then has no other way in until a refresh
    /// negotiates one. A healthy event socket is the proof that the route stands.
    private func reachMacIfConnectionFailed() async {
        guard isRoot || model.showsWorkroomInbox, let hostID = model.activeHostID else { return }
        guard WorkroomInboxRefreshPolicy.reachesMacFirst(
            isOnline: model.phase == .online, eventSocketHealthy: model.isEventSocketHealthy(for: hostID)
        ) else { return }
        await model.refresh(reason: .userCheck)
    }

    private func loadMore(_ kind: RemoteWorkroomSectionKind) async {
        loadingMore = kind
        loadMoreFailure = nil
        defer { loadingMore = nil }
        do {
            let page = try await model.fetchWorkroomInbox(cursors: pages.cursors(advancing: kind), sessionID: sessionID,
                                                          chat: chat?.mark.key, waiting: asksWaitingFirst)
            if let section = page.sections.first(where: { $0.kind == kind }) { pages.append(section) }
        } catch {
            loadMoreFailure = (kind, error.localizedDescription)
        }
    }

    private func decline() {
        let reason = declineReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = declineTarget else { return }
        guard !reason.isEmpty else {
            actionError = MobileL10n.string("Write why you decline, so the agent knows what to do next.")
            return
        }
        Task {
            do {
                _ = try await model.declineWorkroomQuestion(id: item.id, reason: reason)
                declineReason = ""
                await reload()
            } catch {
                actionError = WorkroomRefusal.message(for: error)
            }
        }
    }
}

/// When the inbox loads again by itself, and when a person's Try Again or pull reaches the Mac
/// before it loads. Pure, so both rules are tested without a screen.
enum WorkroomInboxRefreshPolicy {
    /// After a poll the Mac answered: a moved fingerprint is news, and so is any answer at all
    /// while the last load's failure is still said above the rows. The connection that failed
    /// recovers underneath them — the app's own reconnection negotiates a new tunnel — and
    /// the warning used to stay until something on the Mac changed, which for a person whose
    /// questions are all answered is never: a TLS error from a tunnel replaced at launch was
    /// still on screen six minutes later.
    static func reloads(answered: String, shown: String?, showsRefreshFailure: Bool) -> Bool {
        answered != shown || showsRefreshFailure
    }

    /// The model can say online while the route under it has ended, so online alone is not
    /// enough to skip the refresh; a healthy event socket is.
    static func reachesMacFirst(isOnline: Bool, eventSocketHealthy: Bool) -> Bool {
        !isOnline || !eventSocketHealthy
    }
}

// MARK: - Rows and cards

struct WorkroomQuestionRow: View {
    @Environment(\.remoteTheme) private var theme
    let item: RemoteWorkroomQuestionSummaryDTO
    let viewer: RemoteWorkroomViewer
    let isNew: Bool
    /// Who asked and in which room, said once for a run of rows that share them rather than on
    /// every row of a room where one agent asks everything.
    var showsOrigin = true
    /// Whether a waiting question says so; a section that is all waiting already does.
    var showsWaiting = true
    /// Whether the owner's row says whom the question went to. Every row does, since one list
    /// holds questions to several people, except under a person's own heading.
    var namesRecipient = true

    /// Rows that need no origin line of their own. Whom a question went to is not part of it:
    /// the owner's rows each say that, and a participant's are all theirs.
    static func sameOrigin(_ first: RemoteWorkroomQuestionSummaryDTO, _ second: RemoteWorkroomQuestionSummaryDTO) -> Bool {
        first.askerName == second.askerName && first.roomTitle == second.roomTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
            if viewer == .owner, namesRecipient {
                // Whom it went to leads the row, in their colour, with its state beside it.
                HStack(alignment: .center, spacing: MobileDesign.Spacing.small) {
                    WorkroomPersonBadge(name: item.personName, colour: item.personColour,
                                        side: WorkroomPersonBadgeDefaults.row)
                    Text(MobileL10n.string("To %@", item.personName))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.label)
                        .lineLimit(1)
                    Spacer(minLength: MobileDesign.Spacing.small)
                    badge
                }
                title
            } else {
                HStack(alignment: .top, spacing: MobileDesign.Spacing.small) {
                    title
                    Spacer(minLength: MobileDesign.Spacing.small)
                    badge
                }
            }
            if showsOrigin {
                if viewer == .participant, let mark = item.chat {
                    // The chat's mark and name, as the list of chats shows them, then its room.
                    HStack(alignment: .firstTextBaseline, spacing: MobileDesign.Spacing.tight) {
                        WorkroomChatMarkView(mark: mark, name: item.askerName, side: WorkroomChatMarkDefaults.chip)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        Text(item.askerName)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.label)
                    }
                    Text(item.roomTitle)
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryLabel)
                        .lineLimit(2)
                } else {
                    Text(viewer == .owner ? item.roomTitle : MobileL10n.string("From %@ · %@", item.askerName, item.roomTitle))
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryLabel)
                        .lineLimit(2)
                }
            }
            if let preview = item.unreadPreview {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(theme.label)
                    .lineLimit(2)
                    .padding(.top, MobileDesign.Spacing.hairline)
            }
            // A sentence, not a ticking timer: "för 5 minuter sedan", read once per load.
            Text(Date(timeIntervalSince1970: item.updatedAt).formatted(.relative(presentation: .named)))
                .font(.caption)
                .foregroundStyle(theme.tertiaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme, emphasized: isNew)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(item.title)
            .font(.headline)
            .foregroundStyle(theme.label)
            .multilineTextAlignment(.leading)
            .lineLimit(3)
    }

    @ViewBuilder
    private var badge: some View {
        if isNew {
            WorkroomBadge(text: MobileL10n.string("New message"), emphasis: .new)
        } else if showsWaiting || item.state != .open {
            WorkroomStateBadge(state: item.state)
        }
    }
}

struct WorkroomBadge: View {
    enum Emphasis { case neutral, waiting, done, new }

    @Environment(\.remoteTheme) private var theme
    let text: String
    let emphasis: Emphasis

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, MobileDesign.Spacing.small)
            .padding(.vertical, MobileDesign.Spacing.hairline)
            .foregroundStyle(foreground)
            .background(emphasis == .new ? theme.accent : theme.controlResting, in: Capsule())
    }

    private var foreground: Color {
        switch emphasis {
        case .neutral: return theme.secondaryLabel
        case .waiting: return theme.warning
        case .done: return theme.positive
        case .new: return theme.accentForeground
        }
    }
}

struct WorkroomStateBadge: View {
    let state: RemoteWorkroomQuestionState

    var body: some View {
        switch state {
        case .open: WorkroomBadge(text: MobileL10n.string("Waiting"), emphasis: .waiting)
        case .answered: WorkroomBadge(text: MobileL10n.string("Answered"), emphasis: .done)
        case .declined: WorkroomBadge(text: MobileL10n.string("Declined"), emphasis: .neutral)
        case .withdrawn: WorkroomBadge(text: MobileL10n.string("Withdrawn"), emphasis: .neutral)
        case .unknown: EmptyView()
        }
    }
}

private struct WorkroomEmptyCard: View {
    @Environment(\.remoteTheme) private var theme
    let viewer: RemoteWorkroomViewer
    /// Whether this phone may show notifications: the card promises one only when it can.
    let notifies: Bool
    /// One chat's list, which is empty because that chat has asked nobody.
    var inChat = false

    var body: some View {
        VStack(spacing: MobileDesign.Spacing.medium) {
            Image(systemName: "checkmark.bubble")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.accent)
            Text(inChat ? MobileL10n.string("This chat hasn’t asked anyone") : MobileL10n.string("No questions right now"))
                .font(.headline)
            Text(inChat
                 ? MobileL10n.string("When its agent asks someone in a Linked Workroom, the question and the answers appear here.")
                 : viewer == .owner
                 ? MobileL10n.string("Questions agents ask in open workrooms appear here.")
                 : notifies
                    ? MobileL10n.string("When an AI agent needs your help, the question appears here and you get a notification.")
                    : MobileL10n.string("When an AI agent needs your help, the question appears here."))
                .font(.subheadline)
                .foregroundStyle(theme.secondaryLabel)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(MobileDesign.Spacing.pane)
        .workroomCard(theme)
    }
}

struct WorkroomFailureCard: View {
    @Environment(\.remoteTheme) private var theme
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(theme.negative)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryLabel)
            Button(MobileL10n.string("Retry"), action: retry)
                .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme)
    }
}

/// A membership the Mac no longer lets in: the owner signed this person out or withdrew the
/// invitation. Retrying cannot change that, so the card says so and offers to remove it, with
/// Try Again kept for a Mac that was only confused.
private struct WorkroomEndedCard: View {
    @Environment(\.remoteTheme) private var theme
    let remove: () -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label(MobileL10n.string("This Linked Workroom has ended"), systemImage: "door.left.hand.closed")
                .font(.headline)
                .foregroundStyle(theme.label)
            Text(MobileL10n.string("The Mac no longer lets this iPhone in: the invitation was withdrawn or you were signed out. Remove it here, or ask for a new invitation."))
                .font(.subheadline)
                .foregroundStyle(theme.secondaryLabel)
            Button(role: .destructive, action: remove) {
                Text(MobileL10n.string("Remove from This iPhone"))
            }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
            Button(MobileL10n.string("Retry"), action: retry)
                .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme)
    }
}

/// Asks once, with the reason in view, before iOS asks. A participant who says no is told
/// where the switch is instead of being asked again. Not now puts either card away: the
/// question is the Notifications onboarding's, shared with the dashboard's card, and the switch
/// reminder is remembered on its own.
struct WorkroomNotificationCard: View {
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    @AppStorage("workroomNotificationsOffAcknowledged") private var offAcknowledged = false
    @State private var isRequesting = false

    var body: some View {
        if notifications.shouldOfferOnboarding {
            card(
                title: MobileL10n.string("Get a notification when you’re asked something"),
                message: MobileL10n.string("Threading tells you when a new question or message arrives, and nothing else."),
                action: MobileL10n.string("Turn on notifications"),
                dismiss: { notifications.deferOnboarding() }
            ) {
                isRequesting = true
                Task {
                    await notifications.requestAuthorization()
                    await notifications.sync(hosts: model.hosts)
                    isRequesting = false
                }
            }
        } else if notifications.hasReadAuthorization, notifications.authorizationStatus == .denied, !offAcknowledged {
            card(
                title: MobileL10n.string("Notifications are off"),
                message: MobileL10n.string("Turn them on in Settings to hear about new questions."),
                action: MobileL10n.string("Open Settings"),
                dismiss: { offAcknowledged = true }
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
    }

    private func card(title: String, message: String, action: String, dismiss: @escaping () -> Void,
                      perform: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            HStack(alignment: .top, spacing: MobileDesign.Spacing.medium) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                    Text(title).font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: MobileDesign.Spacing.small) {
                Button(action: perform) {
                    HStack {
                        if isRequesting { ProgressView().controlSize(.small) }
                        Text(action)
                    }
                }
                .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
                .disabled(isRequesting)
                Button(MobileL10n.string("Not now"), action: dismiss)
                    .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme))
            }
        }
        .padding(MobileDesign.Spacing.inset)
        .workroomCard(theme)
    }
}

extension View {
    /// The one card these screens stand on: the theme's panel, radius and border.
    func workroomCard(_ theme: RemoteThemePalette, emphasized: Bool = false) -> some View {
        background(theme.panel, in: RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .strokeBorder(emphasized ? theme.accent : theme.border,
                                  lineWidth: max(theme.borderWidth, emphasized ? 1.5 : 1))
            }
    }
}
