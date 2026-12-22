import Clocks
import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

/// The Remote Mac window's reading: the other Mac makes the parts, this one plays them.
@MainActor
struct RemoteClientSpeechTests {
  private final class Host {
    var asked: [String] = []
    var failures: [RemoteClientRequestError] = []

    nonisolated deinit {}

    // swiftlint:disable:next async_without_await
    func answer(_ type: String, _ fields: [String: String], _ ints: [String: Int]) async throws -> [String: String] {
      asked.append(type + (ints["index"].map { " \($0)" } ?? ""))
      if type != "speech.stop", !failures.isEmpty { throw failures.removeFirst() }
      switch type {
      case "speech.get": return ["speechId": "s1", "source": "screen"]
      case "speech.part":
        #expect(fields["speechId"] == "s1")
        return ["b64": Data("sound".utf8).base64EncodedString(), "last": ints["index"] == 1 ? "true" : "false"]
      default: return [:]
      }
    }
  }

  private func open(_ host: Host) async throws -> any SpeechReading {
    let item = RemoteSpeechReading.item(id: "x", contentID: "c", clock: ImmediateClock()) { type, fields, ints, _ in
      try await host.answer(type, fields, ints)
    }
    return try await item.open()
  }

  private static func lost(_ kind: RemoteClientRequestError.Kind = .connectionLost) -> RemoteClientRequestError {
    RemoteClientRequestError(kind: kind, message: "gone", code: nil)
  }

  @Test func partsAreSavedAndRemovedAtTheEnd() async throws {
    let host = Host()
    let reading = try await open(host)
    #expect(reading.isApproximate)
    let first = try await reading.part(0)
    #expect(try Data(contentsOf: first.file) == Data("sound".utf8))
    #expect(!first.isLast)
    #expect(try await reading.part(1).isLast)
    reading.close()
    #expect(!FileManager.default.fileExists(atPath: first.file.path))
    for _ in 0..<100 where host.asked.last != "speech.stop" { await Task.yield() }
    #expect(host.asked == ["speech.get", "speech.part 0", "speech.part 1", "speech.stop"])
  }

  @Test func aLostPathIsAskedAgain() async throws {
    let host = Host()
    let reading = try await open(host)
    host.failures = [Self.lost(), Self.lost(.notConnected)]
    _ = try await reading.part(0)
    #expect(host.asked == ["speech.get", "speech.part 0", "speech.part 0", "speech.part 0"])
    reading.close()
  }

  @Test func theHostsRefusalIsShownAsItIs() async throws {
    let host = Host()
    host.failures = [RemoteClientRequestError(kind: .host, message: "no voice", code: "speech_not_installed")]
    await #expect(throws: SpeechError.remote("no voice")) { _ = try await open(host) }
    #expect(host.asked == ["speech.get"])
  }

  @Test func onlyAHostThatSaysSoOffersTheReading() throws {
    func tab(_ extra: String) throws -> RemoteClientTab {
      try JSONDecoder().decode(
        RemoteClientTab.self, from: Data(#"{"id":"t","contentId":"c","title":"x"\#(extra)}"#.utf8))
    }
    #expect(try tab(#","canSpeak":true"#).canSpeak)
    #expect(try !tab("").canSpeak)
  }
}
