import Foundation

// MARK: - Company Suggestion

/// A company the names of some logins suggest: a family of two or more logins in no company yet.
struct CompanySuggestion: Equatable, Sendable {
    /// What the company would be called, spelled the way the logins' names most often spell it.
    let name: String

    /// The family word the logins share, folded: `sonda` for `Sonda01` and `SondaCodex`.
    let familyWord: String

    /// The family's logins, in the order every account list reads.
    let accounts: [AgentAccount]

    /// A company the user already has whose name is the same family, which these logins would
    /// join rather than a second company of the same name. Nil when there is none.
    let existingCompanyID: CompanyID?

    var members: [AccountID] { accounts.map(\.id) }
}

// MARK: - Company Suggestions

/// Proposes companies from the families login names already fall into, so the person setting
/// companies up confirms a list rather than building one.
///
/// A login's family is the leading word of the name it prints, read the way a person would:
/// split at separators, digits and camel case (`SondaCodex` is `Sonda` and `Codex`), case and
/// diacritics set aside, trailing numbers gone (`rinda03` is `rinda`), and words that name a
/// runtime or its maker dropped (`Codex`, `Claude Code`, `OpenAI`), also when one is fused onto
/// the end or start of a word (`sondacodex`). An address names a person before its `@` and an
/// organization after it, so an address's family is its domain (`david@sonda.se` is `sonda`),
/// and an address at a public mailbox provider (`everlof@gmail.com`, or its slug
/// `everlof-gmail-com`) names nobody's company at all. Only when the printed name yields no word
/// is the handle read the same way (minus its provider prefix), because two sources per login
/// would let one person's logins meet through a handle their names never shared.
///
/// Logins already in a company are left out; only families of two or more are suggested;
/// suggestions come in name order, deterministically. Pure, O(logins), run when Settings builds
/// its page.
enum CompanySuggestions {

    // MARK: - Suggestions

    /// `printedName` is the name each login prints where the suggestions are shown, asked once
    /// per login; `companies` are the user's companies, whose logins are never suggested again.
    static func suggestions(
        for accounts: [AgentAccount],
        companies: [Company],
        printedName: (AgentAccount) -> String = { $0.displayName }
    ) -> [CompanySuggestion] {
        let claimed = Set(companies.flatMap(\.members))
        let named = accounts
            .filter { !claimed.contains($0.id) }
            .map { (account: $0, name: printedName($0)) }
        let inOrder = AccountGrouping.ordered(named, account: { $0.account }, printedName: { $0.name })

        var families: [String: (accounts: [AgentAccount], spellings: [String])] = [:]
        for login in inOrder {
            guard let found = family(of: login.account, printedName: login.name) else { continue }
            families[found.word, default: ([], [])].accounts.append(login.account)
            if let spelling = found.spelling {
                families[found.word, default: ([], [])].spellings.append(spelling)
            }
        }

        let existing = companies
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { company in familyWord(in: company.name).word.map { ($0, company.id) } }

        return families
            .filter { $0.value.accounts.count >= Defaults.minimumFamilySize }
            .map { word, family in
                CompanySuggestion(
                    name: familyName(word: word, spellings: family.spellings),
                    familyWord: word,
                    accounts: family.accounts,
                    existingCompanyID: existing.first { $0.0 == word }?.1
                )
            }
            .sorted { lhs, rhs in
                let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.familyWord < rhs.familyWord
            }
    }

    // MARK: - One Login

    /// A login's family: the folded word, and how its printed name spells it (nil when the word
    /// came from the handle, which is no evidence of how a person writes it).
    struct Family: Equatable, Sendable {
        let word: String
        let spelling: String?
    }

    /// The family a login belongs to by its names, or nil when it names none. Internal for its
    /// tests.
    static func family(of account: AgentAccount, printedName: String) -> Family? {
        let name = printedName.isEmpty ? account.displayName : printedName
        let reading = familyWord(in: name)
        if let word = reading.word { return Family(word: word, spelling: reading.spelling) }
        guard !reading.isPersonal, !account.handle.isStandard else { return nil }
        return familyWord(in: account.handle.name).word.map { Family(word: $0, spelling: nil) }
    }

    // MARK: - Reading A Name

    /// What one name says about a family: a word, explicitly nobody's (an address at a public
    /// mailbox), or nothing at all.
    private struct Reading {
        var word: String?
        var spelling: String?
        var isPersonal = false

        static let nothing = Reading()
        static let personal = Reading(isPersonal: true)
    }

    private static func familyWord(in text: String) -> Reading {
        if let at = text.lastIndex(of: "@") {
            return organizationWord(inDomain: text[text.index(after: at)...])
        }
        let runs = letterRuns(in: text)
        if isPublicAddressSlug(runs) { return .personal }
        return firstWord(in: runs)
    }

    /// An address's organization: the label before its public suffix (`sonda` in `sonda.se`,
    /// `acme` in `mail.acme.co.uk`), nobody's at a public mailbox provider.
    private static func organizationWord(inDomain domain: Substring) -> Reading {
        var labels = domain.split(separator: ".").map(String.init)
        if labels.count > 1 { labels.removeLast() }
        if labels.count > 1, let last = labels.last, Words.secondLevelSuffixes.contains(folded(last)) {
            labels.removeLast()
        }
        guard let organization = labels.last, !Words.publicMailboxes.contains(folded(organization)) else {
            return .personal
        }
        let reading = firstWord(in: letterRuns(in: organization))
        return reading.word == nil ? .personal : reading
    }

