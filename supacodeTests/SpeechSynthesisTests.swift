import Clocks
import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

nonisolated struct SpeechSynthesisTests {
  private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "speech-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    nonisolated deinit { try? FileManager.default.removeItem(at: url) }
  }

  // MARK: - Helper process

  /// A shell script that answers like `speak.py`. `$n` is how many times it was started.
  private func helper(
    _ folder: Folder, clock: any Clock<Duration> = ContinuousClock(), _ body: String
  ) -> SpeechHelper {
    let script = """
      echo x >> starts; n=$(wc -l < starts | tr -d ' ')
      echo '{"ready":true}'
      while read -r line; do
        id=$(printf '%s' "$line" | sed -E 's/.*"id":([0-9]+).*/\\1/')
        \(body)
      done
      """
    return SpeechHelper(
      launch: .init(
        executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], directory: folder.url,
        environment: ["PATH": "/usr/bin:/bin"]),
      clock: clock)
  }

  private func request(_ folder: Folder) -> SpeechHelper.Request {
    .init(
      script: SpeechScript(text: "Текст", speed: 1.5), start: SpeechCursor(), seconds: 1,
      output: folder.url.appending(path: "0.m4a"))
  }

  private func starts(_ folder: Folder) throws -> Int {
    try String(contentsOf: folder.url.appending(path: "starts"), encoding: .utf8).count(where: \.isNewline)
  }

  @Test func oneProcessAnswersManyRequests() async throws {
    let folder = Folder()
    let helper = helper(folder, #"echo "{\"id\":$id,\"seconds\":2.5,\"next\":[1,2]}""#)
    let expected = SpeechPartInfo(seconds: 2.5, next: SpeechCursor(block: 1, sentence: 2))
    #expect(try await helper.make(request(folder)) == expected)
    #expect(try await helper.make(request(folder)) == expected)
    #expect(try starts(folder) == 1)
  }

  @Test func aProcessThatDiesIsStartedAgainOnce() async throws {
    let folder = Folder()
    let once = helper(folder, #"[ "$n" = 1 ] && exit 1; echo "{\"id\":$id,\"seconds\":1,\"next\":null}""#)
    #expect(try await once.make(request(folder)) == SpeechPartInfo(seconds: 1, next: nil))
    #expect(try starts(folder) == 2)

    let other = Folder()
    await #expect(throws: SpeechHelper.Failure.process) { try await helper(other, "exit 1").make(request(other)) }
    #expect(try starts(other) == 2)
  }

  @Test func aProcessThatHangsIsKilled() async throws {
    let folder = Folder()
    let helper = helper(folder, clock: AnswerThenExpire(), "echo $$ >> pids; sleep 60")
    await #expect(throws: SpeechHelper.Failure.process) { try await helper.make(request(folder)) }
    let pids = try String(contentsOf: folder.url.appending(path: "pids"), encoding: .utf8).split(separator: "\n")
    #expect(!pids.isEmpty)
    for pid in pids.compactMap({ pid_t($0) }) {
      let deadline = ContinuousClock.now + .seconds(5)
      while kill(pid, 0) == 0, ContinuousClock.now < deadline { await Task.yield() }
      #expect(kill(pid, 0) == -1)
    }
  }

  @Test func aRefusedPartIsNotTriedAgain() async throws {
    let folder = Folder()
    let helper = helper(folder, #"echo "{\"id\":$id,\"error\":\"sentence\"}""#)
    await #expect(throws: SpeechHelper.Failure.refused) { try await helper.make(request(folder)) }
    #expect(try starts(folder) == 1)
  }

  /// Every sleep ends after a moment of real time, long enough for a script to start and answer.
  private struct AnswerThenExpire: Clock {
    typealias Instant = ContinuousClock.Instant
    var now: Instant { ContinuousClock.now }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
      try await ContinuousClock().sleep(for: .milliseconds(700))
    }
  }

  // MARK: - Cache

  @Test func aPartCountsOnlyWithItsInfo() throws {
    let root = Folder()
    let cache = SpeechCache(directory: root.url, voice: "a")
    let folder = try cache.folder(for: "text")
    try Data("sound".utf8).write(to: SpeechCache.sound(0, in: folder))
    #expect(SpeechCache.info(0, in: folder) == nil)
    let info = SpeechPartInfo(seconds: 1, next: nil)
    try SpeechCache.save(info, 0, in: folder)
    #expect(SpeechCache.info(0, in: folder) == info)
    #expect(try SpeechCache(directory: root.url, voice: "b").folder(for: "text") != folder)
    #expect(try cache.folder(for: SpeechScript(text: "text", speed: 1.5)) != folder)
    let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
    #expect(mode == 0o700)
  }

  @Test func oldTextsGoThenTheOldestAboveTheLimit() throws {
    let root = Folder()
    let cache = SpeechCache(directory: root.url, voice: "a")
    let now = Date.now
    for (name, days) in [("expired", 8.0), ("older", 2), ("newer", 1)] as [(SpeechScript, Double)] {
      let file = SpeechCache.sound(0, in: try cache.folder(for: name))
      try Data(count: 100).write(to: file)
      try FileManager.default.setAttributes(
        [.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: file.path)
    }
    func left() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: root.url.path).count }
    cache.trim(now: now)
    #expect(try left() == 2)
    cache.trim(now: now, maximumSize: 150)
    #expect(try left() == 1)
    #expect(FileManager.default.fileExists(atPath: SpeechCache.sound(0, in: try cache.folder(for: "newer")).path))
  }

  @Test func readingAPartKeepsItsTextFromBeingRemoved() async throws {
    let root = Folder()
    let cache = SpeechCache(directory: root.url, voice: "v")
    let synthesizer = synthesizer(root, FakeVoice())
    _ = try await synthesizer.part(0, of: "a", priority: .listener)
    let folder = try cache.folder(for: "a")
    let old = Date.now.addingTimeInterval(-SpeechCache.maximumAge - 60)
    for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
      try FileManager.default.setAttributes(
        [.modificationDate: old], ofItemAtPath: folder.appending(path: file).path)
    }
    _ = try await synthesizer.part(0, of: "a", priority: .listener)
    cache.trim()
    #expect(SpeechCache.info(0, in: folder) != nil)
  }

  // MARK: - Synthesizer

  /// Speaks a text of `parts` parts and notes what it was asked for.
  private struct FakeVoice: Sendable {
    let asked = LockIsolated<[String]>([])
    var parts = 3
    var gate: AsyncStream<Void>?
    var failsAt: Int?

    func speak(_ request: SpeechHelper.Request) async throws -> SpeechPartInfo {
      asked.withValue { $0.append("\(request.script.text)\(request.start.block)") }
      if let gate { for await _ in gate { break } }
      if request.start.block == failsAt { throw SpeechHelper.Failure.refused }
      try Data("sound".utf8).write(to: request.output)
      let next = request.start.block + 1
      return SpeechPartInfo(seconds: 1, next: next < parts ? SpeechCursor(block: next) : nil)
    }
  }

  private func synthesizer(_ root: Folder, _ voice: FakeVoice) -> SpeechSynthesizer {
    SpeechSynthesizer(cache: SpeechCache(directory: root.url, voice: "v")) { try await voice.speak($0) }
  }

  @Test func partsAreMadeInOrderAndKept() async throws {
    let root = Folder()
    let voice = FakeVoice()
    let synthesizer = synthesizer(root, voice)
    let last = try await synthesizer.part(2, of: "a", priority: .listener)
    #expect(last?.isLast == true)
    #expect(try await synthesizer.part(0, of: "a", priority: .listener)?.isLast == false)
    #expect(voice.asked.value == ["a0", "a1", "a2"])
    await #expect(throws: SpeechError.invalid("no such part")) {
      try await synthesizer.part(3, of: "a", priority: .listener)
    }
  }

  @Test func equalRequestsShareTheWork() async throws {
    let root = Folder()
    let voice = FakeVoice()
    let synthesizer = synthesizer(root, voice)
    async let first = synthesizer.part(0, of: "a", priority: .listener)
    async let second = synthesizer.part(0, of: "a", priority: .preparation)
    #expect(try await first == second)
    #expect(voice.asked.value == ["a0"])
  }

  @Test func aListenerGoesBeforePreparationAndAStaleOneIsDropped() async throws {
    let root = Folder()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    var voice = FakeVoice()
    voice.gate = gate
    let synthesizer = synthesizer(root, voice)
    let running = Task { try await synthesizer.part(0, of: "a", priority: .preparation) }
    while voice.asked.value.isEmpty { await Task.yield() }
    let stale = Task { try await synthesizer.part(0, of: "b", priority: .preparation) { false } }
    await Task.megaYield()
    let listener = Task { try await synthesizer.part(0, of: "c", priority: .listener) }
    await Task.megaYield()
    open.finish()
    _ = try await (running.value, listener.value)
    #expect(try await stale.value == nil)
    #expect(voice.asked.value == ["a0", "c0"])
  }

  @Test func aRequestForTheEndDoesNotHoldUpAnotherListener() async throws {
    let root = Folder()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    var voice = FakeVoice()
    voice.gate = gate
    let synthesizer = synthesizer(root, voice)
    let far = Task { try await synthesizer.part(2, of: "a", priority: .listener) }
    while voice.asked.value.isEmpty { await Task.yield() }
    let other = Task { try await synthesizer.part(0, of: "b", priority: .listener) }
    await Task.megaYield()
    open.finish()
    _ = try await (far.value, other.value)
    #expect(voice.asked.value.prefix(2) == ["a0", "b0"])
  }

  @Test func aFailedPartIsReportedAndNotKept() async throws {
    let root = Folder()
    var voice = FakeVoice()
    voice.failsAt = 1
    let synthesizer = synthesizer(root, voice)
    #expect(try await synthesizer.part(0, of: "a", priority: .listener) != nil)
    for _ in 1...2 {
      await #expect(throws: SpeechError.synthesis) { try await synthesizer.part(1, of: "a", priority: .listener) }
    }
    #expect(voice.asked.value == ["a0", "a1", "a1"])
  }
}

nonisolated extension SpeechScript: ExpressibleByStringLiteral {
  public init(stringLiteral text: String) {
    self.init(text: text, speed: 1)
  }
}
