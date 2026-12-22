import Foundation

/// The last thing an agent said to its user in the current turn, read from the agent's own transcript.
nonisolated struct LastAgentMessage: Equatable, Sendable {
  let id: String
  /// Markdown, as the agent wrote it.
  let text: String
  /// The turn ended or waits for the user's answer, so this text will not grow.
  let isComplete: Bool

  enum Format: Equatable, Sendable {
    case claude
    case codex
  }

  enum Outcome: Equatable, Sendable {
    case message(LastAgentMessage)
    /// The current turn has no text yet. An older turn is never given in its place.
    case noMessage
    case unreadable
  }

  /// Blocking: call it off the main actor.
  static func read(_ file: URL, format: Format, sessionID: String, blockSize: Int = 256 << 10) -> Outcome {
    guard var lines = try? ReversedLines(file, blockSize: blockSize) else { return .unreadable }
    defer { lines.close() }
    var turn: any TranscriptTurn =
      switch format {
      case .claude: ClaudeTurn()
      case .codex: CodexTurn()
      }
    var isLastLine = true
    do {
      while let line = try lines.next() {
        defer { isLastLine = false }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
          // The agent may still be writing the last line. Any other could be where this turn starts.
          guard isLastLine else { return .unreadable }
          continue
        }
        if turn.reachedStart(object) { return outcome(turn, sessionID: sessionID) }
      }
    } catch {
      return .unreadable
    }
    guard !turn.isBroken else { return .unreadable }
    return outcome(turn, sessionID: sessionID)
  }

  private static func outcome(_ turn: any TranscriptTurn, sessionID: String) -> Outcome {
    guard let said = turn.said else { return .noMessage }
    return .message(LastAgentMessage(id: "\(sessionID):\(said.id)", text: said.text, isComplete: said.isComplete))
  }
}

/// Collects the current turn from a transcript's lines, given from the last to the first.
nonisolated protocol TranscriptTurn {
  /// Takes one line; true once nothing older can change the result.
  mutating func reachedStart(_ line: [String: Any]) -> Bool
  var said: LastAgentMessage? { get }
  /// The start of the file came before the turn could be followed to its start.
  var isBroken: Bool { get }
}

// MARK: - Claude Code

