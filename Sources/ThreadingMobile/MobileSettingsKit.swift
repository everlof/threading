import SwiftUI

// MARK: - Mobile Settings Kit

/// The phone's settings vocabulary: the Mac's (`SettingsUI` and `HelpPopoverButton`, see
/// `docs/architecture/design-system.md`) stated for SwiftUI, so a page is assembled rather than
/// drawn.
///
/// Every settings page had grown its own copy of the same four things — a `settingsSection`
/// helper, an accent-tile row, a metric row, a footer paragraph under each card — and the copies
/// had drifted: a 44-point tile on one page and none on the next, the theme's typeface on one
/// caption and the system's on the next, a footer of three sentences under a card of one switch,
/// and a "●" or a middle dot standing in for a state. The rules the Mac's pages follow hold here:
///
/// - **A row says one thing in one line.** Its title, then at most one short line saying what it
///   does or what it is set to. Everything longer is the "?" beside the row's or the section's
///   name (`MobileSettingsHelp`), which also speaks the whole explanation to VoiceOver.
/// - **A section is a caption and a card.** No paragraph under a card; the caption's "?" is where
///   that paragraph went. A card of one row needs no caption.
/// - **A state is a badge** (`MobileStatusBadge`), beside the control that changes it.
/// - **A row that leads somewhere explains itself where it leads**, so a navigation or menu row
///   carries no "?" — a button inside a link's label is two answers to one tap.
enum MobileSettingsMetrics {
    /// Between two sections of a page.
    static let sectionSpacing = MobileDesign.Spacing.pane
    /// Between a section's caption and its card.
    static let captionSpacing = MobileDesign.Spacing.small
    /// A row's inset from its card's edges.
    static let rowInset = MobileDesign.Spacing.inset
    static let rowVerticalInset = MobileDesign.Spacing.small
    /// The least a row stands, so the smallest row is still a whole tap target.
    static let rowMinimumHeight = MobileDesign.Size.minimumTapTarget
    /// The accent tile a directory row leads with. Smaller than a tap target on purpose: the tile
    /// names the row, the row is the target, and a 44-point tile stood as tall as both lines of
    /// words beside it.
    static let tile: CGFloat = 30
    static let tileSymbol: CGFloat = 15
    /// A tile follows the theme's control radius up to this, so a rounded theme does not turn
    /// its small square into a circle.
    static let tileRadiusLimit: CGFloat = 8
    /// Where a tiled row's words begin, which is where its divider begins.
    static var textAfterTile: CGFloat { rowInset + tile + MobileDesign.Spacing.medium }
    /// What a row and its words fade to while disabled: the themed switch's own value, so a row
    /// and its switch dim as one.
    static let disabledOpacity = 0.45
    static let helpSymbol = "questionmark.circle"
    static let badgeHeight: CGFloat = 22
    static let badgeDot: CGFloat = 6
    /// The Mac's `Design.Opacity.statusBadgeWash`: the tone's ink as a quiet plate.
    static let badgeWash = 0.16
    static let badgeWashIncreasedContrast = 0.3
}

// MARK: - Mobile Settings Text

/// Words on a settings page: an English source key, localized here, or text that is already in
/// the reader's language.
///
/// A string literal is a key, so `title: "Theme motion"` reads like a label and is still found
/// by the localization lint. Anything else has to say which it is with `.verbatim` — a Mac's
/// name, a count, or a sentence already built through `MobileL10n` with its arguments in it — so
/// a name can never be looked up as a key by accident, and a key can never be shown untranslated.
struct MobileSettingsText: Equatable, ExpressibleByStringLiteral {
    let string: String

    init(stringLiteral key: String) {
        string = MobileL10n.string(key)
    }

    private init(resolved: String) {
        string = resolved
    }

    static func verbatim(_ text: String) -> MobileSettingsText {
        MobileSettingsText(resolved: text)
    }
}

// MARK: - Mobile Settings Help

/// What a settings "?" explains: the phone's `HelpTopic`.
///
/// The prose that is too long to stand beside a control. The button that shows it takes its name
/// from the caption or row it stands beside, so the words are written once.
struct MobileSettingsHelp: Equatable {
    let paragraphs: [String]

    init(_ paragraphs: MobileSettingsText...) {
        self.paragraphs = paragraphs.map(\.string)
    }

