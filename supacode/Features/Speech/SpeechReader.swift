import AVFoundation
import Foundation
import Observation

/// Something that can be read aloud: the text and its parts come from this Mac or from a remote one.
@MainActor
protocol SpeechReading: AnyObject {
  /// The text was found on the screen, so it may miss or add a little.
  var isApproximate: Bool { get }
  func part(_ index: Int) async throws(SpeechError) -> SpeechPart
  /// The reading ended, played to the end or not. May be called again.
  func close()
}

/// Plays parts one after the other.
@MainActor
protocol SpeechOutput: AnyObject {
  func enqueue(_ file: URL)
  /// Returns once at most `count` parts are still to be played to their end, or a part failed.
  func waitUntilPending(atMost count: Int) async
  /// A part could not be played; nothing after it is played either.
  var hasFailed: Bool { get }
  func stop()
}

/// Reads one message at a time in the whole app; starting another stops the first.
@MainActor
@Observable
final class SpeechReader {
  enum State: Equatable {
    case idle
    case preparing
    case playing(isApproximate: Bool)
    case failed(String)

    var isActive: Bool {
      switch self {
      case .preparing, .playing: true
      case .idle, .failed: false
      }
    }
  }

  /// What a button starts. `id` names the terminal, on whichever Mac it is.
  struct Item {
    let id: String
    let open: () async throws(SpeechError) -> any SpeechReading
    /// Where the terminal shows its own state.
    var stateChanged: (State) -> Void = { _ in }
  }

  static let shared = SpeechReader()

  private(set) var state = State.idle
  private(set) var itemID: String?
  /// The voice is missing on this Mac; the app opens its settings.
  @ObservationIgnored var voiceMissing: () -> Void = {}
  @ObservationIgnored private let makeOutput: () -> any SpeechOutput
  @ObservationIgnored private var run: Task<Void, Never>?
  @ObservationIgnored private var item: Item?
  @ObservationIgnored private var output: (any SpeechOutput)?
  @ObservationIgnored private var reading: (any SpeechReading)?

  init(makeOutput: @escaping () -> any SpeechOutput = { SpeechQueueOutput() }) {
    self.makeOutput = makeOutput
  }

  nonisolated deinit {}

  func state(of id: String) -> State {
    itemID == id ? state : .idle
  }

  /// Starts reading the item, or stops it when it is the one being read.
  func toggle(_ item: Item) {
    let isActive = itemID == item.id && state.isActive
    stop()
    guard !isActive else { return }
    self.item = item
    itemID = item.id
    set(.preparing)
    let output = makeOutput()
    self.output = output
    run = Task { [weak self] in await self?.read(item, output) }
  }

  /// Stops whatever is read and clears a shown error.
  func stop() {
    run?.cancel()
    run = nil
    output?.stop()
    output = nil
    // At once, not when a part that is still awaited comes: another Mac may be making it.
    reading?.close()
    reading = nil
    set(.idle)
    item = nil
    itemID = nil
  }

  /// Hides a shown error.
  func dismissError(of id: String) {
    guard case .failed = state(of: id) else { return }
    stop()
  }

  func stop(where matches: (String) -> Bool) {
    if let itemID, matches(itemID) { stop() }
  }

  private func read(_ item: Item, _ output: any SpeechOutput) async {
    var failure: SpeechError?
    do throws(SpeechError) {
      let opened = try await item.open()
      guard !Task.isCancelled else { return opened.close() }
      reading = opened
      try await play(opened, output)
    } catch {
      failure = error
    }
    // What already plays is finished first, also when a later part failed.
    guard !Task.isCancelled else { return }
    await output.waitUntilPending(atMost: 0)
    guard !Task.isCancelled else { return }
    if failure == nil, output.hasFailed { failure = .playback }
    guard let failure else { return stop() }
    reading?.close()
    reading = nil
    set(.failed(failure.message))
    if failure == .notInstalled { voiceMissing() }
  }

  private func play(_ reading: any SpeechReading, _ output: any SpeechOutput) async throws(SpeechError) {
    var index = 0
    while !Task.isCancelled {
      let part = try await reading.part(index)
      guard !Task.isCancelled else { return }
      output.enqueue(part.file)
      set(.playing(isApproximate: reading.isApproximate))
      if part.isLast { return }
      index += 1
      // One part ahead is enough: stopping early then wastes little.
      await output.waitUntilPending(atMost: 1)
      if output.hasFailed { throw .playback }
    }
  }

  private func set(_ state: State) {
    guard self.state != state else { return }
    self.state = state
    item?.stateChanged(state)
  }
}

/// The app's player: a queue, so one part follows the other without a gap.
@MainActor
final class SpeechQueueOutput: SpeechOutput {
  private(set) var hasFailed = false
  private let player = AVQueuePlayer()
  private var pending: [AVPlayerItem] = []
  private var waiters: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []
  private var observers: [any NSObjectProtocol] = []
  private var statuses: [NSKeyValueObservation] = []

  init() {
    let names = [
      (AVPlayerItem.didPlayToEndTimeNotification, false), (AVPlayerItem.failedToPlayToEndTimeNotification, true),
    ]
    for (name, isFailure) in names {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
          MainActor.assumeIsolated { self?.ended(item, isFailure: isFailure) }
        })
    }
  }

  nonisolated deinit {}

  func enqueue(_ file: URL) {
    guard !hasFailed else { return }
    let item = AVPlayerItem(url: file)
    pending.append(item)
    // A file that cannot be opened never plays, so it never reports an end.
    statuses.append(
      item.observe(\.status) { [weak self] item, _ in
        guard item.status == .failed else { return }
        let id = ObjectIdentifier(item)
        Task { @MainActor in self?.ended(id, isFailure: true) }
      })
    player.insert(item, after: nil)
    player.play()
  }

  func waitUntilPending(atMost count: Int) async {
    guard pending.count > count else { return }
    await withCheckedContinuation { waiters.append((count, $0)) }
  }

  func stop() {
    player.pause()
    player.removeAllItems()
    pending = []
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    statuses = []
    release()
  }

  private func ended(_ item: ObjectIdentifier?, isFailure: Bool) {
    guard pending.contains(where: { ObjectIdentifier($0) == item }) else { return }
    if isFailure {
      hasFailed = true
      player.pause()
      player.removeAllItems()
      pending = []
    }
    pending.removeAll { ObjectIdentifier($0) == item }
    release()
  }

  private func release() {
    let ready = waiters.filter { pending.count <= $0.count }
    waiters.removeAll { pending.count <= $0.count }
    for waiter in ready { waiter.resume.resume() }
  }
}

/// A reading made on this Mac.
@MainActor
final class LocalSpeechReading: SpeechReading {
  let isApproximate: Bool
  private let service: SpeechService
  private let script: SpeechScript

  init(service: SpeechService, message: SpokenMessage) {
    self.service = service
    script = message.script
    isApproximate = message.source == .screen
  }

  nonisolated deinit {}

  func part(_ index: Int) async throws(SpeechError) -> SpeechPart {
    try await service.part(index, of: script)
  }

  func close() {}
}
