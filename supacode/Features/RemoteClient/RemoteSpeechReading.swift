import Foundation

/// A reading made by another Mac: this one fetches the parts and plays them.
@MainActor
final class RemoteSpeechReading: SpeechReading {
  typealias Request =
    @MainActor @Sendable (
      _ type: String, _ fields: [String: String], _ ints: [String: Int], _ timeout: Duration
    ) async throws -> [String: String]

  /// `speech.get` may ask a model about the screen, after another such question.
  static let openTimeout: Duration = .seconds(90)
  static let partTimeout: Duration = .seconds(45)
  static let stopTimeout: Duration = .seconds(10)
  /// How long a lost connection may take to come back (LAN to relay, or a new socket).
  static let reconnectAttempts = 30
  static let reconnectDelay: Duration = .seconds(1)

  let isApproximate: Bool
  private let speechID: String
  private let clock: any Clock<Duration>
  private let request: Request
  private let folder: URL
  private var isClosed = false

  private init(
    speechID: String, isApproximate: Bool, clock: any Clock<Duration>, request: @escaping Request, folder: URL
  ) {
    self.speechID = speechID
    self.isApproximate = isApproximate
    self.clock = clock
    self.request = request
    self.folder = folder
  }

  nonisolated deinit {}

  static func itemID(hostID: String?, contentID: String) -> String {
    "remote:\(hostID ?? ""):\(contentID)"
  }

  static func item(
    id: String, contentID: String, clock: any Clock<Duration>, request: @escaping Request
  ) -> SpeechReader.Item {
    SpeechReader.Item(id: id) { () throws(SpeechError) -> any SpeechReading in
      let answer = try await send(
        "speech.get", ["contentId": contentID], timeout: openTimeout, clock: clock, request: request)
      guard let speechID = answer["speechId"] else { throw .remote("the Mac sent an answer without a reading") }
      let folder = FileManager.default.temporaryDirectory.appending(
        path: "supacode-speech-\(UUID().uuidString)", directoryHint: .isDirectory)
      do {
        try FileManager.default.createDirectory(
          at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      } catch {
        throw .remote("the sound could not be saved on this Mac")
      }
      return RemoteSpeechReading(
        speechID: speechID, isApproximate: answer["source"] == SpokenMessage.Source.screen.rawValue, clock: clock,
        request: request, folder: folder)
    }
  }

  func part(_ index: Int) async throws(SpeechError) -> SpeechPart {
    let answer = try await Self.send(
      "speech.part", ["speechId": speechID], ["index": index], timeout: Self.partTimeout, clock: clock,
      request: request)
    guard let sound = answer["b64"].flatMap({ Data(base64Encoded: $0) }), !sound.isEmpty else {
      throw .remote("the Mac sent a part without sound")
    }
    let file = folder.appending(path: "\(index).m4a")
    // Stopped meanwhile: its folder is gone.
    guard !isClosed else { throw .remote("this reading was stopped") }
    do {
      try sound.write(to: file)
    } catch {
      throw .remote("the sound could not be saved on this Mac")
    }
    return SpeechPart(
      file: file, seconds: answer["seconds"].flatMap(Double.init) ?? 0, isLast: answer["last"] == "true")
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    try? FileManager.default.removeItem(at: folder)
    Task { [request, speechID] in
      _ = try? await request("speech.stop", ["speechId": speechID], [:], Self.stopTimeout)
    }
  }

  /// Asks again when the path was lost: the reading on the other Mac does not belong to a connection.
  private static func send(
    _ type: String, _ fields: [String: String], _ ints: [String: Int] = [:], timeout: Duration,
    clock: any Clock<Duration>, request: Request
  ) async throws(SpeechError) -> [String: String] {
    for attempt in 1...reconnectAttempts {
      do {
        return try await request(type, fields, ints, timeout)
      } catch let error as RemoteClientRequestError {
        let isLost = error.kind == .connectionLost || error.kind == .notConnected
        guard isLost, attempt < reconnectAttempts, !Task.isCancelled else { throw .remote(error.message) }
      } catch {
        throw .remote("the Mac did not answer")
      }
      try? await clock.sleep(for: reconnectDelay)
    }
    throw .remote("the connection to the Mac was lost")
  }
}
