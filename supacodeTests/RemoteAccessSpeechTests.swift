import Clocks
import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

/// `speech.*`: a client opens a reading of a terminal and fetches its parts.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemoteAccessSpeechTests {
  /// Speaks "text of <content>" in three parts whose bytes are their index.
  private final class Voice {
    let folder = FileManager.default.temporaryDirectory.appending(path: "remote-speech-\(UUID().uuidString)")
    var error: SpeechError?
    var gate: AsyncStream<Void>?
    var messageGate: AsyncStream<Void>?
    var partBytes = 1

    init() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    nonisolated deinit { try? FileManager.default.removeItem(at: folder) }

    var source: RemoteSpeechSource {
      RemoteSpeechSource(
        message: { [self] contentID throws(SpeechError) in
          if let messageGate { for await _ in messageGate { break } }
          if let error { throw error }
          return SpokenMessage(
            id: "m1", script: SpeechScript(text: "text of \(contentID)", speed: 1), source: .transcript)
        },
        part: { [self] index, _, isWanted throws(SpeechError) in
          if let gate { for await _ in gate { break } }
          guard await isWanted() else { throw .invalid("this reading has ended") }
          guard index < 3 else { throw .invalid("no such part") }
          let file = folder.appending(path: "\(index)")
          try? Data(repeating: UInt8(index), count: partBytes).write(to: file)
          return SpeechPart(file: file, seconds: 1.5, isLast: index == 2)
        })
    }
  }

  private let clock = TestClock()

  private func harness(_ voice: Voice?) -> RemoteRouterHarness {
    RemoteRouterHarness(clock: clock, speech: voice?.source)
  }

  private func answers(_ log: RemoteFrameLog, _ type: String, count: Int = 1) async -> [[String: Any]] {
    _ = await RemoteRouterTestSupport.settle { log.messages(ofType: type).count >= count }
    return log.messages(ofType: type)
  }

  private func open(_ harness: RemoteRouterHarness, _ connID: String, _ log: RemoteFrameLog) async throws -> String {
    let before = log.messages(ofType: "speech.get").count
    harness.send(connID, #"{"t":"speech.get","id":21,"contentId":"\#(harness.contents[0].uuidString)"}"#)
    let answer = try #require(await answers(log, "speech.get", count: before + 1).last)
    return try #require(answer["speechId"] as? String)
  }

  @Test func aReadingIsOpenedFetchedAndStopped() async throws {
    let voice = Voice()
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    let speechID = try await open(harness, "phone-1", log)
    let opened = try #require(log.messages(ofType: "speech.get").first)
    #expect(opened["id"] as? Int == 21)
    #expect(opened["contentId"] as? String == harness.contents[0].uuidString)
    #expect(opened["messageId"] as? String == "m1")
    #expect(opened["source"] as? String == "transcript")
    #expect(opened["text"] as? String == "text of \(harness.contents[0])")

    harness.send("phone-1", #"{"t":"speech.part","id":22,"speechId":"\#(speechID)","index":2}"#)
    let part = try #require(await answers(log, "speech.part").first)
    #expect(part["id"] as? Int == 22)
    #expect(part["index"] as? Int == 2)
    #expect(part["mime"] as? String == "audio/mp4")
    #expect(part["seconds"] as? Double == 1.5)
    #expect(part["b64"] as? String == Data([2]).base64EncodedString())
    #expect(part["last"] as? Bool == true)

    for id in [23, 24] {
      harness.send("phone-1", #"{"t":"speech.stop","id":\#(id),"speechId":"\#(speechID)"}"#)
    }
    #expect(await answers(log, "speech.stop", count: 2).count == 2)
    harness.send("phone-1", #"{"t":"speech.part","id":25,"speechId":"\#(speechID)","index":0}"#)
    #expect(await answers(log, "error").first?["code"] as? String == "speech_invalid")
  }

  @Test func aReadingGoesOnOverAnotherConnection() async throws {
    let harness = harness(Voice())
    let relay = harness.openPhone("phone-1")
    let speechID = try await open(harness, "phone-1", relay)
    harness.send("phone-1", #"{"t":"conn.close"}"#)
    let lan = harness.openPhone("phone-2")
    harness.send("phone-2", #"{"t":"speech.part","id":1,"speechId":"\#(speechID)","index":0}"#)
    #expect(await answers(lan, "speech.part").count == 1)
  }

  @Test func refusalsCarryTheirCode() async throws {
    let voice = Voice()
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    let content = harness.contents[0].uuidString
    for (index, error) in [SpeechError.noMessage, .notInstalled, .messageNotFound].enumerated() {
      voice.error = error
      harness.send("phone-1", #"{"t":"speech.get","id":\#(index),"contentId":"\#(content)"}"#)
      let answer = await answers(log, "error", count: index + 1).last
      #expect(answer?["code"] as? String == error.code)
      #expect(answer?["contentId"] as? String == content)
    }
    harness.send("phone-1", #"{"t":"speech.get","id":9}"#)
    harness.send("phone-1", #"{"t":"speech.part","id":9,"speechId":"x"}"#)
    harness.send("phone-1", #"{"t":"speech.part","id":9,"speechId":"x","index":-1}"#)
    harness.send("phone-1", #"{"t":"speech.stop","id":9}"#)
    let invalid = await answers(log, "error", count: 7).suffix(4)
    #expect(invalid.allSatisfy { $0["code"] as? String == "speech_invalid" })
  }

  @Test func aHostWithoutAVoiceServiceSaysSo() async {
    let harness = harness(nil)
    let log = harness.openPhone("phone-1")
    harness.send("phone-1", #"{"t":"speech.get","id":1,"contentId":"\#(harness.contents[0].uuidString)"}"#)
    #expect(await answers(log, "error").first?["code"] as? String == "speech_unavailable")
  }

  @Test func atMostTwoPartsWaitPerConnection() async throws {
    let voice = Voice()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    let speechID = try await open(harness, "phone-1", log)
    voice.gate = gate
    for index in 0...2 {
      harness.send("phone-1", #"{"t":"speech.part","id":\#(index),"speechId":"\#(speechID)","index":\#(index)}"#)
    }
    #expect(await answers(log, "error").first?["code"] as? String == "speech_busy")
    release.finish()
    #expect(await answers(log, "speech.part", count: 2).count == 2)
    voice.gate = nil
    harness.send("phone-1", #"{"t":"speech.part","id":3,"speechId":"\#(speechID)","index":2}"#)
    #expect(await answers(log, "speech.part", count: 3).count == 3)
  }

  @Test func aStoppedReadingMakesNoMoreParts() async throws {
    let voice = Voice()
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    let speechID = try await open(harness, "phone-1", log)
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    voice.gate = gate
    harness.send("phone-1", #"{"t":"speech.part","id":1,"speechId":"\#(speechID)","index":0}"#)
    harness.send("phone-1", #"{"t":"speech.stop","id":2,"speechId":"\#(speechID)"}"#)
    #expect(await answers(log, "speech.stop").count == 1)
    release.finish()
    #expect(await answers(log, "error").first?["code"] as? String == "speech_invalid")
    #expect(log.messages(ofType: "speech.part").isEmpty)
  }

  @Test func atMostTwoMessagesAreLookedForPerConnection() async throws {
    let voice = Voice()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    voice.messageGate = gate
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    for id in 1...3 {
      harness.send(
        "phone-1", #"{"t":"speech.get","id":\#(id),"contentId":"\#(harness.contents[0].uuidString)"}"#)
    }
    #expect(await answers(log, "error").first?["code"] as? String == "speech_busy")
    release.finish()
    #expect(await answers(log, "speech.get", count: 2).count == 2)
  }

  @Test func aPartOverTheLimitIsNotSent() async throws {
    let voice = Voice()
    voice.partBytes = RemoteSpeechDesk.maximumPartBytes + 1
    let harness = harness(voice)
    let log = harness.openPhone("phone-1")
    let speechID = try await open(harness, "phone-1", log)
    harness.send("phone-1", #"{"t":"speech.part","id":1,"speechId":"\#(speechID)","index":0}"#)
    #expect(await answers(log, "error").first?["code"] as? String == "speech_failed")
  }

  @Test func theOldestReadingEndsFirstAndAnIdleOneByItself() async throws {
    let desk = RemoteSpeechDesk(source: Voice().source, clock: clock)
    let voice = Voice()
    let limited = RemoteSpeechDesk(source: voice.source, clock: clock)
    #expect(desk.openReadings.isEmpty)
    var ids: [String] = []
    for _ in 0..<RemoteSpeechDesk.maximumReadings {
      ids.append(try await limited.get(Self.message(contentId: UUID()), connID: "a").speechId)
    }
    _ = try await limited.part(Self.message(speechId: ids[0], index: 0), connID: "a")
    let newest = try await limited.get(Self.message(contentId: UUID()), connID: "a").speechId
    #expect(limited.openReadings == Array(ids[2...]) + [ids[0], newest])
    await Task.megaYield()
    await clock.advance(by: RemoteSpeechDesk.idleLimit)
    #expect(await RemoteRouterTestSupport.settle { limited.openReadings.isEmpty })
  }

  private static func message(
    contentId: UUID? = nil, speechId: String? = nil, index: Int? = nil
  ) -> RemoteInboundMessage {
    var message = RemoteInboundMessage(t: "speech")
    message.contentId = contentId?.uuidString
    message.speechId = speechId
    message.index = index
    return message
  }
}
