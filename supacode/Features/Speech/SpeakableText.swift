import Foundation

/// Turns an agent's Markdown into text a voice can read: no code, no addresses, no hashes.
nonisolated enum SpeakableText {
  static let maximumLength = 20_000
  /// Far more than is ever spoken, so a huge message costs no more than a long one.
  private static let maximumSource = maximumLength * 5
  static let continuesNotice = "Съобщението продължава на екрана."
  private static let codeNotice = "Има код."
  private static let linkWord = "линк"

  /// `descriptions` say what a code block or a table holds, by the place of the block in the message.
  static func make(from markdown: String, descriptions: [Int: String] = [:]) -> String {
    let spoken = blocks(of: markdown).enumerated().map { index, block in
      descriptions[index].map { sentence(inline($0)) }.flatMap { $0.isEmpty ? nil : $0 } ?? speak(block)
    }
    let text = spoken.filter { !$0.isEmpty }.joined(separator: "\n")
    // Last on purpose: the voice package switches the voice on tags in square brackets.
    let safe = text.filter { $0 != "[" && $0 != "]" }
    return cut(safe, isPartOfMore: markdown.count > maximumSource)
  }

  static func blocks(of markdown: String) -> [MarkdownBlocks.Block] {
    MarkdownBlocks.parse(String(markdown.prefix(maximumSource)).filter { !isPrivateUse($0) })
  }

  static func isCut(_ spoken: String) -> Bool { spoken.hasSuffix(continuesNotice) }

  private static func cut(_ text: String, isPartOfMore: Bool) -> String {
    guard text.count > maximumLength || isPartOfMore else { return text }
    let head = text.prefix(maximumLength)
    let sentence = String(head).replacingPattern(#"^([\s\S]*[.!?…])\s[\s\S]*$"#, with: "$1")
    let whole = sentence.count < head.count ? sentence : String(head)
    return whole + " " + continuesNotice
  }

  // MARK: - Text

  private static func speak(_ block: MarkdownBlocks.Block) -> String {
    switch block {
    case .code: codeNotice
    case .text(let text): sentence(inline(text))
    case .table(let rows):
      rows.map { cells in sentence(cells.map(inline).filter { !$0.isEmpty }.joined(separator: ", ")) }
        .filter { !$0.isEmpty }.joined(separator: "\n")
    }
  }

  private static func sentence(_ text: String) -> String {
    guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
    return text.isMatch(#"[.!?…:;,]["»“”')\]]*$"#) ? text : text + "."
  }

  private static func inline(_ markdown: String) -> String {
    var (text, codes) = extractCode(markdown)
    text = text.replacingPattern(#"!\[([^\[\]]*)\]\([^()\s]*(?:\s+"[^"]*")?\)"#, with: "$1")
    text = text.replacingPattern(#"\[([^\[\]]*)\]\((?:[^()\s]|\([^()\s]*\))*(?:\s+"[^"]*")?\)"#, with: "$1")
    text = text.replacingPattern(#"(?<!\\)\[([^\[\]]+)\]\[[^\[\]]*\]"#, with: "$1")
    text = plain(text)
    text = text.replacingPattern(#"<!--[\s\S]*?-->|</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>"#, with: "")
    text = text.replacingPattern(#"\*\*|~~|(?<![\w])__(?=\S)|(?<=\S)__(?![\w])"#, with: "")
    text = text.replacingPattern(#"(?<![\w*])\*(?=[^\s*])([^*]*[^\s*])\*(?![\w*])"#, with: "$1")
    text = text.replacingPattern(#"(?<![\w_])_(?=[^\s_])([^_]*[^\s_])_(?![\w_])"#, with: "$1")
    text = text.replacingPattern(#"\\([!-/:-@\[-`{-~])"#, with: "$1")
    for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&nbsp;", " "), ("&amp;", "&")] {
      text = text.replacing(entity, with: character)
    }
    for (index, code) in codes.enumerated() { text = text.replacing(placeholder(index), with: code) }
    text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isPictograph($0) }))
    // Here too, so the spaces inside a bracket collapse with the rest.
    text = text.replacingPattern(#"[\[\]\s]+"#, with: " ")
    return text.replacingPattern(#"\s+([.,;:!?…)])"#, with: "$1").trimmingCharacters(in: .whitespaces)
  }

  /// Addresses, paths and hashes, which are the same in prose and in inline code.
  private static func plain(_ text: String) -> String {
    var text = text.replacingPattern(
      #"<?(?:https?|ftp|file)://[^\s<>()\[\]|]*[^\s<>()\[\]|.,;:!?'"*]>?"#, with: linkWord)
    text = text.replacingPattern(#"\b[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\b"#, with: "")
    text = text.replacingPattern(#"\b(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,64}\b"#, with: "")
    // Two slashes make a path; one can be "и/или".
    return text.replacingPattern(
      #"(?<![\w/])(?=[^\s/]*/[^\s/]*/)(?=[\w./~-]*[A-Za-zА-я])[\w.~-]*(?:/[\w.@+-]*)*/([\w.@+-]*\w)/?"#, with: "$1")
  }

  /// Swaps inline code for placeholders, so nothing in it is read as Markdown.
  private static func extractCode(_ text: String) -> (text: String, codes: [String]) {
    guard let regex = try? NSRegularExpression(pattern: #"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#) else {
      return (text, [])
    }
    let source = text as NSString
    var codes: [String] = []
    var result = ""
    var end = 0
    for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
      result +=
        source.substring(with: NSRange(location: end, length: match.range.location - end)) + placeholder(codes.count)
      codes.append(spokenCode(source.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)))
      end = match.range.upperBound
    }
    return (result + source.substring(from: end), codes)
  }

  private static func spokenCode(_ code: String) -> String {
    let text = plain(code)
    guard text.contains("/"), !text.contains(where: \.isWhitespace) else { return text }
    return text.split(separator: "/").last.map(String.init) ?? ""
  }

  private static func placeholder(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }

  private static func isPrivateUse(_ character: Character) -> Bool {
    character.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) }
  }

  private static func isPictograph(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x200D, 0x20E3, 0xFE0E, 0xFE0F, 0x2300...0x23FF, 0x2600...0x27BF, 0x2B00...0x2BFF, 0x1F000...0x1FAFF,
      0xE0020...0xE007F:
      true
    default: false
    }
  }
}
