import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

nonisolated struct SpeechAgentSessionLocatorTests {
  private static let running = "11111111-1111-4111-8111-111111111111"
  private static let stored = "22222222-2222-4222-8222-222222222222"
  /// Tue Dec 22 08:18:48 2026 UTC.
  private static let started = Date(timeIntervalSince1970: 1_797_927_528)

  /// A private home with the agents' files, removed when the test ends.
  private final class Home {
    /// With `/private`, as directory listings name it.
    let url = URL(filePath: "/private" + FileManager.default.temporaryDirectory.path).appending(
      path: "speech-locator-\(UUID().uuidString)", directoryHint: .isDirectory)

    nonisolated deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ path: String, _ text: String = "{}\n", modified: Date? = nil) throws -> URL {
      let file = url.appending(path: path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: file, atomically: true, encoding: .utf8)
      if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
      }
      return file
    }

    func session(
      pid: pid_t, id: String = running, kind: String = "interactive", procStart: String = "Tue Dec 22 08:18:48 2026",
      root: String = ".claude"
    ) throws {
      try write(
        "\(root)/sessions/\(pid).json",
        #"{"pid":\#(pid),"sessionId":"\#(id)","kind":"\#(kind)","procStart":"\#(procStart)"}"#)
    }
  }

  private func process(
    _ pid: pid_t, _ agent: SkillAgent?, environment: [String: String] = [:], started: Date = started
  ) -> AgentProcess {
    AgentProcess(pid: pid, startedAt: started, agent: agent, environment: environment)
  }

  private func locate(
    _ terminal: AgentSessionLocator.Terminal, record: AgentSessionRecord? = nil, home: Home
  ) -> AgentSessionLocation {
    AgentSessionLocator(home: home.url).locate(terminal: terminal, record: record)
  }

  @Test func theRunningProcessWinsOverAStaleRecord() throws {
    let home = Home()
    try home.session(pid: 20)
    let transcript = try home.write(".claude/projects/-work/\(Self.running).jsonl")
    try home.write(".claude/projects/-work/\(Self.stored).jsonl")
    let found = locate(
      .command([process(20, .claude), process(21, nil)]),
      record: AgentSessionRecord(agent: "claude", sessionID: Self.stored), home: home)
    #expect(found == .session(.init(agent: .claude, id: Self.running, transcript: transcript)))
  }

  @Test func aSessionWithoutATranscriptYetIsStillThatSession() throws {
    let home = Home()
    try home.session(pid: 20)
    #expect(
      locate(.command([process(20, .claude)]), home: home)
        == .session(.init(agent: .claude, id: Self.running, transcript: nil)))
  }

  @Test func theProcessConfigDirectoryIsUsed() throws {
    let home = Home()
    try home.session(pid: 20, root: "other")
    let transcript = try home.write("other/projects/-work/\(Self.running).jsonl")
    let environment = ["CLAUDE_CONFIG_DIR": home.url.appending(path: "other").path]
    #expect(
      locate(.command([process(20, .claude, environment: environment)]), home: home)
        == .session(.init(agent: .claude, id: Self.running, transcript: transcript)))
  }

  @Test func theLeaderDecidesBetweenTwoConversations() throws {
    let home = Home()
    try home.session(pid: 20)
    try home.session(pid: 21, id: Self.stored)
    let running = AgentSessionLocation.session(.init(agent: .claude, id: Self.running, transcript: nil))
    #expect(locate(.command([process(20, .claude), process(21, .claude)]), home: home) == running)
    #expect(
      locate(.command([process(19, nil), process(20, .claude), process(21, .claude)]), home: home)
        == .screen(.unresolvedClaude))
    #expect(locate(.command([process(19, nil), process(20, .claude)]), home: home) == running)
  }

  @Test func theHomeOfTheProcessIsUsed() throws {
    let home = Home()
    try home.session(pid: 20)
    let process = process(20, .claude, environment: ["HOME": home.url.path])
    #expect(
      AgentSessionLocator(home: URL(filePath: "/nonexistent")).locate(terminal: .command([process]), record: nil)
        == .session(.init(agent: .claude, id: Self.running, transcript: nil)))
  }

  @Test(arguments: [
    ("interactive", "Tue Dec 22 08:18:49 2026"),
    ("interactive", "Tue Dec 22 10:18:48 2026"),
    ("bg", "Tue Dec 22 08:18:48 2026"),
  ])
  func aFileOfAnotherProcessIsRefusedAndSoIsTheRecord(kind: String, procStart: String) throws {
    let home = Home()
    try home.session(pid: 20, kind: kind, procStart: procStart)
    try home.write(".claude/projects/-work/\(Self.stored).jsonl")
    let found = locate(
      .command([process(20, .claude)]), record: AgentSessionRecord(agent: "claude", sessionID: Self.stored),
      home: home)
    #expect(found == .screen(.unresolvedClaude))
  }

  @Test func atThePromptTheStoredSessionIsRead() throws {
    let home = Home()
    let transcript = try home.write(".claude/projects/-work/\(Self.stored).jsonl")
    let record = AgentSessionRecord(agent: "claude", sessionID: Self.stored)
    let expected = AgentSessionLocation.session(.init(agent: .claude, id: Self.stored, transcript: transcript))
    #expect(locate(.prompt, record: record, home: home) == expected)
    #expect(locate(.notRunning, record: record, home: home) == expected)
    #expect(locate(.unreadable, record: record, home: home) == .screen(.noSession))
  }

  @Test func codexIsReadFromItsRecordWhileItRuns() throws {
    let home = Home()
    let rollout = try home.write(
      ".codex/sessions/2026/12/22/rollout-2026-12-22T10-00-00-\(Self.stored).jsonl",
      modified: Self.started.addingTimeInterval(60))
    let record = AgentSessionRecord(agent: "codex", sessionID: Self.stored)
    #expect(
      locate(.command([process(20, .codex), process(21, .codex)]), record: record, home: home)
        == .session(.init(agent: .codex, id: Self.stored, transcript: rollout)))
  }

  @Test func aCodexRolloutOlderThanTheProcessIsRefused() throws {
    let home = Home()
    try home.write(
      ".codex/sessions/2026/12/21/rollout-2026-12-21T10-00-00-\(Self.stored).jsonl",
      modified: Self.started.addingTimeInterval(-60))
    let record = AgentSessionRecord(agent: "codex", sessionID: Self.stored)
    #expect(locate(.command([process(20, .codex)]), record: record, home: home) == .screen(.staleRecord))
  }

  @Test(arguments: [[SkillAgent.codex, .claude], [.grok], []])
  func aGroupThatDoesNotMatchTheRecordIsRefused(agents: [SkillAgent]) throws {
    let home = Home()
    try home.write(
      ".codex/sessions/2026/12/22/rollout-x-\(Self.stored).jsonl", modified: Self.started.addingTimeInterval(60))
    let processes = agents.enumerated().map { process(pid_t(20 + $0.offset), $0.element) } + [process(30, nil)]
    let found = locate(
      .command(processes), record: AgentSessionRecord(agent: "codex", sessionID: Self.stored), home: home)
    guard case .screen = found else {
      Issue.record("expected the screen, got \(found)")
      return
    }
  }

  @Test(arguments: [
    AgentSessionRecord(agent: "claude", sessionID: "../../../etc/passwd"),
    AgentSessionRecord(agent: "grok", sessionID: stored),
  ])
  func anUnusableRecordIsRefused(record: AgentSessionRecord) {
    #expect(locate(.prompt, record: record, home: Home()) == .screen(.noSession))
  }

  @Test(
    arguments: [
      (["/Users/me/.local/bin/claude"], SkillAgent.claude),
      (["codex", "--model", "x"], .codex),
      (["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"], .codex),
      (["/usr/bin/vim", "claude"], nil),
      (["node", "--inspect", "/x/server.js"], nil),
      ([], nil),
    ] as [([String], SkillAgent?)])
  func agentsAreRecognisedByTheirCommand(arguments: [String], agent: SkillAgent?) {
    #expect(AgentProcess.agent(arguments: arguments) == agent)
  }

  @Test func thisProcessCanBeRead() throws {
    let process = try #require(AgentProcess.read(pid: getpid()))
    #expect(process.pid == getpid())
    #expect(process.startedAt < .now)
    #expect(process.environment["HOME"] != nil)
  }
}
