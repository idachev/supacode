import Darwin
import Foundation

/// Asks a command-line model one question: the prompt goes in on stdin, the answer comes back on
/// stdout. The command runs in the user's login shell and an empty folder of its own.
nonisolated struct ModelCommandRunner: Sendable {
  /// Haiku through the owner's Claude login, with no tools, hooks or saved session.
  static let haiku =
    "exec claude -p --model haiku --safe-mode --tools '' --output-format text --no-session-persistence"

  /// In bytes. A longer prompt is refused.
  let maximumInput: Int
  /// In bytes. The rest of a longer answer is dropped.
  let maximumOutput: Int
  /// For the whole run, writing the prompt included.
  let timeout: Duration
  var clock: any Clock<Duration> = ContinuousClock()
  /// nil gives the command the app's own environment.
  var environment: [String: String]?

  /// Screen text as a JSON string, so a prompt can mark it as data.
  static func quoted(_ text: String) -> String {
    guard let data = try? JSONEncoder().encode(text) else { return "\"\"" }
    return String(decoding: data, as: UTF8.self)  // swiftlint:disable:this optional_data_string_conversion
  }

  /// nil when the command failed, ran out of time or was cancelled.
  @concurrent
  func run(command: String, prompt: String) async -> String? {
    guard prompt.utf8.count <= maximumInput else { return nil }
    let directory = FileManager.default.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    } catch { return nil }
    defer { try? FileManager.default.removeItem(at: directory) }

    let outputURL = directory.appending(path: "result")
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
      let output = try? FileHandle(forUpdating: outputURL)
    else { return nil }
    defer { try? output.close() }

    let process = Process()
    process.executableURL = URL(filePath: "/bin/zsh")
    process.arguments = ["-lc", #"export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "# + command]
    process.currentDirectoryURL = directory
    if let environment { process.environment = environment }
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let input = Pipe()
    process.standardInput = input
    guard await finishes(process, reading: prompt, from: input) else { return nil }

    guard (try? output.seek(toOffset: 0)) != nil, let data = try? output.read(upToCount: maximumOutput)
    else { return nil }
    return String(bytes: data, encoding: .utf8)
  }

  /// Asks the command to end and makes sure of it, so the next question never runs beside it.
  private func end(_ process: Process) async {
    guard process.isRunning else { return }
    process.terminate()
    let pid = process.processIdentifier
    // Its own task: the caller may be cancelled already, and then every wait here would return at once.
    await Task.detached {
      for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
      guard process.isRunning else { return }
      kill(pid, SIGKILL)
      for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    }.value
  }

  private func finishes(_ process: Process, reading prompt: String, from input: Pipe) async -> Bool {
    let writer = input.fileHandleForWriting
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return false }
    let exit = AsyncStream<Int32> { continuation in
      process.terminationHandler = { finished in
        continuation.yield(finished.terminationStatus)
        continuation.finish()
      }
    }
    guard (try? process.run()) != nil else { return false }
    // On a thread of its own: a command that never reads blocks this write until it is ended.
    DispatchQueue.global(qos: .userInitiated).async {
      try? writer.write(contentsOf: Data(prompt.utf8))
      try? writer.close()
    }
    let status = await withTaskGroup(of: Int32?.self) { group in
      group.addTask { await exit.first { _ in true } }
      group.addTask { [clock, timeout] in
        try? await clock.sleep(for: timeout)
        return nil
      }
      defer { group.cancelAll() }
      return await group.next() ?? nil
    }
    if status == nil { await end(process) }
    return status == 0
  }
}