/// One line per content block; the blocks of a message share `message.id`, and `parentUuid`
/// links each line to the one it follows, so a branch the user left is never on the chain.
nonisolated struct ClaudeTurn: TranscriptTurn {
  private enum Next {
    case last
    case parent(String?)
  }

  private var next = Next.last
  /// Per message, newest block first. Kept for lines off the chain too: with parallel tool calls
  /// a block of the same message can be a sibling of the chain.
  private var texts: [String: [String]] = [:]
  private var questions: [String: [String]] = [:]
  private var answeredTools: Set<String> = []
  /// The last message with text, and the last one with an open question; often the same.
  private var messageID: String?
  private var questionID: String?
  private var endedTurn: Bool?

  var isBroken: Bool {
    guard messageID == nil, questionID == nil, case .parent(.some) = next else { return false }
    return true
  }

  var said: LastAgentMessage? {
    guard let newestID = questionID ?? messageID else { return nil }
    let open = questionID.flatMap { questions[$0] } ?? []
    let blocks = (messageID.flatMap { texts[$0] } ?? []).reversed() + open.reversed()
    return LastAgentMessage(
      id: newestID, text: blocks.joined(separator: "\n\n"), isComplete: endedTurn == true || !open.isEmpty)
  }

  mutating func reachedStart(_ line: [String: Any]) -> Bool {
    guard let uuid = line["uuid"] as? String, line["isSidechain"] as? Bool != true else { return false }
    let message = line["message"] as? [String: Any] ?? [:]
    let isAssistant = line["type"] as? String == "assistant" && line["isApiErrorMessage"] as? Bool != true
    if isAssistant { collect(message) }
    if line["type"] as? String == "user" { collectAnswers(message) }

    if case .parent(let parent) = next, uuid != parent { return false }
    if isAssistant, reachedOlderMessage(message) { return true }
    if Self.isPrompt(line, message) { return true }
    // A compacted conversation starts a new chain that names the old one.
    let parent = line["parentUuid"] as? String ?? line["logicalParentUuid"] as? String
    next = .parent(parent)
    return parent == nil
  }

  /// Takes an assistant line of the chain; true when the wanted message is complete before it.
  private mutating func reachedOlderMessage(_ message: [String: Any]) -> Bool {
    guard let id = message["id"] as? String else { return false }
    if let messageID, messageID != id { return true }
    endedTurn = endedTurn ?? (message["stop_reason"] as? String == "end_turn")
    if questions[id] != nil, questionID == nil { questionID = id }
    if texts[id] != nil { messageID = id }
    return false
  }

  private mutating func collect(_ message: [String: Any]) {
    guard let id = message["id"] as? String else { return }
    for block in Self.blocks(message).reversed() {
      if let text = Self.text(block) { texts[id, default: []].append(text) }
      if let question = openQuestion(block) { questions[id, default: []].append(question) }
    }
  }

  private static func text(_ block: [String: Any]) -> String? {
    guard block["type"] as? String == "text", let text = block["text"] as? String,
      !text.allSatisfy(\.isWhitespace)
    else { return nil }
    return text
  }

  private func openQuestion(_ block: [String: Any]) -> String? {
    guard block["type"] as? String == "tool_use", block["name"] as? String == "AskUserQuestion",
      let tool = block["id"] as? String,
      !answeredTools.contains(tool)
    else { return nil }
    return Self.question(block["input"] as? [String: Any])
  }

  private mutating func collectAnswers(_ message: [String: Any]) {
    answeredTools.formUnion(Self.blocks(message).compactMap { $0["tool_use_id"] as? String })
  }

  private static func blocks(_ message: [String: Any]) -> [[String: Any]] {
    message["content"] as? [[String: Any]] ?? []
  }

  private static func question(_ input: [String: Any]?) -> String? {
    let questions = (input?["questions"] as? [[String: Any]] ?? []).compactMap { entry -> String? in
      guard let question = entry["question"] as? String else { return nil }
      let options = (entry["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
      return ([question] + [options.map { "- \($0)" }.joined(separator: "\n")]).filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }
    return questions.isEmpty ? nil : questions.joined(separator: "\n\n")
  }

  /// Lines Claude Code files under `user` that no user wrote as a prompt.
  private static let notPrompts = [
    "<task-notification", "<bash-input", "<bash-stdout", "<bash-stderr", "<command-name", "<local-command-",
    "[Request interrupted",
  ]

  private static func isPrompt(_ line: [String: Any], _ message: [String: Any]) -> Bool {
    guard line["type"] as? String == "user", line["isMeta"] as? Bool != true,
      line["isCompactSummary"] as? Bool != true, !message.isEmpty
    else { return false }
    let blocks = blocks(message)
    guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return false }
    let text = message["content"] as? String ?? blocks.lazy.compactMap { $0["text"] as? String }.first ?? ""
    let start = text.drop(while: \.isWhitespace)
    return !notPrompts.contains { start.hasPrefix($0) }
  }
}

// MARK: - Codex

/// A turn runs from `task_started` to `task_complete`, which repeats the final message.
nonisolated struct CodexTurn: TranscriptTurn {
  private var text: String?
  private var ordinal: Int?
  private var turnID: String?
  private var isComplete = false

  let isBroken = false

  var said: LastAgentMessage? {
    text.map { LastAgentMessage(id: "\(turnID ?? "turn"):\(ordinal ?? 0)", text: $0, isComplete: isComplete) }
  }

  mutating func reachedStart(_ line: [String: Any]) -> Bool {
    guard let payload = line["payload"] as? [String: Any] else { return false }
    let kind = payload["type"] as? String
    switch line["type"] as? String {
    case "event_msg" where kind == "task_complete":
      turnID = payload["turn_id"] as? String
      isComplete = true
      take(payload["last_agent_message"] as? String, line)
      return text != nil
    case "event_msg" where kind == "task_started":
      turnID = payload["turn_id"] as? String
      return true
    case "response_item" where kind == "message" && payload["role"] as? String == "assistant":
      let content = payload["content"] as? [[String: Any]] ?? []
      take(content.compactMap { $0["text"] as? String }.joined(separator: "\n\n"), line)
      return false
    default:
      return false
    }
  }

  private mutating func take(_ candidate: String?, _ line: [String: Any]) {
    guard text == nil, let candidate, !candidate.allSatisfy(\.isWhitespace) else { return }
    text = candidate
    ordinal = line["ordinal"] as? Int
  }
}
