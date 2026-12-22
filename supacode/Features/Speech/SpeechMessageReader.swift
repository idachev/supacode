import Foundation
import SupacodeSettingsShared

/// The terminal a message is read from, as the app knows it.
nonisolated struct SpeechTarget: Equatable, Sendable {
  let contentID: UUID
  let record: AgentSessionRecord?
  let isOnSSHHost: Bool
  /// An agent is listed in the tab, or a session is stored for it.
  let hasAgent: Bool

  var socketPath: String { ZmxRemoteStream.socketPath(contentID: contentID) }
}

/// An agent's last message, ready to be spoken.
nonisolated struct SpokenMessage: Equatable, Sendable {
  enum Source: String, Sendable {
    case transcript
    /// Cut from the screen by a model's row numbers, so it is approximate.
    case screen
  }

  let id: String
  let script: SpeechScript
  let source: Source
}

/// Finds what the agent in a terminal last said. It only reads: it never wakes, types into or
/// ends a session.
nonisolated struct SpeechMessageReader: Sendable {
  static let captureRows = ScreenMessage.maximumRows

  var locator = AgentSessionLocator()
  var terminal: @Sendable (_ socketPath: String) -> AgentSessionLocator.Terminal = {
    AgentSessionLocator.Terminal.read(socketPath: $0)
  }
  var screen: @Sendable (_ socketPath: String) -> String? = { socketPath in
    ZmxRemoteStream.captureOnce(
      socketPath: socketPath, format: ZmxIPCFrameEncoder.formatPlain, scrollbackRows: captureRows
    ).map { String(decoding: $0, as: UTF8.self) }  // swiftlint:disable:this optional_data_string_conversion
  }
  var model: ScreenMessage.Model = ScreenMessage.haiku
  private let screenTurn = ScreenTurn()
  private let questions = SharedWork<String>()

  /// The message from the agent's own files; nil when no file can be named and only the screen is left.
  @concurrent
  func transcript(of target: SpeechTarget) async throws(SpeechError) -> LastAgentMessage? {
    guard !target.isOnSSHHost else { return nil }
    guard case .session(let session) = locator.locate(terminal: terminal(target.socketPath), record: target.record)
    else { return nil }
    // A session without a file has not been written to yet.
    guard let file = session.transcript else { throw .noMessage }
    switch LastAgentMessage.read(file, format: session.agent == .codex ? .codex : .claude, sessionID: session.id) {
    case .noMessage: throw .noMessage
    case .unreadable: throw .transcriptUnreadable
    case .message(let message):
      guard !SpeakableText.make(from: message.text).isEmpty else { throw .noMessage }
      return message
    }
  }

  /// The message as the screen shows it, ready to speak.
  @concurrent
  func fromScreen(of target: SpeechTarget) async throws(SpeechError) -> String {
    guard let captured = screen(target.socketPath) else { throw .messageNotFound }
    let markdown = await questions.value(captured) { [screenTurn, model] in
      await screenTurn.run { await ScreenMessage.find(screen: captured, model: model) }
    }
    let text = SpeakableText.make(from: markdown ?? "")
    guard !text.isEmpty else { throw .messageNotFound }
    return text
  }
}

/// Lets one question about a screen run at a time; one that was given up while it waited is not asked.
private actor ScreenTurn {
  private var isBusy = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func run(_ work: @Sendable () async -> String?) async -> String? {
    if isBusy {
      await withCheckedContinuation { waiting.append($0) }
    }
    isBusy = true
    defer { passOn() }
    return Task.isCancelled ? nil : await work()
  }

  /// The turn stays taken while it goes to the next one.
  private func passOn() {
    if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
  }
}