    /// Everything the popover says, as one string — the button's VoiceOver hint, so moving a
    /// paragraph behind a press takes it away from nobody.
    var spokenSummary: String {
        paragraphs.joined(separator: " ")
    }
}

/// The "?" beside a name, and the themed popover it opens.
///
/// The glyph is quiet — secondary ink, the size of the words beside it — but the target is a
/// whole 44 points. The target lends its slack to the line around it rather than standing that
/// tall, so a caption with a "?" is as tall as a caption without one.
struct MobileSettingsHelpButton: View {
    @Environment(\.remoteTheme) private var theme
    @State private var isPresented = false
    /// What the help is about: the caption or row title beside it.
    let subject: String
    let help: MobileSettingsHelp

    var body: some View {
        let target = MobileDesign.Size.minimumTapTarget
        let slack = MobileDesign.Size.opticalInset(
            target: target,
            mark: MobileDesign.Size.glyph(.subheadline)
        )
        Button {
            isPresented = true
        } label: {
            Image(systemName: MobileSettingsMetrics.helpSymbol)
                .font(theme.chromeSwiftUIFont(.subheadline))
                .foregroundStyle(theme.secondaryLabel)
                .frame(width: target, height: target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // An explanation stays readable beside a control that is off — that is when it is
        // needed most — so the row's `disabled` does not reach the "?".
        .environment(\.isEnabled, true)
        .padding(-slack)
        .accessibilityLabel(MobileL10n.string("About %@", subject))
        .accessibilityHint(help.spokenSummary)
        .mobileThemedPopover(
            isPresented: $isPresented,
            theme: theme,
            arrowEdge: .top,
            allowsOppositeEdge: true
        ) {
            MobileSettingsHelpContent(subject: subject, help: help)
        }
    }
}

/// The popover's words: the subject, then each paragraph.
struct MobileSettingsHelpContent: View {
    @Environment(\.remoteTheme) private var theme
    let subject: String
    let help: MobileSettingsHelp

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            Text(verbatim: subject)
                .font(theme.chromeSwiftUIFont(.headline))
                .foregroundStyle(theme.label)
            ForEach(Array(help.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(verbatim: paragraph)
                    .font(theme.chromeSwiftUIFont(.subheadline))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MobileDesign.Spacing.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Page and Section

/// A settings destination: the theme's ground, its sections one fixed distance apart, and a
/// navigation bar in the surface role.
///
/// Pages had stated these one at a time, and drifted: a plain ground on some and the moving
/// backdrop on others, a 20-point margin on one and 16 on the next.
struct MobileSettingsPage<Content: View>: View {
    @Environment(\.remoteTheme) private var theme
    private let title: String
    private let content: Content

    init(_ title: MobileSettingsText, @ViewBuilder content: () -> Content) {
        self.title = title.string
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileSettingsMetrics.sectionSpacing) {
                content
            }
            .padding(.horizontal, MobileDesign.Spacing.inset)
            .padding(.top, MobileDesign.Spacing.medium)
            .padding(.bottom, MobileDesign.Spacing.pane)
        }
        .mobileThemeBackdrop(theme)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.surface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }
}

/// A caption and the card under it. A card of one row is given no caption.
struct MobileSettingsSection<Content: View>: View {
    private let title: String?
    private let help: MobileSettingsHelp?
    private let content: Content

    init(
        _ title: MobileSettingsText? = nil,
        help: MobileSettingsHelp? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title?.string
        self.help = help
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MobileSettingsMetrics.captionSpacing) {
            if let title {
                MobileSettingsCaption(title: .verbatim(title), help: help)
                    .padding(.horizontal, MobileSettingsMetrics.rowInset)
            }
            ThemedRowGroup { content }
        }
    }
}

/// A section's name and its "?". It carries no inset of its own, so a `List` header — which
/// the list already insets — and a page's caption both stand where their card's words do.
struct MobileSettingsCaption: View {
    @Environment(\.remoteTheme) private var theme
    private let title: String
    private let help: MobileSettingsHelp?

    init(title: MobileSettingsText, help: MobileSettingsHelp? = nil) {
        self.title = title.string
        self.help = help
    }

    var body: some View {
        HStack(spacing: MobileDesign.Spacing.tight) {
            Text(verbatim: title)
                .font(theme.chromeSwiftUIFont(.headline))
                .foregroundStyle(theme.label)
                .textCase(nil)
                .accessibilityAddTraits(.isHeader)
            if let help {
                MobileSettingsHelpButton(subject: title, help: help)
            }
        }
    }
}

/// The hairline between two rows of a settings card: from where the words begin to the card's
/// trailing edge, the way a grouped table draws it.
struct MobileSettingsDivider: View {
    /// Whether the rows lead with a tile, which moves where their words begin.
    var afterTile = false

    var body: some View {
        ThemedRowDivider(
            leadingInset: afterTile ? MobileSettingsMetrics.textAfterTile : MobileSettingsMetrics.rowInset,
            trailingInset: 0
        )
    }
}

// MARK: - Rows

/// How a row's one line under its title is drawn.
enum MobileSettingsDetailStyle {
    /// What the row does, or what it is set to.
    case plain
    /// Something the reader has to act on: a refusal, a step left to do.
    case caution
    /// Characters compared by eye or copied — an identity code, a prompt.
    case code
}

/// The accent tile a directory row leads with.
struct MobileSettingsTile: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: MobileSettingsMetrics.tileSymbol, weight: .semibold))
            .foregroundStyle(theme.accent)
            .frame(width: MobileSettingsMetrics.tile, height: MobileSettingsMetrics.tile)
            .background(
                theme.accentMuted,
                in: RoundedRectangle(
                    cornerRadius: min(theme.controlRadius, MobileSettingsMetrics.tileRadiusLimit),
                    style: .continuous
                )
            )
            .accessibilityHidden(true)
    }
}

