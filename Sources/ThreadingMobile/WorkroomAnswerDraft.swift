import Foundation
import ThreadingRemoteKit

/// What the person has chosen and written so far, field by field, before it is sent.
///
/// Values are the wire values the Mac validates against the form: option ids, the
/// `RemoteWorkroomYesNo` and `RemoteWorkroomConfirmation` raw values, a decimal number as typed,
/// or text. The phone checks the same rules first so a person learns what is missing before a
/// round trip, and the Mac checks them again whatever the phone said.
struct WorkroomAnswerDraft: Equatable {
    var values: [String: [String]] = [:]
    var comment = ""

    init() {}

    /// The form as the latest answer left it, so changing an answer starts from it.
    init(question: RemoteWorkroomQuestionDTO) {
        values = Dictionary(
            question.latestAnswer.map { ($0.field, $0.values) },
            uniquingKeysWith: { first, _ in first }
        )
        comment = question.latestComment
    }

    func single(_ field: String) -> String? { values[field]?.first }

    func contains(_ value: String, in field: String) -> Bool {
        values[field]?.contains(value) == true
    }

    mutating func choose(_ value: String, in field: String) {
        values[field] = [value]
    }

    mutating func toggle(_ value: String, in field: String) {
        var chosen = values[field] ?? []
        if let index = chosen.firstIndex(of: value) { chosen.remove(at: index) } else { chosen.append(value) }
        values[field] = chosen
    }

    mutating func setText(_ text: String, in field: String) {
        values[field] = [text]
    }

    // MARK: Checking

    /// What stops the answer, and the field it is about, so the form can say which one and take
    /// the person there instead of naming a rule they have to match against every field.
    enum Problem: Equatable {
        /// A required field is empty. `isChoice` says whether it is chosen or written.
        case missing(field: String, label: String, isChoice: Bool)
        /// A number field is not a number, or outside its range.
        case number(field: String, label: String)
        /// A text is too long; nil is the comment.
        case tooLong(field: String?)
        /// An answer with no fields needs its comment.
        case emptyAnswer

        /// The field to show, or nil for the comment.
        var field: String? {
            switch self {
            case .missing(let field, _, _), .number(let field, _): return field
            case .tooLong(let field): return field
            case .emptyAnswer: return nil
            }
        }
    }

    /// The first thing that would make the Mac refuse this answer, or nil.
    func problem(for fields: [RemoteWorkroomFieldDTO]) -> Problem? {
        if fields.isEmpty, comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .emptyAnswer
        }
        for field in fields {
            let entered = entries(field)
            if entered.isEmpty {
                if field.required {
                    return .missing(field: field.id, label: field.label, isChoice: !field.kind.isWritten)
                }
                continue
            }
            switch field.kind {
            case .number:
                guard let value = Self.number(entered[0]),
                      field.minimum.map({ value >= $0 }) ?? true,
                      field.maximum.map({ value <= $0 }) ?? true else {
                    return .number(field: field.id, label: field.label)
                }
            case .shortText:
                guard entered[0].utf8.count <= RemoteWorkroomLimits.shortTextBytes else {
                    return .tooLong(field: field.id)
                }
            case .longText:
                guard entered[0].utf8.count <= RemoteWorkroomLimits.longTextBytes else {
                    return .tooLong(field: field.id)
                }
            case .singleChoice, .multiChoice, .yesNo, .confirm, .unknown:
                break
            }
        }
        guard comment.utf8.count <= RemoteWorkroomLimits.commentBytes else { return .tooLong(field: nil) }
        return nil
    }

    /// The request this draft sends: every field with something in it, trimmed the way the
    /// portal trims, and the comment as written.
    func request(for fields: [RemoteWorkroomFieldDTO]) -> RemoteWorkroomAnswerRequestDTO {
        RemoteWorkroomAnswerRequestDTO(
            answers: fields.compactMap { field in
                let entered = entries(field)
                return entered.isEmpty ? nil : RemoteWorkroomFieldAnswerDTO(field: field.id, values: entered)
            },
            comment: comment
        )
    }

    /// A field's non-empty values. Long text keeps its own whitespace; every other kind is
    /// trimmed, because a stray space after a number or a choice is not part of the answer. A
    /// choice the question no longer offers — the agent edited it while this draft was kept — is
    /// not sent.
    private func entries(_ field: RemoteWorkroomFieldDTO) -> [String] {
        let offered = Set(field.options.map(\.id))
        let isChoice = field.kind == .singleChoice || field.kind == .multiChoice
        return (values[field.id] ?? [])
            .map { field.kind == .longText ? $0 : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter { !isChoice || offered.contains($0) }
    }

    /// A finite decimal with `.` or `,` as its separator: a Swedish expert types `0,5`. The same
    /// rule the Mac applies, so a value the phone accepts is one the Mac accepts.
    static func number(_ text: String) -> Double? {
        let normalized = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard normalized.utf8.count <= 32, let value = Double(normalized), value.isFinite else { return nil }
        return value
    }
}

