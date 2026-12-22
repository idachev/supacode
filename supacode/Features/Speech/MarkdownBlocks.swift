import Foundation

/// The blocks of an agent's Markdown, as far as reading them aloud needs them.
nonisolated struct MarkdownBlocks {
  enum Block: Equatable, Sendable {
    /// A paragraph, a heading or a list item, on one line.
    case text(String)
    case table(rows: [[String]])
    case code(String)
  }

  private struct Fence {
    let marker: Substring
    var lines: [String] = []
  }

  private(set) var blocks: [Block] = []
  private var paragraph: [String] = []
  private var fence: Fence?
  private var rows: [[String]] = []
  /// Whether the rows of the open table start with a bar; a line that differs is no row of it.
  private var hasLeadingBar = false

  static func parse(_ markdown: String) -> [Block] {
    var parser = MarkdownBlocks()
    let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    for (index, line) in lines.enumerated() {
      parser.take(line, next: index + 1 < lines.count ? withoutQuote(lines[index + 1]) : "")
    }
    parser.closeFence()
    parser.endBlock()
    return parser.blocks
  }

  private mutating func take(_ raw: String, next: String) {
    let line = Self.withoutQuote(raw)
    if let marker = fence?.marker {
      if line.hasPrefix(marker), line.allSatisfy({ $0 == marker.first }) {
        closeFence()
      } else {
        fence?.lines.append(raw)
      }
    } else if let marker = Self.fenceMarker(Self.blockStart(line) ?? line) {
      endBlock()
      fence = Fence(marker: marker)
    } else if isTableRow(line, next: next) {
      endParagraph()
      if rows.isEmpty { hasLeadingBar = line.hasPrefix("|") }
      if !Self.isTableSeparator(line) { rows.append(Self.cells(of: line)) }
    } else {
      takeText(line)
    }
  }

  private mutating func takeText(_ line: String) {
    if line.isEmpty || line.isMatch(#"^(?:[-*_=]\s*){3,}$"#) {
      endBlock()
    } else if let item = Self.blockStart(line) {
      endBlock()
      paragraph = [item]
      if line.hasPrefix("#") { endParagraph() }
    } else {
      endTable()
      paragraph.append(line)
    }
  }

  // MARK: - Ends

  private mutating func endBlock() {
    endParagraph()
    endTable()
  }

  private mutating func endParagraph() {
    if !paragraph.isEmpty { blocks.append(.text(paragraph.joined(separator: " "))) }
    paragraph = []
  }

  private mutating func endTable() {
    if !rows.isEmpty { blocks.append(.table(rows: rows)) }
    rows = []
  }

  private mutating func closeFence() {
    if let fence { blocks.append(.code(fence.lines.joined(separator: "\n"))) }
    fence = nil
  }

  // MARK: - Lines

  private static func withoutQuote(_ line: String) -> String {
    line.replacingPattern(#"^\s*(?:>\s?)+"#, with: "").trimmingCharacters(in: .whitespaces)
  }

  private static func fenceMarker(_ line: String) -> Substring? {
    guard let first = line.first, first == "`" || first == "~" else { return nil }
    let marker = line.prefix { $0 == first }
    guard marker.count >= 3, !line.dropFirst(marker.count).contains("`") else { return nil }
    return marker
  }

  /// The text of a heading or a list item, nil for any other line.
  private static func blockStart(_ line: String) -> String? {
    let text = line.replacingPattern(#"^(?:#{1,6}\s+|(?:[-*+]|\d{1,9}[.)])\s+(?:\[[ xX]\]\s+)?)"#, with: "")
    return text == line ? nil : text.replacingPattern(#"\s+#+$"#, with: "")
  }

  /// Only the separator row makes a table: a sentence may hold a `|` too, and must stay the agent's own.
  private func isTableRow(_ line: String, next: String) -> Bool {
    guard line.contains("|") else { return false }
    if rows.isEmpty { return Self.isTableSeparator(next) }
    if Self.isTableSeparator(line) { return true }
    return line.hasPrefix("|") == hasLeadingBar && Self.blockStart(line) == nil
  }

  private static func isTableSeparator(_ line: String) -> Bool {
    line.contains("|") && line.isMatch(#"^\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?$"#)
  }

  private static func cells(of line: String) -> [String] {
    let escapedPipe = "\u{1}"
    return line.replacingPattern(#"^\||(?<!\\)\|$"#, with: "")
      .replacing("\\|", with: escapedPipe).split(separator: "|")
      .map { String($0).replacing(escapedPipe, with: "|").trimmingCharacters(in: .whitespaces) }
  }
}

/// ICU patterns: reading Markdown needs lookbehind, which a Swift `Regex` does not take.
nonisolated extension String {
  func replacingPattern(_ pattern: String, with template: String) -> String {
    replacingOccurrences(of: pattern, with: template, options: .regularExpression)
  }

  func isMatch(_ pattern: String) -> Bool {
    range(of: pattern, options: .regularExpression) != nil
  }
}
