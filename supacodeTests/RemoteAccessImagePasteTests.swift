import Clocks
import ConcurrencyExtras
import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

/// `image.paste`: the host saves the image and pastes its path into the
/// attached terminal, or refuses it without typing anything.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemoteAccessImagePasteTests {
  private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("png".utf8)
  private static let byteLimit = 2 * 1024 * 1024

  /// A phone attached to the first tab, with images saved under a temporary directory.
  private struct Phone {
    let harness: RemoteRouterHarness
    let log: RemoteFrameLog
    let stream: FakeRemoteStream
    let directory: URL

    var contentID: UUID { harness.contents[0] }
    var savedFiles: [String] {
      (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }
    /// Everything typed into the terminal.
    var typed: String { String(bytes: stream.sent.value.flatMap(\.self), encoding: .utf8) ?? "" }

    @MainActor func paste(_ data: Data, id: Int = 11) {
      let base64 = data.base64EncodedString()
      harness.send(
        "phone-1",
        #"{"t":"image.paste","id":\#(id),"contentId":"\#(contentID.uuidString)","b64":"\#(base64)"}"#)
    }

    /// Hands terminal output to the router and waits until the phone got it.
    @MainActor func emit(_ event: ZmxRemoteStream.Event) async {
      let before = log.messages(ofType: "out").count
      stream.emit(event)
      #expect(await RemoteRouterTestSupport.settle { log.messages(ofType: "out").count > before })
    }

    /// Puts a folder in the image directory, which it creates.
    func makeFolder(_ name: String, modified: Date) throws {
      let folder = directory.appending(path: name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try setModified(modified, of: folder)
    }

    func makeFile(_ name: String, modified: Date) throws {
      let file = directory.appending(path: name)
      try Data("old".utf8).write(to: file)
      try setModified(modified, of: file)
    }

    private func setModified(_ date: Date, of item: URL) throws {
      try FileManager.default.setAttributes(
        [.modificationDate: date], ofItemAtPath: item.path(percentEncoded: false))
    }

    func end() {
      try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }
  }

  private static func attachedPhone(
    folder: String = "images", host: RemoteHost? = nil, now: Date = Date()
  ) async throws -> Phone {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "image-paste-\(UUID().uuidString)", directoryHint: .isDirectory)
      .appending(path: folder, directoryHint: .isDirectory)
    let harness = RemoteRouterHarness(
      clock: TestClock(), host: host, imageStore: RemoteImageStore(directory: directory, now: { now }))
    let log = harness.openPhone("phone-1")
    harness.send("phone-1", #"{"t":"attach","id":1,"contentId":"\#(harness.contents[0].uuidString)"}"#)
    #expect(await RemoteRouterTestSupport.settle { !log.messages(ofType: "attached").isEmpty })
    let stream = try #require(harness.streams(of: harness.contents[0]).first)
    return Phone(harness: harness, log: log, stream: stream, directory: directory)
  }

  private static func addAgent(to phone: Phone) throws {
    let chrome = try #require(phone.harness.registerTerminal(phone.contentID).chrome as? TerminalTabChrome)
    chrome.agents = [.init(agent: .claude, activity: .idle)]
  }

  /// The only error the phone got is `error`, names the request
  /// and the terminal, and left nothing typed and nothing on disk.
  private static func expectRefused(
    _ phone: Phone, _ error: (code: String, message: String), sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let errors = phone.log.messages(ofType: "error")
    #expect(errors.count == 1, sourceLocation: sourceLocation)
    #expect(errors.first?["id"] as? Int == 11, sourceLocation: sourceLocation)
    #expect(errors.first?["code"] as? String == error.code, sourceLocation: sourceLocation)
    #expect(errors.first?["message"] as? String == error.message, sourceLocation: sourceLocation)
    #expect(errors.first?["contentId"] as? String == phone.contentID.uuidString, sourceLocation: sourceLocation)
    #expect(phone.log.messages(ofType: "image.paste").isEmpty, sourceLocation: sourceLocation)
    #expect(phone.stream.sent.value.isEmpty, sourceLocation: sourceLocation)
    #expect(phone.savedFiles.isEmpty, sourceLocation: sourceLocation)
  }

  // MARK: - Paste

  @Test func aProgramThatTurnedBracketedPasteOnGetsOne() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    await phone.emit(.snapshot(Array("\u{1B}[?2004hcodex".utf8)))
    phone.paste(Self.png)
    #expect(phone.typed.hasPrefix("\u{1B}[200~/"))
    #expect(phone.typed.hasSuffix(".png\u{1B}[201~"))
  }

  @Test func aProgramThatTurnedBracketedPasteOffGetsThePlainPath() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    try Self.addAgent(to: phone)
    await phone.emit(.snapshot(Array("\u{1B}[?2004hprompt".utf8)))
    await phone.emit(.output(Array("\u{1B}[?2004lvi".utf8)))
    phone.paste(Self.png)
    #expect(phone.typed.hasPrefix("/"))
    #expect(phone.typed.hasSuffix(".png"))
  }

  @Test func theModeSurvivesOutputThatDoesNotNameIt() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    await phone.emit(.snapshot(Array("prompt\u{1B}[?20".utf8)))
    await phone.emit(.output(Array("04h".utf8)))
    await phone.emit(.output(Array("more text".utf8)))
    phone.paste(Self.png)
    #expect(phone.typed.hasPrefix("\u{1B}[200~/"))
  }

  @Test func anEmptyFirstScreenLeavesTheModeUnknown() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    try Self.addAgent(to: phone)
    phone.stream.emit(.snapshot([]))
    // The phone gets no frame for it; once the pump takes the next event, it is done with this one.
    phone.stream.hold(.closed)
    phone.stream.emit(.closed(reason: "test"))
    await phone.stream.heldTaken()
    defer { phone.stream.releaseHeld() }
    phone.paste(Self.png)
    #expect(phone.typed.hasPrefix("\u{1B}[200~/"))
  }

  @Test func bracketedPasteModeFollowsTheOutput() {
    var mode = BracketedPasteMode()
    func isOn(after text: String) -> Bool {
      mode.consume(Array(text.utf8))
      return mode.isOn
    }
    #expect(!isOn(after: "plain ?2004h text"))
    #expect(!isOn(after: "\u{1B}[2004h\u{1B}[?12004h\u{1B}[?1006h"))
    // One sequence cut between two chunks.
    #expect(!isOn(after: "\u{1B}[?20"))
    #expect(isOn(after: "04h"))
    #expect(isOn(after: "\u{1B}[?1006;25l"))
    #expect(!isOn(after: "\u{1B}[?1006;2004l"))
    #expect(isOn(after: "\u{1B}\u{1B}[?1049;2004h"))
    // A full reset of the terminal.
    #expect(!isOn(after: "\u{1B}c"))
  }

  // Before the first screen arrives, whether an agent runs decides.

  @Test func anAgentGetsThePathAsABracketedPaste() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    try Self.addAgent(to: phone)
    phone.paste(Self.png)
    let name = try #require(phone.savedFiles.first)
    let file = phone.directory.appending(path: name)
    #expect(phone.savedFiles.count == 1)
    #expect(name.hasSuffix(".png"))
    #expect(try Data(contentsOf: file) == Self.png)
    #expect(phone.typed == "\u{1B}[200~\(file.path(percentEncoded: false))\u{1B}[201~")
    let reply = try #require(phone.log.messages(ofType: "image.paste").first)
    #expect(reply["id"] as? Int == 11)
    #expect(reply["contentId"] as? String == phone.contentID.uuidString)
    #expect(phone.log.messages(ofType: "error").isEmpty)
  }

  /// No hook reported the agent; the host recognised it from its waiting
  /// screen, and `list` shows it to the phone.
  @Test func anAgentSeenOnlyOnTheScreenGetsABracketedPaste() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    let reminders = phone.harness.terminalManager.agentInputReminders
    let waiting = AgentInputReminderMonitor.Terminal(
      worktreeID: phone.harness.worktreeID, title: "Tab",
      screen: "Do you want to proceed?\n❯ 1. Yes\n2. No\nEsc to cancel", zmxSocket: nil, agentHint: nil)
    reminders.start(snapshot: { (terminals: [phone.contentID: waiting], delay: .zero) }, didScan: {})
    defer { reminders.stop() }
    #expect(await RemoteRouterTestSupport.settle { reminders.ready[phone.contentID] != nil })
    phone.paste(Self.png)
    #expect(phone.typed.hasPrefix("\u{1B}[200~"))
    #expect(phone.typed.hasSuffix("\u{1B}[201~"))
  }

  @Test func aTerminalWithoutAnAgentGetsThePlainPath() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Self.png)
    let name = try #require(phone.savedFiles.first)
    #expect(phone.typed == phone.directory.appending(path: name).path(percentEncoded: false))
  }

  @Test func aPathWithASpaceIsEscapedInTheTerminalOnly() async throws {
    let phone = try await Self.attachedPhone(folder: "my images")
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Self.png)
    let name = try #require(phone.savedFiles.first)
    #expect(phone.typed.hasSuffix(#"/my\ images/\#(name)"#))
  }

  @Test func theImageIsReadableByTheOwnerOnly() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Self.png)
    let name = try #require(phone.savedFiles.first)
    func mode(_ url: URL) throws -> Int? {
      try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
    }
    #expect(try mode(phone.directory.appending(path: name)) == 0o600)
    #expect(try mode(phone.directory) == 0o700)
  }

  @Test(arguments: [
    (Data([0xFF, 0xD8, 0xFF, 0xE0]), "jpg"),
    (Data("GIF89a".utf8), "gif"),
    (Data("RIFF\u{1}\u{2}\u{3}\u{4}WEBPVP8 ".utf8), "webp"),
  ])
  func theExtensionFollowsTheBytes(image: Data, pathExtension: String) async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(image)
    #expect(phone.savedFiles.map { URL(filePath: $0).pathExtension } == [pathExtension])
  }

  @Test func anInputSentRightAfterAnImageIsTypedAfterIt() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Self.png)
    let text = Data(" look".utf8).base64EncodedString()
    phone.harness.send(
      "phone-1", #"{"t":"input","contentId":"\#(phone.contentID.uuidString)","b64":"\#(text)"}"#)
    #expect(phone.typed.hasSuffix(".png look"))
  }

  // MARK: - Refusals

  @Test func anotherFormatIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Data("#!/bin/sh".utf8))
    Self.expectRefused(phone, ("image_invalid", "the image must be PNG, JPEG, GIF or WebP"))
  }

  @Test func theLargestImageIsTakenAndOneByteMoreIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    let largest = Self.png + Data(count: Self.byteLimit - Self.png.count)
    phone.paste(largest + Data([0]))
    Self.expectRefused(phone, ("image_invalid", "the image is larger than 2 MiB"))
    phone.paste(largest, id: 12)
    #expect(phone.log.messages(ofType: "image.paste").first?["id"] as? Int == 12)
    let name = try #require(phone.savedFiles.first)
    #expect(try Data(contentsOf: phone.directory.appending(path: name)) == largest)
    // Long enough that its base64 alone is over the limit.
    phone.paste(largest + Data(count: 3), id: 13)
    let last = try #require(phone.log.messages(ofType: "error").last)
    #expect(last["id"] as? Int == 13)
    #expect(last["message"] as? String == "the image is larger than 2 MiB")
  }

  @Test func aMissingOrBrokenImageIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    let content = phone.contentID.uuidString
    phone.harness.send("phone-1", #"{"t":"image.paste","id":11,"contentId":"\#(content)"}"#)
    Self.expectRefused(phone, ("image_invalid", "image.paste needs base64 b64"))
    phone.harness.send("phone-1", #"{"t":"image.paste","id":12,"contentId":"\#(content)","b64":"%%%"}"#)
    let broken = try #require(phone.log.messages(ofType: "error").last)
    #expect(broken["id"] as? Int == 12)
    #expect(broken["code"] as? String == "image_invalid")
    #expect(broken["message"] as? String == "image.paste needs base64 b64")
    #expect(phone.stream.sent.value.isEmpty)
    #expect(phone.savedFiles.isEmpty)
  }

  @Test func aMissingContentIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.harness.send("phone-1", #"{"t":"image.paste","id":11,"b64":"\#(Self.png.base64EncodedString())"}"#)
    let error = try #require(phone.log.messages(ofType: "error").first)
    #expect(error["code"] as? String == "image_invalid")
    #expect(error["message"] as? String == "image.paste needs a contentId")
    #expect(error["contentId"] == nil)
  }

  @Test func aTerminalThatIsNotAttachedIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.harness.send("phone-1", #"{"t":"detach","contentId":"\#(phone.contentID.uuidString)"}"#)
    phone.paste(Self.png)
    Self.expectRefused(phone, ("image_unavailable", "terminal not attached"))
  }

  @Test func aReadOnlyTerminalIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    let chrome = try #require(phone.harness.registerTerminal(phone.contentID).chrome as? TerminalTabChrome)
    chrome.isReadOnly = true
    phone.paste(Self.png)
    Self.expectRefused(phone, ("image_unavailable", "this terminal is read-only"))
  }

  @Test func aTerminalOfAnSSHWorktreeIsRefused() async throws {
    let phone = try await Self.attachedPhone(host: RemoteHost(alias: "devbox"))
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    phone.paste(Self.png)
    Self.expectRefused(phone, ("image_unavailable", "images cannot be pasted into an ssh worktree's terminal"))
  }

  @Test func aTerminalThatTakesNoInputLeavesNoFileBehind() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    // The fake stream refuses `send` from here on, while the phone stays attached.
    phone.stream.stopped.setValue(true)
    phone.paste(Self.png)
    let error = try #require(phone.log.messages(ofType: "error").first)
    #expect(error["code"] as? String == "image_failed")
    #expect(error["message"] as? String == "terminal input failed")
    #expect(phone.log.messages(ofType: "image.paste").isEmpty)
    #expect(phone.savedFiles.isEmpty)
  }

  @Test func anImageThatCannotBeSavedIsRefused() async throws {
    let phone = try await Self.attachedPhone()
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    // A file where the directory should be.
    let parent = phone.directory.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try Data().write(to: URL(filePath: phone.directory.path(percentEncoded: false), directoryHint: .notDirectory))
    phone.paste(Self.png)
    Self.expectRefused(phone, ("image_failed", "the image could not be saved on the Mac"))
  }

  // MARK: - Cleanup

  @Test func aPasteDeletesImagesOlderThanAWeekAndNothingElse() async throws {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let week: TimeInterval = 7 * 24 * 60 * 60
    let phone = try await Self.attachedPhone(now: now)
    defer { phone.harness.router.stop() }
    defer { phone.end() }
    let expired = "\(UUID().uuidString).png"
    let recent = "\(UUID().uuidString).jpg"
    let foreign = "notes.png"
    let folder = "\(UUID().uuidString).gif"
    try phone.makeFolder(folder, modified: now - week * 2)
    try phone.makeFile(expired, modified: now - week - 60)
    try phone.makeFile(recent, modified: now - week + 60)
    try phone.makeFile(foreign, modified: now - week * 2)
    phone.paste(Self.png)
    let left = Set(phone.savedFiles)
    #expect(!left.contains(expired))
    #expect(left.isSuperset(of: [recent, foreign, folder]))
    #expect(left.count == 4)
  }
}
