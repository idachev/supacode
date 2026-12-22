import AVFoundation
import Foundation
import Testing

@testable import supacode

@MainActor
struct SpeechReaderTests {
  private final class Output: SpeechOutput {
    var files: [String] = []
    var pending = 0
    var isStopped = false
    var hasFailed = false
    private var waiters: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []

    nonisolated deinit {}

    func enqueue(_ file: URL) {
      files.append(file.lastPathComponent)
      pending += 1
    }

    func waitUntilPending(atMost count: Int) async {
      guard pending > count else { return }
      await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func stop() {
      isStopped = true
      pending = 0
      release()
    }

    func finishOne() {
      pending -= 1
      release()
    }

    private func release() {
      let ready = waiters.filter { pending <= $0.count }
      waiters.removeAll { pending <= $0.count }
      for waiter in ready { waiter.resume.resume() }
    }
  }

  private final class Reading: SpeechReading {
    let isApproximate = true
    let parts: Int
    var failsAt: Int?
    var asked: [Int] = []
    var gate: AsyncStream<Void>?
    var isClosed = false

    init(parts: Int, failsAt: Int? = nil) {
      self.parts = parts
      self.failsAt = failsAt
    }

    nonisolated deinit {}

    func part(_ index: Int) async throws(SpeechError) -> SpeechPart {
      asked.append(index)
      if let gate { for await _ in gate { break } }
      if index == failsAt { throw .synthesis }
      return SpeechPart(file: URL(filePath: "/\(index)"), seconds: 1, isLast: index == parts - 1)
    }

    func close() { isClosed = true }
  }

  private final class Harness {
    let output = Output()
    var states: [SpeechReader.State] = []
    lazy var reader = SpeechReader { [output] in output }

    nonisolated deinit {}

    func item(_ reading: Reading, id: String = "a") -> SpeechReader.Item {
      SpeechReader.Item(id: id) { () throws(SpeechError) -> any SpeechReading in
        reading
      } stateChanged: { [weak self] in
        self?.states.append($0)
      }
    }

    func settle(_ condition: () -> Bool) async {
      for _ in 0..<1_000 where !condition() { await Task.yield() }
    }
  }

  @Test func partsAreAskedOneAheadAndPlayedInOrder() async {
    let harness = Harness()
    let reading = Reading(parts: 4)
    harness.reader.toggle(harness.item(reading))
    await harness.settle { reading.asked.count == 2 }
    for _ in 0..<50 { await Task.yield() }
    #expect(reading.asked == [0, 1])
    for played in 1...4 {
      harness.output.finishOne()
      await harness.settle { reading.asked.count == min(played + 2, 4) }
    }
    await harness.settle { harness.reader.state == .idle }
    #expect(harness.output.files == ["0", "1", "2", "3"])
    #expect(harness.states == [.preparing, .playing(isApproximate: true), .idle])
    #expect(reading.isClosed)
  }

  @Test func theSameItemAgainStopsIt() async {
    let harness = Harness()
    let reading = Reading(parts: 4)
    harness.reader.toggle(harness.item(reading))
    await harness.settle { harness.reader.state == .playing(isApproximate: true) }
    harness.reader.toggle(harness.item(reading))
    await harness.settle { reading.isClosed }
    #expect(harness.output.isStopped)
    #expect(harness.reader.itemID == nil)
    #expect(harness.states.last == .idle)
  }

  @Test func stoppingEndsAReadingThatStillWaitsForAPart() async {
    let harness = Harness()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let reading = Reading(parts: 2)
    reading.gate = gate
    harness.reader.toggle(harness.item(reading))
    await harness.settle { !reading.asked.isEmpty }
    harness.reader.stop()
    #expect(reading.isClosed)
    open.finish()
    await harness.settle { false }
    #expect(harness.output.files.isEmpty)
    #expect(harness.reader.state == .idle)
  }

  @Test func anotherItemStopsTheFirst() async {
    let harness = Harness()
    let first = Reading(parts: 4)
    harness.reader.toggle(harness.item(first))
    await harness.settle { harness.reader.state == .playing(isApproximate: true) }
    harness.reader.toggle(harness.item(Reading(parts: 1), id: "b"))
    await harness.settle { first.isClosed }
    #expect(harness.reader.state(of: "a") == .idle)
    #expect(harness.reader.itemID == "b")
  }

  @Test func anErrorIsShownAfterWhatAlreadyPlays() async {
    let harness = Harness()
    let reading = Reading(parts: 4, failsAt: 1)
    harness.reader.toggle(harness.item(reading))
    await harness.settle { reading.asked.count == 2 }
    #expect(harness.reader.state.isActive)
    harness.output.finishOne()
    await harness.settle { !harness.reader.state.isActive }
    #expect(harness.reader.state == .failed("the message could not be read to the end"))
    // The next press tries again.
    harness.reader.toggle(harness.item(Reading(parts: 1)))
    #expect(harness.reader.state == .preparing)
  }

  @Test func aPartThatCannotBePlayedIsNotASuccess() async {
    let harness = Harness()
    let reading = Reading(parts: 3)
    harness.reader.toggle(harness.item(reading))
    await harness.settle { reading.asked.count == 2 }
    harness.output.hasFailed = true
    harness.output.pending = 1
    harness.output.finishOne()
    await harness.settle { !harness.reader.state.isActive }
    #expect(harness.reader.state == .failed("a part of the message could not be played"))
    #expect(reading.asked == [0, 1])
  }

  @Test func aMissingVoiceIsReported() async {
    let harness = Harness()
    var reported = 0
    harness.reader.voiceMissing = { reported += 1 }
    harness.reader.toggle(
      SpeechReader.Item(id: "a") { () throws(SpeechError) -> any SpeechReading in throw .notInstalled })
    await harness.settle { reported == 1 }
    #expect(reported == 1)
  }

  /// The app's real player with a file of silence.
  @Test(.timeLimit(.minutes(1))) func theQueueTellsWhenAPartHasPlayed() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "silence-\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: file) }
    try Self.writeSilence(to: file, seconds: 0.3)
    let output = SpeechQueueOutput()
    output.enqueue(file)
    output.enqueue(file)
    await output.waitUntilPending(atMost: 1)
    await output.waitUntilPending(atMost: 0)
    #expect(!output.hasFailed)
    output.enqueue(URL(filePath: "/nonexistent.m4a"))
    await output.waitUntilPending(atMost: 0)
    #expect(output.hasFailed)
    output.stop()
  }

  private static func writeSilence(to file: URL, seconds: Double) throws {
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
    ]
    let audio = try AVAudioFile(forWriting: file, settings: settings)
    let frames = AVAudioFrameCount(24_000 * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frames))
    buffer.frameLength = frames
    try audio.write(from: buffer)
  }
}
