import Foundation
import Sharing
import SupacodeSettingsShared

nonisolated private let speechLogger = SupaLogger("Speech")

/// Text and sound of agents' last messages, for the Mac's own button and for remote clients alike.
@MainActor
final class SpeechService {
  struct Options: Equatable {
    var prepares: Bool
    var readsScreen: Bool
    var describesBlocks: Bool
    var speed: Double
  }

  let voice: SpeechVoice
  private let reader: SpeechMessageReader
  private let narrator: MessageNarrator
  private let target: (UUID) -> SpeechTarget?
  private let options: @MainActor () -> Options
  /// The last message prepared per terminal, with the options it was made for.
  private var prepared: [UUID: Prepared] = [:]
  /// Preparations run one after the other, so many agents that end at once ask one question at a time.
  private var preparation: Task<Void, Never>?

  private struct Prepared: Equatable {
    let messageID: String
    let options: Options
  }

  init(
    voice: SpeechVoice, reader: SpeechMessageReader = SpeechMessageReader(),
    narrator: MessageNarrator = MessageNarrator(),
    options: @escaping @MainActor () -> Options = SpeechService.savedOptions, target: @escaping (UUID) -> SpeechTarget?
  ) {
    self.voice = voice
    self.reader = reader
    self.narrator = narrator
    self.options = options
    self.target = target
  }

  nonisolated deinit {}

  static func savedOptions() -> Options {
    @Shared(.settingsFile) var settingsFile: SettingsFile
    return Options(
      prepares: settingsFile.global.speechPreparationEnabled,
      readsScreen: settingsFile.global.speechScreenFallbackEnabled,
      describesBlocks: settingsFile.global.speechDescriptionsEnabled,
      speed: settingsFile.global.speechSpeed)
  }

  /// Looks at the terminal anew each time. What takes long, the model's answer, is shared by
  /// everyone who asks about the same text, and ends when nobody waits for it.
  func message(of contentID: UUID) async throws(SpeechError) -> SpokenMessage {
    guard voice.synthesizer != nil else { throw .notInstalled }
    guard let target = target(contentID) else { throw .invalid("no such terminal") }
    do throws(SpeechError) {
      let message = try await find(target)
      speechLogger.info(
        "message found, source: \(message.source.rawValue), contentId: \(contentID), "
          + "length: \(message.script.text.count)")
      return message
    } catch {
      speechLogger.info("message not found, code: \(error.code), contentId: \(contentID), reason: '\(error.message)'")
      throw error
    }
  }

  private func find(_ target: SpeechTarget) async throws(SpeechError) -> SpokenMessage {
    if let message = try await reader.transcript(of: target) {
      let text = await narrator.spokenText(of: message.text, describes: options().describesBlocks)
      let script = SpeechScript(text: text, speed: options().speed)
      return SpokenMessage(id: message.id, script: script, source: .transcript)
    }
    guard target.hasAgent, options().readsScreen else { throw .messageNotFound }
    let script = SpeechScript(text: try await reader.fromScreen(of: target), speed: options().speed)
    return SpokenMessage(id: "\(target.contentID.uuidString):screen", script: script, source: .screen)
  }

  /// `isWanted` is asked before each part that has to be made on the way.
  func part(
    _ index: Int, of script: SpeechScript, isWanted: @escaping @Sendable () async -> Bool = { true }
  ) async throws(SpeechError) -> SpeechPart {
    guard let synthesizer = voice.synthesizer else { throw .notInstalled }
    guard index >= 0 else { throw .invalid("no such part") }
    guard let part = try await synthesizer.part(index, of: script, priority: .listener, isWanted: isWanted) else {
      throw .invalid("this reading has ended")
    }
    if !part.isLast {
      // The next part is made while this one plays; a failure shows when it is asked for.
      Task { _ = try? await synthesizer.part(index + 1, of: script, priority: .preparation, isWanted: isWanted) }
    }
    return part
  }

  /// An agent in the terminal may have ended its turn: makes the start of its message ahead of time.
  /// The transcript decides, because the agent also reports itself idle in the middle of a turn.
  func prepare(_ contentID: UUID) async {
    guard options().prepares, let synthesizer = voice.synthesizer, let target = target(contentID) else { return }
    guard let message = try? await reader.transcript(of: target), message.isComplete else { return }
    let wanted = Prepared(messageID: message.id, options: options())
    guard prepared[contentID] != wanted else { return }
    prepared[contentID] = wanted
    let earlier = preparation
    let work = Task {
      await earlier?.value
      let isMade = await makeStart(of: message, target, synthesizer)
      // Dropped or failed: the next idle report may try again.
      if !isMade, prepared[contentID] == wanted { prepared[contentID] = nil }
    }
    preparation = work
    await work.value
  }

  private func makeStart(
    of message: LastAgentMessage, _ target: SpeechTarget, _ synthesizer: SpeechSynthesizer
  ) async -> Bool {
    let isWanted: @Sendable () async -> Bool = { [reader] in
      let latest = try? await reader.transcript(of: target)
      return latest?.id == message.id
    }
    guard await isWanted() else { return false }
    let text = await narrator.spokenText(of: message.text, describes: options().describesBlocks)
    let script = SpeechScript(text: text, speed: options().speed)
    let part = try? await synthesizer.part(0, of: script, priority: .preparation, isWanted: isWanted)
    return part != nil
  }
}