/// A row's words: the title with its "?", and one line under it.
struct MobileSettingsLabel: View {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let detail: String?
    var detailStyle: MobileSettingsDetailStyle = .plain
    /// How VoiceOver says the line, when the characters are not how it should be heard — an
    /// identity code is read as "Identity code", then the code.
    var spokenDetail: String?
    var help: MobileSettingsHelp?
    /// Whether VoiceOver reads the words here. A row whose control already says them — a
    /// switch named by its title — keeps them out, so they are not heard twice.
    var speaksWords = true

    var body: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
            HStack(spacing: MobileDesign.Spacing.tight) {
                Text(verbatim: title)
                    .font(theme.chromeSwiftUIFont(.body))
                    .foregroundStyle(theme.label)
                    .accessibilityHidden(!speaksWords)
                if let help {
                    MobileSettingsHelpButton(subject: title, help: help)
                }
            }
            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(detailFont)
                    .foregroundStyle(detailStyle == .caution ? theme.warning : theme.secondaryLabel)
                    // One line by design; a second only so a long translation or a large text
                    // size wraps rather than losing its end.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(spokenDetail ?? detail)
                    .accessibilityHidden(!speaksWords)
            }
        }
    }

    private var detailFont: Font {
        switch detailStyle {
        case .plain, .caution: theme.chromeSwiftUIFont(.footnote)
        case .code: .footnote.monospaced()
        }
    }
}

