import Darwin
import Foundation
import SupacodeSettingsShared

/// One process of the group that holds a terminal, as far as finding its agent needs it.
nonisolated struct AgentProcess: Equatable, Sendable {
  let pid: pid_t
  let startedAt: Date
  /// The agent this process is, nil for anything else (an MCP server, `caffeinate`, an editor).
  let agent: SkillAgent?
  let environment: [String: String]

  /// Reads the process from the kernel; nil when it ended or belongs to another user.
  /// Blocking: call it off the main actor.
  static func read(pid: pid_t) -> AgentProcess? {
    guard let startedAt = startTime(pid: pid), let launch = launchBlock(pid: pid) else { return nil }
    return AgentProcess(
      pid: pid, startedAt: startedAt, agent: agent(arguments: launch.arguments), environment: launch.environment)
  }

  /// The agent a command line runs: by the program's name, or by the script's name under an interpreter.
  static func agent(arguments: [String]) -> SkillAgent? {
    guard let program = arguments.first.map(commandName) else { return nil }
    if let agent = agentsByCommand[program] { return agent }
    guard interpreters.contains(program), arguments.count > 1 else { return nil }
    return agentsByCommand[commandName(arguments[1])]
  }

  private static let interpreters: Set<String> = ["node", "bun", "deno", "python", "python3"]

  private static let agentsByCommand: [String: SkillAgent] = {
    var commands = Dictionary(uniqueKeysWithValues: SkillAgent.allCases.map { ($0.rawValue, $0) })
    commands["agy"] = .antigravity
    commands["kiro-cli"] = .kiro
    return commands
  }()

  private static func commandName(_ path: String) -> String {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    for suffix in [".js", ".mjs", ".cjs", ".py"] where name.hasSuffix(suffix) {
      return String(name.dropLast(suffix.count))
    }
    return name
  }

  private static func startTime(pid: pid_t) -> Date? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var process = kinfo_proc()
    var length = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, UInt32(mib.count), &process, &length, nil, 0) == 0, length > 0 else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(process.kp_proc.p_starttime.tv_sec))
  }

  /// `KERN_PROCARGS2`: the argument count, the executable's path, padding, the arguments, the environment.
  private static func launchBlock(pid: pid_t) -> (arguments: [String], environment: [String: String])? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var length = 0
    guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 4 else { return nil }
    var buffer = [UInt8](repeating: 0, count: length)
    guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0, length > 4 else { return nil }
    let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
    let block = buffer[4..<length]
    guard count >= 0, let pathEnd = block.firstIndex(of: 0),
      let start = block[pathEnd...].firstIndex(where: { $0 != 0 })
    else { return nil }
    // An empty argument is a real one, so empty pieces stay.
    let pieces = block[start...].split(separator: 0, omittingEmptySubsequences: false).map {
      String(bytes: $0, encoding: .utf8) ?? ""
    }
    let environment = pieces.dropFirst(count).compactMap { entry -> (String, String)? in
      guard let equals = entry.firstIndex(of: "=") else { return nil }
      return (String(entry[..<equals]), String(entry[entry.index(after: equals)...]))
    }
    return (Array(pieces.prefix(count)), Dictionary(environment) { first, _ in first })
  }
}
