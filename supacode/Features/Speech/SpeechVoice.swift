import Foundation
import Observation
import SupacodeSettingsShared

nonisolated private let voiceLogger = SupaLogger("Speech")

/// The voice on this Mac: whether it is installed, and what speaks once it is.
@MainActor
@Observable
final class SpeechVoice {
  enum State: Equatable {
    case notInstalled
    case installing(SpeechInstaller.Step?)
    case ready
    case failed(String)
  }

  private(set) var state: State
  @ObservationIgnored private let installation: SpeechInstallation
  @ObservationIgnored private let installer: SpeechInstaller
  @ObservationIgnored private let cacheDirectory: URL
  @ObservationIgnored private var current: SpeechSynthesizer?

  init(
    installation: SpeechInstallation = .live, installer: SpeechInstaller? = nil,
    cacheDirectory: URL = SpeechCache.defaultDirectory
  ) {
    self.installation = installation
    self.installer = installer ?? SpeechInstaller(installation: installation)
    self.cacheDirectory = cacheDirectory
    state = installation.isInstalled ? .ready : .notInstalled
  }

  nonisolated deinit {}

  /// nil until the voice is installed.
  var synthesizer: SpeechSynthesizer? {
    guard state == .ready else { return nil }
    if let current { return current }
    let helper = SpeechHelper(launch: installation.launch(in: installation.directory))
    let cache = SpeechCache(directory: cacheDirectory, voice: installation.voiceKey)
    let synthesizer = SpeechSynthesizer(cache: cache) { try await helper.make($0) }
    current = synthesizer
    return synthesizer
  }

  func install() async {
    if case .installing = state { return }
    state = .installing(nil)
    do {
      try await installer.install { [weak self] step in await self?.advance(to: step) }
      // The next reading starts the voice from the new files.
      current = nil
      state = .ready
      voiceLogger.info("voice installed")
    } catch {
      voiceLogger.warning("voice not installed, code: \(error.code)")
      state = .failed(error.message)
    }
  }

  private func advance(to step: SpeechInstaller.Step) {
    state = .installing(step)
  }
}