/// One row of a settings card: an optional tile, the words, and whatever the row ends with.
///
/// The row dims its own words while disabled; what it ends with dims itself, the way the themed
/// switch already did, so nothing fades twice.
struct MobileSettingsRow<Accessory: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    private let symbol: String?
    private let title: String
    private let detail: String?
    private let detailStyle: MobileSettingsDetailStyle
    private let spokenDetail: String?
    private let help: MobileSettingsHelp?
    private let speaksWords: Bool
    private let accessory: Accessory

    init(
        symbol: String? = nil,
        title: MobileSettingsText,
        detail: MobileSettingsText? = nil,
        detailStyle: MobileSettingsDetailStyle = .plain,
        spokenDetail: String? = nil,
        help: MobileSettingsHelp? = nil,
        speaksWords: Bool = true,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.symbol = symbol
        self.title = title.string
        self.detail = detail?.string
        self.detailStyle = detailStyle
        self.spokenDetail = spokenDetail
        self.help = help
        self.speaksWords = speaksWords
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: MobileDesign.Spacing.small) {
            HStack(spacing: MobileDesign.Spacing.medium) {
                if let symbol { MobileSettingsTile(symbol: symbol) }
                MobileSettingsLabel(
                    title: title,
                    detail: detail,
                    detailStyle: detailStyle,
                    spokenDetail: spokenDetail,
                    help: help,
                    speaksWords: speaksWords
                )
            }
            .opacity(isEnabled ? 1 : MobileSettingsMetrics.disabledOpacity)
            // The words are sized first. A stack shares what is left between its flexible
            // children, so without this the spacer took half the row and a line that fitted
            // wrapped at the middle of the card.
            .layoutPriority(1)
            Spacer(minLength: 0)
            accessory
        }
        .padding(.horizontal, MobileSettingsMetrics.rowInset)
        .padding(.vertical, MobileSettingsMetrics.rowVerticalInset)
        .frame(maxWidth: .infinity, minHeight: MobileSettingsMetrics.rowMinimumHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension MobileSettingsRow where Accessory == EmptyView {
    init(
        symbol: String? = nil,
        title: MobileSettingsText,
        detail: MobileSettingsText? = nil,
        detailStyle: MobileSettingsDetailStyle = .plain,
        help: MobileSettingsHelp? = nil
    ) {
        self.init(
            symbol: symbol,
            title: title,
            detail: detail,
            detailStyle: detailStyle,
            help: help
        ) { EmptyView() }
    }
}

/// A row that opens another settings page in the same navigation stack.
struct MobileSettingsNavigationRow<Destination: View>: View {
    private let symbol: String?
    private let title: MobileSettingsText
    private let detail: MobileSettingsText?
    private let destination: () -> Destination

    init(
        symbol: String? = nil,
        title: MobileSettingsText,
        detail: MobileSettingsText? = nil,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.destination = destination
    }

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            MobileSettingsRow(symbol: symbol, title: title, detail: detail) {
                MobileSettingsChevron()
            }
        }
        .buttonStyle(MobileSettingsRowButtonStyle())
    }
}

/// A switch. The switch is the control — the words beside it are not — so a "?" beside the
/// title is a target of its own rather than a press that also flips the setting.
struct MobileSettingsToggleRow: View {
    @Environment(\.remoteTheme) private var theme
    private let symbol: String?
    private let title: MobileSettingsText
    private let detail: MobileSettingsText?
    private let detailStyle: MobileSettingsDetailStyle
    private let help: MobileSettingsHelp?
    @Binding private var isOn: Bool

    init(
        symbol: String? = nil,
        title: MobileSettingsText,
        detail: MobileSettingsText? = nil,
        detailStyle: MobileSettingsDetailStyle = .plain,
        help: MobileSettingsHelp? = nil,
        isOn: Binding<Bool>
    ) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.detailStyle = detailStyle
        self.help = help
        _isOn = isOn
    }

    var body: some View {
        MobileSettingsRow(
            symbol: symbol,
            title: title,
            detail: detail,
            detailStyle: detailStyle,
            help: help,
            speaksWords: false
        ) {
            Toggle(isOn: $isOn) { EmptyView() }
                .toggleStyle(MobileThemedToggleStyle(theme: theme, showsLabel: false))
                .fixedSize()
                .accessibilityLabel(title.string)
                .accessibilityHint(detail?.string ?? "")
        }
    }
}

/// A measurement or a fact: its name, and its value at the trailing edge.
struct MobileSettingsValueRow: View {
    private let title: MobileSettingsText
    private let value: MobileSettingsText
    private let help: MobileSettingsHelp?

    init(title: MobileSettingsText, value: MobileSettingsText, help: MobileSettingsHelp? = nil) {
        self.title = title
        self.value = value
        self.help = help
    }

    var body: some View {
        MobileSettingsRow(title: title, help: help) {
            MobileSettingsValue(value)
        }
        .accessibilityElement(children: help == nil ? .combine : .contain)
    }
}

/// A number chosen a step at a time, with what it comes to as the row's line.
struct MobileSettingsStepperRow: View {
    private let title: MobileSettingsText
    private let detail: MobileSettingsText
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let step: Int

    init(
        title: MobileSettingsText,
        detail: MobileSettingsText,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int = 1
    ) {
        self.title = title
        self.detail = detail
        _value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        MobileSettingsRow(title: title, detail: detail, speaksWords: false) {
            Stepper(value: $value, in: range, step: step) { EmptyView() }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(title.string)
                .accessibilityValue(detail.string)
        }
    }
}

/// An amount on a continuous scale: the title and the amount on one line, the slider under the
/// words.
struct MobileSettingsSliderRow: View {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    private let symbol: String?
    private let title: String
    private let valueText: String
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double