extension RemoteWorkroomFieldKind {
    /// Typed rather than chosen: the fields a keyboard edits.
    var isWritten: Bool {
        switch self {
        case .number, .shortText, .longText: return true
        case .singleChoice, .multiChoice, .yesNo, .confirm, .unknown: return false
        }
    }
}

// MARK: - Drafts

/// Half-written answers and messages, kept per question, so leaving a question — Back, a
/// notification for another one, Next question, iOS ending the app in the background — loses
/// nothing that was typed or chosen. A draft goes once what it held is sent.
///
/// Property-list values in the app's defaults, keyed by pairing and question. Bounded to the
/// `capacity` most recently saved questions; each holds at most one form (twelve fields, each
/// capped by the form's own limits) and one message.
@MainActor
struct WorkroomDraftStore {
    struct Saved: Equatable {
        /// The form as the person left it, or nil when they had not touched it.
        var answer: WorkroomAnswerDraft?
        var message: String

        var isEmpty: Bool { answer == nil && message.isEmpty }
    }

    static let capacity = 20
    private static let key = "workroomDrafts"
    private enum Field {
        static let values = "values"
        static let comment = "comment"
        static let message = "message"
        static let savedAt = "savedAt"
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(pairing: String, question: String) -> Saved? {
        guard let entry = entries[Self.entryKey(pairing, question)] as? [String: Any] else { return nil }
        let answer = (entry[Field.values] as? [String: [String]]).map { values -> WorkroomAnswerDraft in
            var draft = WorkroomAnswerDraft()
            draft.values = values
            draft.comment = entry[Field.comment] as? String ?? ""
            return draft
        }
        let saved = Saved(answer: answer, message: entry[Field.message] as? String ?? "")
        return saved.isEmpty ? nil : saved
    }

    /// Keeps `saved` for the question, or forgets the question when nothing is left in it.
    func save(_ saved: Saved, pairing: String, question: String, now: Date = Date()) {
        var all = entries
        let key = Self.entryKey(pairing, question)
        if saved.isEmpty {
            guard all.removeValue(forKey: key) != nil else { return }
        } else {
            var entry: [String: Any] = [
                Field.message: saved.message,
                Field.savedAt: now.timeIntervalSince1970,
            ]
            if let answer = saved.answer {
                entry[Field.values] = answer.values
                entry[Field.comment] = answer.comment
            }
            all[key] = entry
            if all.count > Self.capacity {
                let oldest = all.sorted { savedAt($0.value) < savedAt($1.value) }
                for (staleKey, _) in oldest.prefix(all.count - Self.capacity) { all[staleKey] = nil }
            }
        }
        defaults.set(all, forKey: Self.key)
    }

    /// Every draft a pairing held, when its record goes.
    func forget(pairing: String) {
        let prefix = Self.entryKey(pairing, "")
        let kept = entries.filter { !$0.key.hasPrefix(prefix) }
        defaults.set(kept, forKey: Self.key)
    }

    private var entries: [String: Any] {
        defaults.dictionary(forKey: Self.key) ?? [:]
    }

    private func savedAt(_ entry: Any) -> Double {
        (entry as? [String: Any])?[Field.savedAt] as? Double ?? 0
    }

    private static func entryKey(_ pairing: String, _ question: String) -> String {
        pairing + "/" + question
    }
}

/// The Mac's reasons for refusing a workroom write, as `RemoteErrorDTO.detail` names them.
/// Named once here so the phone never spells a wire token inline.
enum WorkroomRefusal: String {
    case answerRequired = "answer_required"
    case answerChoice = "answer_choice"
    case answerYesNo = "answer_yes_no"
    case answerConfirm = "answer_confirm"
    case answerNumber = "answer_number"
    case answerText = "answer_text"
    case answerRevisions = "answer_revisions"
    case comment
    case note
    case notes

    /// What the person reads for an error a workroom route answered with.
    static func message(for error: Error) -> String {
        guard let error = error as? RemoteClientError, case let .server(status, _, detail) = error else {
            return error.localizedDescription
        }
        switch status {
        case 400:
            switch detail.flatMap(WorkroomRefusal.init(rawValue:)) {
            case .answerRequired: return MobileL10n.string("Fill in every field that is not marked optional.")
            case .answerChoice, .answerYesNo, .answerConfirm: return MobileL10n.string("Choose one of the options.")
            case .answerNumber: return MobileL10n.string("Enter a number within the stated range.")
            case .answerText, .comment, .note: return MobileL10n.string("That text is too long.")
            case .answerRevisions: return MobileL10n.string("This answer can’t be changed again.")
            case .notes: return MobileL10n.string("This conversation is full.")
            case nil: return MobileL10n.string("Check your answer and try again.")
            }
        case 403: return MobileL10n.string("You can’t do that on this question.")
        case 404: return MobileL10n.string("This question isn’t available any more.")
        case 409: return MobileL10n.string("This question is closed.")
        default: return error.localizedDescription
        }
    }
}
