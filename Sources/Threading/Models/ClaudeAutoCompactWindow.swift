import Foundation

// MARK: - Claude Auto-Compact Window

/// How full a Claude conversation's context may grow before Claude summarises it, as one chat
/// chose it for itself.
///
/// Claude settles the window once, at startup, and the first source that states one wins:
/// `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, then `--autocompact`, then `autoCompactWindow` across the
/// settings layers — managed, `--settings`, `.claude/settings.local.json`,
/// `.claude/settings.json`, the account's own file, and inside each file a
/// `modelSettings.<model>.autoCompactWindow` entry ahead of the top-level key — and last the
/// window Claude tunes for the model. This value is the `--autocompact` step. A session holding
/// nil states no flag and leaves the files deciding: the third state `permissionMode` and
/// `remoteControl` keep, for the same reason — a value written to mean "no opinion" would
/// override a project file the user set deliberately.
///
/// **Measured against CLI 2.1.312 on Opus 5.5, in a project whose `.claude/settings.json` says
/// 500000**, through the stream transport's `get_context_usage` control request with no model
/// turn: no flag ran a 500k window that compacts at 467k (`autocompactSource: settings`);
/// `--autocompact auto` ran the model's 1M, compacting at 967k (`model-default`); and
/// `--autocompact 300k` ran 300k, compacting at 267k.
///
/// **The flag belongs to the process.** Claude reads it at startup and watches nothing that could
/// carry a new one, so a choice made while a chat runs applies the next time it starts.
enum ClaudeAutoCompactWindow: Hashable, Sendable {
  /// `--autocompact auto`: the window Claude tunes for the model, whatever a settings file says.
  case auto
  /// `--autocompact <tokens>`: a fixed window inside `tokenRange`.
  case tokens(Int)

  // MARK: - Properties

  /// What the CLI accepts. A value outside it is refused at parse time and the chat never starts,
  /// so nothing outside it is ever constructed.
  static let tokenRange = 100_000...1_000_000

  /// The sizes offered without typing one: Claude's floor-adjacent 200k up to its 1M ceiling, in
  /// the steps people actually reach for.
  static let presets: [ClaudeAutoCompactWindow] = [
    200_000, 300_000, 400_000, 500_000, 750_000, 1_000_000
  ].map(ClaudeAutoCompactWindow.tokens)

  /// How far below the window compaction fires: the summary's own output budget, which the CLI
  /// caps at 20k, plus a 13k buffer. Measured as above — 500k → 467k, 300k → 267k, 1M → 967k.
  static let compactionReserve = 33_000

  /// The flag's operand, and the record's stored spelling: `auto` or a bare token count.
  var flagValue: String {
    switch self {
    case .auto: return ClaudeAutoCompactWindowDefaults.autoValue
    case .tokens(let count): return String(count)
    }
  }

  /// The window in tokens, or nil for `auto`, whose size depends on the model.
  var tokenCount: Int? {
    guard case .tokens(let count) = self else { return nil }
    return count
  }

  /// Where compaction fires for a fixed window. Nil for `auto`, whose window is the model's.
  var compactionThreshold: Int? {
    tokenCount.map { $0 - Self.compactionReserve }
  }

  // MARK: - Initialization

  /// A fixed window, or nil outside the range the CLI accepts.
  init?(tokens: Int) {
    guard Self.tokenRange.contains(tokens) else { return nil }
    self = .tokens(tokens)
  }

  /// Reads a stored value or what a person typed: `auto`, `500000`, `500k`, `0.5M`, `500 000`,
  /// or `500` as shorthand for 500k, which is the CLI's own shorthand too.
  ///
  /// Nil for anything else, including a size outside `tokenRange` — a value the flag would
  /// refuse is never stored, because the chat would then fail to start on every resume.
  init?(flagValue: String) {
    let text = flagValue
      .lowercased()
      .filter { !$0.isWhitespace && $0 != "_" }
    guard !text.isEmpty else { return nil }

    if text == ClaudeAutoCompactWindowDefaults.autoValue {
      self = .auto
      return
    }

    let multiplier: Double
    var number = Substring(text)
    switch number.last {
    case "k":
      multiplier = 1_000
      number = number.dropLast()
    case "m":
      multiplier = 1_000_000
      number = number.dropLast()
    default:
      multiplier = 1
    }

    let tokens: Int
    if multiplier == 1 {
      // Grouping only: a bare count is whole, so a comma or point in it separates thousands.
      let digits = number.filter { $0 != "," && $0 != "." }
      guard !digits.isEmpty, digits.allSatisfy(\.isASCIIDigit), let count = Int(digits) else {
        return nil
      }
      let shorthandRange = (Self.tokenRange.lowerBound / 1_000)...(Self.tokenRange.upperBound / 1_000)
      tokens = shorthandRange.contains(count) ? count * 1_000 : count
    } else {
      // With a unit, a comma is a decimal separator: "0,5m" is how Swedish writes half a million.
      guard let value = Double(number.replacingOccurrences(of: ",", with: ".")),
            value.isFinite, value > 0
      else { return nil }
      tokens = Int((value * multiplier).rounded())
    }

    self.init(tokens: tokens)
  }

  // MARK: - Public Methods

  /// A size as the app writes token counts everywhere else: `500K`, `467K`, `1M`, `1.5M`. The
  /// flag itself is lower-case (`--autocompact 500k`), and `init?(flagValue:)` reads either; on
  /// screen one panel said "186K" for usage and "500k" for the window beside it.
  static func label(tokens: Int) -> String {
    let count = max(0, tokens)
    if count < 1_000 { return String(count) }
    if count < 1_000_000 { return compact(Double(count) / 1_000) + "K" }
    return compact(Double(count) / 1_000_000) + "M"
  }

  // MARK: - Private Methods

  private static func compact(_ value: Double) -> String {
    let rounded = (value * 10).rounded() / 10
    return rounded == rounded.rounded()
      ? String(Int(rounded))
      : String(format: "%.1f", rounded)
  }
}

// MARK: - Defaults

enum ClaudeAutoCompactWindowDefaults {
  /// The CLI's flag, and the settings key the same value takes in a settings file.
  static let flag = "--autocompact"
  static let settingsKey = "autoCompactWindow"
  static let modelSettingsKey = "modelSettings"
  static let autoValue = "auto"

  /// Outranks every flag and settings file, so a chat can show it but not override it.
  static let environmentKey = "CLAUDE_CODE_AUTO_COMPACT_WINDOW"
}

private extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }
}