    init(
        symbol: String? = nil,
        title: MobileSettingsText,
        valueText: MobileSettingsText,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double
    ) {
        self.symbol = symbol
        self.title = title.string
        self.valueText = valueText.string
        _value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        HStack(alignment: .top, spacing: MobileDesign.Spacing.medium) {
            if let symbol { MobileSettingsTile(symbol: symbol) }
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                HStack(alignment: .firstTextBaseline, spacing: MobileDesign.Spacing.small) {
                    Text(verbatim: title)
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(theme.label)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(verbatim: valueText)
                        .font(theme.chromeSwiftUIFont(.body).monospacedDigit())
                        .foregroundStyle(theme.secondaryLabel)
                }
                .accessibilityHidden(true)
                Slider(value: $value, in: range, step: step)
                    .tint(theme.accent)
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
            }
        }
        .opacity(isEnabled ? 1 : MobileSettingsMetrics.disabledOpacity)
        .padding(.horizontal, MobileSettingsMetrics.rowInset)
        .padding(.vertical, MobileSettingsMetrics.rowVerticalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row that does something when pressed: its title in the accent, or in the negative ink when
/// what it does cannot be taken back.
struct MobileSettingsActionRow: View {
    enum Role {
        case standard
        case destructive
    }

    @Environment(\.remoteTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    private let symbol: String?
    private let showsTile: Bool
    private let title: String
    private let detail: String?
    private let role: Role
    private let isWorking: Bool
    private let action: () -> Void

    /// - Parameter showsTile: Draws the symbol on the accent tile, for a row in a card whose
    ///   other rows lead with one. Otherwise the bare symbol stands in the tile's column.
    /// - Parameter isWorking: The row's one loader (`docs/architecture/status-integrity.md`). It
    ///   is true only while the operation this row started is in flight — the caller's own task,
    ///   which owns its cancellation and its bound — and the caller clears it on every outcome:
    ///   success returns the row to its title, and a refusal or failure is the caller's alert,
    ///   never a spinner left standing. The row cannot be pressed again while it is true.
    init(
        symbol: String? = nil,
        showsTile: Bool = false,
        title: MobileSettingsText,
        detail: MobileSettingsText? = nil,
        role: Role = .standard,
        isWorking: Bool = false,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.showsTile = showsTile
        self.title = title.string
        self.detail = detail?.string
        self.role = role
        self.isWorking = isWorking
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MobileDesign.Spacing.medium) {
                if let symbol, showsTile {
                    MobileSettingsTile(symbol: symbol)
                } else if let symbol {
                    // In the tile's column, so its words start where a tiled row's do.
                    Image(systemName: symbol)
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(ink)
                        .frame(width: MobileSettingsMetrics.tile)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                    Text(verbatim: title)
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(ink)
                    if let detail {
                        Text(verbatim: detail)
                            .font(theme.chromeSwiftUIFont(.footnote))
                            .foregroundStyle(theme.secondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.secondaryLabel)
                }
            }
            .opacity(isEnabled ? 1 : MobileSettingsMetrics.disabledOpacity)
            .padding(.horizontal, MobileSettingsMetrics.rowInset)
            .padding(.vertical, MobileSettingsMetrics.rowVerticalInset)
            .frame(maxWidth: .infinity, minHeight: MobileSettingsMetrics.rowMinimumHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileSettingsRowButtonStyle())
        .disabled(isWorking)
    }

    private var ink: Color {
        role == .destructive ? theme.negative : theme.accent
    }
}

/// A compact action at a row's trailing edge — Reset…, Copy, Turn On — in the themed secondary
/// style. Its title says what it does, destructive or not; colour does not.
struct MobileSettingsButton: View {
    @Environment(\.remoteTheme) private var theme
    private let title: String
    private let action: () -> Void

    init(_ title: MobileSettingsText, action: @escaping () -> Void) {
        self.title = title.string
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .lineLimit(1)
        }
        .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme, width: .intrinsic))
        .fixedSize()
    }
}

// MARK: - Accessories

/// A navigation row's trailing mark.
struct MobileSettingsChevron: View {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: "chevron.right")
            .font(theme.chromeSwiftUIFont(.footnote, weight: .semibold))
            .foregroundStyle(theme.tertiaryLabel)
            .opacity(isEnabled ? 1 : MobileSettingsMetrics.disabledOpacity)
            .accessibilityHidden(true)
    }
}

