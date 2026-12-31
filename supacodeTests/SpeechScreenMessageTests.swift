import Clocks
import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

nonisolated struct SpeechScreenMessageTests {
  private static let screen = """
    > do it
    ⏺ I changed two files
      and ran the tests.

    │ > input            │
    ? for shortcuts
    """

  private func find(_ answer: String?) async -> String? {
    await ScreenMessage.find(screen: Self.screen) { _ in answer }
  }

  @Test func theNamedRowsAreCutFromTheScreen() async {
    #expect(await find("2-3\n") == "I changed two files\nand ran the tests.")
    #expect(await find("5 - 5") == "> input")
  }

  @Test(arguments: ["NONE", "", "2-9", "3-2", "0-1", "2", "Rows 2-3", "2-3\nI changed", "99999-99999"])
  func anyOtherAnswerIsRefused(answer: String) async {
    #expect(await find(answer) == nil)
  }

  @Test func aFailedOrUselessAnswerGivesNothing() async {
    #expect(await find(nil) == nil)
    #expect(await find("4-4") == nil)
  }

  @Test func onlyTheEndOfTheScreenIsSentAsData() async {
    let sent = LockIsolated("")
    let rows = (1...400).map { "row \($0)" }.joined(separator: "\n")
    _ = await ScreenMessage.find(screen: rows + "\n\n\n") { prompt in
      sent.setValue(prompt)
      return nil
    }
    #expect(!sent.value.contains("row 250\\n"))
    #expect(sent.value.contains("1: row 251\\n"))
    #expect(sent.value.contains("150: row 400"))
  }

  @Test func anEmptyScreenNeverReachesTheModel() async {
    let found = await ScreenMessage.find(screen: "\n  \n") { _ in
      Issue.record("asked the model")
      return "1-1"
    }
    #expect(found == nil)
  }

  // MARK: - The command

  /// Runs out once the file exists, so a slow start of the shell under load does not count.
  private struct FileClock: Clock {
    typealias Instant = ContinuousClock.Instant
    let file: URL
    /// Waits here between the start of the command and the end of the time.
    var whenStarted: @Sendable () async -> Void = {}
    var now: Instant { ContinuousClock.now }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
      while !FileManager.default.fileExists(atPath: file.path) {
        try Task.checkCancellation()
        await Task.yield()
      }
      await whenStarted()
    }
  }

  private func runner(
    input: Int = 1 << 20, output: Int = 1 << 20, clock: any Clock<Duration> = ContinuousClock()
  ) -> ModelCommandRunner {
    ModelCommandRunner(
      maximumInput: input, maximumOutput: output, timeout: .seconds(120), clock: clock,
      // Not the owner's shell profile: macOS may ask before a new build of the app reads what it loads.
      environment: ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "ZDOTDIR": "/var/empty"])
  }

  @Test func aLongPromptGoesInAndTheAnswerIsCut() async {
    let prompt = String(repeating: "дълъг ред\n", count: 20_000)
    #expect(await runner().run(command: "cat", prompt: prompt) == prompt)
    #expect(await runner(output: 4).run(command: "cat", prompt: "abcdefgh") == "abcd")
    #expect(await runner(input: 4).run(command: "cat", prompt: "abcdefgh") == nil)
    #expect(await runner().run(command: "exit 3", prompt: "x") == nil)
  }

  /// A command that says it started, never reads its input and ignores the polite signal.
  /// It ends with the test process, so a crashed run leaves no loop behind.
  private static func deafCommand(_ file: URL) -> String {
    "trap '' TERM; echo $$ > '\(file.path).new'; mv '\(file.path).new' '\(file.path)'; "
      + "while kill -0 $PPID 2>/dev/null; do sleep 0.1; done"
  }

  @Test(.timeLimit(.minutes(2))) @MainActor func theMainActorStaysFreeWhileACommandDoesNotRead() async {
    let file = FileManager.default.temporaryDirectory.appending(path: "runner-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (released, release) = AsyncStream.makeStream(of: Void.self)
    let clock = FileClock(file: file) {
      start.finish()
      for await _ in released {}
    }
    let run = Task {
      await runner(clock: clock).run(
        command: Self.deafCommand(file), prompt: String(repeating: "x", count: 1 << 19))
    }
    // Only a free main actor gets past this line, and the command ends only after it.
    for await _ in started {}
    release.finish()
    #expect(await run.value == nil)
  }

  @Test(.timeLimit(.minutes(2))) func aCommandThatNeverReadsIsEnded() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "runner-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let prompt = String(repeating: "x", count: 1 << 19)
    #expect(await runner(clock: FileClock(file: file)).run(command: Self.deafCommand(file), prompt: prompt) == nil)
    let pid = try #require(pid_t(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines)))
    #expect(kill(pid, 0) == -1)
  }
}
