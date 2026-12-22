import Darwin
import Foundation

/// What one zmx session's processes say about its terminal.
nonisolated enum TerminalSessionReading: Equatable, Sendable {
  /// The session is not running, or its first process could not be read.
  case unavailable
  /// The session runs and no command is known to hold its terminal.
  case prompt
  /// Something the shell started holds the terminal and has not returned.
  /// `group` is its process group, so two polls can tell one long command from two short ones.
  case command(group: pid_t)
}

/// Reads who holds a session's terminal from the kernel's process table, so it
/// needs no shell integration, no agent hook and no live surface.
nonisolated enum TerminalSessionProbe {
  struct ProcessEntry: Equatable, Sendable {
    let pid: pid_t
    let parent: pid_t
    let group: pid_t
    /// The process group in the foreground of the process's terminal.
    let foregroundGroup: pid_t
  }

  /// `root` is the session's first process (`login`); the shell is its child.
  /// A background job leaves the shell in the foreground, so it reads as `prompt`,
  /// and so does a session started without `login`, whose shell is `root` itself.
  static func reading(root: pid_t, processes: [ProcessEntry]) -> TerminalSessionReading {
    guard let shell = processes.first(where: { $0.parent == root }), shell.foregroundGroup > 0,
      shell.foregroundGroup != shell.group
    else { return .prompt }
    return .command(group: shell.foregroundGroup)
  }

  /// Blocking: call it off the main actor.
  static func read(root: pid_t) -> TerminalSessionReading {
    guard let terminal = ZmxRemoteStream.controllingTerminal(pid: root) else { return .unavailable }
    return reading(root: root, processes: processes(on: terminal) ?? [])
  }

  /// The reading of a session by its zmx name. Blocking: call it off the main actor.
  static func read(sessionName: String) -> TerminalSessionReading {
    ZmxRemoteStream.sessionPID(socketPath: ZmxRemoteStream.socketPath(sessionName: sessionName)).map(read(root:))
      ?? .unavailable
  }

  /// The processes of the group that holds the terminal, its leader first; empty at the prompt.
  static func foregroundProcesses(root: pid_t, processes: [ProcessEntry]) -> [pid_t] {
    guard case .command(let group) = reading(root: root, processes: processes) else { return [] }
    let members = processes.filter { $0.group == group }.map(\.pid).sorted()
    return members.filter { $0 == group } + members.filter { $0 != group }
  }

  /// Whether the list tells who holds the terminal; without the shell it does not.
  static func hasShell(root: pid_t, processes: [ProcessEntry]) -> Bool {
    processes.contains { $0.parent == root && $0.foregroundGroup > 0 }
  }

  /// nil when the session's processes cannot be read. Blocking: call it off the main actor.
  static func foregroundProcesses(root: pid_t) -> [pid_t]? {
    guard let terminal = ZmxRemoteStream.controllingTerminal(pid: root), let processes = processes(on: terminal),
      hasShell(root: root, processes: processes)
    else { return nil }
    return foregroundProcesses(root: root, processes: processes)
  }

  /// nil when the kernel did not answer.
  private static func processes(on terminal: dev_t) -> [ProcessEntry]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, terminal]
    var length = 0
    guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
    let stride = MemoryLayout<kinfo_proc>.stride
    // Room for processes that start between the two calls.
    var buffer = [kinfo_proc](repeating: kinfo_proc(), count: length / stride + 16)
    length = buffer.count * stride
    guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
    return buffer.prefix(length / stride).map {
      ProcessEntry(
        pid: $0.kp_proc.p_pid, parent: $0.kp_eproc.e_ppid,
        group: $0.kp_eproc.e_pgid, foregroundGroup: $0.kp_eproc.e_tpgid)
    }
  }
}

/// Polls every terminal session of the open layouts, opened on the Mac or not.
@MainActor
final class TerminalSessionMonitor {
  static let pollInterval: Duration = .seconds(2)

  private var pollTask: Task<Void, Never>?

  nonisolated deinit {}

  /// `sessions` gives the zmx socket per content; `didRead` gets one reading for each.
  func start(
    sessions: @escaping @MainActor () -> [UUID: String],
    didRead: @escaping @MainActor ([UUID: TerminalSessionReading]) -> Void
  ) {
    guard pollTask == nil else { return }
    pollTask = Task { [weak self] in
      let clock = ContinuousClock()
      // Asking zmx for the pid opens a connection, so ask once per session.
      var roots: [UUID: pid_t] = [:]
      while !Task.isCancelled, self != nil {
        let sockets = sessions()
        let known = roots.filter { sockets[$0.key] != nil }
        let polled = await Task.detached(priority: .utility) { Self.poll(sockets, roots: known) }.value
        guard !Task.isCancelled else { return }
        roots = polled.roots
        didRead(polled.readings)
        do { try await clock.sleep(for: Self.pollInterval) } catch { return }
      }
    }
  }

  private nonisolated static func poll(
    _ sockets: [UUID: String], roots known: [UUID: pid_t]
  ) -> (readings: [UUID: TerminalSessionReading], roots: [UUID: pid_t]) {
    var readings: [UUID: TerminalSessionReading] = [:]
    var roots: [UUID: pid_t] = [:]
    for (id, socket) in sockets {
      readings[id] = .unavailable
      guard let root = known[id] ?? ZmxRemoteStream.sessionPID(socketPath: socket) else { continue }
      let reading = TerminalSessionProbe.read(root: root)
      readings[id] = reading
      // Forget an unreadable pid, so the next poll asks zmx again.
      if reading != .unavailable { roots[id] = root }
    }
    return (readings, roots)
  }
}
