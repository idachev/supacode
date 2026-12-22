import ComposableArchitecture
import Foundation
import SupacodeSettingsShared

/// What the app's own button, menu, shortcut and palette do with a terminal of this Mac.
@MainActor
final class SpeechControls {
  static let shared = SpeechControls()

  /// nil before launch has finished, and in tests.
  private(set) var service: SpeechService?
  private let reader: SpeechReader
  private let chrome: (UUID) -> TerminalTabChrome?

  init(
    reader: SpeechReader = .shared,
    chrome: @escaping (UUID) -> TerminalTabChrome? = {
      ContentRuntime.liveValue.content(for: ContentID(rawValue: $0))?.chrome as? TerminalTabChrome
    }
  ) {
    self.reader = reader
    self.chrome = chrome
  }

  nonisolated deinit {}

  func start(_ service: SpeechService, voiceMissing: @escaping () -> Void) {
    self.service = service
    reader.voiceMissing = voiceMissing
  }

  /// Reads the terminal's last message, or stops when it is being read.
  func toggle(_ contentID: UUID) {
    guard let service else { return }
    reader.toggle(
      SpeechReader.Item(id: contentID.uuidString) { () throws(SpeechError) -> any SpeechReading in
        let message = try await service.message(of: contentID)
        return LocalSpeechReading(service: service, message: message)
      } stateChanged: { [chrome] state in
        chrome(contentID)?.speech = state
      })
  }

  /// Hides a shown error.
  func dismissError(_ contentID: UUID) {
    reader.dismissError(of: contentID.uuidString)
  }
}

/// `SpeechControls` for reducers.
nonisolated struct SpeechClient: Sendable {
  var toggle: @MainActor @Sendable (_ contentID: UUID) -> Void
  /// An agent there may have ended its turn.
  var prepare: @MainActor @Sendable (_ contentID: UUID) async -> Void
  /// Reads something of another Mac, or stops when it is being read.
  var toggleRemote: @MainActor @Sendable (SpeechReader.Item) -> Void
  /// Stops the reading whose item id begins so.
  var stopRemote: @MainActor @Sendable (_ prefix: String) -> Void
}

extension SpeechClient: DependencyKey {
  static let liveValue = SpeechClient(
    toggle: { SpeechControls.shared.toggle($0) },
    prepare: { await SpeechControls.shared.service?.prepare($0) },
    toggleRemote: { SpeechReader.shared.toggle($0) },
    stopRemote: { prefix in SpeechReader.shared.stop { $0.hasPrefix(prefix) } }
  )
  static let testValue = SpeechClient(toggle: { _ in }, prepare: { _ in }, toggleRemote: { _ in }, stopRemote: { _ in })
}

extension WorktreeTerminalManager {
  /// The terminal as reading needs it; nil when no worktree lists it. It never starts a session.
  func speechTarget(contentID: UUID) -> SpeechTarget? {
    let id = ContentID(rawValue: contentID)
    let repositories = appStore?.withState(\.repositories.repositories) ?? []
    for worktree in repositories.flatMap(\.worktrees) {
      guard let tab = layoutState(for: worktree.id)?.layout.tab(containingContent: id)?.tab else { continue }
      // The live content first: the layout learns a new session only with the next save.
      let content = ContentRuntime.liveValue.content(for: id)
      let state = content?.snapshot().state ?? tab.content.state
      let chrome = content?.chrome as? TerminalTabChrome
      return SpeechTarget(
        contentID: contentID, record: state.agentSession, isOnSSHHost: worktree.host != nil,
        hasAgent: chrome?.canSpeak ?? (state.agentSession != nil))
    }
    return nil
  }
}

nonisolated extension ContentState {
  var agentSession: AgentSessionRecord? {
    switch self {
    case .terminal(let state): state.agentSession
    }
  }
}
