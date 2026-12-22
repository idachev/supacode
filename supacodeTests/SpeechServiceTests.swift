import Clocks
import ConcurrencyExtras
import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

@MainActor
struct SpeechServiceTests {
  private static let sessionID = "22222222-2222-4222-8222-222222222222"

  /// A home with one Claude transcript, an installed voice that is never started, and its cache.
  private final class Fixture {
    let root = URL(filePath: "/private" + FileManager.default.temporaryDirectory.path).appending(
      path: "speech-service-\(UUID().uuidString)", directoryHint: .isDirectory)
    let contentID = UUID()
    let asked = LockIsolated(0)
    let described = LockIsolated(0)
    let gate = LockIsolated<AsyncStream<Void>?>(nil)
    let describeGate = LockIsolated<AsyncStream<Void>?>(nil)
    let screenText = LockIsolated<String?>(nil)
    var hasAgent = true
    var isOnSSHHost = false
    var options = SpeechService.Options(prepares: true, readsScreen: true, describesBlocks: true, speed: 1.5)

    nonisolated deinit { try? FileManager.default.removeItem(at: root) }

    /// The stand-in for Python answers every request with one whole part, and notes each.
    var voiceStarts: Int {
      let notes = try? String(contentsOf: root.appending(path: "asked"), encoding: .utf8)
      return notes?.count(where: \.isNewline) ?? 0
    }

    var installation: SpeechInstallation {
      SpeechInstallation(root: root.appending(path: "speech"), resources: root.appending(path: "resources"))
    }