/// A menu row's trailing mark: the choice opens over the row rather than leading anywhere.
struct MobileSettingsMenuIndicator: View {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(theme.chromeSwiftUIFont(.footnote, weight: .semibold))
            .foregroundStyle(theme.tertiaryLabel)
            .opacity(isEnabled ? 1 : MobileSettingsMetrics.disabledOpacity)
            .accessibilityHidden(true)
    }
}

/// A value at a row's trailing edge.
struct MobileSettingsValue: View {
    @Environment(\.remoteTheme) private var theme
    private let text: String

    init(_ text: MobileSettingsText) {
        self.text = text.string
    }

    var body: some View {
        Text(verbatim: text)
            .font(theme.chromeSwiftUIFont(.body).monospacedDigit())
            .foregroundStyle(theme.secondaryLabel)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
    }
}

/// A state in one or two words — **On**, **Online**, **Can’t reach your Mac** — on a quiet plate
/// of its tone, with a dot that carries the tone for anyone who does not read colour.
///
/// The Mac's `ThemedStatusBadge`, stated for the phone: one component for what had been a green
/// "●" beside a headline on one page, a filled checkmark on the next and a bare word on a third.
struct MobileStatusBadge: View {
    /// What the state means. Colour follows meaning, never the other way round.
    enum Tone: Equatable {
        /// Working as asked: on, online, ready.
        case positive
        /// Needs the person: a step left to do, a Mac that cannot be reached.
        case caution
        /// Neither good nor bad: off, not set up, idle.
        case neutral
        /// Broken or refused.
        case negative
    }

    @Environment(\.remoteTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String
    let tone: Tone

    var body: some View {
        if !text.isEmpty {
            HStack(spacing: MobileDesign.Spacing.tight) {
                Circle()
                    .fill(ink)
                    .frame(width: MobileSettingsMetrics.badgeDot, height: MobileSettingsMetrics.badgeDot)
                Text(verbatim: text)
                    .font(theme.chromeSwiftUIFont(.footnote, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, MobileDesign.Spacing.small)
            .frame(minHeight: MobileSettingsMetrics.badgeHeight)
            .background(
                ink.opacity(
                    contrast == .increased
                        ? MobileSettingsMetrics.badgeWashIncreasedContrast
                        : MobileSettingsMetrics.badgeWash
                ),
                // A pill, unless the theme squares its controls the way it squares its cards.
                in: RoundedRectangle(
                    cornerRadius: min(MobileSettingsMetrics.badgeHeight / 2, theme.controlRadius),
                    style: .continuous
                )
            )
            .fixedSize()
            // The word is the value; the tone is said by the word itself, never by colour alone.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
        }
    }

    private var ink: Color {
        switch tone {
        case .positive: theme.positive
        case .caution: theme.warning
        case .neutral: theme.secondaryLabel
        case .negative: theme.negative
        }
    }
}

/// A line the reader has to see under a card or a flow: a refusal, a result, a step that did not
/// work. It is not an explanation — that is a "?" — and it says what happened, in its tone.
struct MobileSettingsNotice: View {
    @Environment(\.remoteTheme) private var theme
    private let text: String
    private let tone: MobileStatusBadge.Tone

    init(_ text: MobileSettingsText, tone: MobileStatusBadge.Tone = .caution) {
        self.text = text.string
        self.tone = tone
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: MobileDesign.Spacing.small) {
            Image(systemName: symbol)
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(tone == .neutral ? theme.secondaryLabel : theme.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(theme.chromeSwiftUIFont(.footnote))
        .padding(.horizontal, MobileSettingsMetrics.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch tone {
        case .positive: "checkmark.circle.fill"
        case .caution, .negative: "exclamationmark.triangle.fill"
        case .neutral: "info.circle"
        }
    }

    private var ink: Color {
        switch tone {
        case .positive: theme.positive
        case .caution: theme.warning
        case .neutral: theme.secondaryLabel
        case .negative: theme.negative
        }
    }
}

/// The pressed wash of a row that is a button or a link, painted inside its card's clip.
struct MobileSettingsRowButtonStyle: ButtonStyle {
    @Environment(\.remoteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.controlResting : .clear)
            .animation(
                reduceMotion ? nil : .easeOut(duration: MobileDesign.Motion.controlResponse),
                value: configuration.isPressed
            )
    }
}