    /// Whether a name is an address at a public mailbox written as a slug, as a handle made from
    /// one is: `everlof-gmail-com`.
    private static func isPublicAddressSlug(_ runs: [Substring]) -> Bool {
        guard runs.count >= Defaults.minimumAddressSlugWords else { return false }
        return Words.topLevelDomains.contains(folded(runs[runs.count - 1]))
            && Words.publicMailboxes.contains(folded(runs[runs.count - 2]))
    }

    /// The first word long enough to name a family, runtime words dropped.
    private static func firstWord(in runs: [Substring]) -> Reading {
        for run in runs where !Words.runtime.contains(folded(run)) {
            for part in camelCaseParts(of: run) {
                let key = folded(part)
                guard !Words.runtime.contains(key) else { continue }
                let (word, spelling) = strippingRuntimeAffix(key, spelling: String(part))
                guard word.count >= Defaults.minimumWordLength else { continue }
                return Reading(word: word, spelling: spelling)
            }
        }
        return .nothing
    }

    /// `sondacodex` is `sonda`: a runtime or vendor word fused onto either end of a longer word.
    private static func strippingRuntimeAffix(_ key: String, spelling: String) -> (String, String) {
        for affix in Words.affixes {
            let remainder = key.count - affix.count
            guard remainder >= Defaults.minimumAffixRemainder else { continue }
            if key.hasSuffix(affix) {
                return (String(key.dropLast(affix.count)), String(spelling.dropLast(affix.count)))
            }
            if key.hasPrefix(affix) {
                return (String(key.dropFirst(affix.count)), String(spelling.dropFirst(affix.count)))
            }
        }
        return (key, spelling)
    }

    /// Maximal runs of letters: every digit, space and punctuation mark separates words, which
    /// is also what drops a number from the end of one.
    private static func letterRuns(in text: String) -> [Substring] {
        text.split { !$0.isLetter }
    }

    /// `SondaCodex` is `Sonda`, `Codex`; `AIWork` is `AI`, `Work`.
    private static func camelCaseParts(of run: Substring) -> [Substring] {
        let characters = Array(run.indices)
        var parts: [Substring] = []
        var start = run.startIndex
        for (offset, index) in characters.enumerated() where offset > 0 {
            let previous = run[characters[offset - 1]]
            let current = run[index]
            let next = offset + 1 < characters.count ? run[characters[offset + 1]] : nil
            let lowerToUpper = previous.isLowercase && current.isUppercase
            let acronymEnd = previous.isUppercase && current.isUppercase && (next?.isLowercase ?? false)
            guard lowerToUpper || acronymEnd else { continue }
            parts.append(run[start..<index])
            start = index
        }
        parts.append(run[start...])
        return parts
    }

    private static func folded<S: StringProtocol>(_ text: S) -> String {
        String(text).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    /// The spelling the names use most, ties to the one that sorts first (capitals do); a name
    /// written only in lowercase gets a capital, as a company heading does. A family read only
    /// from handles is its word, capitalized.
    private static func familyName(word: String, spellings: [String]) -> String {
        var counts: [String: Int] = [:]
        for spelling in spellings { counts[spelling, default: 0] += 1 }
        let chosen = counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
        }?.key ?? word
        guard chosen == chosen.lowercased() else { return chosen }
        return chosen.prefix(1).uppercased() + chosen.dropFirst()
    }

    // MARK: - Vocabulary

    private enum Defaults {
        /// A family worth a company has at least two logins; one login is just a login.
        static let minimumFamilySize = 2
        /// Shorter than this, a word is an initial, not a family.
        static let minimumWordLength = 2
        /// What must remain of a word after a fused runtime word comes off it: `xcodex` is not
        /// the `x` family.
        static let minimumAffixRemainder = 3
        /// Local part, mailbox provider and top-level domain.
        static let minimumAddressSlugWords = 3
    }

    private enum Words {
        /// Words that name a runtime or its maker, never a payer: each runtime's identifier and
        /// the words of its name, the makers, and the name discovery gives a standard login.
        static let runtime: Set<String> = {
            var words = Set(AgentKind.allCases.map(\.rawValue))
            for kind in AgentKind.allCases {
                words.formUnion(kind.displayName.lowercased().split(separator: " ").map(String.init))
            }
            words.formUnion(makers)
            words.insert(AgentAccountDefaults.defaultDisplayName.lowercased())
            words.insert(AccountHandle.standardName)
            return words
        }()

        static let makers: Set<String> = ["anthropic", "openai", "chatgpt", "xai"]

        /// The runtime and maker words that come off a longer word, longest first so `opencode`
        /// is tried before anything it contains.
        static let affixes: [String] = (Set(AgentKind.allCases.map(\.rawValue)).union(makers))
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }

        /// Mailbox providers whose addresses belong to people rather than organizations.
        static let publicMailboxes: Set<String> = [
            "aol", "fastmail", "gmail", "gmx", "googlemail", "hey", "hotmail", "icloud", "live",
            "mac", "mail", "me", "msn", "outlook", "pm", "proton", "protonmail", "tuta",
            "tutanota", "yahoo", "yandex", "zoho"
        ]

        /// Top-level domains common enough to mark a slug as an address.
        static let topLevelDomains: Set<String> = [
            "ai", "app", "co", "com", "de", "dev", "dk", "eu", "fi", "io", "me", "net", "no",
            "nu", "org", "se", "uk", "us"
        ]

        /// Second-level suffixes that stand between an organization and its country code.
        static let secondLevelSuffixes: Set<String> = ["ac", "co", "com", "edu", "gov", "net", "org"]
    }
}