    func write(_ lines: [String]) throws {
      let folder = root.appending(path: ".claude/projects/-work", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try (lines.joined(separator: "\n") + "\n").write(
        to: folder.appending(path: "\(sessionID).jsonl"), atomically: true, encoding: .utf8)
    }

    func service(installed: Bool = true, screen: String? = "⏺ От екрана\n", answer: String? = "1-1") throws
      -> SpeechService
    {
      if installed {
        let model = SpeechInstallation.model(in: installation.directory)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        for file in SpeechInstallation.files { try Data().write(to: model.appending(path: file.name)) }
        let python = SpeechInstallation.python(in: installation.directory)
        try FileManager.default.createDirectory(
          at: python.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
          #!/bin/sh
          echo '{"ready":true}'
          while read -r line; do
            echo x >> '\(root.path)/asked'
            id=$(printf '%s' "$line" | sed -E 's/.*"id":([0-9]+).*/\\1/')
            out=$(printf '%s' "$line" | sed -E 's/.*"out":"([^"]*)".*/\\1/; s#\\\\/#/#g')
            echo sound > "$out"
            echo "{\\"id\\":$id,\\"seconds\\":1,\\"next\\":null}"
          done
          """
        try script.write(to: python, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
      }
      let voice = SpeechVoice(installation: installation, cacheDirectory: root.appending(path: "cache"))
      let reader = SpeechMessageReader(
        locator: AgentSessionLocator(home: root), terminal: { _ in .prompt },
        screen: { [screenText] _ in screenText.value ?? screen },
        model: { [asked, gate] _ in
          asked.withValue { $0 += 1 }
          if let gate = gate.value { for await _ in gate { break } }
          return answer
        })
      let target: (UUID) -> SpeechTarget? = { [weak self] id in
        guard let self, id == contentID else { return nil }
        return SpeechTarget(
          contentID: id, record: AgentSessionRecord(agent: "claude", sessionID: sessionID), isOnSSHHost: isOnSSHHost,
          hasAgent: hasAgent)
      }
      let narrator = MessageNarrator { [described, describeGate] _ in
        described.withValue { $0 += 1 }
        if let gate = describeGate.value { for await _ in gate { break } }
        return #"{"1": "Тук има код, който изтрива папка."}"#
      }
      return SpeechService(
        voice: voice, reader: reader, narrator: narrator, options: { [self] in options }, target: target)
    }
  }

  private static let prompt = #"{"type":"user","uuid":"u1","message":{"content":"go"}}"#
  private static let answer = """
    {"type":"assistant","uuid":"u2","parentUuid":"u1","message":{"id":"m1","stop_reason":"end_turn",\
    "content":[{"type":"text","text":"**Готово**"}]}}
    """

  @Test func theTranscriptIsReadAndTheScreenIsNotAsked() async throws {
    let fixture = Fixture()
    try fixture.write([Self.prompt, Self.answer])
    let message = try await fixture.service().message(of: fixture.contentID)
    #expect(
      message
        == SpokenMessage(
          id: "\(Self.sessionID):m1", script: SpeechScript(text: "Готово.", speed: 1.5), source: .transcript))
    #expect(fixture.asked.value == 0)
  }

  private static let codeAnswer = """
    {"type":"assistant","uuid":"u2","parentUuid":"u1","message":{"id":"m1","stop_reason":"end_turn",\
    "content":[{"type":"text","text":"Готово.\\n```\\nrm -r x\\n```"}]}}
    """

  @Test func codeIsDescribedUnlessTheSettingIsOff() async throws {
    let fixture = Fixture()
    try fixture.write([Self.prompt, Self.codeAnswer])
    let service = try fixture.service()
    #expect(
      try await service.message(of: fixture.contentID).script.text == "Готово.\nТук има код, който изтрива папка.")
    fixture.options.describesBlocks = false
    #expect(try await service.message(of: fixture.contentID).script.text == "Готово.\nИма код.")
    #expect(fixture.described.value == 1)
  }

  @Test func aTranscriptWithoutTextOrThatCannotBeReadNeverStartsTheScreen() async throws {
    let fixture = Fixture()
    let service = try fixture.service()
    await #expect(throws: SpeechError.noMessage) { try await service.message(of: fixture.contentID) }
    try fixture.write([Self.prompt])
    await #expect(throws: SpeechError.noMessage) { try await service.message(of: fixture.contentID) }
    try fixture.write(["broken", "broken"])
    await #expect(throws: SpeechError.transcriptUnreadable) { try await service.message(of: fixture.contentID) }
    #expect(fixture.asked.value == 0)
  }

  @Test func anSSHTerminalIsReadFromItsScreen() async throws {
    let fixture = Fixture()
    fixture.isOnSSHHost = true
    try fixture.write([Self.prompt, Self.answer])
    let message = try await fixture.service().message(of: fixture.contentID)
    #expect(message.script.text == "От екрана.")
    #expect(message.source == .screen)
    await #expect(throws: SpeechError.messageNotFound) {
      try await fixture.service(answer: "NONE").message(of: fixture.contentID)
    }
    await #expect(throws: SpeechError.messageNotFound) {
      try await fixture.service(screen: nil).message(of: fixture.contentID)
    }
  }

  @Test func theScreenStaysHereWithoutAnAgentOrWithTheSettingOff() async throws {
    let fixture = Fixture()
    fixture.isOnSSHHost = true
    fixture.hasAgent = false
    let service = try fixture.service()
    await #expect(throws: SpeechError.messageNotFound) { try await service.message(of: fixture.contentID) }
    fixture.hasAgent = true
    fixture.options.readsScreen = false
    await #expect(throws: SpeechError.messageNotFound) { try await service.message(of: fixture.contentID) }
    #expect(fixture.asked.value == 0)
  }

  @Test func equalRequestsShareOneSearch() async throws {
    let fixture = Fixture()
    fixture.isOnSSHHost = true
    let service = try fixture.service()
    async let first = service.message(of: fixture.contentID)
    async let second = service.message(of: fixture.contentID)
    #expect(try await first == second)
    #expect(fixture.asked.value == 1)
  }

  @Test func aRequestDuringAnotherSeesTheNewerMessage() async throws {
    let fixture = Fixture()
    try fixture.write([Self.prompt, Self.codeAnswer])
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    fixture.describeGate.setValue(gate)
    let service = try fixture.service()
    let first = Task { try await service.message(of: fixture.contentID) }
    while fixture.described.value == 0 { await Task.yield() }
    try fixture.write([Self.prompt, Self.answer])
    #expect(try await service.message(of: fixture.contentID).script.text == "Готово.")
    open.finish()
    #expect(try await first.value.script.text.contains("изтрива папка"))
  }

  @Test func aScreenQuestionGivenUpWhileItWaitsIsNotAsked() async throws {
    let fixture = Fixture()
    fixture.isOnSSHHost = true
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    fixture.gate.setValue(gate)
    let service = try fixture.service()
    let first = Task { try await service.message(of: fixture.contentID) }
    while fixture.asked.value == 0 { await Task.yield() }
    fixture.screenText.setValue("Друг екран")
    let second = Task { try await service.message(of: fixture.contentID) }
    await Task.megaYield()
    second.cancel()
    await Task.megaYield()
    open.finish()
    _ = try await first.value
    await #expect(throws: SpeechError.messageNotFound) { try await second.value }
    #expect(fixture.asked.value == 1)
  }

  @Test func anInstallationWithAMissingFileIsNotReady() throws {
    let fixture = Fixture()
    _ = try fixture.service()
    #expect(fixture.installation.isInstalled)
    let model = SpeechInstallation.model(in: fixture.installation.directory)
    try FileManager.default.removeItem(at: model.appending(path: SpeechInstallation.package.name))
    #expect(SpeechVoice(installation: fixture.installation).state == .notInstalled)
  }

  @Test func withoutAVoiceOrATerminalThereIsAnError() async throws {
    let fixture = Fixture()
    let missing = try fixture.service(installed: false)
    await #expect(throws: SpeechError.notInstalled) { try await missing.message(of: fixture.contentID) }
    let service = try fixture.service()
    await #expect(throws: SpeechError.invalid("no such terminal")) { try await service.message(of: UUID()) }
    await #expect(throws: SpeechError.invalid("no such part")) { try await service.part(-1, of: "a") }
  }

  @Test(arguments: [(0.2, 1.0), (1.651, 1.65), (1.0, 1.0), (9, 2.0), (.nan, 1.65)])
  func theSpeedStaysInItsRangeOnAWholeStep(chosen: Double, kept: Double) throws {
    #expect(GlobalSettings.normalizedSpeechSpeed(chosen) == kept)
    #expect(GlobalSettings.default.speechSpeed == 1.65)
  }

  @Test func aMessageIsPreparedAgainForAnotherSpeed() async throws {
    let fixture = Fixture()
    try fixture.write([Self.prompt, Self.codeAnswer])
    let service = try fixture.service()
    await service.prepare(fixture.contentID)
    await service.prepare(fixture.contentID)
    #expect(fixture.voiceStarts == 1)
    fixture.options.speed = 1.25
    await service.prepare(fixture.contentID)
    #expect(fixture.voiceStarts == 2)
  }

  // MARK: - Install

  private func installer(
    _ fixture: Fixture, tool: URL = URL(filePath: "/bin/ls"), content: String = "wrong", speaks: Bool = true
  ) -> SpeechInstaller {
    SpeechInstaller(
      installation: fixture.installation, uvCandidates: [tool],
      download: { _ in
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try content.write(to: file, atomically: true, encoding: .utf8)
        return file
      },
      run: { _, _, _ in },
      speak: { _, _ in if !speaks { throw SpeechHelper.Failure.process } })
  }

  @Test func aWrongDownloadInstallsNothing() async throws {
    let fixture = Fixture()
    let voice = SpeechVoice(installation: fixture.installation, installer: installer(fixture))
    #expect(voice.state == .notInstalled)
    await voice.install()
    guard case .failed(let reason) = voice.state else {
      Issue.record("expected a failure, got \(voice.state)")
      return
    }
    #expect(reason.contains("not the expected one"))
    #expect(!fixture.installation.isInstalled)
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.installation.root.path).isEmpty)
  }

  @Test func withoutUvTheReasonSaysHowToGetIt() async throws {
    let fixture = Fixture()
    let voice = SpeechVoice(
      installation: fixture.installation, installer: installer(fixture, tool: URL(filePath: "/nonexistent/uv")))
    await voice.install()
    #expect(voice.state == .failed("uv is missing on the Mac; install it with: brew install uv"))
  }

  @Test func theVoiceProcessGetsACleanEnvironment() {
    let fixture = Fixture()
    let launch = fixture.installation.launch(in: fixture.installation.directory)
    #expect(Set(launch.environment.keys) == ["HOME", "TMPDIR", "LANG", "PATH"])
    #expect(launch.arguments.first == "-I")
  }
}
