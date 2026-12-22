import Foundation

/// One part of a reading, ready to play.
nonisolated struct SpeechPart: Equatable, Sendable {
  let file: URL
  let seconds: Double
  let isLast: Bool
}

/// Makes parts one at a time. What someone waits for goes before what is only prepared.
actor SpeechSynthesizer {
  nonisolated enum Priority: Sendable {
    case listener
    case preparation
  }

  typealias Voice = @Sendable (SpeechHelper.Request) async throws -> SpeechPartInfo

  /// One sentence first, so the sound starts at once.
  static let firstPartSeconds = 0.1
  static let partSeconds = 15.0

  private let cache: SpeechCache
  private let voice: Voice
  private var isBusy = false
  private var waiting: [(priority: Priority, turn: CheckedContinuation<Void, Never>)] = []

  init(cache: SpeechCache, voice: @escaping Voice) {
    self.cache = cache
    self.voice = voice
  }

  /// A text somebody wants to hear.
  private struct Job {
    let script: SpeechScript
    let folder: URL
    let priority: Priority
    let isWanted: @Sendable () async -> Bool
  }

  /// Part `index` of a text, with every part before it. `isWanted` is asked again when the part's
  /// turn comes. nil when it is no longer wanted.
  func part(
    _ index: Int, of script: SpeechScript, priority: Priority, isWanted: @escaping @Sendable () async -> Bool = { true }
  ) async throws(SpeechError) -> SpeechPart? {
    do {
      let job = Job(script: script, folder: try cache.folder(for: script), priority: priority, isWanted: isWanted)
      if let ready = try Self.ready(index, in: job.folder) { return ready }
      guard try await makeParts(through: index, of: job) else { return nil }
      return try Self.ready(index, in: job.folder)
    } catch let error as SpeechError {
      throw error
    } catch {
      throw .synthesis
    }
  }

  /// A turn for each part: one request for the end of a long text must not hold up the others.
  /// False when the job is no longer wanted.
  private func makeParts(through index: Int, of job: Job) async throws -> Bool {
    var start = SpeechCursor()
    for position in 0...index {
      guard let info = try await info(position, from: start, job) else { return false }
      if position == index { break }
      guard let next = info.next else { throw SpeechError.invalid("no such part") }
      start = next
    }
    return true
  }

  private func info(_ index: Int, from start: SpeechCursor, _ job: Job) async throws -> SpeechPartInfo? {
    if let ready = SpeechCache.info(index, in: job.folder) { return ready }
    await takeTurn(job.priority)
    defer { endTurn() }
    guard await job.isWanted(), !Task.isCancelled else { return nil }
    // Someone may have made it while this request waited.
    if let ready = SpeechCache.info(index, in: job.folder) { return ready }
    return try await make(index, from: start, job)
  }

  private static func ready(_ index: Int, in folder: URL) throws -> SpeechPart? {
    guard let info = SpeechCache.info(index, in: folder) else {
      // The part before the asked one may already be the last.
      if index > 0, let previous = SpeechCache.info(index - 1, in: folder), previous.next == nil {
        throw SpeechError.invalid("no such part")
      }
      return nil
    }
    SpeechCache.touch(index, in: folder)
    return SpeechPart(file: SpeechCache.sound(index, in: folder), seconds: info.seconds, isLast: info.next == nil)
  }

  private func make(_ index: Int, from start: SpeechCursor, _ job: Job) async throws -> SpeechPartInfo {
    let request = SpeechHelper.Request(
      script: job.script, start: start, seconds: index == 0 ? Self.firstPartSeconds : Self.partSeconds,
      output: SpeechCache.sound(index, in: job.folder))
    // Its own task: a caller that gives up must not stop the voice in the middle of a part.
    let info = try await Task { [voice] in try await voice(request) }.value
    try SpeechCache.save(info, index, in: job.folder)
    // Once per text is enough: later parts of it add little.
    if index == 0 { DispatchQueue.global(qos: .utility).async { [cache] in cache.trim() } }
    return info
  }

  // MARK: - Turns

  private func takeTurn(_ priority: Priority) async {
    guard isBusy else {
      isBusy = true
      return
    }
    await withCheckedContinuation { waiting.append((priority, $0)) }
  }

  private func endTurn() {
    let next = waiting.firstIndex { $0.priority == .listener } ?? waiting.indices.first
    guard let next else {
      isBusy = false
      return
    }
    waiting.remove(at: next).turn.resume()
  }
}
