import Foundation
import SupacodeSettingsShared

/// Where the last message of a terminal's agent can be read.
nonisolated enum AgentSessionLocation: Equatable, Sendable {
  case session(Session)
  /// No session of this Mac can be named for certain; only the screen is left.
  case screen(Reason)

  struct Session: Equatable, Sendable {
    let agent: SkillAgent
    let id: String
    /// nil while the agent has not written its transcript yet.
    let transcript: URL?
  }

  enum Reason: String, Equatable, Sendable {
    case sshWorktree
    /// Nothing names a session this Mac can read.
    case noSession
    /// A `claude` runs there, but no session file proves which conversation it holds.
    case unresolvedClaude
    /// The processes in the terminal are not the ones the stored session belongs to.
    case otherProcess
    /// The stored session was not written since the running agent started.
    case staleRecord
  }
}

/// Names the agent session of a terminal. A wrong session is worse than none, so anything that
/// contradicts a candidate refuses it.
nonisolated struct AgentSessionLocator: Sendable {
  enum Terminal: Equatable, Sendable {
    /// The session runs but its processes could not be read.
    case unreadable
    case notRunning
    case prompt
    /// The group that holds the terminal, its leader first.
    case command([AgentProcess])

    /// Blocking: call it off the main actor.
    static func read(socketPath: String) -> Terminal {
      guard FileManager.default.fileExists(atPath: socketPath) else { return .notRunning }
      guard let root = ZmxRemoteStream.sessionPID(socketPath: socketPath),
        let group = TerminalSessionProbe.foregroundProcesses(root: root)
      else { return .unreadable }
      return group.isEmpty ? .prompt : .command(group.compactMap(AgentProcess.read))
    }
  }

  var home: URL = FileManager.default.homeDirectoryForCurrentUser

  /// Blocking: call it off the main actor.
  func locate(terminal: Terminal, record: AgentSessionRecord?) -> AgentSessionLocation {
    switch terminal {
    case .unreadable:
      return .screen(.noSession)
    case .notRunning, .prompt:
      return stored(record, home: [:]).map(AgentSessionLocation.session) ?? .screen(.noSession)
    case .command(let processes):
      if let leader = processes.first, let session = claudeSession(of: leader) { return .session(session) }
      let sessions = processes.compactMap(claudeSession(of:))
      // Two conversations under another leader: nothing says which one the user sees.
      if let session = sessions.first {
        return sessions.allSatisfy { $0 == session } ? .session(session) : .screen(.unresolvedClaude)
      }
      return runningCodex(processes, record: record)
    }
  }

  private func runningCodex(_ processes: [AgentProcess], record: AgentSessionRecord?) -> AgentSessionLocation {
    let agents = Set(processes.compactMap(\.agent))
    if agents.contains(.claude) { return .screen(.unresolvedClaude) }
    guard agents == [.codex], let codex = processes.first(where: { $0.agent == .codex }),
      let session = stored(record, home: codex.environment), session.agent == .codex
    else { return .screen(.otherProcess) }
    guard let transcript = session.transcript, let changed = Self.modificationDate(transcript),
      changed >= codex.startedAt
    else { return .screen(.staleRecord) }
    return .session(session)
  }

  // MARK: - Claude

  private struct ClaudeSessionFile: Decodable {
    let pid: pid_t
    let sessionId: String
    let kind: String
    let procStart: String
  }

  /// The conversation `process` holds now, by the file Claude Code keeps for each running process.
  private func claudeSession(of process: AgentProcess) -> AgentSessionLocation.Session? {
    let root = claudeRoot(process.environment)
    guard let data = try? Data(contentsOf: root.appending(path: "sessions/\(process.pid).json")),
      let file = try? JSONDecoder().decode(ClaudeSessionFile.self, from: data),
      file.pid == process.pid, file.kind == "interactive", Self.isSessionID(file.sessionId),
      // The pid may have been reused since the file was written.
      Self.processStart(file.procStart) == process.startedAt
    else { return nil }
    return .init(agent: .claude, id: file.sessionId, transcript: claudeTranscript(file.sessionId, root: root))
  }

  /// `Tue Dec 22 08:18:48 2026`, in UTC.
  static func processStart(_ text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    // A day below ten is padded with a second space.
    return formatter.date(from: text.split(separator: " ").joined(separator: " "))
  }

  private func claudeRoot(_ environment: [String: String]) -> URL {
    root("CLAUDE_CONFIG_DIR", environment, fallback: ".claude")
  }

  private func claudeTranscript(_ id: String, root: URL) -> URL? {
    let projects = Self.children(of: root.appending(path: "projects", directoryHint: .isDirectory))
    return Self.newest(projects.map { $0.appending(path: "\(id).jsonl") })
  }

  // MARK: - Stored record

  private func stored(_ record: AgentSessionRecord?, home environment: [String: String]) -> AgentSessionLocation
    .Session?
  {
    guard let record, Self.isSessionID(record.sessionID) else { return nil }
    switch SkillAgent(rawValue: record.agent) {
    case .claude:
      let transcript = claudeTranscript(record.sessionID, root: claudeRoot(environment))
      return .init(agent: .claude, id: record.sessionID, transcript: transcript)
    case .codex:
      return .init(agent: .codex, id: record.sessionID, transcript: codexRollout(record.sessionID, environment))
    default:
      return nil
    }
  }

  private func codexRollout(_ id: String, _ environment: [String: String]) -> URL? {
    let sessions = root("CODEX_HOME", environment, fallback: ".codex").appending(path: "sessions")
    let files = FileManager.default.enumerator(at: sessions, includingPropertiesForKeys: nil)
    let matches = files?.compactMap { $0 as? URL }.filter {
      $0.lastPathComponent.hasPrefix("rollout-") && $0.lastPathComponent.hasSuffix("-\(id).jsonl")
    }
    return Self.newest(matches ?? [])
  }

  // MARK: - Files

  /// The id becomes part of a path, and a record's id comes from inside the terminal.
  private static func isSessionID(_ id: String) -> Bool {
    UUID(uuidString: id) != nil
  }

  /// The folder an agent keeps its files in: what its environment names, else `fallback` in its own home.
  private func root(_ name: String, _ environment: [String: String], fallback: String) -> URL {
    if let configured = environment[name], configured.hasPrefix("/") {
      return URL(filePath: configured, directoryHint: .isDirectory)
    }
    let home = environment["HOME"].map { URL(filePath: $0, directoryHint: .isDirectory) } ?? home
    return home.appending(path: fallback, directoryHint: .isDirectory)
  }

  private static func children(of directory: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
  }

  private static func newest(_ files: [URL]) -> URL? {
    files.compactMap { file in modificationDate(file).map { (file, $0) } }.max { $0.1 < $1.1 }?.0
  }

  private static func modificationDate(_ file: URL) -> Date? {
    try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
  }
}
