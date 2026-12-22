import Foundation
import Testing

@testable import supacode

nonisolated struct SpeechLastAgentMessageTests {
  /// Synthetic transcript lines; each links to the one before it unless told otherwise.
  private struct Claude {
    private(set) var lines: [String] = []
    private var last: String?
    private var count = 0

    @discardableResult
    mutating func add(_ type: String, _ fields: [String: Any], parent: String? = nil, linked: Bool = true) -> String {
      count += 1
      let uuid = "u\(count)"
      var line = fields
      line["type"] = type
      line["uuid"] = uuid
      if let parent = parent ?? last { line["parentUuid"] = parent }
      lines.append(Self.json(line))
      if linked { last = uuid }
      return uuid
    }

    @discardableResult
    mutating func prompt(_ text: String, parent: String? = nil, _ fields: [String: Any] = [:]) -> String {
      add("user", fields.merging(["message": ["role": "user", "content": text]]) { $1 }, parent: parent)
    }

    @discardableResult
    mutating func assistant(
      _ id: String, _ blocks: [[String: Any]], stop: String = "end_turn", parent: String? = nil, linked: Bool = true,
      _ fields: [String: Any] = [:]
    ) -> String {
      let message: [String: Any] = ["id": id, "role": "assistant", "content": blocks, "stop_reason": stop]
      return add("assistant", fields.merging(["message": message]) { $1 }, parent: parent, linked: linked)
    }

    @discardableResult
    mutating func result(_ toolUse: String, parent: String? = nil) -> String {
      let block: [String: Any] = ["type": "tool_result", "tool_use_id": toolUse, "content": "ok"]
      return add("user", ["message": ["role": "user", "content": [block]]], parent: parent)
    }

    mutating func raw(_ line: String) { lines.append(line) }

    static func json(_ value: [String: Any]) -> String {
      let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
      return String(bytes: data, encoding: .utf8) ?? ""
    }
  }

  private static func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
  private static var thinking: [String: Any] { ["type": "thinking", "thinking": "hm"] }
  private static func tool(_ id: String, _ name: String = "Bash", input: [String: Any] = [:]) -> [String: Any] {
    ["type": "tool_use", "id": id, "name": name, "input": input]
  }
  private static func ask(_ id: String) -> [String: Any] {
    tool(
      id, "AskUserQuestion",
      input: [
        "questions": [
          ["question": "Which colour?", "header": "C", "options": [["label": "Red"], ["label": "Blue"]]]
        ]
      ])
  }

  private func read(
    _ lines: [String], agent: LastAgentMessage.Format = .claude, trailing: String = "\n", blockSize: Int = 64
  ) throws -> LastAgentMessage.Outcome {
    let file = FileManager.default.temporaryDirectory.appending(path: "speech-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    try (lines.joined(separator: "\n") + trailing).write(to: file, atomically: true, encoding: .utf8)
    return LastAgentMessage.read(file, format: agent, sessionID: "s", blockSize: blockSize)
  }

  private func message(_ text: String, _ id: String, complete: Bool) -> LastAgentMessage.Outcome {
    .message(.init(id: "s:\(id)", text: text, isComplete: complete))
  }

  // MARK: - Claude

  @Test func subagentsAndApiErrorsAreNotTheAgentsMessage() throws {
    var log = Claude()
    log.prompt("go")
    let main = log.assistant("m1", [Self.text("Main answer")])
    log.assistant("m2", [Self.text("From a subagent")], parent: main, linked: false, ["isSidechain": true])
    log.assistant("m3", [Self.text("API Error")], ["isApiErrorMessage": true])
    #expect(try read(log.lines) == message("Main answer", "m1", complete: true))
  }

  @Test func blocksOfOneMessageAreJoinedInFileOrder() throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.text("Older")], stop: "tool_use")
    log.assistant("m2", [Self.thinking], stop: "tool_use")
    log.assistant("m2", [Self.text("First")], stop: "tool_use")
    let call = log.assistant("m2", [Self.tool("t1")], stop: "tool_use")
    log.assistant("m2", [Self.text("Second")], stop: "tool_use")
    log.result("t1", parent: call)
    log.raw(#"{"type":"assistant","uuid":"cut","message":{"id":"m9","content":[{"type":"te"#)
    #expect(try read(log.lines, trailing: "") == message("First\n\nSecond", "m2", complete: false))
  }

  @Test func anAbandonedBranchIsNotRead() throws {
    var log = Claude()
    let start = log.prompt("go")
    log.assistant("m1", [Self.text("Abandoned")])
    log.prompt("again", parent: start)
    log.assistant("m2", [Self.text("Current")])
    #expect(try read(log.lines) == message("Current", "m2", complete: true))
  }

  @Test func anOlderTurnIsNeverReadInPlaceOfThisOne() throws {
    var log = Claude()
    log.prompt("one")
    log.assistant("m1", [Self.text("Old answer")])
    log.prompt("two")
    log.assistant("m2", [Self.thinking, Self.tool("t1")], stop: "tool_use")
    log.result("t1")
    #expect(try read(log.lines) == .noMessage)
  }

  @Test(arguments: [
    "<task-notification>done</task-notification>", "<bash-input>ls</bash-input>", "<bash-stdout>x</bash-stdout>",
    "<command-name>/model</command-name>", "<local-command-stdout>ok</local-command-stdout>",
    "[Request interrupted by user]",
  ])
  func linesTheUserDidNotPromptWithDoNotStartATurn(text: String) throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.text("Answer")])
    log.add("system", ["subtype": "turn_duration"])
    log.add("attachment", [:])
    log.prompt(text)
    log.prompt("a peer wrote", ["isMeta": true])
    #expect(try read(log.lines) == message("Answer", "m1", complete: true))
  }

  @Test func aSkillCommandIsAPrompt() throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.text("Old")])
    log.prompt("<command-message>review</command-message>")
    #expect(try read(log.lines) == .noMessage)
  }

  @Test func anOpenQuestionIsReadWithItsOptions() throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.text("I need a choice.")], stop: "tool_use")
    log.assistant("m1", [Self.ask("q1")], stop: "tool_use")
    let open = "I need a choice.\n\nWhich colour?\n\n- Red\n- Blue"
    #expect(try read(log.lines) == message(open, "m1", complete: true))
    log.result("q1")
    #expect(try read(log.lines) == message("I need a choice.", "m1", complete: false))
  }

  @Test func aBlockOfAnUnknownTypeIsNotAQuestion() throws {
    var log = Claude()
    log.prompt("go")
    var block = Self.ask("q1")
    block["type"] = "unknown"
    log.assistant("m1", [Self.text("Text"), block], stop: "tool_use")
    #expect(try read(log.lines) == message("Text", "m1", complete: false))
  }

  @Test func aQuestionAfterAMessageIsReadWithIt() throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.text("Before")], stop: "tool_use")
    log.assistant("m2", [Self.ask("q1")], stop: "tool_use")
    #expect(try read(log.lines) == message("Before\n\nWhich colour?\n\n- Red\n- Blue", "m2", complete: true))
  }

  @Test func aQuestionWithoutAnyTextIsReadAlone() throws {
    var log = Claude()
    log.prompt("go")
    log.assistant("m1", [Self.ask("q1")], stop: "tool_use")
    #expect(try read(log.lines) == message("Which colour?\n\n- Red\n- Blue", "m1", complete: true))
  }

  @Test func aCompactedConversationGoesOnAcrossTheBoundary() throws {
    var log = Claude()
    log.prompt("go")
    let answer = log.assistant("m1", [Self.text("Answer")])
    log.raw(
      #"{"type":"system","subtype":"compact_boundary","uuid":"b","parentUuid":null,"logicalParentUuid":"\#(answer)"}"#)
    log.prompt("Summary", parent: "b", ["isCompactSummary": true])
    #expect(try read(log.lines) == message("Answer", "m1", complete: true))
  }

  @Test func aTranscriptThatCannotBeReadIsAnErrorNotAnEmptyTurn() throws {
    #expect(try read(["not json", "{also not"]) == .unreadable)
    let missing = URL(filePath: "/nonexistent/\(UUID().uuidString)")
    #expect(LastAgentMessage.read(missing, format: .claude, sessionID: "s") == .unreadable)
    var log = Claude()
    log.assistant("m1", [Self.tool("t1")], parent: "gone")
    #expect(try read(log.lines) == .unreadable)
  }

  // MARK: - Codex

  private static func codex(_ type: String, _ payload: [String: Any], _ ordinal: Int) -> String {
    Claude.json(["type": type, "payload": payload, "ordinal": ordinal])
  }
  private static func started(_ turn: String, _ ordinal: Int) -> String {
    codex("event_msg", ["type": "task_started", "turn_id": turn], ordinal)
  }
  private static func said(_ text: String, _ ordinal: Int) -> String {
    let content = [["type": "output_text", "text": text]]
    return codex("response_item", ["type": "message", "role": "assistant", "content": content], ordinal)
  }
  private static func completed(_ turn: String, _ text: String?, _ ordinal: Int) -> String {
    codex(
      "event_msg", ["type": "task_complete", "turn_id": turn, "last_agent_message": text ?? NSNull()], ordinal)
  }

  @Test func codexReadsTheFinishedTurn() throws {
    let lines = [
      Self.started("t1", 1), Self.said("working", 2), Self.completed("t1", "Done.", 3),
      Self.codex("event_msg", ["type": "token_count"], 4),
    ]
    #expect(try read(lines, agent: .codex) == message("Done.", "t1:3", complete: true))
  }

  @Test func codexReadsTheNewestTextOfARunningTurn() throws {
    let lines = [
      Self.started("t1", 1), Self.completed("t1", "Old.", 2), Self.started("t2", 3), Self.said("one", 4),
      Self.said("two", 5),
    ]
    #expect(try read(lines, agent: .codex) == message("two", "t2:5", complete: false))
    #expect(try read(Array(lines.prefix(3)), agent: .codex) == .noMessage)
  }

  @Test func aBrokenLineInsideTheTurnIsNotSkipped() throws {
    let lines = [
      Self.started("t1", 1), Self.completed("t1", "Old.", 2), #"{"type":"event_msg","payload":{"type":"task_st"#,
      Self.codex("event_msg", ["type": "token_count"], 4),
    ]
    #expect(try read(lines, agent: .codex) == .unreadable)
    #expect(try read(Array(lines.prefix(3)), agent: .codex) == message("Old.", "t1:2", complete: true))
  }

  @Test func codexTurnThatEndedWithoutAFinalMessageReadsWhatItSaid() throws {
    let lines = [Self.started("t1", 1), Self.said("one", 2), Self.completed("t1", nil, 3)]
    #expect(try read(lines, agent: .codex) == message("one", "t1:2", complete: true))
    #expect(try read(["broken", "broken"], agent: .codex) == .unreadable)
  }
}
