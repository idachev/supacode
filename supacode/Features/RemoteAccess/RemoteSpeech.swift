import Foundation

nonisolated struct RemoteSpeechGetMessage: Encodable, Equatable, Sendable {
  var t = "speech.get"  // swiftlint:disable:this identifier_name
  let id: Int?
  let contentId: String
  let speechId: String
  let messageId: String
  let source: String
  let text: String
}

nonisolated struct RemoteSpeechPartMessage: Encodable, Equatable, Sendable {
  var t = "speech.part"  // swiftlint:disable:this identifier_name
  let id: Int?
  let speechId: String
  let index: Int
  var mime = "audio/mp4"
  let seconds: Double
  let b64: String
  let last: Bool
}

nonisolated struct RemoteSpeechStopMessage: Encodable, Equatable, Sendable {
  var t = "speech.stop"  // swiftlint:disable:this identifier_name
  let id: Int?
  let speechId: String
}

/// Where `speech.*` gets messages and sound (`SpeechService` in the app).
struct RemoteSpeechSource {
  typealias IsWanted = @Sendable () async -> Bool

  var message: @MainActor (_ contentID: UUID) async throws(SpeechError) -> SpokenMessage
  var part:
    @MainActor (_ index: Int, _ script: SpeechScript, _ isWanted: @escaping IsWanted) async throws(SpeechError) ->
      SpeechPart

  init(
    message: @escaping @MainActor (_ contentID: UUID) async throws(SpeechError) -> SpokenMessage,
    part:
      @escaping @MainActor (_ index: Int, _ script: SpeechScript, _ isWanted: @escaping IsWanted)
      async throws(SpeechError) -> SpeechPart
  ) {
    self.message = message
    self.part = part
  }

  init(_ service: SpeechService) {
    self.init(
      message: { id throws(SpeechError) in try await service.message(of: id) },
      part: { index, script, isWanted throws(SpeechError) in
        try await service.part(index, of: script, isWanted: isWanted)
      })
  }
}

/// The readings remote clients opened. A reading belongs to no connection, so a client goes on
/// with it over another path; it ends `idleLimit` after its last request.
@MainActor
final class RemoteSpeechDesk {
  static let maximumReadings = 8
  static let maximumWaitingParts = 2
  static let maximumWaitingMessages = 2
  static let maximumPartBytes = 512 << 10
  static let idleLimit: Duration = .seconds(600)

  private struct Reading {
    let script: SpeechScript
    var expiry: Task<Void, Never>
  }

  private let source: RemoteSpeechSource?
  private let clock: any Clock<Duration>
  private var readings: [String: Reading] = [:]
  /// Reading ids, the one used longest ago first.
  private var order: [String] = []
  private var waitingParts: [String: Int] = [:]
  private var waitingMessages: [String: Int] = [:]

  init(source: RemoteSpeechSource?, clock: any Clock<Duration>) {
    self.source = source
    self.clock = clock
  }

  nonisolated deinit {}

  var openReadings: [String] { order }

  func get(_ message: RemoteInboundMessage, connID: String) async throws(SpeechError) -> RemoteSpeechGetMessage {
    guard let source else { throw .unavailable("reading aloud is not running on the Mac") }
    guard let raw = message.contentId, let contentID = UUID(uuidString: raw) else {
      throw .invalid("speech.get needs a contentId")
    }
    guard waitingMessages[connID, default: 0] < Self.maximumWaitingMessages else {
      throw .busy
    }
    waitingMessages[connID, default: 0] += 1
    defer { Self.answered(connID, &waitingMessages) }
    let spoken = try await source.message(contentID)
    let speechID = UUID().uuidString
    // The client may have left meanwhile; nobody would ever ask for this reading.
    if !Task.isCancelled { open(speechID, spoken.script) }
    return RemoteSpeechGetMessage(
      id: message.id, contentId: raw, speechId: speechID, messageId: spoken.id, source: spoken.source.rawValue,
      text: spoken.script.text)
  }

  func part(_ message: RemoteInboundMessage, connID: String) async throws(SpeechError) -> RemoteSpeechPartMessage {
    guard let speechID = message.speechId, let index = message.index, index >= 0 else {
      throw .invalid("speech.part needs a speechId and an index")
    }
    guard let source, let script = readings[speechID]?.script else { throw .invalid("this reading has ended") }
    guard waitingParts[connID, default: 0] < Self.maximumWaitingParts else {
      throw .busy
    }
    waitingParts[connID, default: 0] += 1
    defer { Self.answered(connID, &waitingParts) }
    touch(speechID)
    let part = try await source.part(index, script) { [weak self] in await self?.isOpen(speechID) == true }
    guard let sound = await Self.sound(of: part), sound.count <= Self.maximumPartBytes else { throw .synthesis }
    return RemoteSpeechPartMessage(
      id: message.id, speechId: speechID, index: index, seconds: part.seconds, b64: sound.base64EncodedString(),
      last: part.isLast)
  }

  @concurrent
  private nonisolated static func sound(of part: SpeechPart) async -> Data? {
    try? Data(contentsOf: part.file)
  }

  func stop(_ message: RemoteInboundMessage) throws(SpeechError) -> RemoteSpeechStopMessage {
    guard let speechID = message.speechId else { throw .invalid("speech.stop needs a speechId") }
    end(speechID)
    return RemoteSpeechStopMessage(id: message.id, speechId: speechID)
  }

  func endAll() {
    for speechID in order { end(speechID) }
  }

  // MARK: - Readings

  private func isOpen(_ speechID: String) -> Bool { readings[speechID] != nil }

  private func open(_ speechID: String, _ script: SpeechScript) {
    while order.count >= Self.maximumReadings { end(order[0]) }
    readings[speechID] = Reading(script: script, expiry: expiry(of: speechID))
    order.append(speechID)
  }

  private func touch(_ speechID: String) {
    readings[speechID]?.expiry.cancel()
    readings[speechID]?.expiry = expiry(of: speechID)
    order.removeAll { $0 == speechID }
    order.append(speechID)
  }

  private func end(_ speechID: String) {
    readings.removeValue(forKey: speechID)?.expiry.cancel()
    order.removeAll { $0 == speechID }
  }

  private func expiry(of speechID: String) -> Task<Void, Never> {
    let clock = clock
    return Task { [weak self] in
      do { try await clock.sleep(for: Self.idleLimit) } catch { return }
      guard !Task.isCancelled else { return }
      self?.end(speechID)
    }
  }

  private static func answered(_ connID: String, _ waiting: inout [String: Int]) {
    let left = waiting[connID, default: 1] - 1
    waiting[connID] = left > 0 ? left : nil
  }
}
