import Darwin
import Foundation
import SupacodeSettingsShared

nonisolated private let helperLogger = SupaLogger("Speech")

/// What the voice reads and how fast; two paces of one text are two sounds.
nonisolated struct SpeechScript: Equatable, Sendable {
  let text: String
  /// 1 is the voice's own pace.
  let speed: Double
}

/// Where a part of a text begins: a block (a line of the text) and a sentence in it.
nonisolated struct SpeechCursor: Codable, Equatable, Sendable {
  var block = 0
  var sentence = 0
}

/// One part the voice made.
nonisolated struct SpeechPartInfo: Codable, Equatable, Sendable {
  let seconds: Double
  /// Where the next part begins; nil after the last one.
  let next: SpeechCursor?
}

/// The process that speaks (`Resources/speech/speak.py`): started on the first need, stopped after
/// `idleLimit`, killed when it does not answer in time.
actor SpeechHelper {
  nonisolated struct Launch: Equatable, Sendable {
    let executable: URL
    let arguments: [String]
    let directory: URL
    let environment: [String: String]
  }

  nonisolated struct Request: Equatable, Sendable {
    let script: SpeechScript
    let start: SpeechCursor
    /// The sound to aim at; a part ends with the sentence that passes it.
    let seconds: Double
    let output: URL
  }

  nonisolated enum Failure: Error, Equatable {
    /// The process did not start, died or did not answer in time.
    case process
    /// The process answered that it cannot make this part.
    case refused
  }

  static let answerLimit: Duration = .seconds(20)
  static let idleLimit: Duration = .seconds(600)

  private let launch: Launch
  private let clock: any Clock<Duration>
  private var connection: SpeechHelperConnection?
  private var idle: Task<Void, Never>?
  private var lastID = 0

  init(launch: Launch, clock: any Clock<Duration> = ContinuousClock()) {
    self.launch = launch
    self.clock = clock
  }

  deinit {
    idle?.cancel()
    connection?.kill()
  }

  /// Makes one part. The caller sends one request at a time. A process that dies or hangs is
  /// replaced once.
  func make(_ request: Request) async throws -> SpeechPartInfo {
    idle?.cancel()
    defer { stopWhenIdle() }
    do {
      return try await attempt(request)
    } catch Failure.process {
      helperLogger.warning("voice helper failed, starting it again")
      return try await attempt(request)
    }
  }

  func stop() {
    connection?.kill()
    connection = nil
  }

  private func attempt(_ request: Request) async throws -> SpeechPartInfo {
    do {
      let connection = try await connected()
      lastID += 1
      let wire = WireRequest(
        id: lastID, text: request.script.text, block: request.start.block, sentence: request.start.sentence,
        speed: request.script.speed, seconds: request.seconds, out: request.output.path)
      connection.send(try JSONEncoder().encode(wire))
      let line = try await line(from: connection)
      let answer = try? JSONDecoder().decode(WireAnswer.self, from: line)
      guard let answer, answer.id == lastID else { throw Failure.process }
      if let error = answer.error {
        helperLogger.warning("voice helper refused a part, error: \(error)")
        throw Failure.refused
      }
      guard let seconds = answer.seconds, answer.next == nil || answer.next?.count == 2 else { throw Failure.process }
      return SpeechPartInfo(
        seconds: seconds, next: answer.next.map { SpeechCursor(block: $0[0], sentence: $0[1]) })
    } catch Failure.refused {
      throw Failure.refused
    } catch {
      stop()
      throw Failure.process
    }
  }

  private func connected() async throws -> SpeechHelperConnection {
    if let connection, connection.isRunning { return connection }
    let connection = try SpeechHelperConnection(launch: launch)
    self.connection = connection
    // Its first line says that the model is loaded.
    _ = try await line(from: connection)
    helperLogger.info("voice helper started")
    return connection
  }

  private func line(from connection: SpeechHelperConnection) async throws -> Data {
    let clock = clock
    return try await withThrowingTaskGroup(of: Data?.self) { group in
      group.addTask { await connection.lines.first { _ in true } }
      group.addTask {
        try await clock.sleep(for: Self.answerLimit)
        return nil
      }
      defer { group.cancelAll() }
      guard let line = try await group.next() ?? nil else { throw Failure.process }
      return line
    }
  }

  private func stopWhenIdle() {
    let clock = clock
    idle?.cancel()
    idle = Task { [weak self] in
      do { try await clock.sleep(for: Self.idleLimit) } catch { return }
      await self?.stop()
    }
  }

  private nonisolated struct WireRequest: Encodable {
    let id: Int
    let text: String
    let block: Int
    let sentence: Int
    let speed: Double
    let seconds: Double
    let out: String
  }

  private nonisolated struct WireAnswer: Decodable {
    let id: Int
    let seconds: Double?
    let next: [Int]?
    let error: String?
  }
}

/// The running process and its pipes. A line of its stdout is one element of `lines`.
nonisolated private final class SpeechHelperConnection: Sendable {
  let lines: AsyncStream<Data>
  private let process: Process
  private let writer: FileHandle
  private let writes = DispatchQueue(label: "app.supabit.supacode.speech-helper")

  init(launch: SpeechHelper.Launch) throws {
    process = Process()
    process.executableURL = launch.executable
    process.arguments = launch.arguments
    process.currentDirectoryURL = launch.directory
    process.environment = launch.environment
    // Someone listens, also while the app itself is in the background.
    process.qualityOfService = .userInitiated
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    // Not logged: a library's warning may quote the text.
    process.standardError = FileHandle.nullDevice
    writer = input.fileHandleForWriting
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
    self.lines = lines
    let reader = output.fileHandleForReading
    try process.run()
    Thread.detachNewThread {
      var pending = Data()
      while case let chunk = reader.availableData, !chunk.isEmpty {
        pending.append(chunk)
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
          continuation.yield(Data(pending[..<newline]))
          pending = Data(pending[(newline + 1)...])
        }
      }
      continuation.finish()
    }
  }

  var isRunning: Bool { process.isRunning }

  func send(_ line: Data) {
    // Off the caller: a process that stopped reading would block the write.
    writes.async { [writer] in try? writer.write(contentsOf: line + Data("\n".utf8)) }
  }

  func kill() {
    guard process.isRunning else { return }
    // The group first: it is the helper's own once it runs, with the converter in it.
    Darwin.kill(-process.processIdentifier, SIGKILL)
    Darwin.kill(process.processIdentifier, SIGKILL)
  }
}
